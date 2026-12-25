import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_hub_views.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/desktop_settings_view.dart';
import 'package:orbis/features/settings/mobile_settings_view.dart';
import 'package:orbis/features/settings/settings_shared.dart';
import 'package:orbis/features/settings/tv_settings_view.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _TestPlayerBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus(
    state: PlaybackState.playing,
    position: Duration(seconds: 120),
    duration: Duration(minutes: 45),
    volume: 60,
  );
  Duration? lastSeek;
  double? lastRate;
  double? lastVolume;
  VideoFitMode? lastFit;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  @override
  PlaybackStatus get status => _status;

  void _emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async => _emit(_status);

  @override
  Future<void> play() async =>
      _emit(_status.copyWith(state: PlaybackState.playing));

  @override
  Future<void> pause() async =>
      _emit(_status.copyWith(state: PlaybackState.paused));

  @override
  Future<void> seek(Duration position) async {
    lastSeek = position;
    _emit(_status.copyWith(position: position));
  }

  @override
  Future<void> setVolume(double volume) async {
    lastVolume = volume;
    _emit(_status.copyWith(volume: volume));
  }

  @override
  Future<void> setRate(double rate) async {
    lastRate = rate;
    _emit(_status.copyWith(rate: rate));
  }

  @override
  Future<void> setAudioTrack(String trackId) async =>
      _emit(_status.copyWith(activeAudioTrackId: trackId));

  @override
  Future<void> setSubtitleTrack(String? trackId) async =>
      _emit(_status.copyWith(activeSubtitleTrackId: trackId));

  @override
  Future<void> loadExternalSubtitle(
    String url, {
    String? title,
    String? language,
  }) async {}

  @override
  Future<void> setSubtitleDelay(Duration delay) async =>
      _emit(_status.copyWith(subtitleDelay: delay));

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    lastFit = mode;
    _emit(_status.copyWith(fitMode: mode));
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async =>
      _emit(_status.copyWith(hardwareDecode: enabled));

  @override
  Future<void> dispose() async => _controller.close();
}

