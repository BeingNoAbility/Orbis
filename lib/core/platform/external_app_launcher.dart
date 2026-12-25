import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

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

/// Pure-async external player discovery and OS application launcher.
abstract final class ExternalAppLauncher {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );
  static const MethodChannel _androidFileChannel = MethodChannel(
    'com.orbis.orbis/native_file',
  );

  /// Optional test hook intercepting external media URL launches in tests.
  static Future<bool> Function({
    required String url,
    required String mimeType,
    String? title,
    Map<String, String> headers,
    String? customPlayerPath,
  })?
  debugExternalUrlLauncher;

  /// Optional test hook intercepting result-returning external media launches.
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
  static Future<bool> Function(String localPath, {String? mimeType})?
  debugNativeFileOpener;

  /// Optional test hook intercepting result-returning local media launches.
  static Future<ExternalMediaLaunchResult> Function(
    String localPath, {
    String? mimeType,
    Duration? startPosition,
    required bool expectResult,
  })?
  debugLocalMediaResultOpener;

  /// Test-only hook to observe companion subtitle/audio tracks passed to
  /// [openExternalMediaUrl].
  static void Function({
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
  })?
  debugExternalCompanionsObserver;

  /// Test-only hook to override Android installed external player discovery.
  static Future<List<ExternalPlayerPreference>> Function({
    required bool isAudio,
  })?
  debugListAndroidExternalPlayers;

  /// Test-only hook to observe the preferred Android package/activity forwarded
  /// into external launch calls.
  static void Function({String? preferredPackage, String? preferredActivity})?
  debugExternalTargetObserver;

  static bool _externalPlayerDetected = false;
  static String? _cachedDesktopExternalPlayer;

  static Future<String?> _findCommandOnPath(
    String finder,
    List<String> commands,
  ) async {
    for (final cmd in commands) {
      try {
        final res = await Process.run(finder, <String>[cmd]);
        if (res.exitCode == 0) {
          final found = res.stdout.toString().trim().split('\n').first.trim();
          if (found.isNotEmpty) return found;
        }
      } catch (error) {
        if (kDebugMode) {
          debugPrint('ExternalAppLauncher._findCommandOnPath($cmd): $error');
        }
      }
    }
    return null;
  }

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
      detected ??= await _findCommandOnPath('where', const <String>[
        'mpv.exe',
        'vlc.exe',
      ]);
    } else if (Platform.isLinux) {
      detected = await _findCommandOnPath('which', const <String>[
        'mpv',
        'vlc',
        'celluloid',
        'smplayer',
      ]);
    }
    _cachedDesktopExternalPlayer = detected;
    _externalPlayerDetected = true;
    return detected;
  }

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
    } catch (error) {
      if (kDebugMode) {
        debugPrint('ExternalAppLauncher.listAndroidExternalPlayers: $error');
      }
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

  static String _sanitizeCliValue(String raw) =>
      raw.replaceAll(RegExp(r'[\r\n\x00]'), ' ');

  /// Launches a streaming media URL directly in an external player without
  /// downloading the file first.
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

  static Future<ExternalMediaLaunchResult> _launchExternalUrlOnAndroid({
    required String trimmed,
    required String mimeType,
    String? title,
    required Map<String, String> headers,
    required List<ExternalCompanionTrack> subtitleTracks,
    Duration? startPos,
    required bool expectResult,
    String? cleanPkg,
    String? cleanAct,
  }) async {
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

  static List<String> _buildMacOsAppArgs({
    required String player,
    required String lower,
    required String trimmed,
    String? title,
    Duration? startPos,
    required Map<String, String> headers,
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
  }) {
    final args = <String>['-a', player];
    if (!lower.contains('iina') && !lower.contains('mpv')) {
      args.add(trimmed);
      return args;
    }
    final flagPrefix = lower.contains('iina') ? '--mpv-' : '--';
    args.addAll(<String>['--args', trimmed]);
    if (title != null && title.isNotEmpty) {
      args.add('${flagPrefix}force-media-title=${_sanitizeCliValue(title)}');
    }
    if (startPos != null) {
      args.add('${flagPrefix}start=${startPos.inSeconds}');
    }
    for (final entry in headers.entries) {
      args.add(
        '${flagPrefix}http-header-fields-append=${_sanitizeCliValue(entry.key)}: ${_sanitizeCliValue(entry.value)}',
      );
    }
    for (final sub in subtitleTracks) {
      args.add(
        '${flagPrefix}sub-files-append=${_sanitizeCliValue(sub.uriOrPath)}',
      );
    }
    for (final aud in audioTracks) {
      args.add(
        '${flagPrefix}audio-files-append=${_sanitizeCliValue(aud.uriOrPath)}',
      );
    }
    return args;
  }

  static List<String> _buildDesktopCliArgs({
    required String lower,
    required String trimmed,
    String? title,
    Duration? startPos,
    required Map<String, String> headers,
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
  }) {
    final args = <String>[];
    if (lower.contains('mpv')) {
      if (title != null && title.isNotEmpty) {
        args.add('--force-media-title=${_sanitizeCliValue(title)}');
      }
      if (startPos != null) {
        args.add('--start=${startPos.inSeconds}');
      }
      for (final entry in headers.entries) {
        args.add(
          '--http-header-fields-append=${_sanitizeCliValue(entry.key)}: ${_sanitizeCliValue(entry.value)}',
        );
      }
      for (final sub in subtitleTracks) {
        args.add('--sub-file=${_sanitizeCliValue(sub.uriOrPath)}');
      }
      for (final aud in audioTracks) {
        args.add('--audio-file=${_sanitizeCliValue(aud.uriOrPath)}');
      }
      args.addAll(<String>['--', trimmed]);
    } else if (lower.contains('vlc')) {
      if (title != null && title.isNotEmpty) {
        args.add('--meta-title=${_sanitizeCliValue(title)}');
      }
      if (startPos != null) {
        args.add('--start-time=${startPos.inSeconds}');
      }
      for (final entry in headers.entries) {
        final k = entry.key.toLowerCase();
        if (k == 'referer') {
          args.add('--http-referrer=${_sanitizeCliValue(entry.value)}');
        } else if (k == 'user-agent') {
          args.add('--http-user-agent=${_sanitizeCliValue(entry.value)}');
        }
      }
      for (final sub in subtitleTracks) {
        args.add(
          sub.isLocalFile
              ? '--sub-file=${_sanitizeCliValue(sub.uriOrPath)}'
              : '--input-slave=${_sanitizeCliValue(sub.uriOrPath)}',
        );
      }
      for (final aud in audioTracks) {
        args.add('--input-slave=${_sanitizeCliValue(aud.uriOrPath)}');
      }
      args.addAll(<String>['--', trimmed]);
    } else if (lower.contains('potplayer')) {
      args.add(trimmed);
      if (startPos != null) {
        args.add('/seek=${_formatPotPlayerSeek(startPos)}');
      }
      if (subtitleTracks.isNotEmpty) {
        args.add('/sub=${_sanitizeCliValue(subtitleTracks.first.uriOrPath)}');
      }
    } else {
      args.addAll(<String>['--', trimmed]);
    }
    return args;
  }

  static Future<ExternalMediaLaunchResult?> _launchExternalUrlOnDesktop({
    required String trimmed,
    String? title,
    required Map<String, String> headers,
    String? customPlayerPath,
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
    Duration? startPos,
  }) async {
    final explicit = (customPlayerPath ?? '').trim();
    final player = explicit.isNotEmpty
        ? explicit
        : await detectDesktopExternalPlayer();
    if (player == null || player.isEmpty) return null;

    final parsedTarget = Uri.tryParse(trimmed);
    final hasSafeScheme =
        parsedTarget != null &&
        const <String>{
          'http',
          'https',
          'file',
        }.contains(parsedTarget.scheme.toLowerCase());
    final isSafeLocalPath =
        !trimmed.startsWith('-') && await File(trimmed).exists();
    if (!hasSafeScheme && !isSafeLocalPath) {
      return const ExternalMediaLaunchResult(launched: false);
    }

    final lower = p.basename(player).toLowerCase();
    if (Platform.isMacOS && player.endsWith('.app')) {
      final args = _buildMacOsAppArgs(
        player: player,
        lower: lower,
        trimmed: trimmed,
        title: title,
        startPos: startPos,
        headers: headers,
        subtitleTracks: subtitleTracks,
        audioTracks: audioTracks,
      );
      await Process.start('open', args, mode: ProcessStartMode.detached);
      return const ExternalMediaLaunchResult(launched: true);
    }

    final args = _buildDesktopCliArgs(
      lower: lower,
      trimmed: trimmed,
      title: title,
      startPos: startPos,
      headers: headers,
      subtitleTracks: subtitleTracks,
      audioTracks: audioTracks,
    );
    await Process.start(player, args, mode: ProcessStartMode.detached);
    return const ExternalMediaLaunchResult(launched: true);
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
        return await _launchExternalUrlOnAndroid(
          trimmed: trimmed,
          mimeType: mimeType,
          title: title,
          headers: headers,
          subtitleTracks: subtitleTracks,
          startPos: startPos,
          expectResult: expectResult,
          cleanPkg: cleanPkg,
          cleanAct: cleanAct,
        );
      }
      if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
        final desktopResult = await _launchExternalUrlOnDesktop(
          trimmed: trimmed,
          title: title,
          headers: headers,
          customPlayerPath: customPlayerPath,
          subtitleTracks: subtitleTracks,
          audioTracks: audioTracks,
          startPos: startPos,
        );
        if (desktopResult != null) return desktopResult;
      }
      final ok = await launchUrl(
        Uri.parse(trimmed),
        mode: LaunchMode.externalApplication,
      );
      return ExternalMediaLaunchResult(launched: ok);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('ExternalAppLauncher.openExternalMediaUrlForResult: $error');
      }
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
    } catch (error) {
      if (kDebugMode) {
        debugPrint('ExternalAppLauncher.openLocalFileForResult: $error');
      }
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
    } catch (error) {
      if (kDebugMode) {
        debugPrint('ExternalAppLauncher.openWithNativeApp: $error');
      }
      return false;
    }
  }
}
