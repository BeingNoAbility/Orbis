import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Threshold above which non-streaming files ask for confirmation before
/// downloading into the local staging cache for external app opening.
const int kExternalDownloadConfirmThresholdBytes = 50 * 1024 * 1024; // 50 MiB

/// Unified smart external-app launcher shared across Media Player, Desktop,
/// Mobile, File Info, and PDF views:
/// 1. Local files (`__local__`): zero-copy direct native open.
/// 2. Video / Audio streams: **direct upstream URL passthrough first** (zero
///    download, zero fragile background relay). Only falls back to an explicit
///    user choice dialog (Copy Link / Desktop keep-alive proxy / Download) when
///    auth or incompatible headers block direct passthrough.
/// 3. Non-streaming documents (`.docx`, `.pdf`, `.psd`, etc.): seamlessly stages
///    small files (`<= 50 MiB`), and prompts with file size before downloading
///    large files (`> 50 MiB`).
abstract final class SmartExternalOpener {
  static bool _isStreamingMedia(FileEntry entry, ExternalLaunchTarget target) {
    return entry.fileType == FileType.video ||
        entry.fileType == FileType.audio ||
        target.mimeType.startsWith('video/') ||
        target.mimeType.startsWith('audio/');
  }

  static bool get _isDesktopHost =>
      !kIsWeb && (Platform.isLinux || Platform.isMacOS || Platform.isWindows);

  static Map<String, String> _headersMap(List<HeaderPair> headers) =>
      <String, String>{for (final h in headers) h.name: h.value};

