import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/models.dart';

/// Versioned wire format identifier for Orbis cross-device sync bundles.
const String kOrbisSyncFormat = 'orbis_sync_v1';

/// Current schema version for [kOrbisSyncFormat].
const int kOrbisSyncVersion = 1;

/// Maximum UTF-8 byte length eligible for direct ISO 18004 QR code rendering.
const int kOrbisSyncQrMaxBytes = 1800;

/// Summary returned after importing an [kOrbisSyncFormat] bundle.
@immutable
class ConfigSyncImportResult {
  /// Creates an import result summary.
  const ConfigSyncImportResult({
    required this.added,
    required this.updated,
    required this.skipped,
    required this.settingsApplied,
  });

  /// Number of newly created sites.
  final int added;

  /// Number of existing sites updated via smart deduplication.
  final int updated;

  /// Number of malformed/unsupported entries skipped.
  final int skipped;

  /// Whether portable UI & playback preferences were applied.
  final bool settingsApplied;
}

enum _ServerImportOutcome { added, updated, skipped }

/// Cross-device site & preference synchronization service (`orbis_sync_v1`).
///
/// Security contract:
/// - [exportBundle] defaults `includePasswords: false` so exported bundles and
///   sync QR codes contain **zero credentials** unless explicitly opted in.
/// - [importBundle] persists every imported site exclusively through
///   [ServerListNotifier.save], keeping credentials inside the OS Keychain.
abstract final class ConfigSyncService {
  /// Produces a canonical deduplication key from protocol, normalized URL, and root path.
  static String normalizeSiteKey(
    ServerType type,
    String baseUrl,
    String rootPath,
  ) {
    var url = baseUrl.trim().toLowerCase();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    var root = rootPath.trim();
    if (root.isEmpty) {
      root = '/';
    } else {
      if (!root.startsWith('/')) root = '/$root';
      while (root.length > 1 && root.endsWith('/')) {
        root = root.substring(0, root.length - 1);
      }
    }
    return '${type.name}|$url|$root';
  }

  /// Exports sites and portable user preferences as a compact `orbis_sync_v1` JSON string.
  static Future<String> exportBundle({
    required List<ServerConfig> servers,
    required SecretStore secretStore,
    required AppSettingsState settings,
    bool includePasswords = false,
    bool includeSettings = true,
  }) async {
    final exportedServers = <Map<String, Object?>>[];
    for (final s in servers) {
      // Never export machine-local pseudo/sidecar servers (127.0.0.1) to other
      // devices where they would be unreachable and pollute the site list.
      if (s.id == kLocalOpenListServerId || s.id == kLocalServerId) {
        continue;
      }
      var password = '';
      if (includePasswords) {
        final stored = await secretStore.readPassword(s.id);
        password = (stored != null && stored.isNotEmpty) ? stored : s.password;
      }
      exportedServers.add(<String, Object?>{
        'name': s.name,
        'serverType': s.serverType.name,
        'baseUrl': s.baseUrl,
        'username': s.username,
        'password': password,
        'rootPath': s.rootPath,
        'allowInsecureTls': s.allowInsecureTls,
        'maxConcurrency': s.maxConcurrency,
      });
    }

    final payload = <String, Object?>{
      'format': kOrbisSyncFormat,
      'version': kOrbisSyncVersion,
      'exportedAt': DateTime.now().millisecondsSinceEpoch,
      'includePasswords': includePasswords,
      'servers': exportedServers,
      if (includeSettings)
        'settings': <String, Object?>{
          'themeMode': settings.themeMode.name,
          'languagePreference': settings.languagePreference.name,
          'uiFontScale': settings.uiFontScale,
          'gridInlinePreview': settings.gridInlinePreview,
          'hwdecMode': settings.hwdecMode.name,
          'videoQualityProfile': settings.videoQualityProfile.name,
          'hdrToneMapping': settings.hdrToneMapping.name,
          'audioDownmixStereo': settings.audioDownmixStereo,
          'audioNightMode': settings.audioNightMode,
          'audioPassthrough': settings.audioPassthrough,
          'playerBufferMb': settings.playerBufferMb,
          'subtitleScale': settings.subtitleScale,
          'subtitlePos': settings.subtitlePos,
          'subtitleAssOverride': settings.subtitleAssOverride,
          'playerEnginePreference': settings.playerEnginePreference.name,
          'subtitleCodepageName': settings.subtitleCodepageName,
          'subtitleFont': settings.subtitleFont,
        },
    };
    return jsonEncode(payload);
  }

