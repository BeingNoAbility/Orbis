import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/onboarding/onboarding_wizard_page.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/local_openlist_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/settings/tv_settings_view.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _TestPlayerBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus(
    state: PlaybackState.paused,
    position: Duration(minutes: 2),
    duration: Duration(minutes: 45),
    audioTracks: <MediaTrackInfo>[
      MediaTrackInfo(id: 'a1', title: 'Japanese', language: 'ja', codec: 'aac'),
    ],
    activeAudioTrackId: 'a1',
    subtitleTracks: <MediaTrackInfo>[
      MediaTrackInfo(id: 's1', title: 'ZH', language: 'zh', codec: 'ass'),
    ],
  );

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  void _emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async => _emit(_status.copyWith(state: PlaybackState.paused));

  @override
  Future<void> play() async =>
      _emit(_status.copyWith(state: PlaybackState.playing));

  @override
  Future<void> pause() async =>
      _emit(_status.copyWith(state: PlaybackState.paused));

  @override
  Future<void> seek(Duration position) async =>
      _emit(_status.copyWith(position: position));

  @override
  Future<void> setVolume(double volume) async =>
      _emit(_status.copyWith(volume: volume));

  @override
  Future<void> setRate(double rate) async =>
      _emit(_status.copyWith(rate: rate));

  @override
  Future<void> setFitMode(VideoFitMode fitMode) async =>
      _emit(_status.copyWith(fitMode: fitMode));

  @override
  Future<void> setHardwareDecode({required bool enabled}) async =>
      _emit(_status.copyWith(hardwareDecode: enabled));

  @override
  Future<void> setAudioTrack(String trackId) async =>
      _emit(_status.copyWith(activeAudioTrackId: trackId));

  @override
  Future<void> setSubtitleTrack(String? trackId) async =>
      _emit(_status.copyWith(activeSubtitleTrackId: trackId));

  @override
  Future<void> setSubtitleDelay(Duration delay) async =>
      _emit(_status.copyWith(subtitleDelay: delay));

  @override
  Future<void> loadExternalSubtitle(
    String url, {
    String? title,
    String? language,
  }) async {}

  @override
  Future<void> dispose() async => _controller.close();
}