  static String _formatProgressClock(int ms) {
    final totalSec = (ms ~/ 1000).clamp(0, 359999);
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  static void _handleFallbackClearIfNeeded({
    required ExternalMediaLaunchResult res,
    required ExternalPlayerPreference? preferredAndroidPlayer,
    required bool isAudio,
    required AppSettingsNotifier settingsNotifier,
    required AppLocalizations l10n,
    required ValueChanged<String> notify,
  }) {
    if (res.fallbackToChooser && preferredAndroidPlayer != null) {
      settingsNotifier.clearAndroidExternalPlayer(isAudio: isAudio);
      notify(
        l10n.externalPlayerUnavailableFallback(preferredAndroidPlayer.label),
      );
    }
  }

  static Future<({Duration? startPosition, int fallbackDurationMs})>
  _resolveSavedResume({
    required CoreRepository repo,
    required String serverId,
    required FileEntry entry,
    Duration? initialPosition,
    Duration? knownDuration,
  }) async {
    var startPos = (initialPosition != null && initialPosition > Duration.zero)
        ? initialPosition
        : null;
    var durMs = (knownDuration != null && knownDuration > Duration.zero)
        ? knownDuration.inMilliseconds
        : 0;
    if (startPos == null || durMs <= 0) {
      try {
        final saved = await repo
            .getPlaybackProgress(serverId: serverId, remotePath: entry.path)
            .timeout(const Duration(milliseconds: 800));
        if (saved != null) {
          if (startPos == null && saved.positionMs > 5000) {
            startPos = Duration(milliseconds: saved.positionMs);
          }
          if (durMs <= 0 && saved.durationMs > 0) {
            durMs = saved.durationMs;
          }
        }
      } catch (error) {
        if (kDebugMode) {
          debugPrint('SmartExternalOpener: resume lookup skipped: $error');
        }
      }
    }
    return (startPosition: startPos, fallbackDurationMs: durMs);
  }

  static Future<ExternalMediaLaunchResult> _handleExternalProgressReturn({
    required CoreRepository repo,
    required PlaybackProgressRevisionNotifier revNotifier,
    required String serverId,
    required FileEntry entry,
    required ExternalMediaLaunchResult result,
    required bool syncEnabled,
    required int fallbackDurationMs,
    required AppLocalizations l10n,
    required ValueChanged<String> notify,
  }) async {
    if (!syncEnabled || !result.launched || !result.hasReturnedProgress) {
      return result;
    }
    final effectiveDurationMs =
        (result.durationMs != null && result.durationMs! > 0)
        ? result.durationMs!
        : fallbackDurationMs;
    int? targetPosMs;
    if (result.isCompleted) {
      if (effectiveDurationMs > 0) {
        targetPosMs = effectiveDurationMs;
      } else if (result.positionMs != null && result.positionMs! > 0) {
        targetPosMs = result.positionMs!;
      }
    } else if (result.positionMs != null && result.positionMs! > 0) {
      targetPosMs = result.positionMs!;
    }
    if (targetPosMs == null || targetPosMs <= 0) {
      return result;
    }
    try {
      await repo.savePlaybackProgress(
        PlaybackProgress(
          serverId: serverId,
          remotePath: entry.path,
          positionMs: targetPosMs,
          durationMs: effectiveDurationMs,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      revNotifier.bump();
      notify(
        result.isCompleted
            ? l10n.syncedExternalCompleted
            : l10n.syncedExternalProgress(_formatProgressClock(targetPosMs)),
      );
      return ExternalMediaLaunchResult(
        launched: result.launched,
        positionMs: targetPosMs,
        durationMs: effectiveDurationMs > 0 ? effectiveDurationMs : null,
        endBy: result.endBy,
        fallbackToChooser: result.fallbackToChooser,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('SmartExternalOpener: failed to save progress: $error');
      }
      return result;
    }
  }

  /// Opens [entry] in an external player or native system app using the
  /// optimal zero-wait strategy. For streaming/local media on Android, passes
  /// current/saved playback progress and (when enabled) persists the returned
  /// resume position back to SQLite.
  static Future<ExternalMediaLaunchResult> open({
    required BuildContext context,
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
    String? password,
    bool openTransferDrawerOnDownload = false,
    Duration? initialPosition,
    Duration? knownDuration,
    ValueChanged<String>? onStatusMessage,
  }) async {
    final l10n = ref.read(appLocalizationsProvider);
    final repo = ref.read(coreRepositoryProvider);
    final revNotifier = ref.read(playbackProgressRevisionProvider.notifier);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final appSettings = ref.read(appSettingsProvider);

    void notify(String msg) {
      if (onStatusMessage != null) {
        onStatusMessage(msg);
      } else if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(msg)));
      }
    }

    try {
      final target = await repo.resolveExternalLaunchTarget(
        serverId: serverId,
        path: entry.path,
        password: password,
      );
      if (!context.mounted) {
        return const ExternalMediaLaunchResult(launched: false);
      }

      final isMedia = _isStreamingMedia(entry, target);
      final isAudio =
          entry.fileType == FileType.audio ||
          target.mimeType.toLowerCase().startsWith('audio/');
      final preferredAndroidPlayer = isMedia
          ? (isAudio
                ? appSettings.androidExternalAudioPlayer
                : appSettings.androidExternalVideoPlayer)
          : null;

      if (target.isLocal) {
        return await _openLocalTarget(
          context: context,
          repo: repo,
          revNotifier: revNotifier,
          settingsNotifier: settingsNotifier,
          l10n: l10n,
          serverId: serverId,
          entry: entry,
          target: target,
          isMedia: isMedia,
          isAudio: isAudio,
          preferredAndroidPlayer: preferredAndroidPlayer,
          initialPosition: initialPosition,
          knownDuration: knownDuration,
          syncProgress: appSettings.externalPlayerSyncProgress,
          notify: notify,
        );
      }

      if (isMedia) {
        return await _openRemoteMediaTarget(
          context: context,
          ref: ref,
          repo: repo,
          revNotifier: revNotifier,
          settingsNotifier: settingsNotifier,
          l10n: l10n,
          serverId: serverId,
          entry: entry,
          target: target,
          password: password,
          customPlayer: appSettings.externalPlayerPath,
          customCacheDir: appSettings.tempCacheDir,
          openTransferDrawerOnDownload: openTransferDrawerOnDownload,
          initialPosition: initialPosition,
          knownDuration: knownDuration,
          syncProgress: appSettings.externalPlayerSyncProgress,
          preferredAndroidPlayer: preferredAndroidPlayer,
          isAudio: isAudio,
          notify: notify,
        );
      }

      return await _openDocumentTarget(
        context: context,
        ref: ref,
        settingsNotifier: settingsNotifier,
        l10n: l10n,
        serverId: serverId,
        entry: entry,
        target: target,
        openTransferDrawerOnDownload: openTransferDrawerOnDownload,
        notify: notify,
      );
    } catch (error) {
      if (context.mounted) {
        notify(formatCoreError(error, l10n));
      }
      return const ExternalMediaLaunchResult(launched: false);
    }
  }