  /// Validates and imports an `orbis_sync_v1` JSON string into [serverListNotifier]
  /// (and optionally [settingsNotifier]), deduplicating sites safely.
  static Future<ConfigSyncImportResult> importBundle(
    String rawJson, {
    required List<ServerConfig> existingServers,
    required SecretStore secretStore,
    required ServerListNotifier serverListNotifier,
    AppSettingsNotifier? settingsNotifier,
    bool applySettings = true,
  }) async {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Empty configuration payload.');
    }

    final Object? decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException(
        'Configuration payload must be a JSON object.',
      );
    }

    final format = decoded['format'];
    final version = decoded['version'];
    if (format != kOrbisSyncFormat || version != kOrbisSyncVersion) {
      throw FormatException(
        'Unsupported sync bundle format: $format (v$version).',
      );
    }

    final rawServers = decoded['servers'];
    if (rawServers is! List<Object?>) {
      throw const FormatException('Missing or invalid "servers" list.');
    }

    final existingByKey = <String, ServerConfig>{
      for (final s in existingServers)
        normalizeSiteKey(s.serverType, s.baseUrl, s.rootPath): s,
    };

    var added = 0;
    var updated = 0;
    var skipped = 0;
    final now = DateTime.now().millisecondsSinceEpoch;

    for (final item in rawServers) {
      final outcome = await _importServerEntry(
        item,
        existingByKey: existingByKey,
        secretStore: secretStore,
        serverListNotifier: serverListNotifier,
        now: now,
      );
      switch (outcome) {
        case _ServerImportOutcome.added:
          added += 1;
        case _ServerImportOutcome.updated:
          updated += 1;
        case _ServerImportOutcome.skipped:
          skipped += 1;
      }
    }

    var settingsApplied = false;
    final rawSettings = decoded['settings'];
    if (applySettings &&
        settingsNotifier != null &&
        rawSettings is Map<String, Object?>) {
      _applyPortableSettings(rawSettings, settingsNotifier);
      settingsApplied = true;
    }

    return ConfigSyncImportResult(
      added: added,
      updated: updated,
      skipped: skipped,
      settingsApplied: settingsApplied,
    );
  }

  static Future<_ServerImportOutcome> _importServerEntry(
    Object? item, {
    required Map<String, ServerConfig> existingByKey,
    required SecretStore secretStore,
    required ServerListNotifier serverListNotifier,
    required int now,
  }) async {
    if (item is! Map<String, Object?>) {
      return _ServerImportOutcome.skipped;
    }
    final rawUrl = (item['baseUrl'] as String? ?? '').trim();
    final uri = Uri.tryParse(rawUrl);
    if (rawUrl.isEmpty ||
        uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return _ServerImportOutcome.skipped;
    }

    final typeName = (item['serverType'] as String? ?? 'openlist')
        .toLowerCase();
    final serverType = typeName == 'webdav'
        ? ServerType.webDav
        : ServerType.openList;
    final rawRoot = (item['rootPath'] as String? ?? '/').trim();
    final rootPath = rawRoot.isEmpty
        ? '/'
        : (rawRoot.startsWith('/') ? rawRoot : '/$rawRoot');
    final rawName = (item['name'] as String? ?? '').trim();
    final name = rawName.isNotEmpty ? rawName : uri.host;
    final username = (item['username'] as String? ?? '').trim();
    var password = item['password'] as String? ?? '';
    final allowInsecureTls = item['allowInsecureTls'] as bool? ?? false;
    final maxConcurrency = ((item['maxConcurrency'] as num?)?.toInt() ?? 4)
        .clamp(1, 16);

    final key = normalizeSiteKey(serverType, rawUrl, rootPath);
    final existing = existingByKey[key];
    if (existing != null) {
      // Preserve existing Keychain password when importing a redacted bundle.
      if (password.isEmpty) {
        final stored = await secretStore.readPassword(existing.id);
        password = (stored != null && stored.isNotEmpty)
            ? stored
            : existing.password;
      }
      final merged = ServerConfig(
        id: existing.id,
        name: name,
        serverType: serverType,
        baseUrl: rawUrl,
        username: username,
        password: password,
        rootPath: rootPath,
        allowInsecureTls: allowInsecureTls,
        maxConcurrency: maxConcurrency,
        createdAt: existing.createdAt,
        updatedAt: now,
      );
      final saved = await serverListNotifier.save(merged);
      existingByKey[key] = saved;
      return _ServerImportOutcome.updated;
    }

    final created = ServerConfig(
      id: '',
      name: name,
      serverType: serverType,
      baseUrl: rawUrl,
      username: username,
      password: password,
      rootPath: rootPath,
      allowInsecureTls: allowInsecureTls,
      maxConcurrency: maxConcurrency,
      createdAt: now,
      updatedAt: now,
    );
    final saved = await serverListNotifier.save(created);
    existingByKey[key] = saved;
    return _ServerImportOutcome.added;
  }

  static void _applyPortableSettings(
    Map<String, Object?> map,
    AppSettingsNotifier notifier,
  ) {
    final themeName = map['themeMode'] as String?;
    if (themeName != null) {
      final mode = ThemeMode.values
          .where((v) => v.name == themeName)
          .firstOrNull;
      if (mode != null) notifier.setThemeMode(mode);
    }
    final langName = map['languagePreference'] as String?;
    if (langName != null) {
      final pref = AppLanguagePreference.values
          .where((v) => v.name == langName)
          .firstOrNull;
      if (pref != null) notifier.setLanguagePreference(pref);
    }
    final fontScale = (map['uiFontScale'] as num?)?.toDouble();
    if (fontScale != null) notifier.setUiFontScale(fontScale);
    final gridPreview = map['gridInlinePreview'] as bool?;
    if (gridPreview != null) notifier.setGridInlinePreview(gridPreview);
    final hwdecName = map['hwdecMode'] as String?;
    if (hwdecName != null) {
      final mode = HwdecMode.values
          .where((v) => v.name == hwdecName)
          .firstOrNull;
      if (mode != null) notifier.setHwdecMode(mode);
    }
    final qualityName = map['videoQualityProfile'] as String?;
    if (qualityName != null) {
      final quality = VideoQualityProfile.values
          .where((v) => v.name == qualityName)
          .firstOrNull;
      if (quality != null) notifier.setVideoQualityProfile(quality);
    }
    final hdrName = map['hdrToneMapping'] as String?;
    if (hdrName != null) {
      final hdr = HdrToneMapping.values
          .where((v) => v.name == hdrName)
          .firstOrNull;
      if (hdr != null) notifier.setHdrToneMapping(hdr);
    }
    final downmix = map['audioDownmixStereo'] as bool?;
    if (downmix != null) notifier.setAudioDownmixStereo(downmix);
    final night = map['audioNightMode'] as bool?;
    if (night != null) notifier.setAudioNightMode(night);
    final passthrough = map['audioPassthrough'] as bool?;
    if (passthrough != null) notifier.setAudioPassthrough(passthrough);
    final bufferMb = (map['playerBufferMb'] as num?)?.toInt();
    if (bufferMb != null) notifier.setPlayerBufferMb(bufferMb);
    final subScale = (map['subtitleScale'] as num?)?.toDouble();
    if (subScale != null) notifier.setSubtitleScale(subScale);
    final subPos = (map['subtitlePos'] as num?)?.toInt();
    if (subPos != null) notifier.setSubtitlePos(subPos);
    final assOverride = map['subtitleAssOverride'] as bool?;
    if (assOverride != null) notifier.setSubtitleAssOverride(assOverride);
    final engineName = map['playerEnginePreference'] as String?;
    if (engineName != null) {
      final pref = PlayerEnginePreference.values
          .where((v) => v.name == engineName)
          .firstOrNull;
      if (pref != null) notifier.setPlayerEnginePreference(pref);
    }
    final codepage = map['subtitleCodepageName'] as String?;
    if (codepage != null && codepage.isNotEmpty) {
      notifier.setSubtitleCodepageName(codepage);
    }
    final font = map['subtitleFont'] as String?;
    if (font != null) notifier.setSubtitleFont(font);
  }
}
