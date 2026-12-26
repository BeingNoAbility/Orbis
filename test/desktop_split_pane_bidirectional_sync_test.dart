import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/os_shell_integration.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_mutation_sync.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

FileEntry _dir(String path) => FileEntry(
  name: path.split('/').where((s) => s.isNotEmpty).last,
  path: path,
  isDir: true,
  size: 0,
  modifiedAt: 0,
  fileType: FileType.directory,
);

FileEntry _file(String path) => FileEntry(
  name: path.split('/').where((s) => s.isNotEmpty).last,
  path: path,
  isDir: false,
  size: 64,
  modifiedAt: 0,
  fileType: FileType.text,
);

void main() {
  group('Pure Secondary & Primary mutation reconciliation helpers', () {
    test('clamps nested subfolder (/a/b/c -> /a), prunes removed dirs, collapses duplicates, and preserves Windows drive casing (/C:/Foo/Bar -> /C:)', () {
      final back = <SecondaryPaneLocation>[
        (serverId: 'srv-1', path: '/a'),
        (serverId: 'srv-1', path: '/a/b'),
        (serverId: 'srv-1', path: '/a/b/other'),
      ];
      final forward = <SecondaryPaneLocation>[
        (serverId: 'srv-1', path: '/a/b/c/leaf'),
        (serverId: 'srv-1', path: '/a'),
      ];

      final res = reconcileSecondaryPaneState(
        currentServerId: 'srv-1',
        livePanePath: '/a/b/c',
        trackedLocation: (serverId: 'srv-1', path: '/a/b/c'),
        backStack: back,
        forwardStack: forward,
        mutationServerId: 'srv-1',
        removedDirs: const <String>{'/a/b'},
        relocatedDirs: const <UndoRelocatedDir>[],
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        caseInsensitive: false,
      );

      expect(res.changedUiState, isTrue);
      expect(res.targetPath, '/a');
      expect(res.updatedTrackedLocation, (serverId: 'srv-1', path: '/a'));
      // Trailing '/a' matching the clamped target MUST be stripped from both stacks!
      expect(back, isEmpty);
      expect(forward, isEmpty);

      // Case-insensitive Windows local clamp preserves /C: drive casing.
      final winBack = <SecondaryPaneLocation>[
        (serverId: kLocalServerId, path: '/D:/Keep'),
        (serverId: kLocalServerId, path: '/C:/Foo'),
      ];
      final winForward = <SecondaryPaneLocation>[
        (serverId: kLocalServerId, path: '/C:/Foo/Bar/Sub'),
      ];
      final winRes = reconcileSecondaryPaneState(
        currentServerId: kLocalServerId,
        livePanePath: '/C:/Foo/Bar',
        trackedLocation: (serverId: kLocalServerId, path: '/C:/Foo/Bar'),
        backStack: winBack,
        forwardStack: winForward,
        mutationServerId: kLocalServerId,
        removedDirs: const <String>{'/c:/foo'},
        relocatedDirs: const <UndoRelocatedDir>[],
        localRoots: const <LocalRootEntry>[
          LocalRootEntry(name: 'C:', path: '/C:', kind: 'drive'),
        ],
        isAndroid: false,
        caseInsensitive: true,
      );

      expect(winRes.targetPath, '/C:');
      expect(winRes.updatedTrackedLocation, (
        serverId: kLocalServerId,
        path: '/C:',
      ));
      expect(winBack, const <SecondaryPaneLocation>[
        (serverId: kLocalServerId, path: '/D:/Keep'),
      ]);
      expect(winForward, isEmpty);
    });

    test('rewrites Secondary back/forward stacks and active path on rename/move relocation', () {
      final back = <SecondaryPaneLocation>[
        (serverId: 'srv-1', path: '/Other'),
        (serverId: 'srv-1', path: '/Movies'),
      ];
      final forward = <SecondaryPaneLocation>[
        (serverId: 'srv-1', path: '/Movies/Sub/Child'),
      ];

      final res = reconcileSecondaryPaneState(
        currentServerId: 'srv-1',
        livePanePath: '/Movies/Sub',
        trackedLocation: (serverId: 'srv-1', path: '/Movies/Sub'),
        backStack: back,
        forwardStack: forward,
        mutationServerId: 'srv-1',
        removedDirs: const <String>{},
        relocatedDirs: const <UndoRelocatedDir>[
          (oldPath: '/Movies', newPath: '/Cinema'),
        ],
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        caseInsensitive: false,
      );

      expect(res.changedUiState, isTrue);
      expect(res.targetPath, '/Cinema/Sub');
      expect(res.updatedTrackedLocation, (
        serverId: 'srv-1',
        path: '/Cinema/Sub',
      ));
      expect(back, const <SecondaryPaneLocation>[
        (serverId: 'srv-1', path: '/Other'),
        (serverId: 'srv-1', path: '/Cinema'),
      ]);
      expect(forward, const <SecondaryPaneLocation>[
        (serverId: 'srv-1', path: '/Cinema/Sub/Child'),
      ]);
    });

    testWidgets(
      '_syncTrackedEntryForTab synthesizes fallback trackedNavEntry when active Primary tab has null trackedNavEntry',
      (tester) async {
        final fake = FakeCoreRepository(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('/Movies')],
            '/Movies': <FileEntry>[_dir('/Movies/Sub')],
            '/Movies/Sub': <FileEntry>[_file('/Movies/Sub/a.txt')],
          },
        );
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        await container
            .read(browserProvider.notifier)
            .openLocation('srv-openlist', '/Movies/Sub');

        final activeTab = DesktopBrowserTab(
          id: 1,
          section: DesktopContentSection.files,
          serverId: 'srv-openlist',
          path: '/Movies/Sub',
        );
        expect(activeTab.trackedNavEntry, isNull);

        late ({bool changedUiState, String? activeTabSyncTarget}) syncResult;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  syncResult = reconcileDesktopTabsForMutations(
                    ref,
                    tabs: <DesktopBrowserTab>[activeTab],
                    activeTabIndex: 0,
                    currentActiveTab: () => activeTab,
                    serverId: 'srv-openlist',
                    affectedDirs: const <String>{'/'},
                    removedDirs: const <String>{'/Movies'},
                    relocatedDirs: const <UndoRelocatedDir>[],
                    isMounted: () => true,
                  );
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(syncResult.changedUiState, isTrue);
        expect(syncResult.activeTabSyncTarget, '/');
        expect(activeTab.trackedNavEntry?.path, '/');
        expect(container.read(browserProvider).path, '/');
      },
    );
  });

  group('Bidirectional Split View DesktopShell integration tests', () {
    Future<({FakeCoreRepository fake, ProviderContainer container})>
    mountSplitDesktop(
      WidgetTester tester, {
      required String primaryServerId,
      required String primaryPath,
      required String secondaryServerId,
      required String secondaryPath,
      Map<String, List<FileEntry>>? tree,
      List<LocalRootEntry>? localRoots,
      Future<void> Function(List<String> paths)? trashHandler,
    }) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fake =
          FakeCoreRepository(
              tree:
                  tree ??
                  <String, List<FileEntry>>{
                    '/': <FileEntry>[_dir('/Movies'), _dir('/Archive')],
                    '/Movies': <FileEntry>[_dir('/Movies/Sub')],
                    '/Movies/Sub': <FileEntry>[
                      _dir('/Movies/Sub/Child'),
                      _file('/Movies/Sub/demo.txt'),
                    ],
                    '/Movies/Sub/Child': <FileEntry>[
                      _file('/Movies/Sub/Child/leaf.txt'),
                    ],
                    '/Archive': const <FileEntry>[],
                    '/home/demo': <FileEntry>[_dir('/home/demo/SubDir')],
                    '/home/demo/SubDir': <FileEntry>[
                      _dir('/home/demo/SubDir/Deep'),
                    ],
                    '/home/demo/SubDir/Deep': <FileEntry>[
                      _file('/home/demo/SubDir/Deep/note.txt'),
                    ],
                  },
            )
            ..localRoots =
                localRoots ??
                const <LocalRootEntry>[
                  LocalRootEntry(
                    name: 'Home',
                    path: '/home/demo',
                    kind: 'home',
                  ),
                ];
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
          osTrashHandlerProvider.overrideWithValue(
            trashHandler ?? (_) async {},
          ),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select(primaryServerId);
      await container
          .read(browserProvider.notifier)
          .openLocation(primaryServerId, primaryPath);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          key: UniqueKey(),
          container: container,
          child: MaterialApp(
            theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
            home: DesktopShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Split View and position Secondary pane at the requested location.
      await tester.tap(find.byIcon(Icons.vertical_split_outlined));
      await tester.pumpAndSettle();
      await container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .openLocation(secondaryServerId, secondaryPath);
      await tester.pumpAndSettle();

      return (fake: fake, container: container);
    }

    testWidgets(
      'Remote delete Primary -> Secondary clamps Secondary to parent and purges deleted dir from Back history',
      (tester) async {
        final env = await mountSplitDesktop(
          tester,
          primaryServerId: 'srv-openlist',
          primaryPath: '/',
          secondaryServerId: 'srv-openlist',
          secondaryPath: '/Movies',
        );

        // Navigate Secondary deeper (/Movies -> /Movies/Sub) so /Movies enters _backStack.
        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation('srv-openlist', '/Movies/Sub');
        await tester.pumpAndSettle();
        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/Movies/Sub',
        );

        // Primary deletes /Movies via Delete key + confirm dialog.
        final primaryMovies = find
            .descendant(
              of: find.byType(DesktopShell),
              matching: find.text('Movies'),
            )
            .first;
        await tester.tap(primaryMovies);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/',
        );

        // Pressing Secondary Back must skip deleted /Movies & /Movies/Sub and
        // return directly to the pre-existing valid local '/home/demo' entry!
        final backBtn = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.byIcon(Icons.arrow_back_rounded),
        );
        expect(backBtn, findsOneWidget);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(
          env.container.read(secondaryPaneServerIdProvider),
          kLocalServerId,
        );
        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/home/demo',
        );
      },
    );

    testWidgets(
      'Remote delete Secondary -> Primary clamps Primary to parent cleanly',
      (tester) async {
        final env = await mountSplitDesktop(
          tester,
          primaryServerId: 'srv-openlist',
          primaryPath: '/Movies/Sub',
          secondaryServerId: 'srv-openlist',
          secondaryPath: '/',
        );

        final secMovies = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.text('Movies'),
        );
        await tester.tap(secMovies.first);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
        await tester.pumpAndSettle();

        expect(env.container.read(browserProvider).path, '/');
      },
    );

    testWidgets(
      'Local permanent delete (Shift+Delete) works bidirectionally (Primary -> Secondary AND Secondary -> Primary)',
      (tester) async {
        // Direction 1: Primary Shift+Delete /home/demo/SubDir while Secondary is in Deep.
        final env1 = await mountSplitDesktop(
          tester,
          primaryServerId: kLocalServerId,
          primaryPath: '/home/demo',
          secondaryServerId: kLocalServerId,
          secondaryPath: '/home/demo/SubDir/Deep',
        );

        await tester.tap(find.text('SubDir').first);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          env1.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/home/demo',
        );

        // Direction 2: Secondary Shift+Delete /home/demo/SubDir while Primary is in Deep.
        final env2 = await mountSplitDesktop(
          tester,
          primaryServerId: kLocalServerId,
          primaryPath: '/home/demo/SubDir/Deep',
          secondaryServerId: kLocalServerId,
          secondaryPath: '/home/demo',
        );

        final secSubDir = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.text('SubDir'),
        );
        await tester.tap(secSubDir.first);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
        await tester.pumpAndSettle();

        expect(env2.container.read(browserProvider).path, '/home/demo');
      },
    );

    testWidgets(
      'Local OS Trash (Delete) Primary -> Secondary clamps Secondary without pushing deleted dir onto _backStack',
      (tester) async {
        final env = await mountSplitDesktop(
          tester,
          primaryServerId: kLocalServerId,
          primaryPath: '/home/demo',
          secondaryServerId: kLocalServerId,
          secondaryPath: '/home/demo/SubDir',
        );

        // Step Secondary deeper into Deep so SubDir is in _backStack.
        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation(kLocalServerId, '/home/demo/SubDir/Deep');
        await tester.pumpAndSettle();

        // Primary trashes SubDir via Delete (OS Trash).
        await tester.tap(find.text('SubDir').first);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();

        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/home/demo',
        );

        // Secondary Back must NOT jump back into /home/demo/SubDir or /home/demo/SubDir/Deep!
        final backBtn = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.byIcon(Icons.arrow_back_rounded),
        );
        expect(backBtn, findsOneWidget);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        final pathAfterBack = env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .path;
        expect(pathAfterBack.startsWith('/home/demo/SubDir'), isFalse);
        // Local OS Trash Secondary -> Primary clamps Primary to /home/demo as well!
        final env2 = await mountSplitDesktop(
          tester,
          primaryServerId: kLocalServerId,
          primaryPath: '/home/demo/SubDir/Deep',
          secondaryServerId: kLocalServerId,
          secondaryPath: '/home/demo',
        );
        final secSubDir = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.text('SubDir'),
        );
        await tester.tap(secSubDir.first);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();

        expect(env2.container.read(browserProvider).path, '/home/demo');
      },
    );

    testWidgets(
      'Rename & Move Primary -> Secondary relocates Secondary active path and rewrites Forward stack',
      (tester) async {
        final env = await mountSplitDesktop(
          tester,
          primaryServerId: 'srv-openlist',
          primaryPath: '/',
          secondaryServerId: 'srv-openlist',
          secondaryPath: '/Movies/Sub',
        );

        // Navigate Secondary to /Movies/Sub/Child then Back to /Movies/Sub so Child is on _forwardStack!
        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation('srv-openlist', '/Movies/Sub/Child');
        await tester.pumpAndSettle();
        final backBtn = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.byIcon(Icons.arrow_back_rounded),
        );
        await tester.tap(backBtn.first);
        await tester.pumpAndSettle();
        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/Movies/Sub',
        );

        // Primary renames /Movies -> /Cinema.
        await env.container
            .read(browserProvider.notifier)
            .rename(_dir('/Movies'), 'Cinema');
        env.container
            .read(desktopFileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/',
              oldName: 'Movies',
              newName: 'Cinema',
            );
        await tester.pumpAndSettle();

        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/Cinema/Sub',
        );

        // Pressing Secondary Forward now navigates to the rewritten /Cinema/Sub/Child!
        final fwdBtn = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.byIcon(Icons.arrow_forward_rounded),
        );
        await tester.tap(fwdBtn.first);
        await tester.pumpAndSettle();
        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/Cinema/Sub/Child',
        );

        // Primary moves /Cinema into /Archive -> Secondary relocates to /Archive/Cinema/Sub/Child!
        await env.container
            .read(browserProvider.notifier)
            .moveItems(
              srcDir: '/',
              dstDir: '/Archive',
              names: const <String>['Cinema'],
            );
        env.container
            .read(desktopFileUndoProvider.notifier)
            .recordMove(
              serverId: 'srv-openlist',
              items: const <UndoMoveItem>[
                (
                  srcDir: '/',
                  srcName: 'Cinema',
                  dstDir: '/Archive',
                  dstName: 'Cinema',
                ),
              ],
            );
        await tester.pumpAndSettle();

        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/Archive/Cinema/Sub/Child',
        );

        // Direction 2: Secondary renames /Archive/Cinema -> /Archive/Films while Primary is inside!
        await env.container
            .read(browserProvider.notifier)
            .openLocation('srv-openlist', '/Archive/Cinema/Sub');
        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation('srv-openlist', '/Archive');
        await tester.pumpAndSettle();

        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .rename(_dir('/Archive/Cinema'), 'Films');
        env.container
            .read(desktopFileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/Archive',
              oldName: 'Cinema',
              newName: 'Films',
            );
        await tester.pumpAndSettle();

        expect(env.container.read(browserProvider).path, '/Archive/Films/Sub');
      },
    );

    testWidgets(
      'Secondary in search mode inside deleted folder still clamps to parent and exits search cleanly',
      (tester) async {
        final env = await mountSplitDesktop(
          tester,
          primaryServerId: 'srv-openlist',
          primaryPath: '/',
          secondaryServerId: 'srv-openlist',
          secondaryPath: '/Movies/Sub',
        );

        // Enter server search mode inside Secondary (/Movies/Sub).
        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .search('demo');
        await tester.pumpAndSettle();
        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .isSearching,
          isTrue,
        );

        // Primary deletes /Movies -> Secondary must clamp to '/' AND clear isSearching!
        final primaryMovies = find
            .descendant(
              of: find.byType(DesktopShell),
              matching: find.text('Movies'),
            )
            .first;
        await tester.tap(primaryMovies);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
        await tester.pumpAndSettle();

        final secState = env.container.read(
          directoryPaneProvider(BrowserPaneId.secondary),
        );
        expect(secState.path, '/');
        expect(secState.isSearching, isFalse);
      },
    );

    testWidgets(
      'Case-insensitive Windows local delete (/c:/foo) clamps Secondary open in /C:/Foo/Bar to /C:',
      (tester) async {
        FileUndoNotifier.caseInsensitiveLocalOverride = true;
        addTearDown(() => FileUndoNotifier.caseInsensitiveLocalOverride = null);

        final env = await mountSplitDesktop(
          tester,
          primaryServerId: kLocalServerId,
          primaryPath: '/C:',
          secondaryServerId: kLocalServerId,
          secondaryPath: '/C:/Foo/Bar',
          localRoots: const <LocalRootEntry>[
            LocalRootEntry(name: 'C:', path: '/C:', kind: 'drive'),
          ],
          tree: <String, List<FileEntry>>{
            '/C:': <FileEntry>[_dir('/c:/foo')],
            '/c:/foo': <FileEntry>[_dir('/C:/Foo/Bar')],
            '/C:/Foo/Bar': <FileEntry>[_file('/C:/Foo/Bar/doc.txt')],
          },
        );

        await env.container.read(browserProvider.notifier).delete(<FileEntry>[
          _dir('/c:/foo'),
        ]);
        env.container
            .read(desktopFileUndoProvider.notifier)
            .invalidateDeletedPaths(kLocalServerId, const <String>['/c:/foo']);
        await tester.pumpAndSettle();

        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/C:',
        );
      },
    );
  });
}
