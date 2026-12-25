import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _ControllableBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus();
  int pauseCalls = 0;
  final List<Duration> seeks = <Duration>[];

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  void emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    emit(
      PlaybackStatus(
        state: autoPlay ? PlaybackState.playing : PlaybackState.paused,
        position: startPosition ?? const Duration(minutes: 10),
        duration: const Duration(hours: 2),
      ),
    );
  }

  @override
  Future<void> play() async =>
      emit(_status.copyWith(state: PlaybackState.playing));

  @override
  Future<void> pause() async {
    pauseCalls += 1;
    emit(_status.copyWith(state: PlaybackState.paused));
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    emit(_status.copyWith(position: position));
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {}

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setAudioTrack(String trackId) async {}

  @override
  Future<void> setSubtitleTrack(String? trackId) async {}

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {}

  @override
  Future<void> setSubtitleDelay(Duration delay) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

void main() {
  tearDown(() {
    NativeFileBridge.debugExternalMediaResultLauncher = null;
    NativeFileBridge.debugExternalUrlLauncher = null;
    NativeFileBridge.debugLocalMediaResultOpener = null;
    NativeFileBridge.debugNativeFileOpener = null;
  });

  group('PlayerErrorClassifier anomaly & error categorization', () {
    test('classifies Media3 format/decoder errors vs network/IO errors', () {
      expect(
        PlayerErrorClassifier.classifyError(
          'Media3 (ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED): none of extractors could read',
          errorCode: 'ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED',
          suggestExternal: true,
        ),
        PlaybackErrorCategory.formatUnsupported,
      );
      expect(
        PlayerErrorClassifier.classifyError(
          'Media3 (ERROR_CODE_DECODING_FAILED): MediaCodecVideoRenderer error',
          errorCode: 'ERROR_CODE_DECODING_FAILED',
        ),
        PlaybackErrorCategory.formatUnsupported,
      );
      expect(
        PlayerErrorClassifier.classifyError(
          'Media3 (ERROR_CODE_IO_NETWORK_CONNECTION_FAILED): timeout',
          errorCode: 'ERROR_CODE_IO_NETWORK_CONNECTION_FAILED',
        ),
        PlaybackErrorCategory.networkOrIo,
      );
      expect(
        PlayerErrorClassifier.classifyError('Failed to recognize file format.'),
        PlaybackErrorCategory.formatUnsupported,
      );
      expect(
        PlayerErrorClassifier.classifyError(
          'SocketException: Connection reset',
        ),
        PlaybackErrorCategory.networkOrIo,
      );
    });

    test('formats common codec MIME / RFC strings concisely', () {
      expect(
        PlayerErrorClassifier.formatCodecDisplayName('video/dolby-vision'),
        'Dolby Vision',
      );
      expect(
        PlayerErrorClassifier.formatCodecDisplayName('video/x-ms-wmv'),
        'WMV / VC-1',
      );
      expect(
        PlayerErrorClassifier.formatCodecDisplayName('video/vnd.rn-realvideo'),
        'RealVideo',
      );
      expect(
        PlayerErrorClassifier.formatCodecDisplayName('audio/true-hd'),
        'TRUE-HD',
      );
    });
  });

  group('Media3Backend native anomaly events', () {
    test('handles warning, clearWarning, and categorized error events', () {
      final backend = Media3Backend(
        channel: const MethodChannel('test/media3_anomaly'),
        eventChannel: const EventChannel('test/media3_anomaly_events'),
      );

      backend.handleNativeEvent(<String, Object?>{
        'type': 'warning',
        'code': 'video_unsupported',
        'codec': 'video/x-ms-wmv',
        'message': 'Video codec not supported',
      });
      expect(backend.status.warning, isNotNull);
      expect(
        backend.status.warning!.code,
        PlaybackWarningCode.videoUnsupported,
      );
      expect(backend.status.warning!.codec, 'WMV / VC-1');
      expect(backend.status.warning!.suggestExternal, isTrue);

      backend.handleNativeEvent(<String, Object?>{
        'type': 'clearWarning',
        'code': 'video_unsupported',
      });
      expect(backend.status.warning, isNull);
      expect(backend.status.warningMessage, isNull);

      backend.handleNativeEvent(<String, Object?>{
        'type': 'warning',
        'code': 'video_no_first_frame',
        'message': 'No first frame rendered',
      });
      expect(
        backend.status.warning!.code,
        PlaybackWarningCode.videoNoFirstFrame,
      );

      backend.handleNativeEvent(<String, Object?>{
        'type': 'error',
        'errorCode': 'ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED',
        'suggestExternal': true,
        'message': 'Media3 (ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED): rmvb',
      });
      expect(backend.status.state, PlaybackState.error);
      expect(
        backend.status.errorCategory,
        PlaybackErrorCategory.formatUnsupported,
      );

      // Trailing STATE_IDLE emitted by ExoPlayer after PlaybackException must
      // never wipe out the fatal error screen.
      backend.handleNativeEvent(<String, Object?>{
        'type': 'state',
        'state': 'idle',
      });
      expect(backend.status.state, PlaybackState.error);
      expect(
        backend.status.errorCategory,
        PlaybackErrorCategory.formatUnsupported,
      );
      expect(backend.status.errorMessage, isNotNull);
    });
  });

  group('SmartExternalOpener bidirectional progress sync', () {
    testWidgets(
      'passes saved resume position, saves returned external progress & bumps revision',
      (tester) async {
        final repo = FakeCoreRepository();
        await repo.savePlaybackProgress(
          PlaybackProgress(
            serverId: 'srv-openlist',
            remotePath: '/Movies/demo.mkv',
            positionMs: 120000,
            durationMs: 3600000,
            updatedAt: 1000,
          ),
        );

        Duration? passedStart;
        bool? passedExpectResult;
        NativeFileBridge.debugExternalMediaResultLauncher =
            ({
              required url,
              required mimeType,
              title,
              headers = const <String, String>{},
              customPlayerPath,
              startPosition,
              required expectResult,
              required subtitleTracks,
              required audioTracks,
            }) async {
              passedStart = startPosition;
              passedExpectResult = expectResult;
              return const ExternalMediaLaunchResult(
                launched: true,
                positionMs: 905000,
                durationMs: 3600000,
                endBy: 'user',
              );
            };

        final statuses = <String>[];
        late WidgetRef capturedRef;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  externalPlayerSyncProgress: true,
                ),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    capturedRef = ref;
                    return ElevatedButton(
                      onPressed: () => SmartExternalOpener.open(
                        context: context,
                        ref: ref,
                        serverId: 'srv-openlist',
                        entry: const FileEntry(
                          name: 'demo.mkv',
                          path: '/Movies/demo.mkv',
                          isDir: false,
                          size: 1024 * 1024 * 500,
                          modifiedAt: 1,
                          fileType: FileType.video,
                        ),
                        onStatusMessage: statuses.add,
                      ),
                      child: const Text('launch-ext'),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        final revBefore = capturedRef.read(playbackProgressRevisionProvider);
        await tester.tap(find.text('launch-ext'));
        await tester.pumpAndSettle();

        expect(passedStart, const Duration(milliseconds: 120000));
        expect(passedExpectResult, isTrue);
        final saved = await repo.getPlaybackProgress(
          serverId: 'srv-openlist',
          remotePath: '/Movies/demo.mkv',
        );
        expect(saved, isNotNull);
        expect(saved!.positionMs, 905000);
        expect(saved.durationMs, 3600000);
        expect(
          capturedRef.read(playbackProgressRevisionProvider),
          greaterThan(revBefore),
        );
        expect(statuses.any((m) => m.contains('15:05')), isTrue);
      },
    );

    testWidgets(
      'respects externalPlayerSyncProgress=false and ignores zero non-completed return',
      (tester) async {
        final repo = FakeCoreRepository();
        await repo.savePlaybackProgress(
          PlaybackProgress(
            serverId: 'srv-openlist',
            remotePath: '/Movies/demo.mkv',
            positionMs: 420000,
            durationMs: 3600000,
            updatedAt: 1000,
          ),
        );

        bool? passedExpectResult;
        NativeFileBridge.debugExternalMediaResultLauncher =
            ({
              required url,
              required mimeType,
              title,
              headers = const <String, String>{},
              customPlayerPath,
              startPosition,
              required expectResult,
              required subtitleTracks,
              required audioTracks,
            }) async {
              passedExpectResult = expectResult;
              return const ExternalMediaLaunchResult(
                launched: true,
                positionMs: 999000,
                durationMs: 3600000,
              );
            };

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  externalPlayerSyncProgress: false,
                ),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => ElevatedButton(
                    onPressed: () => SmartExternalOpener.open(
                      context: context,
                      ref: ref,
                      serverId: 'srv-openlist',
                      entry: const FileEntry(
                        name: 'demo.mkv',
                        path: '/Movies/demo.mkv',
                        isDir: false,
                        size: 1024 * 1024 * 500,
                        modifiedAt: 1,
                        fileType: FileType.video,
                      ),
                    ),
                    child: const Text('launch-ext-nosync'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('launch-ext-nosync'));
        await tester.pumpAndSettle();

        expect(passedExpectResult, isFalse);
        final saved = await repo.getPlaybackProgress(
          serverId: 'srv-openlist',
          remotePath: '/Movies/demo.mkv',
        );
        expect(saved!.positionMs, 420000);
      },
    );

    testWidgets(
      'marks completed duration when external player returns end_by=playback_completion',
      (tester) async {
        final repo = FakeCoreRepository();
        await repo.savePlaybackProgress(
          PlaybackProgress(
            serverId: 'srv-openlist',
            remotePath: '/Movies/demo.mkv',
            positionMs: 120000,
            durationMs: 3600000,
            updatedAt: 1000,
          ),
        );

        NativeFileBridge.debugExternalMediaResultLauncher =
            ({
              required url,
              required mimeType,
              title,
              headers = const <String, String>{},
              customPlayerPath,
              startPosition,
              required expectResult,
              required subtitleTracks,
              required audioTracks,
            }) async {
              return const ExternalMediaLaunchResult(
                launched: true,
                positionMs: 0,
                durationMs: 3600000,
                endBy: 'playback_completion',
              );
            };

        final statuses = <String>[];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  externalPlayerSyncProgress: true,
                ),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => ElevatedButton(
                    onPressed: () => SmartExternalOpener.open(
                      context: context,
                      ref: ref,
                      serverId: 'srv-openlist',
                      entry: const FileEntry(
                        name: 'demo.mkv',
                        path: '/Movies/demo.mkv',
                        isDir: false,
                        size: 1024 * 1024 * 500,
                        modifiedAt: 1,
                        fileType: FileType.video,
                      ),
                      onStatusMessage: statuses.add,
                    ),
                    child: const Text('launch-ext-done'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('launch-ext-done'));
        await tester.pumpAndSettle();

        final saved = await repo.getPlaybackProgress(
          serverId: 'srv-openlist',
          remotePath: '/Movies/demo.mkv',
        );
        expect(saved!.positionMs, 3600000);
        expect(statuses.any((m) => m.contains('完成')), isTrue);
      },
    );
  });

  group('MediaPlayerPage anomaly banner & categorized error CTA', () {
    testWidgets(
      'surfaces non-blocking anomaly banner, dismisses cleanly, and pauses+syncs on external jump',
      (tester) async {
        final repo = FakeCoreRepository();
        final backend = _ControllableBackend();

        Duration? passedStart;
        NativeFileBridge.debugExternalMediaResultLauncher =
            ({
              required url,
              required mimeType,
              title,
              headers = const <String, String>{},
              customPlayerPath,
              startPosition,
              required expectResult,
              required subtitleTracks,
              required audioTracks,
            }) async {
              passedStart = startPosition;
              return const ExternalMediaLaunchResult(
                launched: true,
                positionMs: 1800000,
                durationMs: 7200000,
              );
            };

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                externalPlayerSyncProgress: true,
              ),
            ),
            playerBackendFactoryProvider.overrideWithValue(() => backend),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: MediaPlayerPage(
                remotePath: '/Movies/demo.mkv',
                displayName: 'demo.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        backend.emit(
          backend.status.copyWith(
            warningMessage: 'WMV3 unsupported',
            warning: const PlaybackWarning(
              code: PlaybackWarningCode.videoUnsupported,
              codec: 'WMV / VC-1',
              message: 'WMV3 unsupported',
              suggestExternal: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.textContaining('WMV / VC-1'), findsOneWidget);
        expect(find.text('忽略'), findsOneWidget);

        // Tap external player button inside the anomaly banner.
        final extButtons = find.widgetWithIcon(
          FilledButton,
          Icons.open_in_new_rounded,
        );
        expect(extButtons, findsOneWidget);
        await tester.tap(extButtons);
        await tester.pumpAndSettle();

        expect(backend.pauseCalls, greaterThanOrEqualTo(1));
        expect(passedStart, const Duration(minutes: 10));
        expect(backend.seeks, contains(const Duration(milliseconds: 1800000)));

        // Dismissing hides the banner cleanly.
        await tester.tap(find.text('忽略'));
        await tester.pump();
        expect(find.textContaining('WMV / VC-1'), findsNothing);
      },
    );

    testWidgets(
      'formatUnsupported fatal error promotes Open External App as primary FilledButton',
      (tester) async {
        final repo = FakeCoreRepository();
        final backend = _ControllableBackend();

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
              ),
            ),
            playerBackendFactoryProvider.overrideWithValue(() => backend),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: MediaPlayerPage(
                remotePath: '/Movies/demo.mkv',
                displayName: 'demo.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        backend.emit(
          backend.status.copyWith(
            state: PlaybackState.error,
            errorCategory: PlaybackErrorCategory.formatUnsupported,
            errorMessage:
                'Media3 (ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED): rmvb',
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('当前格式或编码不受内置播放器支持'), findsOneWidget);
        // Primary FilledButton should be "Open in External App" (icon open_in_new_rounded).
        expect(
          find.widgetWithIcon(FilledButton, Icons.open_in_new_rounded),
          findsOneWidget,
        );
        // Secondary OutlinedButton should be "Retry" (icon refresh_rounded).
        expect(
          find.widgetWithIcon(OutlinedButton, Icons.refresh_rounded),
          findsOneWidget,
        );

        // Switching to a network/IO error keeps Retry as primary FilledButton.
        backend.emit(
          backend.status.copyWith(
            state: PlaybackState.error,
            errorCategory: PlaybackErrorCategory.networkOrIo,
            errorMessage:
                'Media3 (ERROR_CODE_IO_NETWORK_CONNECTION_FAILED): timeout',
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('媒体加载中断或网络连接异常'), findsOneWidget);
        expect(
          find.widgetWithIcon(FilledButton, Icons.refresh_rounded),
          findsOneWidget,
        );
        expect(
          find.widgetWithIcon(OutlinedButton, Icons.open_in_new_rounded),
          findsOneWidget,
        );
      },
    );
  });
}
