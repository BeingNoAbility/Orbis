import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_library_tab.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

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

    test('NativeFileBridge.isStagedFileFresh detects remote modifiedAt updates even when byte size is unchanged', () {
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

      expect(NativeFileBridge.isStagedFileFresh(file, sameEntry), isTrue);
      expect(
        NativeFileBridge.isStagedFileFresh(file, updatedSameSizeEntry),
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
            libraryStorageProvider.overrideWithValue(storage),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.zh),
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
                  strings: const AppStrings(AppLanguage.zh),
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
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.zh),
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
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.zh),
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
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(storage),
            nativeAndroidTvProvider.overrideWithValue(true),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.zh),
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
  });
}