void main() {
  group('v2.4.0 TV Zero-Jitter & Deterministic Focus Architecture', () {
    testWidgets(
      'TV Onboarding Wizard keeps 0.0px layout shift across every D-pad move (including Skip)',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
              nativeAndroidTvProvider.overrideWithValue(true),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: const OnboardingWizardPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final headerRectBefore = tester.getRect(find.text('Orbis TV'));
        final skipRectBefore = tester.getRect(find.text('跳过向导'));
        final ctaRectBefore = tester.getRect(find.text('开始扫码连接媒体库  →'));
        final langRectBefore = tester.getRect(find.text('界面语言'));

        // Focus starts on primary CTA.
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-wiz-s0-cta');

        // Move Up -> Skip button, verify 0.0px layout shift across entire screen!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-wiz-skip');
        expect(tester.getRect(find.text('Orbis TV')), headerRectBefore);
        expect(tester.getRect(find.text('跳过向导')), skipRectBefore);
        expect(tester.getRect(find.text('开始扫码连接媒体库  →')), ctaRectBefore);
        expect(tester.getRect(find.text('界面语言')), langRectBefore);

        // Move Down -> Language option tile, then Down -> Engine tile, then Left -> CTA.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-wiz-s0-lang',
        );
        expect(tester.getRect(find.text('Orbis TV')), headerRectBefore);
        expect(tester.getRect(find.text('界面语言')), langRectBefore);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-wiz-s0-engine',
        );
        expect(tester.getRect(find.text('Orbis TV')), headerRectBefore);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-wiz-s0-cta');
        expect(tester.getRect(find.text('开始扫码连接媒体库  →')), ctaRectBefore);
      },
    );

    testWidgets(
      'TV Settings pressing Left from bottom right-pane option returns to active category (never bottom category)',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
              nativeAndroidTvProvider.overrideWithValue(true),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: const Scaffold(
                backgroundColor: AppTheme.tvCanvas,
                body: TvSettingsView(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Starts focused on Category 0 (播放与画质).
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-settings-cat-0',
        );

        // Press Right -> enters Category 0 Option 0.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-settings-opt-0-0',
        );

        // Press Down twice to reach the 3rd (bottom) option in Playback category
        // (Player Engine selector retired after unifying Android onto Media3 + NextLib).
        for (var i = 0; i < 2; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-settings-opt-0-2',
        );

        // Press Left -> MUST return to Category 0 (active), NOT Category 2 (bottom)!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-settings-cat-0',
        );

        // Move Down to Category 1 -> Right -> Left -> returns to Category 1.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-settings-cat-1',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-settings-opt-1-0',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-settings-cat-1',
        );
      },
    );

    testWidgets(
      'TV Media Player BottomDock ArrowRight reaches Episodes/Subtitles and TvSeekBar ArrowUp/Down switches rows',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository(
          servers: <ServerConfig>[
            const ServerConfig(
              id: 'tv-site',
              name: 'Home OpenList',
              serverType: ServerType.openList,
              baseUrl: 'https://demo.example.invalid',
              username: 'demo',
              password: 'secret',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 1,
              updatedAt: 1,
            ),
          ],
          tree: <String, List<FileEntry>>{
            '/Anime': const <FileEntry>[
              FileEntry(
                name: 'EP01.mkv',
                path: '/Anime/EP01.mkv',
                isDir: false,
                size: 1024 * 1024 * 500,
                modifiedAt: 1,
                fileType: FileType.video,
              ),
              FileEntry(
                name: 'EP02.mkv',
                path: '/Anime/EP02.mkv',
                isDir: false,
                size: 1024 * 1024 * 500,
                modifiedAt: 2,
                fileType: FileType.video,
              ),
            ],
          },
        );

        final fakeBackend = _TestPlayerBackend();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            nativeAndroidTvProvider.overrideWithValue(true),
            playerBackendFactoryProvider.overrideWithValue(() => fakeBackend),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                lastActiveServerId: 'tv-site',
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('tv-site');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: const MediaPlayerPage(
                remotePath: '/Anime/EP01.mkv',
                displayName: 'EP01.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initial TV focus sits cleanly on Play/Pause.
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'orbis-player-play-pause',
        );

        // Press ArrowRight continuously -> must cross from left cluster into
        // right cluster (Episodes -> Subtitles -> Audio -> Speed -> More -> Fullscreen)
        // and NEVER escape into void.
        final visited = <String>[];
        for (var i = 0; i < 9; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
          visited.add(FocusManager.instance.primaryFocus?.debugLabel ?? 'null');
        }
        expect(visited, contains('orbis-dock-seekForward'));
        expect(visited, contains('orbis-dock-next'));
        expect(visited, contains('orbis-dock-episodes'));
        expect(visited, contains('orbis-dock-subtitles'));
        expect(visited, contains('orbis-dock-audio'));
        expect(visited, contains('orbis-dock-more'));
        expect(visited, isNot(contains('orbis-dock-fullscreen')));
        expect(visited, isNot(contains('orbis-player-keys')));

        // Press ArrowUp -> jumps directly to TvSeekBar.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'orbis-player-seekbar',
        );

        // On TvSeekBar, ArrowRight seeks forward (focus stays on seekbar).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'orbis-player-seekbar',
        );

        // On TvSeekBar, ArrowUp MUST jump to TopBar external-player button!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'orbis-player-top-external',
        );

        // On TopBar, ArrowLeft moves to TopBar back button; ArrowDown returns to TvSeekBar.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'orbis-player-top-back',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'orbis-player-seekbar',
        );

        // On TvSeekBar, ArrowDown returns directly to bottom dock.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          startsWith('orbis-dock-'),
        );

        // Flush pending seek timer before disposal.
        await tester.pump(const Duration(milliseconds: 600));
      },
    );
  });

  group('v2.4.0 Smart External Open (Direct Passthrough First)', () {
    tearDown(() {
      NativeFileBridge.debugExternalUrlLauncher = null;
      NativeFileBridge.debugNativeFileOpener = null;
    });

    testWidgets(
      'OpenList video launches via direct URL passthrough with zero downloads; >50MB doc prompts first',
      (tester) async {
        final repo = FakeCoreRepository();
        await repo.upsertServer(
          ServerConfig(
            id: 'ol-1',
            name: 'OpenList',
            serverType: ServerType.openList,
            baseUrl: 'https://demo.example.invalid',
            username: 'u',
            password: 'p',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        await repo.upsertServer(
          ServerConfig(
            id: 'dav-1',
            name: 'WebDAV',
            serverType: ServerType.webDav,
            baseUrl: 'https://demo.example.invalid/dav',
            username: 'u',
            password: 'p',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
        );

        String? launchedUrl;
        String? launchedMime;
        NativeFileBridge.debugExternalUrlLauncher =
            ({
              required String url,
              required String mimeType,
              String? title,
              Map<String, String> headers = const <String, String>{},
              String? customPlayerPath,
            }) async {
              launchedUrl = url;
              launchedMime = mimeType;
              return true;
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
                ),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => Column(
                    children: [
                      ElevatedButton(
                        onPressed: () => SmartExternalOpener.open(
                          context: context,
                          ref: ref,
                          serverId: 'ol-1',
                          entry: const FileEntry(
                            name: 'movie_4k.mkv',
                            path: '/Movies/movie_4k.mkv',
                            isDir: false,
                            size: 12 * 1024 * 1024 * 1024,
                            modifiedAt: 1,
                            fileType: FileType.video,
                          ),
                        ),
                        child: const Text('open-ol-video'),
                      ),
                      ElevatedButton(
                        onPressed: () => SmartExternalOpener.open(
                          context: context,
                          ref: ref,
                          serverId: 'dav-1',
                          entry: const FileEntry(
                            name: 'private.mkv',
                            path: '/Movies/private.mkv',
                            isDir: false,
                            size: 8 * 1024 * 1024 * 1024,
                            modifiedAt: 1,
                            fileType: FileType.video,
                          ),
                        ),
                        child: const Text('open-dav-video'),
                      ),
                      ElevatedButton(
                        onPressed: () => SmartExternalOpener.open(
                          context: context,
                          ref: ref,
                          serverId: 'ol-1',
                          entry: const FileEntry(
                            name: 'huge_design.psd',
                            path: '/Docs/huge_design.psd',
                            isDir: false,
                            size: 120 * 1024 * 1024,
                            modifiedAt: 1,
                            fileType: FileType.other,
                          ),
                        ),
                        child: const Text('open-large-doc'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. OpenList 12GB video -> direct URL passthrough, ZERO transfers!
        await tester.tap(find.text('open-ol-video'));
        await tester.pumpAndSettle();
        expect(
          launchedUrl,
          'https://demo.example.invalid/d/Movies/movie_4k.mkv?sign=fake-direct',
        );
        expect(launchedMime, 'video/mp4');
        expect(await repo.listTransfers(), isEmpty);

        // 2. Authenticated WebDAV video -> prompts explicit choices, ZERO auto-download!
        await tester.tap(find.text('open-dav-video'));
        await tester.pumpAndSettle();
        expect(find.text('使用外部播放器打开'), findsOneWidget);
        expect(find.text('复制原始链接'), findsOneWidget);
        expect(await repo.listTransfers(), isEmpty);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        // 3. Large 120MB non-streaming file -> asks confirmation before downloading!
        await tester.tap(find.text('open-large-doc'));
        await tester.pumpAndSettle();
        expect(find.text('大文件外部打开确认'), findsOneWidget);
        expect(find.text('下载并打开'), findsOneWidget);
        expect(await repo.listTransfers(), isEmpty);
      },
    );
  });

  group('v2.4.0 Desktop Local OpenList Sidecar Engine', () {
    test(
      'PlatformCapabilities strictly gates Local OpenList to Desktop OS',
      () {
        expect(
          PlatformCapabilities.resolve(
            formFactor: AppFormFactor.desktop,
            platform: TargetPlatform.linux,
          ).supportsLocalOpenListSidecar,
          isTrue,
        );
        expect(
          PlatformCapabilities.resolve(
            formFactor: AppFormFactor.desktop,
            platform: TargetPlatform.windows,
          ).supportsLocalOpenListSidecar,
          isTrue,
        );
        expect(
          PlatformCapabilities.resolve(
            formFactor: AppFormFactor.desktop,
            platform: TargetPlatform.macOS,
          ).supportsLocalOpenListSidecar,
          isTrue,
        );
        expect(
          PlatformCapabilities.resolve(
            formFactor: AppFormFactor.mobile,
            platform: TargetPlatform.android,
          ).supportsLocalOpenListSidecar,
          isFalse,
        );
        expect(
          PlatformCapabilities.resolve(
            formFactor: AppFormFactor.tv,
            platform: TargetPlatform.android,
          ).supportsLocalOpenListSidecar,
          isFalse,
        );
        expect(
          PlatformCapabilities.resolve(
            formFactor: AppFormFactor.desktop,
            platform: TargetPlatform.iOS,
          ).supportsLocalOpenListSidecar,
          isFalse,
        );
      },
    );

    testWidgets(
      'Mobile and TV Settings NEVER display Local OpenList Sidecar UI',
      (tester) async {
        final repo = FakeCoreRepository();
        for (final ff in const <AppFormFactor>[
          AppFormFactor.mobile,
          AppFormFactor.tv,
        ]) {
          tester.view.physicalSize = ff == AppFormFactor.tv
              ? const Size(960, 540)
              : const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                formFactorOverrideProvider.overrideWithValue(ff),
                platformCapabilitiesOverrideProvider.overrideWithValue(
                  PlatformCapabilities.resolve(
                    formFactor: ff,
                    platform: TargetPlatform.android,
                  ),
                ),
                initialAppSettingsProvider.overrideWithValue(
                  const AppSettingsState(
                    languagePreference: AppLanguagePreference.zh,
                  ),
                ),
              ],
              child: const MaterialApp(home: SettingsPage()),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('OpenList Sidecar'), findsNothing);
          expect(find.textContaining('本机聚合引擎'), findsNothing);
        }
        tester.view.reset();
      },
    );

    testWidgets(
      'LocalOpenListDialog downloads, starts, auto-connects Keychain site, toggles LAN QR & shows Sidebar live dot',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository();
        final secretStore = MemorySecretStore();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            secretStoreProvider.overrideWithValue(secretStore),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: Row(
                  children: [
                    SizedBox(
                      width: 240,
                      child: DesktopSiteSidebar(
                        pinnedFolders: const <FileEntry>[],
                        onOpenPinned: (_) {},
                      ),
                    ),
                    Expanded(
                      child: Builder(
                        builder: (ctx) => Center(
                          child: FilledButton(
                            onPressed: () => LocalOpenListDialog.show(ctx),
                            child: const Text('open-sidecar-console'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('open-sidecar-console'));
        await tester.pumpAndSettle();

        expect(find.text('一键下载并启动'), findsOneWidget);
        await tester.tap(find.text('一键下载并启动'));
        await tester.pumpAndSettle();

        // Installed + started + auto-connected site + Keychain password stored!
        expect(repo.sidecarInstallCalls, 1);
        expect(repo.sidecarStartCalls, 1);
        expect(find.text('打开 WebUI 管理存储'), findsOneWidget);
        final servers = container.read(serverListProvider).value ?? const [];
        final managed = servers
            .where((s) => s.id == kLocalOpenListServerId)
            .firstOrNull;
        expect(managed, isNotNull);
        expect(managed!.baseUrl, 'http://127.0.0.1:15244');
        expect(managed.password, isEmpty); // scrubbed from SQLite!
        expect(
          await secretStore.readPassword(kLocalOpenListServerId),
          'FakeInitPass12345678',
        );

        // Toggle LAN access -> renders ScannableQrCode + LAN URL.
        await tester.tap(find.text('允许局域网访问（共享给手机 / 电视）'));
        await tester.pumpAndSettle();
        expect(find.byType(ScannableQrCode), findsOneWidget);
        expect(find.text('http://10.0.0.42:15244'), findsOneWidget);

        // Close dialog and verify DesktopSiteSidebar shows live running badge.
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(find.text('本机 OpenList'), findsOneWidget);
        expect(find.text('本机引擎 · 运行中'), findsOneWidget);
      },
    );
  });

  group('v2.4.0 Post-Preview Tri-Platform QA Fixes', () {
    testWidgets(
      'TV Player forces dark cinema sheets (zero white ChoiceChips), locks focus during More sheet, deduplicates Engine & hides Fullscreen',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository();
        final backend = _TestPlayerBackend();
        await backend.play(); // playing state -> auto-hide timer would fire if not locked!
        addTearDown(backend.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            nativeAndroidTvProvider.overrideWithValue(true),
            smartPlayerBackendFactoryProvider.overrideWithValue((_) => backend),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                themeMode: ThemeMode.light,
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
              theme: AppTheme.light(), // Deliberately Light theme to prove dark cinema isolation!
              home: const MediaPlayerPage(
                remotePath: '/Movies/demo.mkv',
                displayName: 'demo.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // TV dock hides Fullscreen button cleanly.
        expect(find.byIcon(Icons.fullscreen_rounded), findsNothing);
        expect(find.byIcon(Icons.fullscreen_exit_rounded), findsNothing);

        // Open Speed sheet under Light MaterialApp -> zero M3 ChoiceChips, dark theme applied.
        await tester.tap(find.text('1.0x'));
        await tester.pumpAndSettle();
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.text('1.5x'), findsOneWidget);
        final speedCtx = tester.element(find.text('1.5x'));
        expect(Theme.of(speedCtx).brightness, Brightness.dark);
        await tester.tap(find.text('1.5x'));
        await tester.pumpAndSettle();

        // Open More sheet -> dark theme, zero ChoiceChips, NO duplicate Hot-Switch Engine row on TV!
        await tester.tap(find.text('更多'));
        await tester.pumpAndSettle();
        expect(find.text('播放选项'), findsOneWidget);
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.textContaining('热切播放引擎'), findsNothing);
        final moreCtx = tester.element(find.text('10s'));
        expect(Theme.of(moreCtx).brightness, Brightness.dark);

        // Wait past the 3.2s auto-hide timeout AND press ArrowDown repeatedly past bottom ->
        // focus MUST stay trapped inside More sheet (never stolen by background dock!).
        await tester.pump(const Duration(seconds: 4));
        for (var i = 0; i < 6; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
        }
        final focusedLabel =
            FocusManager.instance.primaryFocus?.debugLabel ?? '';
        expect(focusedLabel, startsWith('orbis-more-action-'));
      },
    );

    testWidgets(
      'Desktop removes duplicate top-right Queue button and allows removing & restoring sidebar Local Drives',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                onboardingCompleted: true,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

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

        // Top-right duplicate '传输' toolbar pill is gone; unified sidebar '传输队列' remains.
        expect(find.text('传输'), findsNothing);
        expect(find.text('传输队列'), findsOneWidget);
        expect(find.text('主目录'), findsOneWidget);

        // Hide default local root via settings notifier -> immediately removed from sidebar.
        final roots = container.read(localRootsProvider);
        expect(roots, isNotEmpty);
        final homeRoot = roots.first;
        container
            .read(appSettingsProvider.notifier)
            .hideLocalRoot(homeRoot.path);
        await tester.pumpAndSettle();
        expect(find.text('主目录'), findsNothing);

        // Restore via manage '+' button menu in sidebar!
        await tester.tap(find.byTooltip('添加或管理侧栏本机目录'));
        await tester.pumpAndSettle();
        expect(find.text('恢复「主目录」'), findsOneWidget);
        await tester.tap(find.text('恢复「主目录」'));
        await tester.pumpAndSettle();
        expect(find.text('主目录'), findsOneWidget);
      },
    );

    testWidgets(
      'SmartExternalOpener automatically forwards matched sidecar subtitles & external audio URLs without downloading video',
      (tester) async {
        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{
            '/Movies': const <FileEntry>[
              FileEntry(
                name: 'BladeRunner.mkv',
                path: '/Movies/BladeRunner.mkv',
                isDir: false,
                size: 12 * 1024 * 1024 * 1024,
                modifiedAt: 0,
                fileType: FileType.video,
              ),
              FileEntry(
                name: 'BladeRunner.chs.ass',
                path: '/Movies/BladeRunner.chs.ass',
                isDir: false,
                size: 64 * 1024,
                modifiedAt: 0,
                fileType: FileType.other,
              ),
              FileEntry(
                name: 'BladeRunner.dts',
                path: '/Movies/BladeRunner.dts',
                isDir: false,
                size: 180 * 1024 * 1024,
                modifiedAt: 0,
                fileType: FileType.audio,
              ),
            ],
          },
        );
        List<ExternalCompanionTrack> capturedSubs = const [];
        List<ExternalCompanionTrack> capturedAudios = const [];
        NativeFileBridge.debugExternalUrlLauncher = ({
          required String url,
          required String mimeType,
          String? title,
          Map<String, String> headers = const <String, String>{},
          String? customPlayerPath,
        }) async => true;
        NativeFileBridge.debugExternalCompanionsObserver =
            ({
              required List<ExternalCompanionTrack> subtitleTracks,
              required List<ExternalCompanionTrack> audioTracks,
            }) {
              capturedSubs = subtitleTracks;
              capturedAudios = audioTracks;
            };
        addTearDown(() {
          NativeFileBridge.debugExternalUrlLauncher = null;
          NativeFileBridge.debugExternalCompanionsObserver = null;
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
            ],
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) => Scaffold(
                  body: FilledButton(
                    onPressed: () => SmartExternalOpener.open(
                      context: context,
                      ref: ref,
                      serverId: 'srv-openlist',
                      entry: const FileEntry(
                        name: 'BladeRunner.mkv',
                        path: '/Movies/BladeRunner.mkv',
                        isDir: false,
                        size: 12 * 1024 * 1024 * 1024,
                        modifiedAt: 0,
                        fileType: FileType.video,
                      ),
                    ),
                    child: const Text('launch-with-companions'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('launch-with-companions'));
        await tester.pumpAndSettle();

        expect(capturedSubs.length, 1);
        expect(capturedSubs.first.title, 'BladeRunner.chs.ass');
        expect(capturedSubs.first.uriOrPath, contains('BladeRunner.chs.ass'));
        expect(capturedAudios.length, 1);
        expect(capturedAudios.first.title, 'BladeRunner.dts');
        expect(capturedAudios.first.uriOrPath, contains('BladeRunner.dts'));
        expect(await repo.listTransfers(), isEmpty); // 0 video downloads!
      },
    );

    test('Media3Backend enables native SurfaceView HDR mode & syncs setFitMode over MethodChannel', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('com.orbis.orbis/media3_player_test');
      const events = EventChannel('com.orbis.orbis/media3_events_test');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'open' || call.method == 'setHardwareDecode') {
              return <String, Object>{'textureId': 7, 'useSurfaceView': true};
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final backend = Media3Backend(channel: channel, eventChannel: events);
      addTearDown(backend.dispose);

      await backend.open('http://127.0.0.1:9999/hdr.mkv');
      expect(backend.useSurfaceViewListenable.value, isTrue);
      expect(backend.textureIdListenable.value, 7);

      await backend.setFitMode(VideoFitMode.cover);
      expect(
        calls.any(
          (c) =>
              c.method == 'setFitMode' &&
              (c.arguments as Map?)?['mode'] == 'cover',
        ),
        isTrue,
      );
    });
  });
}
