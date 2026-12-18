import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

/// Distinguishes a picked path, an explicit user cancel, and an unavailable OS dialog.
enum NativePickerStatus {
  /// User picked one or more paths.
  picked,

  /// Native dialog opened and the user cancelled it.
  cancelled,

  /// No native dialog utility was available on this host (safe to fall back).
  unavailable,

  /// Selected file could not be staged because local cache lacks free space.
  insufficientStorage,
}

/// Outcome returned by native file/save pickers.
class NativePickerOutcome {
  /// Creates an outcome.
  const NativePickerOutcome({
    required this.status,
    this.paths = const <String>[],
  });

  /// Picked paths (1 for save, >= 1 for multi-select open).
  final List<String> paths;

  /// Resolution status.
  final NativePickerStatus status;

  /// Convenience accessor for single-file pickers.
  String? get singlePath => paths.isEmpty ? null : paths.first;
}

/// A companion external subtitle or audio stream forwarded alongside a direct
/// video URL to an external player (zero video download).
@immutable
class ExternalCompanionTrack {
  /// Creates a companion track descriptor.
  const ExternalCompanionTrack({
    required this.uriOrPath,
    required this.title,
    this.isLocalFile = false,
  });

  /// Direct HTTP(S) URL or local cached file path (for auth-gated tiny subtitles).
  final String uriOrPath;

  /// Human-readable track title / filename shown by the external player.
  final String title;

  /// True when [uriOrPath] points to a local file rather than a remote URL.
  final bool isLocalFile;
}

/// Outcome of launching an external media player, optionally carrying back the
/// resume position reported via Android `onActivityResult` (`MX Player` / `Nova`
/// / `mpv-android` / `mpvKt` / `VLC` / `JustPlayer`).
@immutable
class ExternalMediaLaunchResult {
  /// Creates an external media launch outcome.
  const ExternalMediaLaunchResult({
    required this.launched,
    this.positionMs,
    this.durationMs,
    this.endBy,
    this.fallbackToChooser = false,
  });

  /// Parses the map returned by Android `openExternalUrlForResult` / `openLocalFileForResult`.
  factory ExternalMediaLaunchResult.fromMap(Map<Object?, Object?>? map) {
    if (map == null) {
      return const ExternalMediaLaunchResult(launched: false);
    }
    final launched = map['launched'] == true;
    final rawPos = map['positionMs'];
    final rawDur = map['durationMs'];
    final posMs = rawPos is num ? rawPos.toInt() : null;
    final durMs = rawDur is num ? rawDur.toInt() : null;
    final rawEnd = (map['endBy'] as String?)?.trim();
    final fallback = map['fallbackToChooser'] == true;
    return ExternalMediaLaunchResult(
      launched: launched,
      positionMs: posMs != null && posMs >= 0 ? posMs : null,
      durationMs: durMs != null && durMs >= 0 ? durMs : null,
      endBy: rawEnd != null && rawEnd.isNotEmpty ? rawEnd : null,
      fallbackToChooser: fallback,
    );
  }

  /// True when the OS chooser or external player binary launched successfully.
  final bool launched;

  /// Returned playback position in milliseconds, if reported by the player.
  final int? positionMs;

  /// Returned media duration in milliseconds, if reported by the player.
  final int? durationMs;

  /// Optional player exit reason (e.g. `playback_completion` or `user`).
  final String? endBy;

  /// True when a saved preferred Android player failed to launch (uninstalled
  /// or denied) and Orbis automatically fell back to the OS chooser.
  final bool fallbackToChooser;

  /// True when the external player reported normal end-of-file completion.
  bool get isCompleted => (endBy ?? '').toLowerCase() == 'playback_completion';

  /// True when a usable resume position or completion signal was returned.
  bool get hasReturnedProgress =>
      (positionMs != null && positionMs! > 0) || isCompleted;
}

/// Native OS integration for File Explorer workflows:
/// - Caches remote files to a configurable local temp directory **through TransferManager**
///   so live progress is always visible in the Downloads / Transfers queue.
/// - Opens cached files using native Win32 `ShellExecuteW` (zero `cmd.exe` injection),
///   macOS `open`, Linux `xdg-open`, or OS URI launcher on Mobile.
/// - Reveals downloaded/cached files inside the OS file manager (`SHOpenFolderAndSelectItems`
///   on Windows, `open -R` on macOS, `xdg-open` on Linux).
/// - Opens native Open/Save/Directory-Picker dialogs (COM on Windows, AppleScript on macOS,
///   `zenity` on Linux, and Android SAF via `MainActivity`).
/// Disk usage breakdown inside the unified Orbis cache directory.
class CacheDiskUsage {
  /// Creates a snapshot.
  const CacheDiskUsage({
    this.externalFiles = 0,
    this.externalBytes = 0,
    this.thumbnailFiles = 0,
    this.thumbnailBytes = 0,
  });

  /// Number of external-open & preview temp files on disk.
  final int externalFiles;

  /// Total bytes used by external-open & preview temp files.
  final int externalBytes;

  /// Number of cached thumbnail/cover files on disk.
  final int thumbnailFiles;

  /// Total bytes used by cached thumbnail/cover files.
  final int thumbnailBytes;

  /// Combined file count across all cache subdirectories.
  int get totalFiles => externalFiles + thumbnailFiles;

  /// Combined disk bytes across all cache subdirectories.
  int get totalBytes => externalBytes + thumbnailBytes;
}

