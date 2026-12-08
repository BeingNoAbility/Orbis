import 'dart:io';
import 'package:orbis/core/l10n/app_strings.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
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

  /// Opens [entry] in an external player or native system app using the
  /// optimal zero-wait strategy.
  static Future<void> open({
    required BuildContext context,
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
    String? password,
    bool openTransferDrawerOnDownload = false,
    ValueChanged<String>? onStatusMessage,
  }) async {
    final strings = ref.read(appStringsProvider);
    final zh = strings.isZh;
    final repo = ref.read(coreRepositoryProvider);
    final customPlayer = ref.read(appSettingsProvider).externalPlayerPath;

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
      if (!context.mounted) return;

      // 1. Local file -> direct OS open (zero download).
      if (target.isLocal) {
        final ok = await NativeFileBridge.openWithNativeApp(
          target.url,
          mimeType: target.mimeType,
        );
        if (!ok && context.mounted) {
          notify(
            AppStrings.l10nFor(zh).couldNotOpenWithA(entry.name),
          );
        }
        return;
      }

      // 2. Video / Audio -> direct upstream URL passthrough first (zero download!).
      if (_isStreamingMedia(entry, target)) {
        final headers = _headersMap(target.headers);
        final canDirectWithHeaders =
            !target.requiresAuth &&
            (target.isDirectPassthrough ||
                (!kIsWeb && Platform.isAndroid) ||
                (_isDesktopHost &&
                    await _desktopPlayerSupportsHeaders(customPlayer)));

        if (canDirectWithHeaders) {
          final isVideo =
              entry.fileType == FileType.video ||
              target.mimeType.startsWith('video/');
          final companions = isVideo
              ? await _resolveCompanionTracks(
                  ref: ref,
                  serverId: serverId,
                  entry: entry,
                  password: password,
                )
              : const _ResolvedCompanions();
          if (!context.mounted) return;
          final attachCount =
              companions.subtitles.length + companions.audios.length;
          notify(
            attachCount > 0
                ? (AppStrings.l10nFor(zh).launchingExternalPlayerWithDirect(attachCount))
                : (AppStrings.l10nFor(zh).passingDirectStreamLinkTo),
          );
          final ok = await NativeFileBridge.openExternalMediaUrl(
            target.url,
            mimeType: target.mimeType,
            title: entry.name,
            headers: headers,
            customPlayerPath: customPlayer,
            subtitleTracks: companions.subtitles,
            audioTracks: companions.audios,
          );
          if (!ok && context.mounted) {
            await _showStreamFallbackDialog(
              context: context,
              ref: ref,
              serverId: serverId,
              entry: entry,
              target: target,
              customPlayer: customPlayer,
              openTransferDrawerOnDownload: openTransferDrawerOnDownload,
              notify: notify,
              companions: companions,
              reason: AppStrings.l10nFor(zh).couldNotLaunchAnExternal,
            );
          }
          return;
        }

        // Auth-required WebDAV or unsupported header target: NEVER silently
        // download gigabytes — present clear, instant choices.
        final isVideo =
            entry.fileType == FileType.video ||
            target.mimeType.startsWith('video/');
        final companions = isVideo
            ? await _resolveCompanionTracks(
                ref: ref,
                serverId: serverId,
                entry: entry,
                password: password,
              )
            : const _ResolvedCompanions();
        if (!context.mounted) return;
        await _showStreamFallbackDialog(
          context: context,
          ref: ref,
          serverId: serverId,
          entry: entry,
          target: target,
          customPlayer: customPlayer,
          openTransferDrawerOnDownload: openTransferDrawerOnDownload,
          notify: notify,
          companions: companions,
          reason: target.requiresAuth
              ? (AppStrings.l10nFor(zh).thisStreamRequiresAuthenticationRaw(target.providerLabel))
              : (AppStrings.l10nFor(zh).thisStreamRequiresCustomHttp),
        );
        return;
      }

      // 3. Non-streaming documents: confirm before downloading large files (> 50 MiB).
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
                    AppStrings.l10nFor(zh).largeFileExternalOpen,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            content: Text(
              AppStrings.l10nFor(zh).isNonStreamingFilesMust(entry.name, formatFileSize(effectiveBytes)),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop('cancel'),
                child: Text(strings.cancel),
              ),
              if (target.url.startsWith('http'))
                OutlinedButton(
                  onPressed: () => Navigator.of(ctx).pop('copy'),
                  child: Text(AppStrings.l10nFor(zh).copyLink),
                ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop('download'),
                child: Text(AppStrings.l10nFor(zh).downloadOpen),
              ),
            ],
          ),
        );
        if (!context.mounted || decision == null || decision == 'cancel') {
          return;
        }
        if (decision == 'copy') {
          await Clipboard.setData(ClipboardData(text: target.url));
          notify(strings.linkCopied);
          return;
        }
      }

      await _downloadAndOpenLocal(
        context: context,
        ref: ref,
        serverId: serverId,
        entry: entry,
        mimeType: target.mimeType,
        openTransferDrawerOnDownload: openTransferDrawerOnDownload,
        notify: notify,
      );
    } catch (error) {
      if (context.mounted) {
        notify(error.toString());
      }
    }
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
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
    String? password,
  }) async {
    try {
      final repo = ref.read(coreRepositoryProvider);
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
      final customCacheDir = ref.read(appSettingsProvider).tempCacheDir;

      for (final candidate in subCandidates) {
        try {
          final resolved = await repo
              .resolveExternalLaunchTarget(
                serverId: serverId,
                path: candidate.entry.path,
                password: password,
              )
              .timeout(const Duration(milliseconds: 1500));
          if (resolved.isLocal) {
            subtitles.add(
              ExternalCompanionTrack(
                uriOrPath: resolved.url,
                title: candidate.entry.name,
                isLocalFile: true,
              ),
            );
          } else if (!resolved.requiresAuth && resolved.isDirectPassthrough) {
            subtitles.add(
              ExternalCompanionTrack(
                uriOrPath: resolved.url,
                title: candidate.entry.name,
              ),
            );
          } else if ((candidate.entry.size == 0 ||
                  candidate.entry.size <= 5 * 1024 * 1024) &&
              resolved.url.startsWith('http')) {
            // Tiny auth-gated subtitle (<5 MiB, typically ~50 KB): stage locally
            // in milliseconds while keeping the gigabyte video 100% direct-URL!
            final staged = await _stageTinySubtitleFile(
              serverId: serverId,
              entry: candidate.entry,
              url: resolved.url,
              headers: _headersMap(resolved.headers),
              customCacheDir: customCacheDir,
            );
            if (staged != null) {
              subtitles.add(
                ExternalCompanionTrack(
                  uriOrPath: staged,
                  title: candidate.entry.name,
                  isLocalFile: true,
                ),
              );
            } else if (resolved.fallbackProxyUrl != null &&
                resolved.fallbackProxyUrl!.isNotEmpty &&
                _isDesktopHost) {
              subtitles.add(
                ExternalCompanionTrack(
                  uriOrPath: resolved.fallbackProxyUrl!,
                  title: candidate.entry.name,
                ),
              );
            }
          }
        } catch (_) {
          // Best-effort companion resolution must never block opening the video.
        }
      }

      final audios = <ExternalCompanionTrack>[];
      for (final audEntry in audioCandidates) {
        try {
          final resolved = await repo
              .resolveExternalLaunchTarget(
                serverId: serverId,
                path: audEntry.path,
                password: password,
              )
              .timeout(const Duration(milliseconds: 1500));
          if (resolved.isLocal) {
            audios.add(
              ExternalCompanionTrack(
                uriOrPath: resolved.url,
                title: audEntry.name,
                isLocalFile: true,
              ),
            );
          } else if (!resolved.requiresAuth && resolved.isDirectPassthrough) {
            audios.add(
              ExternalCompanionTrack(
                uriOrPath: resolved.url,
                title: audEntry.name,
              ),
            );
          } else if (resolved.fallbackProxyUrl != null &&
              resolved.fallbackProxyUrl!.isNotEmpty &&
              _isDesktopHost) {
            audios.add(
              ExternalCompanionTrack(
                uriOrPath: resolved.fallbackProxyUrl!,
                title: audEntry.name,
              ),
            );
          }
        } catch (_) {}
      }

      return _ResolvedCompanions(subtitles: subtitles, audios: audios);
    } catch (_) {
      return const _ResolvedCompanions();
    }
  }

  static Future<String?> _stageTinySubtitleFile({
    required String serverId,
    required FileEntry entry,
    required String url,
    required Map<String, String> headers,
    required String customCacheDir,
  }) async {
    try {
      final localPath = NativeFileBridge.tempCachePathFor(
        serverId: serverId,
        remotePath: entry.path,
        fileName: entry.name,
        customCacheDir: customCacheDir,
      );
      final file = File(localPath);
      if (file.existsSync() &&
          entry.size > 0 &&
          file.lengthSync() == entry.size) {
        return localPath;
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 4);
      try {
        final req = await client.getUrl(Uri.parse(url));
        headers.forEach((k, v) => req.headers.set(k, v));
        final resp = await req.close().timeout(const Duration(seconds: 5));
        if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
        final sink = file.openWrite();
        var written = 0;
        await for (final chunk in resp) {
          written += chunk.length;
          if (written > 5 * 1024 * 1024) {
            await sink.close();
            if (file.existsSync()) file.deleteSync();
            return null;
          }
          sink.add(chunk);
        }
        await sink.close();
        return written > 0 ? localPath : null;
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      return null;
    }
  }

  static Future<void> _showStreamFallbackDialog({
    required BuildContext context,
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
    required ExternalLaunchTarget target,
    required String customPlayer,
    required bool openTransferDrawerOnDownload,
    required ValueChanged<String> notify,
    required String reason,
    _ResolvedCompanions companions = const _ResolvedCompanions(),
  }) async {
    final strings = ref.read(appStringsProvider);
    final zh = strings.isZh;
    final sizeText = (entry.size > 0 ? entry.size : target.size) > 0
        ? '（${formatFileSize(entry.size > 0 ? entry.size : target.size)}）'
        : '';
    final canUseDesktopProxy =
        _isDesktopHost &&
        target.fallbackProxyUrl != null &&
        target.fallbackProxyUrl!.isNotEmpty;

    final action = await showDialog<String>(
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
                AppStrings.l10nFor(zh).openInExternalPlayer,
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
                    AppStrings.l10nFor(zh).onDesktopYouCanStream,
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
            child: Text(strings.cancel),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop('copy'),
            child: Text(AppStrings.l10nFor(zh).copyDirectUrl),
          ),
          if (canUseDesktopProxy)
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop('proxy'),
              child: Text(AppStrings.l10nFor(zh).streamViaLocalProxy),
            ),
          if (!canUseDesktopProxy)
            OutlinedButton(
              onPressed: () => Navigator.of(ctx).pop('direct_anyway'),
              child: Text(AppStrings.l10nFor(zh).tryDirectAnyway),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('download'),
            child: Text(AppStrings.l10nFor(zh).downloadOpen2(sizeText)),
          ),
        ],
      ),
    );

    if (!context.mounted || action == null || action == 'cancel') return;
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: target.url));
      notify(strings.linkCopied);
      return;
    }
    if (action == 'proxy' && target.fallbackProxyUrl != null) {
      final ok = await NativeFileBridge.openExternalMediaUrl(
        target.fallbackProxyUrl!,
        mimeType: target.mimeType,
        title: entry.name,
        customPlayerPath: customPlayer,
        subtitleTracks: companions.subtitles,
        audioTracks: companions.audios,
      );
      if (!ok) {
        notify(
          AppStrings.l10nFor(zh).couldNotLaunchExternalPlayer,
        );
      }
      return;
    }
    if (action == 'direct_anyway') {
      final ok = await NativeFileBridge.openExternalMediaUrl(
        target.url,
        mimeType: target.mimeType,
        title: entry.name,
        headers: _headersMap(target.headers),
        customPlayerPath: customPlayer,
        subtitleTracks: companions.subtitles,
        audioTracks: companions.audios,
      );
      if (!ok) {
        notify(AppStrings.l10nFor(zh).couldNotLaunchExternalPlayer2);
      }
      return;
    }
    if (action == 'download') {
      await _downloadAndOpenLocal(
        context: context,
        ref: ref,
        serverId: serverId,
        entry: entry,
        mimeType: target.mimeType,
        openTransferDrawerOnDownload: openTransferDrawerOnDownload,
        notify: notify,
      );
    }
  }

  static Future<void> _downloadAndOpenLocal({
    required BuildContext context,
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
    required String mimeType,
    required bool openTransferDrawerOnDownload,
    required ValueChanged<String> notify,
  }) async {
    final zh = ref.read(appStringsProvider).isZh;
    if (openTransferDrawerOnDownload) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    notify(
      AppStrings.l10nFor(zh).cachingSeeTransfersWillOpen(entry.name),
    );
    final localPath = await NativeFileBridge.cacheViaTransferQueue(
      ref: ref,
      serverId: serverId,
      entry: entry,
    );
    final ok = await NativeFileBridge.openWithNativeApp(
      localPath,
      mimeType: mimeType,
    );
    if (!ok && context.mounted) {
      notify(
        AppStrings.l10nFor(zh).couldNotOpenInA(entry.name),
      );
    }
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
