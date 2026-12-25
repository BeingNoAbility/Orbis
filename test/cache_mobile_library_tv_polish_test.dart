import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/app.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_library_tab.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/browser/widgets/openlist_2fa_dialog.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/settings/settings_shared.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

FileEntry _dir(String path) => FileEntry(
  name: path.split('/').last,
  path: path,
  isDir: true,
  size: 0,
  modifiedAt: 1714649000,
  fileType: FileType.directory,
);

FileEntry _video(String path) => FileEntry(
  name: path.split('/').last,
  path: path,
  isDir: false,
  size: 4096,
  modifiedAt: 1714649500,
  fileType: FileType.video,
);

/// Fake repository that optionally gates a specific path behind a Completer so
/// tests can inspect TV focus mid-load (`state.isLoading == true`).
class _GatedLargeDirRepo extends FakeCoreRepository {
  _GatedLargeDirRepo({super.tree});

  String? gatedPath;
  Completer<void>? gate;

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) async {
    if (gatedPath != null && path == gatedPath && gate != null) {
      await gate!.future;
    }
    return super.listDirectory(
      serverId: serverId,
      path: path,
      page: page,
      perPage: perPage,
      refresh: refresh,
      password: password,
    );
  }
}

void main() {
  group('Systemic Cache Invalidation (Artwork + Staging)', () {
    testWidgets(
      'EntryArtwork re-resolves newly added folder cover immediately after browser refresh without manual cache clear',
      (tester) async {
        clearFolderCoverCache();
        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('/Movies')],
            '/Movies': <FileEntry>[_dir('/Movies/Dune')],
            '/Movies/Dune': <FileEntry>[_video('/Movies/Dune/Dune.mkv')],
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
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        await container.read(browserProvider.notifier).navigateTo('/Movies');

        final duneFolder = _dir('/Movies/Dune');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Scaffold(
                body: SizedBox(
                  width: 140,
                  height: 200,
                  child: EntryArtwork(entry: duneFolder),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initial probe saw no cover and cached the negative miss.
        expect(repo.resolveFolderCoverCalls, 1);
        expect(find.byType(Image), findsNothing);

        // User adds `folder.jpg` into `/Movies/Dune`, then refreshes `/Movies`.
        repo.setDirectoryEntries('/Movies/Dune', <FileEntry>[
          _video('/Movies/Dune/Dune.mkv'),
          const FileEntry(
            name: 'folder.jpg',
            path: '/Movies/Dune/folder.jpg',
            isDir: false,
            size: 2048,
            modifiedAt: 1714650000,
            fileType: FileType.image,
            thumbUrl: 'https://example.invalid/dune-folder.jpg',
          ),
        ]);

        await container.read(browserProvider.notifier).refresh();
        await tester.pumpAndSettle();

        // Refresh invalidated artwork cache for `/Movies` subtree -> mounted
        // EntryArtwork automatically re-probed and picked up the new cover!
        expect(repo.resolveFolderCoverCalls, 2);
        expect(find.byType(Image), findsOneWidget);
      },
    );

    test('NativeFileBridge.isStagedFileFresh detects remote modifiedAt updates even when byte size is unchanged', () async {
      final tmpDir = Directory.systemTemp.createTempSync('orbis_stage_test_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));

      final file = File('${tmpDir.path}/sub.srt')
        ..writeAsStringSync('0123456789');
      final oldStamp = DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000);
      file.setLastModifiedSync(oldStamp);

      const sameEntry = FileEntry(
        name: 'sub.srt',
        path: '/Movies/sub.srt',
        isDir: false,
        size: 10,
        modifiedAt: 1700000000,
        fileType: FileType.text,
      );
      const updatedSameSizeEntry = FileEntry(
        name: 'sub.srt',
        path: '/Movies/sub.srt',
        isDir: false,
        size: 10,
        modifiedAt: 1700003600,
        fileType: FileType.text,
      );

      expect(await NativeFileBridge.isStagedFileFresh(file, sameEntry), isTrue);
      expect(
        await NativeFileBridge.isStagedFileFresh(file, updatedSameSizeEntry),
        isFalse,
      );
    });
  });

  group('Mobile Library Horizontal Swipe', () {
    testWidgets(
      'MobileLibraryTab switches between Favorites and Recent History via horizontal swipe and keeps pill synced',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository(
          servers: const <ServerConfig>[
            ServerConfig(
              id: 'srv-openlist',
              name: 'Living Room NAS',
              serverType: ServerType.openList,
              baseUrl: 'https://nas.example.com',
              username: 'admin',
              password: '',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 1,
              updatedAt: 1,
            ),
            ServerConfig(
              id: 'srv-webdav',
              name: 'Backup WebDAV',
              serverType: ServerType.webDav,
              baseUrl: 'https://dav.example.com',
              username: 'reader',
              password: '',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 2,
              updatedAt: 2,
            ),
          ],
        );
        addTearDown(repo.dispose);
        final storage = MemoryLibraryStorage();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            cacheDirectoryOpsProvider.overrideWithValue(
              const MemoryCacheDirectoryOps(),
            ),
            libraryStorageProvider.overrideWithValue(storage),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: 'srv-openlist', entry: _dir('/Movies'));
        container
            .read(libraryProvider.notifier)
            .recordVisit(
              serverId: 'srv-openlist',
              entry: _video('/Movies/BladeRunner.mkv'),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: MobileLibraryTab(
                  strings: l10nForLocale(const Locale('zh')),
                  onJumpToFilesTab: () {},
                  onOpenEntry: (_, _) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Starts on Favorites page.
        expect(find.text('Movies'), findsOneWidget);
        expect(find.text('BladeRunner.mkv'), findsNothing);

        // Swipe left across PageView -> smoothly switches to Recent History!
        await tester.fling(find.byType(PageView), const Offset(-320, 0), 900);
        await tester.pumpAndSettle();
        expect(find.text('BladeRunner.mkv'), findsOneWidget);

        // Swipe right -> returns to Favorites!
        await tester.fling(find.byType(PageView), const Offset(320, 0), 900);
        await tester.pumpAndSettle();
        expect(find.text('Movies'), findsOneWidget);
      },
    );
  });

  group('Android TV Polish (Rapid D-pad, Site Manager Autofocus/Edit/Delete & Favorites)', () {
    testWidgets(
      'TvShell preserves deterministic focus across 25+ held KeyRepeatEvent ArrowDown presses and pagination',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // 150 items -> triggers pagination (`perPage = 100`, page 2 = 50 items).
        final bigList = List<FileEntry>.generate(
          150,
          (i) => _video('/Movie_${(i + 1).toString().padLeft(3, '0')}.mkv'),
        );
        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{'/': bigList},
        );
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            cacheDirectoryOpsProvider.overrideWithValue(
              const MemoryCacheDirectoryOps(),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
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

        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');

        // Hold ArrowDown: 1 KeyDown + 30 rapid KeyRepeat events across pagination!
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 30));
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          startsWith('tv-card-'),
        );

        for (var i = 0; i < 30; i++) {
          await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump(const Duration(milliseconds: 40));
          final label = FocusManager.instance.primaryFocus?.debugLabel;
          expect(
            label,
            isNotNull,
            reason: 'Focus must NEVER drop to null on repeat #$i',
          );
          expect(
            label,
            startsWith('tv-card-'),
            reason: 'Focus must stay anchored inside the grid on repeat #$i',
          );
        }
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();

        // Pagination triggered and loaded all 150 items while focus stayed locked in grid.
        expect(container.read(browserProvider).entries.length, 150);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          startsWith('tv-card-'),
        );
      },
    );

    testWidgets(
      'TvShell Site Manager immediately autofocuses active site on first open and supports Edit & Delete',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository(
          servers: const <ServerConfig>[
            ServerConfig(
              id: 'srv-openlist',
              name: 'Living Room NAS',
              serverType: ServerType.openList,
              baseUrl: 'https://nas.example.com',
              username: 'admin',
              password: '',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 1,
              updatedAt: 1,
            ),
            ServerConfig(
              id: 'srv-webdav',
              name: 'Backup WebDAV',
              serverType: ServerType.webDav,
              baseUrl: 'https://dav.example.com',
              username: 'reader',
              password: '',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 2,
              updatedAt: 2,
            ),
          ],
        );
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            cacheDirectoryOpsProvider.overrideWithValue(
              const MemoryCacheDirectoryOps(),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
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

        // Tap top-left site selector pill -> dialog MUST autofocus active site row immediately!
        await tester.tap(find.text('Living Room NAS'));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-site-select-0',
        );

        // Press Right -> lands on Edit button -> Select opens ServerFormDialog!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-site-edit-0',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(ServerFormDialog), findsOneWidget);

        // Close Edit dialog via Cancel -> focus returns to Site Manager.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.byType(ServerFormDialog), findsNothing);

        // Move Right to Delete button -> Select opens confirmation with Cancel autofocused!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-site-delete-0',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-delete-cancel',
        );

        // Move Right to Delete confirm -> Select removes the site cleanly!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-delete-confirm',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();

        final remaining = container.read(serverListProvider).value!;
        expect(remaining.any((s) => s.id == 'srv-openlist'), isFalse);
        expect(remaining.length, 1);
      },
    );

    testWidgets(
      'TvShell supports Favorites via card long-press/Menu, Home shelf, and header Favorites dialog',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = FakeCoreRepository(
          servers: const <ServerConfig>[
            ServerConfig(
              id: 'srv-openlist',
              name: 'Living Room NAS',
              serverType: ServerType.openList,
              baseUrl: 'https://nas.example.com',
              username: 'admin',
              password: '',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 1,
              updatedAt: 1,
            ),
            ServerConfig(
              id: 'srv-webdav',
              name: 'Backup WebDAV',
              serverType: ServerType.webDav,
              baseUrl: 'https://dav.example.com',
              username: 'reader',
              password: '',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 2,
              updatedAt: 2,
            ),
          ],
        );
        addTearDown(repo.dispose);
        final storage = MemoryLibraryStorage();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            cacheDirectoryOpsProvider.overrideWithValue(
              const MemoryCacheDirectoryOps(),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(storage),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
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

        // Card 0 ("Movies") is focused initially. Long-press OK (520ms) -> opens Card Action dialog!
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
        await tester.pump(const Duration(milliseconds: 520));
        await tester.pumpAndSettle();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();

        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-card-act-fav',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();

        // Movies is now favorited -> Library updated, Home shelf appears, header shows count!
        expect(
          container.read(libraryProvider).isFavorite('srv-openlist', '/Movies'),
          isTrue,
        );
        expect(find.byTooltip('我的收藏'), findsOneWidget);

        // Tap header Favorites pill -> dialog autofocuses inside and opens Movies on click!
        await tester.tap(find.byTooltip('我的收藏'));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-fav-pin-focused',
        );

        // Move down to the saved favorite row and open it -> navigates directly into `/Movies`!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-fav-open-0');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');
      },
    );

    testWidgets(
      'TvShell never bounces focus to Search during large-directory load and always opens forward on index 0',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final largeAnimeEntries = List<FileEntry>.generate(
          80,
          (i) => _dir('/Anime/Show_${i.toString().padLeft(3, '0')}'),
        );
        final repo = _GatedLargeDirRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('/Anime'), _dir('/Movies')],
            '/Anime': largeAnimeEntries,
            '/Anime/Show_010': <FileEntry>[_video('/Anime/Show_010/ep01.mkv')],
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
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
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

        // Prime FocusScope history with the Search pill (the exact real-world
        // condition that previously caused Flutter focus-detach rescue to jump
        // straight onto `tv-hdr-search` whenever GridView unmounted during load).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        for (var i = 0; i < 3; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
        }
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-hdr-search');

        // Move back down to card 0 (`/Anime`) and open it while gated in `isLoading`.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');

        repo.gatedPath = '/Anime';
        repo.gate = Completer<void>();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Mid-load: focus MUST stay parked on silent `tv-loading-anchor`, NEVER Search!
        expect(container.read(browserProvider).isLoading, isTrue);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-loading-anchor',
        );
        // Stray D-pad press during load must not escape to header pills either.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-loading-anchor',
        );

        // Complete the large directory load -> lands cleanly on index 0!
        repo.gate!.complete();
        repo.gate = null;
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Anime');
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');
        expect(find.text('1 / 80'), findsOneWidget);

        // Navigate down to `Show_010` (index 10 = 2 rows down + 2 right on 4-col 960dp grid),
        // enter it, then BACK to `/Anime` (restores index 10), then BACK to `/`.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        final rememberedLabel = FocusManager.instance.primaryFocus?.debugLabel;
        expect(rememberedLabel, isNot('tv-card-0'));
        expect(rememberedLabel, startsWith('tv-card-'));

        // Back out of `/Anime` to `/` (clears `/Anime`'s child memory).
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');

        // Re-open `/Anime` forward again with gated load:
        // 1) Mid-load stays on `tv-loading-anchor` (never jumps to Search).
        // 2) Post-load opens FIXED on `tv-card-0` (`1 / 80`), NOT the old index!
        repo.gate = Completer<void>();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-loading-anchor',
        );

        repo.gate!.complete();
        repo.gate = null;
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Anime');
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');
        expect(find.text('1 / 80'), findsOneWidget);
      },
    );

    testWidgets(
      'TV ServerFormDialog forces dark cinema contrast under Light ThemeMode and uses two-stage D-pad focus/edit',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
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
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        // Deliberately mount under Light theme (matching default Android TV
        // ThemeMode.system) to ensure ServerFormDialog enforces dark contrast!
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: TvShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Site Manager -> move Right to Edit -> open ServerFormDialog.
        await tester.tap(find.text('Living Room NAS'));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();

        expect(find.byType(ServerFormDialog), findsOneWidget);
        // Must enforce Brightness.dark inside the dialog even under Light app theme.
        final dialogTheme = Theme.of(tester.element(find.text('编辑站点')));
        expect(dialogTheme.brightness, Brightness.dark);
        expect(find.textContaining('方向键切换'), findsOneWidget);

        // Stage 1 (Browse): autofocus lands on Name field WITHOUT opening TextField/IME.
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-name');
        expect(find.byType(TextField), findsNothing);
        expect(find.text('按确认键编辑'), findsOneWidget);

        // D-pad Down moves smoothly across Protocol, URL, Username, Password without trapping!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-form-proto-openlist',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-url');
        expect(find.byType(TextField), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-user');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-pass');

        // Arrow back up to Name field -> press OK to enter Stage 2 (Editing)!
        for (var i = 0; i < 4; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pumpAndSettle();
        }
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-name');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();

        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('按返回键完成'), findsOneWidget);

        // Edit display name inside TextField.
        await tester.enterText(find.byType(TextField), '客厅影院 NAS');
        await tester.pump();

        // Simulate Android TV single physical BACK double-delivery:
        // 1) First, Escape + immediate trailing Navigator.maybePop() within
        //    300ms MUST only exit edit mode back to `tv-form-name` WITHOUT
        //    closing ServerFormDialog.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        final navState = tester.state<NavigatorState>(find.byType(Navigator));
        await navState.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(ServerFormDialog), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-name');
        expect(find.text('客厅影院 NAS'), findsOneWidget);

        // 2) Re-enter edit mode and simulate two back-to-back PopScope
        //    maybePop() deliveries within 40ms -> still exits edit mode ONLY!
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        await navState.maybePop();
        await tester.pump(const Duration(milliseconds: 40));
        await navState.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(ServerFormDialog), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-name');

        // Arrow down to the bottom action bar, move right to Save, and persist!
        for (var i = 0; i < 7; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-form-cancel',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-test');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-save');

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(ServerFormDialog), findsNothing);
        final updated = await repo.listServers();
        expect(updated.first.name, '客厅影院 NAS');
      },
    );

    testWidgets(
      'All TV modals (OrbisApp root dark, Search, QR Pairing, English Site Manager, Folder Password & 2FA) enforce dark theme, zero overflow & two-stage D-pad without double-back',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        // 1. OrbisApp on TV must force Brightness.dark even when saved ThemeMode is light.
        final appContainer = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                themeMode: ThemeMode.light,
                languagePreference: AppLanguagePreference.en,
                onboardingCompleted: true,
              ),
            ),
          ],
        );
        addTearDown(appContainer.dispose);
        await appContainer.read(serverListProvider.future);
        appContainer
            .read(activeServerIdProvider.notifier)
            .select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: appContainer,
            child: const OrbisApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          Theme.of(tester.element(find.byType(TvShell))).brightness,
          Brightness.dark,
        );

        // 2. English TV Site Manager at 960x540dp renders with zero overflow & autofocuses site row.
        await tester.tap(find.text('Living Room NAS'));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-site-select-0',
        );
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();

        // 3. TV QR Pairing dialog autofocuses Close and restores focus on close.
        await tester.tap(find.text('Scan to pair'));
        await tester.pumpAndSettle();
        expect(find.byType(TvQrPairingDialog), findsOneWidget);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-qr-close');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(TvQrPairingDialog), findsNothing);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-hdr-pair');

        // 4. TV Search dialog uses two-stage TvEditableField + double-back protection.
        await tester.tap(find.byTooltip('Search'));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-search-input',
        );
        expect(find.byType(TextField), findsNothing);
        // Move Down without entering edit -> lands on Submit, Left -> Cancel.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-search-submit',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-search-cancel',
        );
        // Arrow up -> OK enters edit -> type 'demo' -> double maybePop exits edit ONLY!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'demo');
        await tester.pump();
        final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
        await nav.maybePop();
        await tester.pump(const Duration(milliseconds: 40));
        await nav.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-search-input',
        );
        // Arrow down -> Select submits search and focuses result card 0.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(appContainer.read(browserProvider).isSearching, isTrue);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');

        // 5. TV FolderPasswordDialog under Light MaterialApp uses dark two-stage edit & double-back guard.
        String? unlockedPwd;
        final ctx = tester.element(find.byType(TvShell));
        unawaited(
          FolderPasswordDialog.show(
            ctx,
            path: '/Private',
            strings: l10nForLocale(const Locale('zh')),
          ).then((v) => unlockedPwd = v),
        );
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-folder-pwd-input',
        );
        expect(find.byType(TextField), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 's3cr3t');
        await tester.pump();
        await nav.maybePop();
        await tester.pump(const Duration(milliseconds: 40));
        await nav.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(FolderPasswordDialog), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-folder-pwd-unlock',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(unlockedPwd, 's3cr3t');

        // 6. TV OpenList2faDialog uses two-stage TvEditableField + double-back guard.
        bool? twoFaResult;
        unawaited(
          OpenList2faDialog.show(
            ctx,
            serverId: 'srv-openlist',
            siteName: 'Living Room NAS',
          ).then((v) => twoFaResult = v),
        );
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-2fa-code');
        expect(find.byType(TextField), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        await nav.maybePop();
        await tester.pump(const Duration(milliseconds: 40));
        await nav.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(OpenList2faDialog), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        // Move down -> left -> Cancel closes cleanly.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-2fa-verify');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-2fa-cancel');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(twoFaResult, isFalse);
      },
    );

    testWidgets(
      'Real-TV regressions: IME collapse exits edit, empty-dir header Down, ImagePreview D-pad flip, TV Cache Manager & Config Sync',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(960, 540);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.view.resetViewInsets();
        });

        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('/EmptyDir'), _dir('/Gallery')],
            '/EmptyDir': const <FileEntry>[],
            '/Gallery': <FileEntry>[
              const FileEntry(
                name: '01_red.png',
                path: '/Gallery/01_red.png',
                isDir: false,
                size: 1200,
                modifiedAt: 1714649500,
                fileType: FileType.image,
              ),
              const FileEntry(
                name: '02_green.png',
                path: '/Gallery/02_green.png',
                isDir: false,
                size: 1200,
                modifiedAt: 1714649500,
                fileType: FileType.image,
              ),
            ],
          },
        );
        final settingsStorage = MemorySettingsStorage();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            cacheDirectoryOpsProvider.overrideWithValue(
              const MemoryCacheDirectoryOps(),
            ),
            settingsStorageProvider.overrideWithValue(settingsStorage),
            nativeAndroidTvProvider.overrideWithValue(true),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container
            .read(appSettingsProvider.notifier)
            .setLanguagePreference(AppLanguagePreference.en);
        await container.read(browserProvider.notifier).load(path: '/EmptyDir');

        // 1. Empty directory: Up from empty CTA -> Header, Down returns to tv-empty-action.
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
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-empty-action',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-hdr-site');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-empty-action',
        );

        // 2. TvEditableField auto-exits editing when soft keyboard viewInsets collapses >0 -> 0.
        final shellCtx = tester.element(find.byType(TvShell));
        unawaited(ServerFormDialog.show(shellCtx));
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-name');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        // Simulate Android TV IME opening, then dismissing via hardware BACK consumed by IME.
        tester.view.viewInsets = const FakeViewPadding(bottom: 220);
        tester.binding.handleMetricsChanged();
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding.zero;
        tester.binding.handleMetricsChanged();
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-form-name');
        // Dialog stayed open; one normal Down moves freely to OpenList protocol pill.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-form-proto-openlist',
        );
        await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
        await tester.pumpAndSettle();

        // 3. TV Granular Cache Manager renders dark 10-foot dialog, autofocuses row 0 & traverses to footer.
        late WidgetRef capturedRef;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Consumer(
                builder: (ctx, ref, _) {
                  capturedRef = ref;
                  return const Scaffold(body: SizedBox.shrink());
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final hostCtx = tester.element(find.byType(Scaffold));
        unawaited(showGranularCacheManagerDialog(hostCtx, capturedRef));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-cache-row-0',
        );
        // Down x4 reaches footer action button with zero overflow at 960x540 English.
        for (var i = 0; i < 4; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-cache-clear-sel',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-cache-cancel',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();

        // 4. TV Config Sync dialog autofocuses Export tab, switches to Import 2-stage TvEditableField.
        unawaited(showConfigSyncDialog(hostCtx));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-sync-tab-exp',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-sync-imp-field',
        );
        expect(find.byType(TextField), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);
        final syncNav = tester.state<NavigatorState>(find.byType(Navigator));
        await syncNav.maybePop();
        await tester.pump(const Duration(milliseconds: 40));
        await syncNav.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(ConfigSyncDialog), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        // Navigate Down -> Down -> Right x2 to Close button and dismiss cleanly.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-sync-close');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(ConfigSyncDialog), findsNothing);

        // 5. ImagePreviewPage on TV flips photos directly on D-pad ArrowRight / ArrowLeft
        //    even when Android TV sets transition_animation_scale = 0 (disableAnimations: true).
        await container.read(browserProvider.notifier).load(path: '/Gallery');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MediaQuery(
              data: const MediaQueryData(
                size: Size(960, 540),
                disableAnimations: true,
              ),
              child: MaterialApp(
                theme: AppTheme.dark(),
                home: const ImagePreviewPage(
                  remotePath: '/Gallery/01_red.png',
                  displayName: '01_red.png',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('1 / 2'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(find.text('2 / 2'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(find.text('1 / 2'), findsOneWidget);
      },
    );
  });

  group(
    'Mobile 6-Page Smooth Swipe, Decoupled Transfers & TV Player Auto-Hide',
    () {
      testWidgets(
        'MobileShell smoothly swipes across Files -> Favorites -> Recent -> Local Transfers -> Cloud Offline -> Settings and back',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final repo = _MultiSiteOfflineRepo(
            servers: const <ServerConfig>[
              ServerConfig(
                id: 'srv-alpha',
                name: 'NAS Alpha',
                serverType: ServerType.openList,
                baseUrl: 'https://alpha.example.com',
                username: 'admin',
                password: '',
                rootPath: '/',
                allowInsecureTls: false,
                maxConcurrency: 4,
                createdAt: 1,
                updatedAt: 1,
              ),
            ],
            offlineTasksByServer: const <String, List<OfflineDownloadTask>>{
              'srv-alpha': <OfflineDownloadTask>[
                OfflineDownloadTask(
                  id: 'off-1',
                  name: 'CloudJob.iso',
                  state: 2,
                  status: 'succeeded',
                  progress: 100.0,
                  error: '',
                  totalBytes: 4096,
                  creator: 'admin',
                ),
              ],
            },
          );
          addTearDown(repo.dispose);
          repo.seedTransfers(const <TransferTask>[
            TransferTask(
              id: 'tx-local-1',
              serverId: 'srv-alpha',
              direction: TransferDirection.download,
              remotePath: '/Movies/LocalClip.mp4',
              localPath: '/tmp/LocalClip.mp4',
              fileName: 'LocalClip.mp4',
              totalBytes: 2048,
              transferredBytes: 2048,
              status: TransferStatus.completed,
              createdAt: 1714649000,
              updatedAt: 1714649001,
            ),
          ]);

          final libraryStorage = MemoryLibraryStorage();
          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(libraryStorage),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('zh')),
              ),
            ],
          );
          addTearDown(container.dispose);
          await container.read(serverListProvider.future);
          // Active browser target is Local Storage -> Transfers must stay decoupled!
          container
              .read(activeServerIdProvider.notifier)
              .select(kLocalServerId);
          container
              .read(libraryProvider.notifier)
              .toggleFavorite(
                serverId: 'srv-alpha',
                entry: _dir('/PinnedMovies'),
              );
          container
              .read(libraryProvider.notifier)
              .recordVisit(
                serverId: 'srv-alpha',
                entry: _video('/Movies/HistoryEpisode.mkv'),
              );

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

          final pagerFinder = find.byKey(
            const ValueKey<String>('mobile-shell-pager'),
          );
          int selectedNavIndex() => tester
              .widget<NavigationBar>(find.byType(NavigationBar))
              .selectedIndex;

          // Page 0: Files Home
          expect(selectedNavIndex(), 0);
          expect(find.text('NAS Alpha'), findsOneWidget);

          // Swipe 0 -> 1: Favorites (Bottom Tab 1)
          await tester.fling(pagerFinder, const Offset(-300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 1);
          expect(find.textContaining('我的收藏'), findsOneWidget);
          expect(find.textContaining('最近打开'), findsOneWidget);
          expect(find.text('PinnedMovies'), findsOneWidget);

          // Swipe 1 -> 2: Recent History (still Bottom Tab 1, pinned pill switches)
          await tester.fling(pagerFinder, const Offset(-300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 1);
          expect(find.text('HistoryEpisode.mkv'), findsOneWidget);

          // Swipe 2 -> 3: Local Transfers (Bottom Tab 2)
          await tester.fling(pagerFinder, const Offset(-300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 2);
          expect(find.text('传输队列'), findsOneWidget);
          expect(find.textContaining('本地传输'), findsOneWidget);
          expect(find.textContaining('云端离线'), findsOneWidget);
          expect(find.text('LocalClip.mp4'), findsOneWidget);
          expect(container.read(transfersPanelTabProvider), 0);

          // Swipe 3 -> 4: Cloud Offline (still Bottom Tab 2, decoupled from Local Storage!)
          await tester.fling(pagerFinder, const Offset(-300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 2);
          expect(container.read(transfersPanelTabProvider), 1);
          expect(find.text('CloudJob.iso'), findsOneWidget);
          expect(find.byTooltip('添加云端离线下载'), findsOneWidget);

          // Swipe 4 -> 5: Settings (Bottom Tab 3)
          await tester.fling(pagerFinder, const Offset(-300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 3);
          expect(find.byType(SettingsPage), findsOneWidget);

          // Reverse swipe 5 -> 4 -> 3 -> 2 -> 1 -> 0
          await tester.fling(pagerFinder, const Offset(300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 2);
          expect(find.text('CloudJob.iso'), findsOneWidget);

          await tester.fling(pagerFinder, const Offset(300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 2);
          expect(find.text('LocalClip.mp4'), findsOneWidget);

          await tester.fling(pagerFinder, const Offset(300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 1);
          expect(find.text('HistoryEpisode.mkv'), findsOneWidget);

          await tester.fling(pagerFinder, const Offset(300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 1);
          expect(find.text('PinnedMovies'), findsOneWidget);

          await tester.fling(pagerFinder, const Offset(300, 0), 900);
          await tester.pumpAndSettle();
          expect(selectedNavIndex(), 0);
          expect(find.text('NAS Alpha'), findsOneWidget);

          // Bottom-tab switch from Library·Recent (page 2) -> Transfers·Local (page 3)
          // must cut cleanly with distinct overlay keys (never replaying a pill slide/flip).
          await tester.tap(find.text('收藏'));
          await tester.pumpAndSettle();
          await tester.tap(find.textContaining('最近打开'));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey<String>('mobile-subtab-library')),
            findsOneWidget,
          );
          await tester.tap(find.text('传输'));
          await tester.pump();
          expect(selectedNavIndex(), 2);
          expect(
            find.byKey(const ValueKey<String>('mobile-subtab-library')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey<String>('mobile-subtab-transfers')),
            findsOneWidget,
          );
          expect(find.text('LocalClip.mp4'), findsOneWidget);
        },
      );

      testWidgets(
        'Mobile Transfers decouples Cloud Offline from Local/WebDAV, switches multiple OpenList sites, and handles 0 OpenList sites',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          // Part A: 2 OpenList sites + 1 WebDAV site while browsing WebDAV/Local Storage.
          final repo = _MultiSiteOfflineRepo(
            servers: const <ServerConfig>[
              ServerConfig(
                id: 'srv-webdav',
                name: 'Backup WebDAV',
                serverType: ServerType.webDav,
                baseUrl: 'https://dav.example.com',
                username: 'reader',
                password: '',
                rootPath: '/',
                allowInsecureTls: false,
                maxConcurrency: 4,
                createdAt: 1,
                updatedAt: 1,
              ),
              ServerConfig(
                id: 'srv-alpha',
                name: 'NAS Alpha',
                serverType: ServerType.openList,
                baseUrl: 'https://alpha.example.com',
                username: 'admin',
                password: '',
                rootPath: '/',
                allowInsecureTls: false,
                maxConcurrency: 4,
                createdAt: 2,
                updatedAt: 2,
              ),
              ServerConfig(
                id: 'srv-beta',
                name: 'NAS Beta',
                serverType: ServerType.openList,
                baseUrl: 'https://beta.example.com',
                username: 'admin',
                password: '',
                rootPath: '/',
                allowInsecureTls: false,
                maxConcurrency: 4,
                createdAt: 3,
                updatedAt: 3,
              ),
            ],
            offlineTasksByServer: const <String, List<OfflineDownloadTask>>{
              'srv-alpha': <OfflineDownloadTask>[
                OfflineDownloadTask(
                  id: 'off-a',
                  name: 'AlphaMovie.mkv',
                  state: 2,
                  status: 'succeeded',
                  progress: 100.0,
                  error: '',
                  totalBytes: 1024,
                  creator: 'admin',
                ),
              ],
              'srv-beta': <OfflineDownloadTask>[
                OfflineDownloadTask(
                  id: 'off-b',
                  name: 'BetaSeries.mkv',
                  state: 2,
                  status: 'succeeded',
                  progress: 100.0,
                  error: '',
                  totalBytes: 2048,
                  creator: 'admin',
                ),
              ],
            },
          );
          addTearDown(repo.dispose);
          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('zh')),
              ),
            ],
          );
          addTearDown(container.dispose);
          await container.read(serverListProvider.future);
          // Select WebDAV site in Files tab.
          container.read(activeServerIdProvider.notifier).select('srv-webdav');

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

          await tester.tap(find.text('传输'));
          await tester.pumpAndSettle();
          expect(find.textContaining('本地传输'), findsOneWidget);
          expect(find.textContaining('云端离线'), findsOneWidget);

          // Tap Cloud Offline -> resolves NAS Alpha automatically & exposes ChoiceChips for both sites.
          await tester.tap(find.textContaining('云端离线'));
          await tester.pumpAndSettle();
          expect(find.text('NAS Alpha'), findsOneWidget);
          expect(find.text('NAS Beta'), findsOneWidget);
          expect(find.text('AlphaMovie.mkv'), findsOneWidget);
          for (final chip in tester.widgetList<ChoiceChip>(
            find.byType(ChoiceChip),
          )) {
            expect(chip.showCheckmark, isFalse);
          }

          // Tap NAS Beta chip -> switches offline queue to NAS Beta.
          await tester.tap(find.text('NAS Beta'));
          await tester.pumpAndSettle();
          expect(find.text('BetaSeries.mkv'), findsOneWidget);

          // Part B: 0 OpenList sites -> Cloud Offline segment is STILL shown with friendly CTA.
          final emptyRepo = _MultiSiteOfflineRepo(
            servers: const <ServerConfig>[],
          );
          addTearDown(emptyRepo.dispose);
          final emptyContainer = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(emptyRepo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('zh')),
              ),
            ],
          );
          addTearDown(emptyContainer.dispose);
          await emptyContainer.read(serverListProvider.future);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: emptyContainer,
              child: MaterialApp(
                theme: AppTheme.light(),
                home: MobileShell(
                  key: const ValueKey<String>('empty-mobile-shell'),
                  onOpenEntry: (_) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('传输'));
          await tester.pumpAndSettle();
          expect(find.text('本地传输'), findsOneWidget);
          expect(find.text('云端离线'), findsOneWidget);

          await tester.tap(find.text('云端离线'));
          await tester.pumpAndSettle();
          expect(find.text('暂无 OpenList 站点'), findsOneWidget);
          expect(find.text('添加站点'), findsOneWidget);
        },
      );

      testWidgets(
        'TV MediaPlayerPage auto-hides controls after 3.2s even with accessibleNavigation enabled (OEM TV AccessibilityService)',
        (tester) async {
          tester.view.physicalSize = const Size(960, 540);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final repo = FakeCoreRepository();
          addTearDown(repo.dispose);
          final backend = _TvAutoHidePlayerBackend();
          addTearDown(backend.dispose);
          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              nativeAndroidTvProvider.overrideWithValue(true),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('zh')),
              ),
              playerBackendFactoryProvider.overrideWithValue(() => backend),
            ],
          );
          addTearDown(container.dispose);
          await container.read(serverListProvider.future);
          container
              .read(activeServerIdProvider.notifier)
              .select('srv-openlist');

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MediaQuery(
                data: const MediaQueryData(
                  size: Size(960, 540),
                  accessibleNavigation: true,
                  disableAnimations: true,
                ),
                child: MaterialApp(
                  theme: AppTheme.dark(),
                  home: const MediaPlayerPage(
                    remotePath: '/Movies/demo.mkv',
                    displayName: 'demo.mkv',
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));

          AnimatedOpacity topBarOpacity() => tester.widget<AnimatedOpacity>(
            find.ancestor(
              of: find.byType(PlayerTopBar),
              matching: find.byType(AnimatedOpacity),
            ),
          );
          AnimatedOpacity bottomDockOpacity() => tester.widget<AnimatedOpacity>(
            find.ancestor(
              of: find.byType(PlayerBottomDock),
              matching: find.byType(AnimatedOpacity),
            ),
          );

          // Starts in `opening` -> transitions to `playing` (mirrors real Media3 streaming start).
          expect(topBarOpacity().opacity, 1.0);
          expect(bottomDockOpacity().opacity, 1.0);
          backend.emitPlaying();
          await tester.pump();

          // Wait 3.4s with zero D-pad input -> HUD MUST auto-hide despite accessibleNavigation == true!
          await tester.pump(const Duration(milliseconds: 3400));
          await tester.pump();
          expect(topBarOpacity().opacity, 0.0);
          expect(bottomDockOpacity().opacity, 0.0);

          // Press D-pad Up -> HUD immediately reappears.
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          expect(topBarOpacity().opacity, 1.0);
          expect(bottomDockOpacity().opacity, 1.0);

          // Wait another 3.4s -> HUD auto-hides cleanly again.
          await tester.pump(const Duration(milliseconds: 3400));
          await tester.pump();
          expect(topBarOpacity().opacity, 0.0);
          expect(bottomDockOpacity().opacity, 0.0);

          // Pause playback -> HUD reappears and stays visible while paused.
          await backend.pause();
          await tester.pump();
          expect(topBarOpacity().opacity, 1.0);
          expect(bottomDockOpacity().opacity, 1.0);
          await tester.pump(const Duration(seconds: 5));
          expect(topBarOpacity().opacity, 1.0);
          expect(bottomDockOpacity().opacity, 1.0);
        },
      );

      test('pathPermissionsProvider re-evaluates Android local storage writability when allFilesPermissionProvider transitions false -> true', () async {
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final permNotifier = _MutableAllFilesPermissionNotifier(false);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            allFilesPermissionProvider.overrideWith(() => permNotifier),
          ],
        );
        addTearDown(container.dispose);

        const target = (serverId: kLocalServerId, path: '/storage/emulated/0');
        await container.read(allFilesPermissionProvider.future);
        final deniedPerms = await container.read(
          pathPermissionsProvider(target).future,
        );
        expect(deniedPerms.canWrite, isFalse);

        permNotifier.setGranted(true);
        final grantedPerms = await container.read(
          pathPermissionsProvider(target).future,
        );
        expect(grantedPerms.canWrite, isTrue);
      });
    },
  );
}