  static Future<ExternalMediaLaunchResult> _openLocalTarget({
    required BuildContext context,
    required CoreRepository repo,
    required PlaybackProgressRevisionNotifier revNotifier,
    required AppSettingsNotifier settingsNotifier,
    required AppLocalizations l10n,
    required String serverId,
    required FileEntry entry,
    required ExternalLaunchTarget target,
    required bool isMedia,
    required bool isAudio,
    required ExternalPlayerPreference? preferredAndroidPlayer,
    required Duration? initialPosition,
    required Duration? knownDuration,
    required bool syncProgress,
    required ValueChanged<String> notify,
  }) async {
    if (isMedia) {
      final resume = await _resolveSavedResume(
        repo: repo,
        serverId: serverId,
        entry: entry,
        initialPosition: initialPosition,
        knownDuration: knownDuration,
      );
      if (!context.mounted) {
        return const ExternalMediaLaunchResult(launched: false);
      }
      final launchResult = await NativeFileBridge.openLocalFileForResult(
        target.url,
        mimeType: target.mimeType,
        startPosition: resume.startPosition,
        expectResult: syncProgress,
        preferredPackage: preferredAndroidPlayer?.packageName,
        preferredActivity: preferredAndroidPlayer?.activityName,
      );
      _handleFallbackClearIfNeeded(
        res: launchResult,
        preferredAndroidPlayer: preferredAndroidPlayer,
        isAudio: isAudio,
        settingsNotifier: settingsNotifier,
        l10n: l10n,
        notify: notify,
      );
      if (!launchResult.launched && context.mounted) {
        notify(l10n.couldNotOpenWithA(entry.name));
        return launchResult;
      }
      return _handleExternalProgressReturn(
        repo: repo,
        revNotifier: revNotifier,
        serverId: serverId,
        entry: entry,
        result: launchResult,
        syncEnabled: syncProgress,
        fallbackDurationMs: resume.fallbackDurationMs,
        l10n: l10n,
        notify: notify,
      );
    }
    final ok = await NativeFileBridge.openWithNativeApp(
      target.url,
      mimeType: target.mimeType,
    );
    if (!ok && context.mounted) {
      notify(l10n.couldNotOpenWithA(entry.name));
    }
    return ExternalMediaLaunchResult(launched: ok);
  }