void main() {
  group('v2.3 Typography & ShortcutMatcher', () {
    test('AppTheme configures OrbisRounded + native multi-weight CJK fallback and readable sizes', () {
      final light = AppTheme.light();
      final dark = AppTheme.dark();
      expect(light.textTheme.bodyMedium?.fontFamily, 'OrbisRounded');
      expect(
        light.textTheme.bodyMedium?.fontFamilyFallback,
        containsAll(<String>['PingFang SC', 'Noto Sans CJK SC']),
      );
      expect(
        light.textTheme.bodyMedium?.fontFamilyFallback,
        isNot(contains('OrbisRoundedCJK')),
      );
      expect(dark.textTheme.bodyMedium?.fontFamily, 'OrbisRounded');
      expect(light.textTheme.bodyMedium!.fontSize!, greaterThanOrEqualTo(15.0));
      expect(light.textTheme.labelSmall!.fontSize!, greaterThanOrEqualTo(12.5));
      // Never enable dense ListTile globally: Flutter hardcodes 13px/12px
      // on dense ListTiles and overrides custom titleTextStyle/subtitleTextStyle.
      expect(light.listTileTheme.dense, isFalse);
      expect(dark.listTileTheme.dense, isFalse);
      expect(
        light.listTileTheme.titleTextStyle?.fontSize,
        greaterThanOrEqualTo(15.0),
      );
    });

    test('ShortcutMatcher parses bracket, backslash, and modifier combos', () {
      expect(
        ShortcutMatcher.parseActivator('[')?.trigger,
        LogicalKeyboardKey.bracketLeft,
      );
      expect(
        ShortcutMatcher.parseActivator(']')?.trigger,
        LogicalKeyboardKey.bracketRight,
      );
      expect(
        ShortcutMatcher.parseActivator('\\')?.trigger,
        LogicalKeyboardKey.backslash,
      );
      final split = ShortcutMatcher.parseActivator('Ctrl+\\');
      expect(split?.control, isTrue);
      expect(split?.trigger, LogicalKeyboardKey.backslash);
      final newDir = ShortcutMatcher.parseActivator('Ctrl+Shift+N');
      expect(newDir?.control, isTrue);
      expect(newDir?.shift, isTrue);
      expect(newDir?.trigger, LogicalKeyboardKey.keyN);
    });
  });

  group('v2.3 TV Shell Focus, Single-Level Back & Natural A-Z', () {
    testWidgets(
      'TvShell BACK pops only 1 directory level, A-Z Down lands on grid index 0, and pairing uses ?lang=zh',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{
            '/': const <FileEntry>[
              FileEntry(
                name: 'Anime',
                path: '/Anime',
                isDir: true,
                size: 0,
                modifiedAt: 1700000000,
                fileType: FileType.directory,
              ),
            ],
            '/Anime': <FileEntry>[
              for (var i = 0; i < 55; i++)
                FileEntry(
                  name: i == 0 ? 'Alpha Show' : 'Show $i',
                  path: '/Anime/show-$i',
                  isDir: true,
                  size: 0,
                  modifiedAt: 1700000000 + i,
                  fileType: FileType.directory,
                ),
            ],
            '/Anime/show-0': const <FileEntry>[
              FileEntry(
                name: 'ep01.mkv',
                path: '/Anime/show-0/ep01.mkv',
                isDir: false,
                size: 1024 * 1024 * 500,
                modifiedAt: 1700000100,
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
            cacheDirectoryOpsProvider.overrideWithValue(
              const MemoryCacheDirectoryOps(),
            ),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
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

        // Navigate 2 levels deep: / -> /Anime -> /Anime/show-0.
        await container.read(browserProvider.notifier).navigateTo('/Anime');
        await tester.pumpAndSettle();
        expect(find.text('全部'), findsOneWidget);
        expect(find.text('CJK'), findsNothing);

        // Focus A-Z 'A' chip and press ArrowDown -> MUST focus grid index 0 ('Alpha Show').
        await tester.tap(find.text('A'));
        await tester.pumpAndSettle();
        expect(find.text('Alpha Show'), findsWidgets);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(find.textContaining('1 / 1'), findsOneWidget);

        // Clear bucket back to ALL, then enter /Anime/show-0.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Anime');

        await container
            .read(browserProvider.notifier)
            .navigateTo('/Anime/show-0');
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Anime/show-0');

        // Rapid double Escape within <180ms MUST only pop 1 level (/Anime), not 2 (/).
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Anime');

        // Pairing QR dialog opens with localized ?lang=zh URL.
        await tester.tap(find.text('扫码配对'));
        await tester.pumpAndSettle();
        expect(
          find.text('http://192.168.1.42:53210/pair?token=fake-token&lang=zh'),
          findsOneWidget,
        );
      },
    );
  });

  group('v2.3 Desktop Hub, Favorites/History, Resizable Columns, Picker & RO Gating', () {
    testWidgets(
      'DesktopShell exposes All Locations Hub, Favorites/History, frosted Split View, resizable columns, and RO selection bar',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        repo.permissionsByServer['srv-openlist'] = const AccountPermissions(
          canWrite: false,
          canRename: false,
          canMove: false,
          canCopy: false,
          canDelete: false,
          canOfflineDl: false,
          isReadOnly: true,
        );

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        await container.read(serverPermissionsProvider('srv-openlist').future);
        container
            .read(libraryProvider.notifier)
            .recordVisit(
              serverId: 'srv-openlist',
              entry: const FileEntry(
                name: 'demo.mkv',
                path: '/Movies/demo.mkv',
                isDir: false,
                size: 4096,
                modifiedAt: 1700000000,
                fileType: FileType.video,
              ),
            );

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

        // Sidebar exposes All Locations, Favorites, Recent History, and Transfer Queue.
        expect(find.text('全部位置'), findsWidgets);
        expect(find.text('收藏夹'), findsOneWidget);
        expect(find.text('最近访问'), findsOneWidget);
        expect(find.text('传输队列'), findsOneWidget);

        // Select a file on Read-Only site -> bottom selection bar hides Cut/Move/Rename/Delete
        // while preserving Copy, Copy to…, and Download!
        await tester.tap(find.text('readme.txt'));
        await tester.pumpAndSettle();
        expect(find.text('复制'), findsOneWidget);
        expect(find.text('复制到…'), findsOneWidget);
        expect(find.text('剪切'), findsNothing);
        expect(find.text('移动到…'), findsNothing);
        expect(find.text('删除'), findsNothing);
        expect(find.text('重命名 (F2)'), findsNothing);

        // Open All Locations Hub via sidebar -> shows Cloud Sites & Local Drives cards.
        await tester.tap(find.text('全部位置').first);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopAllLocationsHubView), findsOneWidget);

        // Open Recent History via sidebar -> shows demo.mkv.
        await tester.tap(find.text('最近访问'));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopLibraryView), findsOneWidget);
        expect(find.text('demo.mkv'), findsOneWidget);

        // Return to Files via clicking Living Room NAS in sidebar.
        await tester.tap(find.text('Living Room NAS').first);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopSortHeader), findsOneWidget);

        // Toggle Split View -> uses OrbisStorageSelector, zero raw DropdownButton.
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopSecondaryPane), findsOneWidget);
        expect(find.byType(OrbisStorageSelector), findsOneWidget);
        expect(find.byType(DropdownButton<String>), findsNothing);
      },
    );

    testWidgets(
      'Scrollable 2-pane Destination Picker renders 15+ sites without clipping or overflow',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        for (var i = 1; i <= 15; i++) {
          await repo.upsertServer(
            ServerConfig(
              id: 'srv-extra-$i',
              name: 'Cloud Node $i',
              serverType: i.isEven ? ServerType.openList : ServerType.webDav,
              baseUrl: 'https://node$i.example.com',
              username: 'u',
              password: 'p',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 1700000000000,
              updatedAt: 1700000000000,
            ),
          );
        }

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Consumer(
                builder: (ctx, ref, _) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => showOrbisDestinationPickerDialog(
                        context: ctx,
                        ref: ref,
                        currentServerId: 'srv-openlist',
                        currentPath: '/',
                        isMove: false,
                      ),
                      child: const Text('OPEN_MANY'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('OPEN_MANY'));
        await tester.pumpAndSettle();

        expect(find.byType(OrbisFrostedDialog), findsOneWidget);
        expect(find.text('Cloud Node 1'), findsOneWidget);
        // Scroll the left source rail down to verify site #15 is reachable.
        await tester.drag(find.byType(ListView).first, const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(find.text('Cloud Node 15'), findsOneWidget);
      },
    );
  });

  group('v2.3 Mobile Dropdown, Library & Transfers Polish', () {
    testWidgets(
      'MobileShell top-left pill opens true frosted dropdown and Transfers tab avoids duplicate header',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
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

        // MobileShell now launches on Files Home by default -> tap site to enter browser.
        await tester.tap(find.text('Living Room NAS'));
        await tester.pumpAndSettle();

        // Tap top-left OrbisStorageSelector pill -> opens anchored frosted dropdown!
        await tester.tap(find.byType(OrbisStorageSelector));
        await tester.pumpAndSettle();
        expect(find.text('云端站点'), findsOneWidget);
        expect(find.text('本机存储'), findsOneWidget);
        expect(find.text('添加站点'), findsOneWidget);
        expect(find.text('管理站点…'), findsNothing);

        // Select Local Storage right from the dropdown.
        await tester.tap(find.text('本机存储'));
        await tester.pumpAndSettle();
        expect(container.read(activeServerIdProvider), kLocalServerId);

        // Switch to Transfers tab -> AppBar shows '传输队列' and panel header is hidden (zero duplicate headers).
        await tester.tap(find.text('传输'));
        await tester.pumpAndSettle();
        expect(find.text('传输队列'), findsOneWidget);
        expect(find.text('传输'), findsOneWidget);
      },
    );
  });

  group(
    'v2.3 Player Adaptive HUD, Custom Seek Step, Vertical Swipes & Settings',
    () {
      testWidgets(
        'Mobile Player renders center transport [-15s/+15s], handles left/right vertical swipes & More sheet',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final repo = FakeCoreRepository();
          addTearDown(repo.dispose);
          final backend = _TestPlayerBackend();
          final storage = MemorySettingsStorage();
          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('zh')),
              ),
              settingsStorageProvider.overrideWithValue(storage),
              playerBackendFactoryProvider.overrideWithValue(() => backend),
            ],
          );
          addTearDown(container.dispose);
          container
              .read(activeServerIdProvider.notifier)
              .select('srv-openlist');
          container.read(appSettingsProvider.notifier).setPlayerSeekSeconds(15);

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

          // Compact mobile viewport renders centered transport overlay with custom ±15s step.
          expect(find.byType(PlayerCenterTransportOverlay), findsOneWidget);
          expect(find.text('-15s'), findsOneWidget);
          expect(find.text('+15s'), findsOneWidget);

          // Tap +15s -> triggers debounced seek preview & commits +15s seek.
          await tester.tap(find.text('+15s'));
          await tester.pump(const Duration(milliseconds: 550));
          expect(backend.lastSeek, const Duration(seconds: 135));

          // Vertical drag on left side -> shows Brightness HUD pill.
          final leftGesture = await tester.startGesture(const Offset(80, 420));
          await leftGesture.moveBy(const Offset(0, -30));
          await tester.pump();
          await leftGesture.moveBy(const Offset(0, -100));
          await tester.pump();
          expect(find.byType(PlayerGestureHudPill), findsOneWidget);
          expect(find.textContaining('亮度'), findsOneWidget);
          await leftGesture.up();
          await tester.pump(const Duration(milliseconds: 800));

          // Vertical drag on right side -> adjusts volume & shows Volume HUD pill.
          final rightGesture = await tester.startGesture(
            const Offset(310, 420),
          );
          await rightGesture.moveBy(const Offset(0, -30));
          await tester.pump();
          await rightGesture.moveBy(const Offset(0, -100));
          await tester.pump();
          expect(find.textContaining('音量'), findsOneWidget);
          expect(backend.lastVolume, greaterThan(60));
          await rightGesture.up();
          await tester.pump(const Duration(milliseconds: 800));

          // Open More sheet -> shows seek step presets & fit mode.
          await tester.tap(find.text('更多'));
          await tester.pumpAndSettle();
          expect(find.text('播放选项'), findsOneWidget);
          expect(find.text('30s'), findsOneWidget);
          await tester.tap(find.text('30s'));
          await tester.pumpAndSettle();
          expect(container.read(appSettingsProvider).playerSeekSeconds, 30);
        },
      );

      testWidgets(
        'Settings views expose seek step, mobile player gestures, TV media-only toggle, and grouped shortcuts',
        (tester) async {
          final container = ProviderContainer(
            overrides: [
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('zh')),
              ),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
            ],
          );
          addTearDown(container.dispose);

          // 1. Mobile Settings -> Player Gestures card
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Scaffold(
                  body: MobileSettingsView(
                    capabilities: PlatformCapabilities.resolve(
                      formFactor: AppFormFactor.mobile,
                      platform: TargetPlatform.android,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('播放器手势'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('播放器手势'), findsOneWidget);
          expect(find.text('左侧上下滑动'), findsOneWidget);
          expect(find.text('右侧上下滑动'), findsOneWidget);

          // 2. Desktop Settings -> uses OrbisSegmentedPill & shows 18+14 grouped shortcuts
          tester.view.physicalSize = const Size(1280, 860);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Scaffold(
                  body: DesktopSettingsView(
                    capabilities: PlatformCapabilities.resolve(
                      formFactor: AppFormFactor.desktop,
                      platform: TargetPlatform.linux,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(OrbisSegmentedPill<ThemeMode>), findsOneWidget);
          expect(find.textContaining('文件管理 18 项 · 播放器 14 项'), findsOneWidget);

          // 3. TV Settings -> seek step & media-only toggle
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.dark(),
                home: const Scaffold(body: TvSettingsView()),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('快进 / 快退步进秒数'), findsOneWidget);
          await tester.tap(find.text('浏览与外观'));
          await tester.pumpAndSettle();
          expect(find.textContaining('仅显示媒体文件'), findsOneWidget);
        },
      );
    },
  );

  group('v2.3.0 Post-Audit Fixes: Nav History, Deep Paths, Folder Favorites & Cache Manager', () {
    testWidgets(
      'Desktop typed history restores section + server + path on Mouse Back without cross-site leaks and isolates non-file toolbar',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        repo.setDirectoryEntries('/home/demo', const <FileEntry>[
          FileEntry(
            name: 'local.txt',
            path: '/home/demo/local.txt',
            isDir: false,
            size: 128,
            modifiedAt: 1700000000,
            fileType: FileType.text,
          ),
        ]);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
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

        // 1. Navigate to /Movies on OpenList, then switch to Favorites section.
        await container.read(browserProvider.notifier).navigateTo('/Movies');
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.upload_file_outlined), findsOneWidget);

        await tester.tap(find.text('收藏夹'));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopLibraryView), findsOneWidget);
        // File-only toolbar actions MUST be hidden while on Favorites!
        expect(find.byIcon(Icons.upload_file_outlined), findsNothing);
        expect(find.byIcon(Icons.create_new_folder_outlined), findsNothing);
        expect(find.textContaining('共 0 项收藏'), findsOneWidget);

        // 2. Press Mouse Back side button -> returns straight to /Movies on OpenList!
        await tester.tapAt(const Offset(700, 400), buttons: kBackMouseButton);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopLibraryView), findsNothing);
        expect(container.read(browserProvider).path, '/Movies');
        expect(container.read(activeServerIdProvider), 'srv-openlist');
        expect(find.byIcon(Icons.upload_file_outlined), findsOneWidget);

        // 3. Switch to Local Home (/home/demo), then switch back to OpenList (/),
        // then Mouse Back -> restores kLocalServerId + /home/demo (never leaks /home/demo to OpenList!).
        await tester.tap(find.text('主目录'));
        await tester.pumpAndSettle();
        expect(container.read(activeServerIdProvider), kLocalServerId);
        expect(container.read(browserProvider).path, '/home/demo');

        await tester.tap(find.text('Living Room NAS'));
        await tester.pumpAndSettle();
        expect(container.read(activeServerIdProvider), 'srv-openlist');
        expect(container.read(browserProvider).path, '/');

        await tester.tapAt(const Offset(700, 400), buttons: kBackMouseButton);
        await tester.pumpAndSettle();
        expect(container.read(activeServerIdProvider), kLocalServerId);
        expect(container.read(browserProvider).path, '/home/demo');

        // 4. Desktop address-bar star button favorites the current folder.
        await tester.tap(find.byIcon(Icons.star_border_rounded));
        await tester.pumpAndSettle();
        expect(
          container
              .read(libraryProvider)
              .isFavorite(kLocalServerId, '/home/demo'),
          isTrue,
        );
      },
    );

    testWidgets(
      'Deep BreadcrumbBar auto-scrolls to current folder, pans on wheel, and TV path uses middle ellipsis',
      (tester) async {
        expect(
          formatMiddleEllipsisPath(
            '/动画/超长番剧分类目录/2026春季新番/Season 02',
            maxChars: 24,
          ),
          '/动画/…/Season 02',
        );

        var favToggled = false;
        const deepPath =
            '/Library/2026/Anime/LongSeriesName/SubfolderA/SubfolderB/Season_02_Final';
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SizedBox(
                width: 240,
                child: BreadcrumbBar(
                  path: deepPath,
                  rootLabel: 'NAS',
                  onNavigate: (_) {},
                  isFavorite: false,
                  onToggleFavorite: () => favToggled = true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollView = tester.widget<SingleChildScrollView>(
          find.byType(SingleChildScrollView),
        );
        expect(scrollView.controller!.offset, greaterThan(0));

        // Wheel scroll left (negative dy) shifts horizontal offset backward.
        final before = scrollView.controller!.offset;
        final center = tester.getCenter(find.byType(SingleChildScrollView));
        tester.binding.handlePointerEvent(
          PointerScrollEvent(
            position: center,
            scrollDelta: const Offset(0, -120),
          ),
        );
        await tester.pump();
        expect(scrollView.controller!.offset, lessThan(before));

        await tester.tap(find.byIcon(Icons.star_border_rounded));
        expect(favToggled, isTrue);
      },
    );

    testWidgets(
      'Granular Cache Manager updates description and selectively clears Rust dir & archive caches',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            cacheDirectoryOpsProvider.overrideWithValue(
              const MemoryCacheDirectoryOps(),
            ),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: const Scaffold(body: TempCacheDirSettingsTile()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('应用缓存目录'), findsOneWidget);
        expect(find.textContaining('剪贴板'), findsNothing);

        await tester.tap(find.text('清理缓存'));
        await tester.pumpAndSettle();
        expect(find.text('分类清理应用缓存'), findsOneWidget);
        expect(find.text('外部打开与预览暂存文件'), findsOneWidget);
        expect(find.text('目录列表缓存'), findsOneWidget);
        expect(find.text('图片与封面缩略图缓存'), findsOneWidget);
        expect(find.text('压缩包与预读索引缓存'), findsOneWidget);

        await tester.tap(find.text('清理所选'));
        await tester.pumpAndSettle();
        expect(repo.clearDirCacheCalls, 1);
        expect(repo.clearArchiveCacheCalls, 1);
      },
    );
  });
}