class _MutableAllFilesPermissionNotifier extends AllFilesPermissionNotifier {
  _MutableAllFilesPermissionNotifier(this._initial);

  final bool _initial;

  @override
  Future<bool> build() async => _initial;

  void setGranted(bool granted) => state = AsyncValue.data(granted);
}

class _MultiSiteOfflineRepo extends FakeCoreRepository {
  _MultiSiteOfflineRepo({
    super.servers,
    this.offlineTasksByServer = const <String, List<OfflineDownloadTask>>{},
  });

  final Map<String, List<OfflineDownloadTask>> offlineTasksByServer;

  @override
  Future<List<OfflineDownloadTask>> listOfflineTasks(String serverId) async {
    return List<OfflineDownloadTask>.from(
      offlineTasksByServer[serverId] ?? const <OfflineDownloadTask>[],
    );
  }
}

class _TvAutoHidePlayerBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus(
    state: PlaybackState.opening,
    position: Duration.zero,
    duration: Duration(minutes: 42),
    volume: 100,
  );

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  @override
  PlaybackStatus get status => _status;

  void _emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  void emitPlaying() => _emit(
    _status.copyWith(
      state: PlaybackState.playing,
      position: const Duration(seconds: 3),
    ),
  );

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
  Future<void> seek(Duration position) async =>
      _emit(_status.copyWith(position: position));

  @override
  Future<void> setVolume(double volume) async =>
      _emit(_status.copyWith(volume: volume));

  @override
  Future<void> setRate(double rate) async =>
      _emit(_status.copyWith(rate: rate));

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
  Future<void> setFitMode(VideoFitMode mode) async =>
      _emit(_status.copyWith(fitMode: mode));

  @override
  Future<void> setHardwareDecode({required bool enabled}) async =>
      _emit(_status.copyWith(hardwareDecode: enabled));

  @override
  Future<void> dispose() async => _controller.close();
}