  static Future<ExternalMediaLaunchResult> _openRemoteMediaTarget({
    required BuildContext context,
    required WidgetRef ref,
    required CoreRepository repo,
    required PlaybackProgressRevisionNotifier revNotifier,
    required AppSettingsNotifier settingsNotifier,
    required AppLocalizations l10n,
    required String serverId,
    required FileEntry entry,
    required ExternalLaunchTarget target,
    required String? password,
    required String customPlayer,
    required String customCacheDir,
    required bool openTransferDrawerOnDownload,
    required Duration? initialPosition,
    required Duration? knownDuration,
    required bool syncProgress,
    required ExternalPlayerPreference? preferredAndroidPlayer,
    required bool isAudio,
    required ValueChanged<String> notify,
  }) async {
    final resume = await _resolveSavedResume(
      repo: repo,
      serverId: serverId,
      entry: entry,
      initialPosition: initialPosition,
      knownDuration: knownDuration,
    );
    if (!context.mounted) {
      return const ExternalMediaLaunchResult(launched: false);
    }
    final headers = _headersMap(target.headers);
    final canDirectWithHeaders =
        !target.requiresAuth &&
        (target.isDirectPassthrough ||
            (!kIsWeb && Platform.isAndroid) ||
            (_isDesktopHost &&
                await _desktopPlayerSupportsHeaders(customPlayer)));

    final isVideo =
        entry.fileType == FileType.video ||
        target.mimeType.startsWith('video/');
    final companions = isVideo
        ? await _resolveCompanionTracks(
            repo: repo,
            customCacheDir: customCacheDir,
            serverId: serverId,
            entry: entry,
            password: password,
          )
        : const _ResolvedCompanions();
    if (!context.mounted) {
      return const ExternalMediaLaunchResult(launched: false);
    }

    if (canDirectWithHeaders) {
      final attachCount =
          companions.subtitles.length + companions.audios.length;
      notify(
        attachCount > 0
            ? l10n.launchingExternalPlayerWithDirect(attachCount)
            : l10n.passingDirectStreamLinkTo,
      );
      final launchResult = await NativeFileBridge.openExternalMediaUrlForResult(
        target.url,
        mimeType: target.mimeType,
        title: entry.name,
        headers: headers,
        customPlayerPath: customPlayer,
        subtitleTracks: companions.subtitles,
        audioTracks: companions.audios,
        startPosition: resume.startPosition,
        expectResult: syncProgress,
        preferredPackage: preferredAndroidPlayer?.packageName,
        preferredActivity: preferredAndroidPlayer?.activityName,
      );
      _handleFallbackClearIfNeeded(
        res: launchResult,
        preferredAndroidPlayer: preferredAndroidPlayer,
        isAudio: isAudio,
        settingsNotifier: settingsNotifier,
        l10n: l10n,
        notify: notify,
      );
      if (!launchResult.launched && context.mounted) {
        return _showStreamFallbackDialog(
          context: context,
          ref: ref,
          repo: repo,
          revNotifier: revNotifier,
          serverId: serverId,
          entry: entry,
          target: target,
          customPlayer: customPlayer,
          openTransferDrawerOnDownload: openTransferDrawerOnDownload,
          notify: notify,
          companions: companions,
          startPosition: resume.startPosition,
          fallbackDurationMs: resume.fallbackDurationMs,
          syncProgress: syncProgress,
          preferredAndroidPlayer: preferredAndroidPlayer,
          isAudio: isAudio,
          reason: l10n.couldNotLaunchAnExternal,
        );
      }
      return _handleExternalProgressReturn(
        repo: repo,
        revNotifier: revNotifier,
        serverId: serverId,
        entry: entry,
        result: launchResult,
        syncEnabled: syncProgress,
        fallbackDurationMs: resume.fallbackDurationMs,
        l10n: l10n,
        notify: notify,
      );
    }

    return _showStreamFallbackDialog(
      context: context,
      ref: ref,
      repo: repo,
      revNotifier: revNotifier,
      serverId: serverId,
      entry: entry,
      target: target,
      customPlayer: customPlayer,
      openTransferDrawerOnDownload: openTransferDrawerOnDownload,
      notify: notify,
      companions: companions,
      startPosition: resume.startPosition,
      fallbackDurationMs: resume.fallbackDurationMs,
      syncProgress: syncProgress,
      preferredAndroidPlayer: preferredAndroidPlayer,
      isAudio: isAudio,
      reason: target.requiresAuth
          ? l10n.thisStreamRequiresAuthenticationRaw(target.providerLabel)
          : l10n.thisStreamRequiresCustomHttp,
    );
  }

