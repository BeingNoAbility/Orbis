import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/adaptive_browser_page.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _TickableFakePlayerBackend implements PlayerBackend {
  _TickableFakePlayerBackend({this.supportsSubtitleDelay = true});

  final bool supportsSubtitleDelay;
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();

  late PlaybackStatus _status = PlaybackStatus(
    state: PlaybackState.idle,
    duration: const Duration(minutes: 30),
    supportsSubtitleDelay: supportsSubtitleDelay,
  );

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  void emitPosition(Duration position) {
    _status = _status.copyWith(
      state: PlaybackState.playing,
      position: position,
    );
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    _status = _status.copyWith(state: PlaybackState.playing);
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> play() async {
    _status = _status.copyWith(state: PlaybackState.playing);
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> pause() async {
    _status = _status.copyWith(state: PlaybackState.paused);
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> seek(Duration position) async => emitPosition(position);

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    _status = _status.copyWith(hardwareDecode: enabled);
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> setRate(double rate) async {
    _status = _status.copyWith(rate: rate);
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> setVolume(double volume) async {
    _status = _status.copyWith(volume: volume);
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> setAudioTrack(String trackId) async {}

  @override
  Future<void> setSubtitleTrack(String? trackId) async {}

  @override
  Future<void> loadExternalSubtitle(
    String url, {
    String? title,
    String? language,
  }) async {}

  @override
  Future<void> setSubtitleDelay(Duration delay) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _status = _status.copyWith(fitMode: mode);
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

void main() {
  group('Perf & Architecture Audit Regressions', () {
    test('AppTheme.light() and AppTheme.dark() return cached singletons', () {
      expect(identical(AppTheme.light(), AppTheme.light()), isTrue);
      expect(identical(AppTheme.dark(), AppTheme.dark()), isTrue);
      expect(identical(AppTheme.light(), AppTheme.dark()), isFalse);
    });

    testWidgets(
      'TV MediaPlayerPage renders zero BackdropFilter, isolates stage ticks, and enables live Media3 subtitle-delay stepper',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final backend = _TickableFakePlayerBackend(supportsSubtitleDelay: true);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            playerBackendFactoryProvider.overrideWithValue(() => backend),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                onboardingCompleted: true,
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: const MediaPlayerPage(
                remotePath: '/Movies/demo.mkv',
                displayName: 'demo.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Zero BackdropFilter on TV player HUD.
        expect(find.byType(BackdropFilter), findsNothing);

        // Capture stage Icon widget instance before emitting position ticks.
        final stageIconBefore = tester.widget<Icon>(
          find.byIcon(Icons.movie_filter_outlined),
        );

        for (var sec = 1; sec <= 5; sec++) {
          backend.emitPosition(Duration(seconds: sec));
          await tester.pump(const Duration(milliseconds: 50));
        }

        // Video stage widget must NOT have rebuilt across position ticks.
        final stageIconAfter = tester.widget<Icon>(
          find.byIcon(Icons.movie_filter_outlined),
        );
        expect(identical(stageIconBefore, stageIconAfter), isTrue);

        // Open Subtitles sheet on TV -> zero BackdropFilter and live subtitle-delay stepper enabled!
        await tester.tap(find.text('字幕'));
        await tester.pumpAndSettle();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.text('字幕偏移仅 libmpv 支持'), findsNothing);
        expect(find.byType(PlayerDelayStepper), findsOneWidget);

        // Close sheet and flush auto-hide timer before teardown.
        await tester.tapAt(const Offset(10, 10));
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'TvShell D-pad navigation updates Hero Banner & index counter with zero BackdropFilter',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{
            '/': List<FileEntry>.generate(
              6,
              (i) => FileEntry(
                name: 'Episode_0${i + 1}.mkv',
                path: '/Episode_0${i + 1}.mkv',
                isDir: false,
                size: (i + 1) * 1024 * 1024,
                modifiedAt: 1714649400 + i,
                fileType: FileType.video,
              ),
            ),
          },
        );
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                onboardingCompleted: true,
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: TvShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.text('1 / 6'), findsOneWidget);

        // Capture GridView widget identity before D-pad moves.
        final gridBefore = tester.widget<GridView>(find.byType(GridView));

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();

        // Hero counter updated to item 4/6 while GridView itself was NOT rebuilt!
        expect(find.text('4 / 6'), findsOneWidget);
        final gridAfter = tester.widget<GridView>(find.byType(GridView));
        expect(identical(gridBefore, gridAfter), isTrue);
      },
    );

    testWidgets(
      'runningTransferCountProvider stays silent during progress ticks while MobileShell keeps zero BackdropFilter overhead',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        repo.seedTransfers(<TransferTask>[
          const TransferTask(
            id: 't-active',
            serverId: 'srv-openlist',
            direction: TransferDirection.download,
            remotePath: '/Movies/demo.mkv',
            localPath: '/tmp/demo.mkv',
            fileName: 'demo.mkv',
            totalBytes: 10000,
            transferredBytes: 1000,
            status: TransferStatus.running,
            createdAt: 1,
            updatedAt: 1,
          ),
        ]);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                onboardingCompleted: true,
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: MobileShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        var countNotifications = 0;
        container.listen<int>(
          runningTransferCountProvider,
          (_, _) => countNotifications += 1,
        );
        final fileListBefore = tester.widget<ListView>(find.byType(ListView));

        // Emit 5 active progress ticks (same running count == 1).
        for (var i = 1; i <= 5; i++) {
          repo.emitProgress(
            TransferProgressEvent(
              taskId: 't-active',
              transferredBytes: 1000 + i * 1000,
              totalBytes: 10000,
              speedBytesPerSec: 500 * i,
              status: TransferStatus.running,
            ),
          );
          await tester.pump();
        }

        // Derived count did not fire -> MobileShell file list never rebuilt!
        expect(countNotifications, 0);
        final fileListAfter = tester.widget<ListView>(find.byType(ListView));
        expect(identical(fileListBefore, fileListAfter), isTrue);
        expect(container.read(transferSpeedsProvider)['t-active'], 2500);
      },
    );

    testWidgets(
      'EntryArtwork resolves passthrough URL immediately when gridInlinePreview toggles false -> true',
      (tester) async {
        clearFolderCoverCache();
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(gridInlinePreview: false),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        const imageEntry = FileEntry(
          name: 'poster.jpg',
          path: '/Movies/poster.jpg',
          isDir: false,
          size: 524288,
          modifiedAt: 1714649500,
          fileType: FileType.image,
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const Scaffold(
                body: SizedBox(
                  width: 120,
                  height: 120,
                  child: EntryArtwork(entry: imageEntry),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(repo.resolvePassthroughCalls, 0);

        container.read(appSettingsProvider.notifier).setGridInlinePreview(true);
        await tester.pumpAndSettle();

        expect(repo.resolvePassthroughCalls, 1);
      },
    );

    testWidgets(
      'AdaptiveBrowserPage on Mobile records visit history exactly once per file tap',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.mobile),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                onboardingCompleted: true,
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final router = GoRouter(
          routes: <RouteBase>[
            GoRoute(path: '/', builder: (_, _) => const AdaptiveBrowserPage()),
            GoRoute(
              path: '/preview/text',
              builder: (_, _) => const Scaffold(body: Text('Preview Stub')),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: AppTheme.light(),
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('readme.txt'));
        await tester.pumpAndSettle();

        expect(find.text('Preview Stub'), findsOneWidget);
        expect(container.read(libraryProvider).history.length, 1);
        expect(
          container.read(libraryProvider).history.first.name,
          'readme.txt',
        );
      },
    );

    testWidgets(
      'DesktopShell prompts FolderPasswordDialog on [PASSWORD_REQUIRED] and unlocks folder',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1366, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{
            '/': const <FileEntry>[
              FileEntry(
                name: 'Private',
                path: '/Private',
                isDir: true,
                size: 0,
                modifiedAt: 1714560000,
                fileType: FileType.directory,
              ),
            ],
            '/Private': const <FileEntry>[
              FileEntry(
                name: 'vault_secret.mkv',
                path: '/Private/vault_secret.mkv',
                isDir: false,
                size: 4096,
                modifiedAt: 1714560100,
                fileType: FileType.video,
              ),
            ],
          },
        );
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                onboardingCompleted: true,
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Desktop static outer panes use lightweight Mica (zero BackdropFilter).
        expect(find.byType(BackdropFilter), findsNothing);

        // Navigate into password-protected /Private folder.
        await container.read(browserProvider.notifier).navigateTo('/Private');
        await tester.pumpAndSettle();

        expect(find.byType(FolderPasswordDialog), findsOneWidget);
        expect(find.text('需要目录访问密码'), findsOneWidget);

        await tester.enterText(
          find.descendant(
            of: find.byType(FolderPasswordDialog),
            matching: find.byType(TextField),
          ),
          'open-sesame',
        );
        await tester.tap(find.text('解锁进入'));
        await tester.pumpAndSettle();

        expect(find.byType(FolderPasswordDialog), findsNothing);
        expect(find.text('vault_secret.mkv'), findsOneWidget);
        expect(container.read(browserProvider).requiresPassword, isFalse);
      },
    );
  });
}