abstract final class NativeFileBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );
  static const MethodChannel _androidFileChannel = MethodChannel(
    'com.orbis.orbis/native_file',
  );

  static const String _kIsolatedCustomSubdir = 'orbis_cache';
  static const String _kCacheMarkerFile = '.orbis_cache_marker';
  static const String _kExternalOpenSubdir = 'external_open';
  static const String _kThumbnailsSubdir = 'thumbnails';
  static const String _kPreviewTempSubdir = 'preview_temp';

  static String _cacheRootPath([String? customCacheDir]) {
    final trimmed = (customCacheDir ?? '').trim();
    if (trimmed.isNotEmpty) {
      // Isolate custom cache inside a dedicated `orbis_cache` subdirectory so
      // selecting an existing non-empty user folder (e.g. `~/Downloads`) can
      // never mix user files with regenerable Orbis caches.
      final cleaned = p.normalize(trimmed);
      if (p.basename(cleaned).toLowerCase() == _kIsolatedCustomSubdir) {
        return cleaned;
      }
      return p.join(cleaned, _kIsolatedCustomSubdir);
    }
    if (!kIsWeb && Platform.isLinux) {
      // Never default to world-writable `/tmp/orbis_cache` on Linux (symlink risk
      // + cleared on reboot). Prefer XDG_CACHE_HOME/orbis or $HOME/.cache/orbis.
      final xdgCache = (Platform.environment['XDG_CACHE_HOME'] ?? '').trim();
      if (xdgCache.isNotEmpty) {
        return p.join(xdgCache, 'orbis');
      }
      final home = (Platform.environment['HOME'] ?? '').trim();
      if (home.isNotEmpty) {
        return p.join(home, '.cache', 'orbis');
      }
    }
    return p.join(Directory.systemTemp.path, 'orbis_cache');
  }

  /// Resolves the display path of the unified Orbis cache root without
  /// performing any synchronous filesystem I/O (safe inside `build()`).
  static String effectiveCacheDirPath([String? customCacheDir]) =>
      _cacheRootPath(customCacheDir);

  /// Resolves the unified Orbis cache root directory (user-configured or system temp).
  ///
  /// All regenerable disk caches live inside structured subdirectories here
  /// (`external_open/`, `thumbnails/`, `preview_temp/`), while durable user
  /// data (`orbis.sqlite3`, settings, Keychain secrets) remains safely in
  /// platform application-support storage.
  static Directory effectiveCacheDir([String? customCacheDir]) {
    final dir = Directory(_cacheRootPath(customCacheDir));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
      if (!kIsWeb && (Platform.isLinux || Platform.isMacOS)) {
        try {
          Process.runSync('chmod', <String>['700', dir.path]);
        } catch (_) {
          // Best-effort owner-only permissions on POSIX cache directory.
        }
      }
    }
    try {
      final marker = File(p.join(dir.path, _kCacheMarkerFile));
      if (!marker.existsSync()) {
        marker.writeAsStringSync('orbis_cache_v1\n', flush: true);
      }
    } catch (_) {}
    return dir;
  }

  /// Subdirectory for external-app staged files.
  static Directory externalOpenCacheDir([String? customCacheDir]) {
    final dir = Directory(
      p.join(effectiveCacheDir(customCacheDir).path, _kExternalOpenSubdir),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Subdirectory for disk-cached image/cover thumbnails.
  static Directory thumbnailCacheDir([String? customCacheDir]) {
    final dir = Directory(
      p.join(effectiveCacheDir(customCacheDir).path, _kThumbnailsSubdir),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Subdirectory for temporary preview/extraction scratch files.
  static Directory previewTempCacheDir([String? customCacheDir]) {
    final dir = Directory(
      p.join(effectiveCacheDir(customCacheDir).path, _kPreviewTempSubdir),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Deterministic 64-bit FNV-1a hex digest stable across process restarts
  /// (unlike Dart's per-isolate salted `String.hashCode`).
  static String _stableHashHex(String input) {
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final unit in input.codeUnits) {
      h1 ^= unit & 0xff;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 ^= (unit >> 8) ^ (unit & 0xff);
      h2 = ((h2 * 0x85ebca6b) ^ (h1 >> 7)) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  /// Returns a deterministic local cache path for staging [entry] for external open.
  static String tempCachePathFor({
    required String serverId,
    required String remotePath,
    required String fileName,
    String? customCacheDir,
  }) {
    final safeName = fileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final hash = _stableHashHex('$serverId\u0000$remotePath');
    final cacheDir = externalOpenCacheDir(customCacheDir);
    return p.join(cacheDir.path, '${hash}_$safeName');
  }

  static bool get _isFlutterTest =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  static (int, int) _measureDirSync(Directory dir) {
    if (!dir.existsSync()) return (0, 0);
    var files = 0;
    var bytes = 0;
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File) {
        files += 1;
        try {
          bytes += entity.lengthSync();
        } catch (_) {}
      }
    }
    return (files, bytes);
  }

  static Future<(int, int)> _measureDirAsync(Directory dir) async {
    if (!await dir.exists()) return (0, 0);
    var files = 0;
    var bytes = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        files += 1;
        try {
          bytes += await entity.length();
        } catch (_) {}
      }
    }
    return (files, bytes);
  }

  /// Measures live disk occupancy across all regenerable cache categories
  /// asynchronously on Dart's native I/O worker pool.
  static Future<CacheDiskUsage> measureCacheDiskUsage([
    String? customCacheDir,
  ]) async {
    final root = Directory(_cacheRootPath(customCacheDir));
    if (_isFlutterTest) {
      if (!root.existsSync()) return const CacheDiskUsage();
      var extFiles = 0;
      var extBytes = 0;
      var thumbFiles = 0;
      var thumbBytes = 0;
      for (final entity in root.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (entity is Directory && name == _kThumbnailsSubdir) {
          final (c, b) = _measureDirSync(entity);
          thumbFiles += c;
          thumbBytes += b;
        } else if (entity is Directory &&
            (name == _kExternalOpenSubdir || name == _kPreviewTempSubdir)) {
          final (c, b) = _measureDirSync(entity);
          extFiles += c;
          extBytes += b;
        }
      }
      return CacheDiskUsage(
        externalFiles: extFiles,
        externalBytes: extBytes,
        thumbnailFiles: thumbFiles,
        thumbnailBytes: thumbBytes,
      );
    }
    if (!await root.exists()) return const CacheDiskUsage();
    var extFiles = 0;
    var extBytes = 0;
    var thumbFiles = 0;
    var thumbBytes = 0;
    await for (final entity in root.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory && name == _kThumbnailsSubdir) {
        final (c, b) = await _measureDirAsync(entity);
        thumbFiles += c;
        thumbBytes += b;
      } else if (entity is Directory &&
          (name == _kExternalOpenSubdir || name == _kPreviewTempSubdir)) {
        final (c, b) = await _measureDirAsync(entity);
        extFiles += c;
        extBytes += b;
      }
    }
    return CacheDiskUsage(
      externalFiles: extFiles,
      externalBytes: extBytes,
      thumbnailFiles: thumbFiles,
      thumbnailBytes: thumbBytes,
    );
  }

  /// Clears external-open & preview temp files strictly inside `external_open/`
  /// and `preview_temp/` without touching `thumbnails/` or any unrelated files.
  static Future<int> clearExternalOpenCache([String? customCacheDir]) async {
    final root = Directory(_cacheRootPath(customCacheDir));
    if (_isFlutterTest) {
      if (!root.existsSync()) return 0;
      var removed = 0;
      for (final subdirName in const <String>[
        _kExternalOpenSubdir,
        _kPreviewTempSubdir,
      ]) {
        final subdir = Directory(p.join(root.path, subdirName));
        if (!subdir.existsSync()) continue;
        for (final child in subdir.listSync(followLinks: false)) {
          try {
            child.deleteSync(recursive: true);
            removed += 1;
          } catch (_) {}
        }
      }
      return removed;
    }
    if (!await root.exists()) return 0;
    var removed = 0;
    for (final subdirName in const <String>[
      _kExternalOpenSubdir,
      _kPreviewTempSubdir,
    ]) {
      final subdir = Directory(p.join(root.path, subdirName));
      if (!await subdir.exists()) continue;
      await for (final child in subdir.list(followLinks: false)) {
        try {
          await child.delete(recursive: true);
          removed += 1;
        } catch (_) {}
      }
    }
    return removed;
  }

  /// Clears disk-cached thumbnails/covers inside `thumbnails/` asynchronously.
  static Future<int> clearThumbnailDiskCache([String? customCacheDir]) async {
    final dir = Directory(
      p.join(_cacheRootPath(customCacheDir), _kThumbnailsSubdir),
    );
    if (_isFlutterTest) {
      if (!dir.existsSync()) return 0;
      var removed = 0;
      for (final entity in dir.listSync(followLinks: false)) {
        try {
          entity.deleteSync(recursive: true);
          removed += 1;
        } catch (_) {}
      }
      return removed;
    }
    if (!await dir.exists()) return 0;
    var removed = 0;
    await for (final entity in dir.list(followLinks: false)) {
      try {
        await entity.delete(recursive: true);
        removed += 1;
      } catch (_) {}
    }
    return removed;
  }

  /// Clears all cached files inside the unified cache directory.
  /// Returns the number of deleted entries.
  static Future<int> clearTempCache([String? customCacheDir]) async {
    final ext = await clearExternalOpenCache(customCacheDir);
    final thumbs = await clearThumbnailDiskCache(customCacheDir);
    return ext + thumbs;
  }

  /// Returns `true` when [file] matches [entry]'s expected byte length and is
  /// at least as new as [entry.modifiedAt] (preventing stale cache hits when a
  /// remote file is overwritten with the exact same byte count).
  static bool isStagedFileFresh(File file, FileEntry entry) {
    if (!file.existsSync() || entry.size <= 0) return false;
    try {
      final stat = file.statSync();
      if (stat.size != entry.size) return false;
      if (entry.modifiedAt > 0 &&
          stat.modified.millisecondsSinceEpoch < entry.modifiedAt * 1000) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Downloads [entry] into the local temp cache **tracked inside the visible
  /// Transfer Queue**, returning the ready local file path on completion.
  ///
  /// Buffers early progress events emitted before [enqueueDownload] returns so
  /// tiny fast-completing files never hang waiting for an already-fired event.
  static Future<String> cacheViaTransferQueue({
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
  }) async {
    final container = ProviderScope.containerOf(ref.context, listen: false);
    final customDir = container.read(appSettingsProvider).tempCacheDir;
    final localPath = tempCachePathFor(
      serverId: serverId,
      remotePath: entry.path,
      fileName: entry.name,
      customCacheDir: customDir,
    );
    final existing = File(localPath);
    if (isStagedFileFresh(existing, entry)) {
      return localPath;
    }

    final repo = container.read(coreRepositoryProvider);
    final transferNotifier = container.read(transferListProvider.notifier);
    final completer = Completer<String>();
    String? taskId;
    var observedTask = false;

    void inspectTasks(List<TransferTask> tasks, {bool failIfMissing = false}) {
      if (completer.isCompleted || taskId == null) return;
      final match = tasks.where((t) => t.id == taskId).firstOrNull;
      if (match == null) {
        if (observedTask || failIfMissing) {
          if (existing.existsSync() &&
              (entry.size <= 0 || isStagedFileFresh(existing, entry))) {
            completer.complete(localPath);
          } else {
            completer.completeError(
              StateError('Download removed from transfer queue'),
            );
          }
        }
        return;
      }
      observedTask = true;
      switch (match.status) {
        case TransferStatus.completed:
          completer.complete(localPath);
        case TransferStatus.failed:
          completer.completeError(
            StateError(match.errorMessage ?? 'Download failed'),
          );
        case TransferStatus.cancelled:
          completer.completeError(StateError('Download cancelled'));
        case TransferStatus.pending:
        case TransferStatus.running:
        case TransferStatus.paused:
          break;
      }
    }

    // Bind to the app-scoped ProviderContainer rather than a transient WidgetRef
    // so navigating away from the initiating page never kills the listener or
    // throws StateError while the transfer is still running.
    final subscription = container.listen<AsyncValue<List<TransferTask>>>(
      transferListProvider,
      (_, next) {
        final tasks = next.value;
        if (tasks != null) inspectTasks(tasks);
      },
    );

    try {
      final task = await transferNotifier.enqueueDownload(
        serverId: serverId,
        remotePath: entry.path,
        localPath: localPath,
      );
      taskId = task.id;
      inspectTasks(<TransferTask>[task]);
      if (!completer.isCompleted) {
        final current = container.read(transferListProvider).value;
        if (current != null) inspectTasks(current);
      }
      if (!completer.isCompleted) {
        final latest = await repo.listTransfers();
        inspectTasks(latest, failIfMissing: true);
      }
      return await completer.future;
    } finally {
      subscription.close();
    }
  }

  /// Optional test hook intercepting external media URL launches in widget/unit tests.
  @visibleForTesting
  static Future<bool> Function({
    required String url,
    required String mimeType,
    String? title,
    Map<String, String> headers,
    String? customPlayerPath,
  })?
  debugExternalUrlLauncher;

  /// Optional test hook intercepting result-returning external media launches.
  @visibleForTesting
  static Future<ExternalMediaLaunchResult> Function({
    required String url,
    required String mimeType,
    String? title,
    Map<String, String> headers,
    String? customPlayerPath,
    Duration? startPosition,
    required bool expectResult,
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
  })?
  debugExternalMediaResultLauncher;

  /// Optional test hook intercepting native local file launches in tests.
  @visibleForTesting
  static Future<bool> Function(String localPath, {String? mimeType})?
  debugNativeFileOpener;

  /// Optional test hook intercepting result-returning local media launches.
  @visibleForTesting
  static Future<ExternalMediaLaunchResult> Function(
    String localPath, {
    String? mimeType,
    Duration? startPosition,
    required bool expectResult,
  })?
  debugLocalMediaResultOpener;

  static bool _externalPlayerDetected = false;
  static String? _cachedDesktopExternalPlayer;

  /// Detects an installed desktop external media player binary (`IINA`,
  /// `PotPlayer`, `mpv`, `VLC`, etc.) asynchronously and caches the result.
  static Future<String?> detectDesktopExternalPlayer() async {
    if (kIsWeb) return null;
    if (_externalPlayerDetected) return _cachedDesktopExternalPlayer;
    String? detected;
    if (Platform.isMacOS) {
      const candidates = <String>[
        '/Applications/IINA.app',
        '/Applications/mpv.app',
        '/Applications/VLC.app',
        '/opt/homebrew/bin/mpv',
        '/usr/local/bin/mpv',
      ];
      for (final path in candidates) {
        if (await File(path).exists() || await Directory(path).exists()) {
          detected = path;
          break;
        }
      }
    } else if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'] ?? '';
      final candidates = <String>[
        r'C:\Program Files\DAUM\PotPlayer\PotPlayerMini64.exe',
        r'C:\Program Files (x86)\DAUM\PotPlayer\PotPlayerMini.exe',
        r'C:\Program Files\VideoLAN\VLC\vlc.exe',
        r'C:\Program Files (x86)\VideoLAN\VLC\vlc.exe',
        if (localAppData.isNotEmpty)
          p.join(localAppData, 'Programs', 'mpv.net', 'mpvnet.exe'),
      ];
      for (final path in candidates) {
        if (await File(path).exists()) {
          detected = path;
          break;
        }
      }
      if (detected == null) {
        for (final cmd in const <String>['mpv.exe', 'vlc.exe']) {
          try {
            final res = await Process.run('where', <String>[cmd]);
            if (res.exitCode == 0) {
              final found = res.stdout
                  .toString()
                  .trim()
                  .split('\n')
                  .first
                  .trim();
              if (found.isNotEmpty) {
                detected = found;
                break;
              }
            }
          } catch (_) {}
        }
      }
    } else if (Platform.isLinux) {
      for (final cmd in const <String>['mpv', 'vlc', 'celluloid', 'smplayer']) {
        try {
          final res = await Process.run('which', <String>[cmd]);
          if (res.exitCode == 0) {
            final found = res.stdout.toString().trim().split('\n').first.trim();
            if (found.isNotEmpty) {
              detected = found;
              break;
            }
          }
        } catch (_) {}
      }
    }
    _cachedDesktopExternalPlayer = detected;
    _externalPlayerDetected = true;
    return detected;
  }

  /// Test-only hook to observe companion subtitle/audio tracks passed to
  /// [openExternalMediaUrl].
  @visibleForTesting
  static void Function({
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
  })?
  debugExternalCompanionsObserver;

  /// Test-only hook to override Android installed external player discovery.
  @visibleForTesting
  static Future<List<ExternalPlayerPreference>> Function({
    required bool isAudio,
  })?
  debugListAndroidExternalPlayers;

  /// Test-only hook overriding [pickDirectoryOutcome] so widget tests can
  /// deterministically simulate picked / cancelled / unavailable outcomes.
  @visibleForTesting
  static Future<NativePickerOutcome> Function({
    required String title,
    String? initialDirectory,
  })?
  debugDirectoryPickerOutcome;

  /// Test-only hook to observe the preferred Android package/activity forwarded
  /// into external launch calls without altering existing launcher test hooks.
  @visibleForTesting
  static void Function({String? preferredPackage, String? preferredActivity})?
  debugExternalTargetObserver;

  /// Lists compatible installed external video or audio players on Android
  /// (powered by `PackageManager.queryIntentActivities` + Manifest `<queries>`).
  static Future<List<ExternalPlayerPreference>> listAndroidExternalPlayers({
    required bool isAudio,
  }) async {
    final testHook = debugListAndroidExternalPlayers;
    if (testHook != null) {
      return testHook(isAudio: isAudio);
    }
    if (kIsWeb || !Platform.isAndroid) {
      return const <ExternalPlayerPreference>[];
    }
    try {
      final raw = await _androidFileChannel.invokeListMethod<Object?>(
        'listExternalMediaPlayers',
        <String, Object>{'mimePrefix': isAudio ? 'audio' : 'video'},
      );
      if (raw == null || raw.isEmpty) {
        return const <ExternalPlayerPreference>[];
      }
      final players = <ExternalPlayerPreference>[];
      for (final item in raw) {
        final parsed = ExternalPlayerPreference.fromJson(item);
        if (parsed != null) {
          players.add(parsed);
        }
      }
      return List<ExternalPlayerPreference>.unmodifiable(players);
    } catch (_) {
      return const <ExternalPlayerPreference>[];
    }
  }

  static String _formatPotPlayerSeek(Duration d) {
    final totalSec = d.inSeconds.clamp(0, 359999);
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  /// Launches a streaming media URL directly in an external player without
  /// downloading the file first (Android `ACTION_VIEW` with MIME/headers/subs,
  /// or Desktop `IINA` / `PotPlayer` / `mpv` / `VLC` / OS URL handler).
  static Future<bool> openExternalMediaUrl(
    String url, {
    required String mimeType,
    String? title,
    Map<String, String> headers = const <String, String>{},
    String? customPlayerPath,
    List<ExternalCompanionTrack> subtitleTracks =
        const <ExternalCompanionTrack>[],
    List<ExternalCompanionTrack> audioTracks = const <ExternalCompanionTrack>[],
    Duration? startPosition,
    String? preferredPackage,
    String? preferredActivity,
  }) async {
    final result = await openExternalMediaUrlForResult(
      url,
      mimeType: mimeType,
      title: title,
      headers: headers,
      customPlayerPath: customPlayerPath,
      subtitleTracks: subtitleTracks,
      audioTracks: audioTracks,
      startPosition: startPosition,
      expectResult: false,
      preferredPackage: preferredPackage,
      preferredActivity: preferredActivity,
    );
    return result.launched;
  }

  /// Launches a streaming media URL in an external player, passing an optional
  /// [startPosition] and (on Android when [expectResult] is `true`) awaiting
  /// the external player's `ActivityResult` progress extras upon return.
  static Future<ExternalMediaLaunchResult> openExternalMediaUrlForResult(
    String url, {
    required String mimeType,
    String? title,
    Map<String, String> headers = const <String, String>{},
    String? customPlayerPath,
    List<ExternalCompanionTrack> subtitleTracks =
        const <ExternalCompanionTrack>[],
    List<ExternalCompanionTrack> audioTracks = const <ExternalCompanionTrack>[],
    Duration? startPosition,
    bool expectResult = false,
    String? preferredPackage,
    String? preferredActivity,
  }) async {
    final trimmed = url.trim();
    if (kIsWeb || trimmed.isEmpty) {
      return const ExternalMediaLaunchResult(launched: false);
    }
    final startPos = (startPosition != null && startPosition > Duration.zero)
        ? startPosition
        : null;
    final cleanPkg = preferredPackage?.trim();
    final cleanAct = preferredActivity?.trim();
    debugExternalTargetObserver?.call(
      preferredPackage: cleanPkg != null && cleanPkg.isNotEmpty
          ? cleanPkg
          : null,
      preferredActivity: cleanAct != null && cleanAct.isNotEmpty
          ? cleanAct
          : null,
    );
    debugExternalCompanionsObserver?.call(
      subtitleTracks: subtitleTracks,
      audioTracks: audioTracks,
    );
    final resultHook = debugExternalMediaResultLauncher;
    if (resultHook != null) {
      return resultHook(
        url: trimmed,
        mimeType: mimeType,
        title: title,
        headers: headers,
        customPlayerPath: customPlayerPath,
        startPosition: startPos,
        expectResult: expectResult,
        subtitleTracks: subtitleTracks,
        audioTracks: audioTracks,
      );
    }
    final hook = debugExternalUrlLauncher;
    if (hook != null) {
      final ok = await hook(
        url: trimmed,
        mimeType: mimeType,
        title: title,
        headers: headers,
        customPlayerPath: customPlayerPath,
      );
      return ExternalMediaLaunchResult(launched: ok);
    }

    try {
      if (Platform.isAndroid) {
        final raw = await _androidFileChannel.invokeMapMethod<Object?, Object?>(
          'openExternalUrlForResult',
          <String, Object?>{
            'url': trimmed,
            'mimeType': mimeType,
            'title': title,
            if (startPos != null) 'startPositionMs': startPos.inMilliseconds,
            'expectResult': expectResult,
            if (cleanPkg != null && cleanPkg.isNotEmpty)
              'preferredPackage': cleanPkg,
            if (cleanAct != null && cleanAct.isNotEmpty)
              'preferredActivity': cleanAct,
            if (headers.isNotEmpty) 'headers': headers,
            if (subtitleTracks.isNotEmpty)
              'subtitles': subtitleTracks
                  .map(
                    (s) => <String, Object>{
                      'uri': s.uriOrPath,
                      'title': s.title,
                      'isLocalFile': s.isLocalFile,
                    },
                  )
                  .toList(growable: false),
          },
        );
        final outcome = ExternalMediaLaunchResult.fromMap(raw);
        if (outcome.launched) return outcome;
        final fallbackOk = await launchUrl(
          Uri.parse(trimmed),
          mode: LaunchMode.externalApplication,
        );
        return ExternalMediaLaunchResult(
          launched: fallbackOk,
          fallbackToChooser: outcome.fallbackToChooser,
        );
      }

      if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
        final explicit = (customPlayerPath ?? '').trim();
        final player = explicit.isNotEmpty
            ? explicit
            : await detectDesktopExternalPlayer();
        if (player != null && player.isNotEmpty) {
          // Validate URL/path BEFORE any platform branch (including macOS `.app`)
          // to prevent scheme abuse or leading-`-` argument injection.
          final parsedTarget = Uri.tryParse(trimmed);
          final hasSafeScheme =
              parsedTarget != null &&
              const <String>{
                'http',
                'https',
                'file',
              }.contains(parsedTarget.scheme.toLowerCase());
          final isSafeLocalPath =
              !trimmed.startsWith('-') && File(trimmed).existsSync();
          if (!hasSafeScheme && !isSafeLocalPath) {
            return const ExternalMediaLaunchResult(launched: false);
          }

          String sanitizeCliValue(String raw) =>
              raw.replaceAll(RegExp(r'[\r\n\x00]'), ' ');

          final lower = p.basename(player).toLowerCase();
          if (Platform.isMacOS && player.endsWith('.app')) {
            final args = <String>['-a', player];
            if (lower.contains('iina') || lower.contains('mpv')) {
              final flagPrefix = lower.contains('iina') ? '--mpv-' : '--';
              args.addAll(<String>['--args', trimmed]);
              if (title != null && title.isNotEmpty) {
                args.add(
                  '${flagPrefix}force-media-title=${sanitizeCliValue(title)}',
                );
              }
              if (startPos != null) {
                args.add('${flagPrefix}start=${startPos.inSeconds}');
              }
              for (final entry in headers.entries) {
                args.add(
                  '${flagPrefix}http-header-fields-append=${sanitizeCliValue(entry.key)}: ${sanitizeCliValue(entry.value)}',
                );
              }
              for (final sub in subtitleTracks) {
                args.add(
                  '${flagPrefix}sub-files-append=${sanitizeCliValue(sub.uriOrPath)}',
                );
              }
              for (final aud in audioTracks) {
                args.add(
                  '${flagPrefix}audio-files-append=${sanitizeCliValue(aud.uriOrPath)}',
                );
              }
            } else {
              args.add(trimmed);
            }
            await Process.start('open', args, mode: ProcessStartMode.detached);
            return const ExternalMediaLaunchResult(launched: true);
          }

          final args = <String>[];
          if (lower.contains('mpv')) {
            if (title != null && title.isNotEmpty) {
              args.add('--force-media-title=${sanitizeCliValue(title)}');
            }
            if (startPos != null) {
              args.add('--start=${startPos.inSeconds}');
            }
            for (final entry in headers.entries) {
              // Use --http-header-fields-append per header instead of comma-joining
              // so commas inside header values (e.g. User-Agent / Cookie) cannot
              // split or inject extra headers.
              args.add(
                '--http-header-fields-append=${sanitizeCliValue(entry.key)}: ${sanitizeCliValue(entry.value)}',
              );
            }
            for (final sub in subtitleTracks) {
              args.add('--sub-file=${sanitizeCliValue(sub.uriOrPath)}');
            }
            for (final aud in audioTracks) {
              args.add('--audio-file=${sanitizeCliValue(aud.uriOrPath)}');
            }
            args.add('--');
            args.add(trimmed);
          } else if (lower.contains('vlc')) {
            if (title != null && title.isNotEmpty) {
              args.add('--meta-title=${sanitizeCliValue(title)}');
            }
            if (startPos != null) {
              args.add('--start-time=${startPos.inSeconds}');
            }
            for (final entry in headers.entries) {
              final k = entry.key.toLowerCase();
              if (k == 'referer') {
                args.add('--http-referrer=${sanitizeCliValue(entry.value)}');
              } else if (k == 'user-agent') {
                args.add('--http-user-agent=${sanitizeCliValue(entry.value)}');
              }
            }
            for (final sub in subtitleTracks) {
              args.add(
                sub.isLocalFile
                    ? '--sub-file=${sanitizeCliValue(sub.uriOrPath)}'
                    : '--input-slave=${sanitizeCliValue(sub.uriOrPath)}',
              );
            }
            for (final aud in audioTracks) {
              args.add('--input-slave=${sanitizeCliValue(aud.uriOrPath)}');
            }
            args.add('--');
            args.add(trimmed);
          } else if (lower.contains('potplayer')) {
            args.add(trimmed);
            if (startPos != null) {
              args.add('/seek=${_formatPotPlayerSeek(startPos)}');
            }
            if (subtitleTracks.isNotEmpty) {
              args.add(
                '/sub=${sanitizeCliValue(subtitleTracks.first.uriOrPath)}',
              );
            }
          } else {
            args.add('--');
            args.add(trimmed);
          }
          await Process.start(player, args, mode: ProcessStartMode.detached);
          return const ExternalMediaLaunchResult(launched: true);
        }
      }

      final ok = await launchUrl(
        Uri.parse(trimmed),
        mode: LaunchMode.externalApplication,
      );
      return ExternalMediaLaunchResult(launched: ok);
    } catch (_) {
      return const ExternalMediaLaunchResult(launched: false);
    }
  }

  /// Opens a local file with an external app, optionally passing a resume
  /// [startPosition] and awaiting Android `ActivityResult` progress when
  /// [expectResult] is `true`.
  static Future<ExternalMediaLaunchResult> openLocalFileForResult(
    String localPath, {
    String? mimeType,
    Duration? startPosition,
    bool expectResult = false,
    String? preferredPackage,
    String? preferredActivity,
  }) async {
    if (kIsWeb || localPath.trim().isEmpty) {
      return const ExternalMediaLaunchResult(launched: false);
    }
    final startPos = (startPosition != null && startPosition > Duration.zero)
        ? startPosition
        : null;
    final cleanPkg = preferredPackage?.trim();
    final cleanAct = preferredActivity?.trim();
    debugExternalTargetObserver?.call(
      preferredPackage: cleanPkg != null && cleanPkg.isNotEmpty
          ? cleanPkg
          : null,
      preferredActivity: cleanAct != null && cleanAct.isNotEmpty
          ? cleanAct
          : null,
    );
    final resultHook = debugLocalMediaResultOpener;
    if (resultHook != null) {
      return resultHook(
        localPath,
        mimeType: mimeType,
        startPosition: startPos,
        expectResult: expectResult,
      );
    }
    final legacyHook = debugNativeFileOpener;
    if (legacyHook != null) {
      final ok = await legacyHook(localPath, mimeType: mimeType);
      return ExternalMediaLaunchResult(launched: ok);
    }
    try {
      if (Platform.isAndroid) {
        final raw = await _androidFileChannel.invokeMapMethod<Object?, Object?>(
          'openLocalFileForResult',
          <String, Object?>{
            'path': localPath,
            'mimeType': mimeType,
            if (startPos != null) 'startPositionMs': startPos.inMilliseconds,
            'expectResult': expectResult,
            if (cleanPkg != null && cleanPkg.isNotEmpty)
              'preferredPackage': cleanPkg,
            if (cleanAct != null && cleanAct.isNotEmpty)
              'preferredActivity': cleanAct,
          },
        );
        return ExternalMediaLaunchResult.fromMap(raw);
      }
      final ok = await openWithNativeApp(
        localPath,
        mimeType: mimeType,
        preferredPackage: cleanPkg,
        preferredActivity: cleanAct,
      );
      return ExternalMediaLaunchResult(launched: ok);
    } catch (_) {
      return const ExternalMediaLaunchResult(launched: false);
    }
  }

  /// Opens [localPath] with the operating system's default registered app.
  static Future<bool> openWithNativeApp(
    String localPath, {
    String? mimeType,
    String? preferredPackage,
    String? preferredActivity,
  }) async {
    if (kIsWeb || localPath.trim().isEmpty) return false;
    final hook = debugNativeFileOpener;
    if (hook != null) {
      return hook(localPath, mimeType: mimeType);
    }
    final cleanPkg = preferredPackage?.trim();
    final cleanAct = preferredActivity?.trim();
    try {
      if (Platform.isAndroid) {
        final ok = await _androidFileChannel.invokeMethod<bool>(
          'openLocalFile',
          <String, Object?>{
            'path': localPath,
            'mimeType': mimeType,
            if (cleanPkg != null && cleanPkg.isNotEmpty)
              'preferredPackage': cleanPkg,
            if (cleanAct != null && cleanAct.isNotEmpty)
              'preferredActivity': cleanAct,
          },
        );
        if (ok == true) return true;
      }
      if (Platform.isWindows) {
        try {
          final ok = await _channel.invokeMethod<bool>(
            'openWithNativeApp',
            <String, Object>{'path': localPath},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          // Fallback without invoking cmd.exe shell parsing: explorer.exe takes a literal arg.
          await Process.start('explorer.exe', <String>[
            localPath,
          ], mode: ProcessStartMode.detached);
          return true;
        }
        return false;
      }
      if (Platform.isMacOS) {
        try {
          final ok = await _channel.invokeMethod<bool>(
            'openWithNativeApp',
            <String, Object>{'path': localPath},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start('open', <String>[
            localPath,
          ], mode: ProcessStartMode.detached);
          return true;
        }
        return false;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[
          localPath,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      return await launchUrl(
        Uri.file(localPath),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  /// Reveals [localPath] inside the OS file manager (selecting the file on
  /// Windows/macOS or opening its parent folder on Linux/Mobile).
  static Future<bool> revealInFileManager(String localPath) async {
    if (kIsWeb || localPath.trim().isEmpty) return false;
    try {
      final parentDir = p.dirname(localPath);
      if (Platform.isWindows) {
        final target = File(localPath).existsSync() ? localPath : parentDir;
        try {
          final ok = await _channel.invokeMethod<bool>(
            'revealInFileManager',
            <String, Object>{'path': target},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start(
            'explorer.exe',
            File(localPath).existsSync()
                ? <String>['/select,', localPath]
                : <String>[parentDir],
            mode: ProcessStartMode.detached,
          );
          return true;
        }
        return false;
      }
      if (Platform.isMacOS) {
        final target = File(localPath).existsSync() ? localPath : parentDir;
        try {
          final ok = await _channel.invokeMethod<bool>(
            'revealInFileManager',
            <String, Object>{'path': target},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start(
            'open',
            File(localPath).existsSync()
                ? <String>['-R', localPath]
                : <String>[parentDir],
            mode: ProcessStartMode.detached,
          );
          return true;
        }
        return false;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[
          parentDir,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isAndroid) {
        // Android 7+ throws FileUriExposedException for raw `file://` directory
        // URIs; return false cleanly so callers show the local file path.
        return false;
      }
      return await launchUrl(
        Uri.directory(parentDir),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  /// Opens a native OS Save-File dialog distinguishing user cancel from
  /// missing OS dialog support so cancelling never triggers a redundant prompt.
  static Future<NativePickerOutcome> pickSaveFileOutcome({
    required String suggestedName,
    String title = 'Save File As',
    String? initialDirectory,
  }) async {
    if (kIsWeb) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    final cleanInitDir = initialDirectory?.trim();
    final hasInitDir = cleanInitDir != null && cleanInitDir.isNotEmpty;
    try {
      if (Platform.isWindows || Platform.isMacOS) {
        try {
          final out = await _channel.invokeMethod<String>(
            'pickSaveFile',
            <String, Object>{
              'suggestedName': suggestedName,
              'title': title,
              if (hasInitDir) 'initialDirectory': cleanInitDir,
            },
          );
          if (out == null || out.trim().isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: <String>[out.trim()],
          );
        } on MissingPluginException {
          if (!Platform.isMacOS) rethrow;
        }
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'POSIX path of (choose file name with prompt (item 1 of argv) default name (item 2 of argv))',
          '-e',
          'end run',
          '--',
          title,
          suggestedName,
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final out = (res.stdout as String).trim();
        return out.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: <String>[out],
              );
      }
      if (Platform.isLinux) {
        try {
          final out = await _channel.invokeMethod<String>(
            'pickSaveFile',
            <String, Object>{
              'suggestedName': suggestedName,
              'title': title,
              if (hasInitDir) 'initialDirectory': cleanInitDir,
            },
          );
          if (out == null || out.trim().isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: <String>[out.trim()],
          );
        } on MissingPluginException {
          // Fall back to zenity in headless/test environments.
        }
        final zenityFilename = hasInitDir
            ? p.join(cleanInitDir, suggestedName)
            : suggestedName;
        final res = await Process.run('zenity', <String>[
          '--file-selection',
          '--save',
          '--confirm-overwrite',
          '--title=$title',
          '--filename=$zenityFilename',
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final out = (res.stdout as String).trim();
        return out.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: <String>[out],
              );
      }
    } catch (_) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Opens a native OS Save-File dialog on Windows/macOS/Linux.
  static Future<String?> pickSaveFilePath({
    required String suggestedName,
    String title = 'Save File As',
    String? initialDirectory,
  }) async {
    final outcome = await pickSaveFileOutcome(
      suggestedName: suggestedName,
      title: title,
      initialDirectory: initialDirectory,
    );
    return outcome.singlePath;
  }

  /// Opens a native multi-file Open-File dialog on Desktop & Android.
  static Future<NativePickerOutcome> pickOpenFilePaths({
    String title = 'Select Files to Upload',
  }) async {
    if (kIsWeb) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    try {
      if (Platform.isAndroid) {
        try {
          final picked = await _androidFileChannel.invokeListMethod<String>(
            'pickFiles',
            <String, Object>{'title': title, 'allowMultiple': true},
          );
          if (picked == null || picked.isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: picked
                .where((e) => e.trim().isNotEmpty)
                .toList(growable: false),
          );
        } on PlatformException catch (e) {
          if (e.code == 'INSUFFICIENT_STORAGE') {
            return const NativePickerOutcome(
              status: NativePickerStatus.insufficientStorage,
            );
          }
          rethrow;
        }
      }
      if (Platform.isWindows || Platform.isMacOS) {
        try {
          final picked = await _channel.invokeListMethod<String>(
            'pickOpenFiles',
            <String, Object>{'title': title, 'allowMultiple': true},
          );
          if (picked == null || picked.isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: picked
                .where((e) => e.trim().isNotEmpty)
                .toList(growable: false),
          );
        } on MissingPluginException {
          if (!Platform.isMacOS) rethrow;
        }
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'set picked to choose file with prompt (item 1 of argv) with multiple selections allowed',
          '-e',
          'set out to ""',
          '-e',
          'repeat with f in picked',
          '-e',
          'set out to out & (POSIX path of f) & linefeed',
          '-e',
          'end repeat',
          '-e',
          'return out',
          '-e',
          'end run',
          '--',
          title,
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final lines = (res.stdout as String)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        return lines.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: lines,
              );
      }
      if (Platform.isLinux) {
        try {
          final picked = await _channel.invokeListMethod<String>(
            'pickOpenFiles',
            <String, Object>{'title': title, 'allowMultiple': true},
          );
          if (picked == null || picked.isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: picked
                .where((e) => e.trim().isNotEmpty)
                .toList(growable: false),
          );
        } on MissingPluginException {
          // Fall back to zenity in headless/test environments.
        }
        final res = await Process.run('zenity', <String>[
          '--file-selection',
          '--multiple',
          '--separator=\n',
          '--title=$title',
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final lines = (res.stdout as String)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        return lines.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: lines,
              );
      }
    } catch (_) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Shares a plain text link through Android's native Share Sheet (`ACTION_SEND`).
  static Future<bool> shareText({required String text, String? subject}) async {
    if (kIsWeb || !Platform.isAndroid || text.trim().isEmpty) return false;
    try {
      final ok = await _androidFileChannel.invokeMethod<bool>(
        'shareText',
        <String, Object>{'text': text, 'subject': ?subject},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Shares a local file via Android's `FileProvider` + native `ACTION_SEND` chooser.
  static Future<bool> shareFile({
    required String localPath,
    String? mimeType,
  }) async {
    if (kIsWeb || !Platform.isAndroid || localPath.trim().isEmpty) return false;
    try {
      final ok = await _androidFileChannel.invokeMethod<bool>(
        'shareFile',
        <String, Object>{'path': localPath, 'mimeType': ?mimeType},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Cleans up temporary Android SAF upload staging files under
  /// `cacheDir/orbis_uploads/` once the upload task finishes or is cancelled.
  static Future<void> cleanupStagedUploads(List<String> paths) async {
    if (kIsWeb || !Platform.isAndroid) return;
    final staged = paths
        .where((path) => path.contains('orbis_uploads'))
        .toList(growable: false);
    if (staged.isEmpty) return;
    try {
      await _androidFileChannel.invokeMethod<int>(
        'cleanupStagedUploads',
        <String, Object>{'paths': staged},
      );
    } catch (_) {}
  }

  /// Opens a native OS Open-File dialog on Windows/macOS/Linux.
  static Future<String?> pickOpenFilePath({String title = 'Open File'}) async {
    final outcome = await pickOpenFilePaths(title: title);
    return outcome.singlePath;
  }

  /// Opens a native OS Folder-Picker dialog on Windows/macOS/Linux, returning
  /// a structured [NativePickerOutcome] so callers can distinguish user Cancel
  /// from an unavailable picker in headless environments.
  static Future<NativePickerOutcome> pickDirectoryOutcome({
    String title = 'Choose Folder',
    String? initialDirectory,
  }) async {
    final testHook = debugDirectoryPickerOutcome;
    if (testHook != null) {
      return testHook(title: title, initialDirectory: initialDirectory);
    }
    if (kIsWeb) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    final cleanInitDir = initialDirectory?.trim();
    final hasInitDir = cleanInitDir != null && cleanInitDir.isNotEmpty;
    try {
      if (Platform.isWindows || Platform.isMacOS) {
        try {
          final out = await _channel.invokeMethod<String>(
            'pickDirectory',
            <String, Object>{
              'title': title,
              if (hasInitDir) 'initialDirectory': cleanInitDir,
            },
          );
          if (out == null || out.trim().isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: <String>[out.trim()],
          );
        } on MissingPluginException {
          if (!Platform.isMacOS) {
            return const NativePickerOutcome(
              status: NativePickerStatus.unavailable,
            );
          }
        }
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'POSIX path of (choose folder with prompt (item 1 of argv))',
          '-e',
          'end run',
          '--',
          title,
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final out = (res.stdout as String).trim();
        return out.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: <String>[out],
              );
      }
      if (Platform.isLinux) {
        try {
          final out = await _channel.invokeMethod<String>(
            'pickDirectory',
            <String, Object>{
              'title': title,
              if (hasInitDir) 'initialDirectory': cleanInitDir,
            },
          );
          if (out == null || out.trim().isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: <String>[out.trim()],
          );
        } on MissingPluginException {
          // Fall back to zenity in headless/test environments.
        }
        final zenityArgs = <String>[
          '--file-selection',
          '--directory',
          '--title=$title',
          if (hasInitDir) '--filename=$cleanInitDir/',
        ];
        final res = await Process.run('zenity', zenityArgs);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final out = (res.stdout as String).trim();
        return out.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: <String>[out],
              );
      }
    } catch (_) {}
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Opens a native OS Folder-Picker dialog on Windows/macOS/Linux.
  static Future<String?> pickDirectoryPath({
    String title = 'Choose Folder',
    String? initialDirectory,
  }) async {
    final outcome = await pickDirectoryOutcome(
      title: title,
      initialDirectory: initialDirectory,
    );
    return outcome.singlePath;
  }
}