  static Future<ExternalMediaLaunchResult> _openDocumentTarget({
    required BuildContext context,
    required WidgetRef ref,
    required AppSettingsNotifier settingsNotifier,
    required AppLocalizations l10n,
    required String serverId,
    required FileEntry entry,
    required ExternalLaunchTarget target,
    required bool openTransferDrawerOnDownload,
    required ValueChanged<String> notify,
  }) async {
    final effectiveBytes = entry.size > 0 ? entry.size : target.size;
    if (effectiveBytes > kExternalDownloadConfirmThresholdBytes) {
      final decision = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              Icon(
                Icons.open_in_new_rounded,
                color: Theme.of(ctx).colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.largeFileExternalOpen,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            l10n.isNonStreamingFilesMust(
              entry.name,
              formatFileSize(effectiveBytes),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: Text(l10n.cancel),
            ),
            if (target.url.startsWith('http'))
              OutlinedButton(
                onPressed: () => Navigator.of(ctx).pop('copy'),
                child: Text(l10n.copyLink),
              ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop('download'),
              child: Text(l10n.downloadOpen),
            ),
          ],
        ),
      );
      if (!context.mounted || decision == null || decision == 'cancel') {
        return const ExternalMediaLaunchResult(launched: false);
      }
      if (decision == 'copy') {
        await Clipboard.setData(ClipboardData(text: target.url));
        notify(l10n.linkCopied);
        return const ExternalMediaLaunchResult(launched: false);
      }
    }

    return _downloadAndOpenLocal(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: entry,
      mimeType: target.mimeType,
      openTransferDrawerOnDownload: openTransferDrawerOnDownload,
      notify: notify,
      settingsNotifier: settingsNotifier,
    );
  }

  static Future<bool> _desktopPlayerSupportsHeaders(
    String customPlayerPath,
  ) async {
    final candidate = customPlayerPath.trim().isNotEmpty
        ? customPlayerPath.trim()
        : (await NativeFileBridge.detectDesktopExternalPlayer() ?? '');
    final lower = candidate.toLowerCase();
    return lower.contains('mpv') ||
        lower.contains('iina') ||
        lower.contains('vlc');
  }

  static Future<_ResolvedCompanions> _resolveCompanionTracks({
    required CoreRepository repo,
    required String customCacheDir,
    required String serverId,
    required FileEntry entry,
    String? password,
  }) async {
    try {
      final idx = entry.path.lastIndexOf('/');
      final parentDir = idx <= 0 ? '/' : entry.path.substring(0, idx);
      final page = await repo
          .listDirectory(
            serverId: serverId,
            path: parentDir,
            page: 1,
            perPage: 200,
            refresh: false,
            password: password,
          )
          .timeout(const Duration(milliseconds: 2200));

      final subCandidates = SidecarSubtitleMatcher.findCandidates(
        videoFileName: entry.name,
        directoryEntries: page.entries,
      ).where((c) => c.isDirectMatch).take(3).toList(growable: false);

      final audioCandidates =
          SidecarSubtitleMatcher.findExternalAudioCandidates(
            videoFileName: entry.name,
            directoryEntries: page.entries,
          ).take(2).toList(growable: false);

      final subtitles = <ExternalCompanionTrack>[];
      for (final candidate in subCandidates) {
        final track = await _resolveSubtitleTrack(
          repo: repo,
          customCacheDir: customCacheDir,
          serverId: serverId,
          entry: candidate.entry,
          password: password,
        );
        if (track != null) {
          subtitles.add(track);
        }
      }

      final audios = <ExternalCompanionTrack>[];
      for (final audEntry in audioCandidates) {
        final track = await _resolveAudioTrack(
          repo: repo,
          serverId: serverId,
          entry: audEntry,
          password: password,
        );
        if (track != null) {
          audios.add(track);
        }
      }

      return _ResolvedCompanions(subtitles: subtitles, audios: audios);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('SmartExternalOpener: companion lookup skipped: $error');
      }
      return const _ResolvedCompanions();
    }
  }

  static Future<ExternalCompanionTrack?> _resolveSubtitleTrack({
    required CoreRepository repo,
    required String customCacheDir,
    required String serverId,
    required FileEntry entry,
    String? password,
  }) async {
    try {
      final resolved = await repo
          .resolveExternalLaunchTarget(
            serverId: serverId,
            path: entry.path,
            password: password,
          )
          .timeout(const Duration(milliseconds: 1500));
      if (resolved.isLocal) {
        return ExternalCompanionTrack(
          uriOrPath: resolved.url,
          title: entry.name,
          isLocalFile: true,
        );
      }
      if (!resolved.requiresAuth && resolved.isDirectPassthrough) {
        return ExternalCompanionTrack(
          uriOrPath: resolved.url,
          title: entry.name,
        );
      }
      if ((entry.size == 0 || entry.size <= 5 * 1024 * 1024) &&
          resolved.url.startsWith('http')) {
        // Tiny auth-gated subtitle (<5 MiB, typically ~50 KB): stage locally
        // in milliseconds while keeping the gigabyte video 100% direct-URL.
        final staged = await _stageTinySubtitleFile(
          serverId: serverId,
          entry: entry,
          url: resolved.url,
          headers: _headersMap(resolved.headers),
          customCacheDir: customCacheDir,
        );
        if (staged != null) {
          return ExternalCompanionTrack(
            uriOrPath: staged,
            title: entry.name,
            isLocalFile: true,
          );
        }
        if (resolved.fallbackProxyUrl != null &&
            resolved.fallbackProxyUrl!.isNotEmpty &&
            _isDesktopHost) {
          return ExternalCompanionTrack(
            uriOrPath: resolved.fallbackProxyUrl!,
            title: entry.name,
          );
        }
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('SmartExternalOpener: subtitle resolve skipped: $error');
      }
    }
    return null;
  }

  static Future<ExternalCompanionTrack?> _resolveAudioTrack({
    required CoreRepository repo,
    required String serverId,
    required FileEntry entry,
    String? password,
  }) async {
    try {
      final resolved = await repo
          .resolveExternalLaunchTarget(
            serverId: serverId,
            path: entry.path,
            password: password,
          )
          .timeout(const Duration(milliseconds: 1500));
      if (resolved.isLocal) {
        return ExternalCompanionTrack(
          uriOrPath: resolved.url,
          title: entry.name,
          isLocalFile: true,
        );
      }
      if (!resolved.requiresAuth && resolved.isDirectPassthrough) {
        return ExternalCompanionTrack(
          uriOrPath: resolved.url,
          title: entry.name,
        );
      }
      if (resolved.fallbackProxyUrl != null &&
          resolved.fallbackProxyUrl!.isNotEmpty &&
          _isDesktopHost) {
        return ExternalCompanionTrack(
          uriOrPath: resolved.fallbackProxyUrl!,
          title: entry.name,
        );
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('SmartExternalOpener: audio resolve skipped: $error');
      }
    }
    return null;
  }

  static Future<String?> _stageTinySubtitleFile({
    required String serverId,
    required FileEntry entry,
    required String url,
    required Map<String, String> headers,
    required String customCacheDir,
  }) async {
    try {
      await NativeFileBridge.ensureExternalOpenCacheDir(customCacheDir);
      final localPath = NativeFileBridge.tempCachePathFor(
        serverId: serverId,
        remotePath: entry.path,
        fileName: entry.name,
        customCacheDir: customCacheDir,
      );
      final file = File(localPath);
      if (await NativeFileBridge.isStagedFileFresh(file, entry)) {
        return localPath;
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 4);
      try {
        final req = await client.getUrl(Uri.parse(url));
        headers.forEach(req.headers.set);
        final resp = await req.close().timeout(const Duration(seconds: 5));
        if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
        final sink = file.openWrite();
        var written = 0;
        var succeeded = false;
        try {
          await for (final chunk in resp.timeout(
            const Duration(seconds: 8),
            onTimeout: (s) {
              s.addError(TimeoutException('Subtitle download timed out'));
              s.close();
            },
          )) {
            written += chunk.length;
            if (written > 5 * 1024 * 1024) {
              return null;
            }
            sink.add(chunk);
          }
          await sink.flush();
          succeeded = written > 0;
        } finally {
          try {
            await sink.close();
          } catch (error) {
            if (kDebugMode) {
              debugPrint('SmartExternalOpener: subtitle sink close: $error');
            }
          }
          if (!succeeded) {
            try {
              if (await file.exists()) {
                await file.delete();
              }
            } catch (error) {
              if (kDebugMode) {
                debugPrint('SmartExternalOpener: subtitle cleanup: $error');
              }
            }
          }
        }
        return succeeded ? localPath : null;
      } finally {
        client.close(force: true);
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('SmartExternalOpener: subtitle stage skipped: $error');
      }
      return null;
    }
  }

  static Future<String?> _promptStreamFallbackChoice({
    required BuildContext context,
    required AppLocalizations l10n,
    required String reason,
    required String sizeText,
    required bool canUseDesktopProxy,
  }) {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.open_in_new_rounded,
              color: Theme.of(ctx).colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.openInExternalPlayer,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(reason),
              if (canUseDesktopProxy) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.seed.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    l10n.onDesktopYouCanStream,
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('cancel'),
            child: Text(l10n.cancel),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop('copy'),
            child: Text(l10n.copyDirectUrl),
          ),
          if (canUseDesktopProxy)
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop('proxy'),
              child: Text(l10n.streamViaLocalProxy),
            ),
          if (!canUseDesktopProxy)
            OutlinedButton(
              onPressed: () => Navigator.of(ctx).pop('direct_anyway'),
              child: Text(l10n.tryDirectAnyway),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('download'),
            child: Text(l10n.downloadAndOpenWithSize(sizeText)),
          ),
        ],
      ),
    );
  }

  static Future<ExternalMediaLaunchResult> _launchExternalStreamUrl({
    required CoreRepository repo,
    required PlaybackProgressRevisionNotifier revNotifier,
    required AppSettingsNotifier settingsNotifier,
    required AppLocalizations l10n,
    required String serverId,
    required FileEntry entry,
    required String url,
    required String mimeType,
    required String customPlayer,
    required _ResolvedCompanions companions,
    required Duration? startPosition,
    required int fallbackDurationMs,
    required bool syncProgress,
    required ExternalPlayerPreference? preferredAndroidPlayer,
    required bool isAudio,
    required String launchFailureMessage,
    required ValueChanged<String> notify,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final launchResult = await NativeFileBridge.openExternalMediaUrlForResult(
      url,
      mimeType: mimeType,
      title: entry.name,
      headers: headers,
      customPlayerPath: customPlayer,
      subtitleTracks: companions.subtitles,
      audioTracks: companions.audios,
      startPosition: startPosition,
      expectResult: syncProgress,
      preferredPackage: preferredAndroidPlayer?.packageName,
      preferredActivity: preferredAndroidPlayer?.activityName,
    );
    _handleFallbackClearIfNeeded(
      res: launchResult,
      preferredAndroidPlayer: preferredAndroidPlayer,
      isAudio: isAudio,
      settingsNotifier: settingsNotifier,
      l10n: l10n,
      notify: notify,
    );
    if (!launchResult.launched) {
      notify(launchFailureMessage);
      return launchResult;
    }
    return _handleExternalProgressReturn(
      repo: repo,
      revNotifier: revNotifier,
      serverId: serverId,
      entry: entry,
      result: launchResult,
      syncEnabled: syncProgress,
      fallbackDurationMs: fallbackDurationMs,
      l10n: l10n,
      notify: notify,
    );
  }

  static Future<ExternalMediaLaunchResult> _showStreamFallbackDialog({
    required BuildContext context,
    required WidgetRef ref,
    required CoreRepository repo,
    required PlaybackProgressRevisionNotifier revNotifier,
    required String serverId,
    required FileEntry entry,
    required ExternalLaunchTarget target,
    required String customPlayer,
    required bool openTransferDrawerOnDownload,
    required ValueChanged<String> notify,
    required String reason,
    _ResolvedCompanions companions = const _ResolvedCompanions(),
    Duration? startPosition,
    int fallbackDurationMs = 0,
    bool syncProgress = true,
    ExternalPlayerPreference? preferredAndroidPlayer,
    bool isAudio = false,
  }) async {
    final l10n = ref.read(appLocalizationsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final effectiveSize = entry.size > 0 ? entry.size : target.size;
    final sizeText = effectiveSize > 0
        ? ' (${formatFileSize(effectiveSize)})'
        : '';
    final canUseDesktopProxy =
        _isDesktopHost &&
        target.fallbackProxyUrl != null &&
        target.fallbackProxyUrl!.isNotEmpty;

    final action = await _promptStreamFallbackChoice(
      context: context,
      l10n: l10n,
      reason: reason,
      sizeText: sizeText,
      canUseDesktopProxy: canUseDesktopProxy,
    );

    if (!context.mounted || action == null || action == 'cancel') {
      return const ExternalMediaLaunchResult(launched: false);
    }
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: target.url));
      notify(l10n.linkCopied);
      return const ExternalMediaLaunchResult(launched: false);
    }
    if (action == 'proxy' && target.fallbackProxyUrl != null) {
      return _launchExternalStreamUrl(
        repo: repo,
        revNotifier: revNotifier,
        settingsNotifier: settingsNotifier,
        l10n: l10n,
        serverId: serverId,
        entry: entry,
        url: target.fallbackProxyUrl!,
        mimeType: target.mimeType,
        customPlayer: customPlayer,
        companions: companions,
        startPosition: startPosition,
        fallbackDurationMs: fallbackDurationMs,
        syncProgress: syncProgress,
        preferredAndroidPlayer: preferredAndroidPlayer,
        isAudio: isAudio,
        launchFailureMessage: l10n.couldNotLaunchExternalPlayer,
        notify: notify,
      );
    }
    if (action == 'direct_anyway') {
      return _launchExternalStreamUrl(
        repo: repo,
        revNotifier: revNotifier,
        settingsNotifier: settingsNotifier,
        l10n: l10n,
        serverId: serverId,
        entry: entry,
        url: target.url,
        mimeType: target.mimeType,
        headers: _headersMap(target.headers),
        customPlayer: customPlayer,
        companions: companions,
        startPosition: startPosition,
        fallbackDurationMs: fallbackDurationMs,
        syncProgress: syncProgress,
        preferredAndroidPlayer: preferredAndroidPlayer,
        isAudio: isAudio,
        launchFailureMessage: l10n.couldNotLaunchExternalPlayerShort,
        notify: notify,
      );
    }
    if (action == 'download') {
      final launchResult = await _downloadAndOpenLocal(
        context: context,
        ref: ref,
        serverId: serverId,
        entry: entry,
        mimeType: target.mimeType,
        openTransferDrawerOnDownload: openTransferDrawerOnDownload,
        notify: notify,
        isMedia: true,
        isAudio: isAudio,
        preferredAndroidPlayer: preferredAndroidPlayer,
        startPosition: startPosition,
        syncProgress: syncProgress,
        settingsNotifier: settingsNotifier,
      );
      if (launchResult.launched) {
        return _handleExternalProgressReturn(
          repo: repo,
          revNotifier: revNotifier,
          serverId: serverId,
          entry: entry,
          result: launchResult,
          syncEnabled: syncProgress,
          fallbackDurationMs: fallbackDurationMs,
          l10n: l10n,
          notify: notify,
        );
      }
      return launchResult;
    }
    return const ExternalMediaLaunchResult(launched: false);
  }

  static Future<ExternalMediaLaunchResult> _downloadAndOpenLocal({
    required BuildContext context,
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
    required String mimeType,
    required bool openTransferDrawerOnDownload,
    required ValueChanged<String> notify,
    bool isMedia = false,
    bool isAudio = false,
    ExternalPlayerPreference? preferredAndroidPlayer,
    Duration? startPosition,
    bool syncProgress = false,
    required AppSettingsNotifier settingsNotifier,
  }) async {
    final l10n = ref.read(appLocalizationsProvider);
    if (openTransferDrawerOnDownload) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    notify(l10n.cachingSeeTransfersWillOpen(entry.name));
    final localPath = await NativeFileBridge.cacheViaTransferQueue(
      ref: ref,
      serverId: serverId,
      entry: entry,
    );
    if (isMedia) {
      final res = await NativeFileBridge.openLocalFileForResult(
        localPath,
        mimeType: mimeType,
        startPosition: startPosition,
        expectResult: syncProgress,
        preferredPackage: preferredAndroidPlayer?.packageName,
        preferredActivity: preferredAndroidPlayer?.activityName,
      );
      _handleFallbackClearIfNeeded(
        res: res,
        preferredAndroidPlayer: preferredAndroidPlayer,
        isAudio: isAudio,
        settingsNotifier: settingsNotifier,
        l10n: l10n,
        notify: notify,
      );
      if (!res.launched && context.mounted) {
        notify(l10n.couldNotOpenInA(entry.name));
      }
      return res;
    }
    final ok = await NativeFileBridge.openWithNativeApp(
      localPath,
      mimeType: mimeType,
    );
    if (!ok && context.mounted) {
      notify(l10n.couldNotOpenInA(entry.name));
    }
    return ExternalMediaLaunchResult(launched: ok);
  }
}

class _ResolvedCompanions {
  const _ResolvedCompanions({
    this.subtitles = const <ExternalCompanionTrack>[],
    this.audios = const <ExternalCompanionTrack>[],
  });

  final List<ExternalCompanionTrack> subtitles;
  final List<ExternalCompanionTrack> audios;
}
