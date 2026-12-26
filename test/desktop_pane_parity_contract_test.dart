import 'dart:async';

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
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_session.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_shortcuts.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_mutation_sync.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

FileEntry _dir(String path) => FileEntry(
  name: path.split('/').where((s) => s.isNotEmpty).last,
  path: path,
  isDir: true,
  size: 0,
  modifiedAt: 100,
  fileType: FileType.directory,
);

FileEntry _file(String path, {FileType type = FileType.text, int size = 64}) =>
    FileEntry(
      name: path.split('/').where((s) => s.isNotEmpty).last,
      path: path,
      isDir: false,
      size: size,
      modifiedAt: 100,
      fileType: type,
    );

ServerConfig _openListServer(String id, String name) => ServerConfig(
  id: id,
  name: name,
  serverType: ServerType.openList,
  baseUrl: 'http://127.0.0.1:5244',
  username: 'admin',
  password: 'pw',
  rootPath: '/',
  allowInsecureTls: false,
  maxConcurrency: 4,
  createdAt: 0,
  updatedAt: 0,
);

class _FailingTransferRepo extends FakeCoreRepository {
  _FailingTransferRepo({super.servers, super.tree});

  bool failTransfers = false;
  bool failNext2fa = false;

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) async {
    if (failNext2fa && serverId == 'srv-1') {
      throw const CoreFfiError(
        code: CoreErrorCode.twoFactorRequired,
        message: '2FA required',
      );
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

  @override
  Future<List<TransferTask>> transferItemsResolved({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  }) async {
    if (failTransfers) {
      throw const CoreFfiError(
        code: CoreErrorCode.io,
        message: 'Simulated transfer error',
      );
    }
    return super.transferItemsResolved(
      srcServerId: srcServerId,
      srcDir: srcDir,
      dstServerId: dstServerId,
      dstDir: dstDir,
      items: items,
      isMove: isMove,
    );
  }
}

class _DelayedImageResolveRepo extends FakeCoreRepository {
  _DelayedImageResolveRepo({super.servers, super.tree});

  final Completer<String> firstResolveCompleter = Completer<String>();
  bool _interceptedFirst = false;

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    if (!_interceptedFirst && path == '/pics/2.jpg') {
      _interceptedFirst = true;
      return firstResolveCompleter.future;
    }
    return 'http://127.0.0.1:1/fresh$path';
  }
}

class _FixedLocalOpenListNotifier extends LocalOpenListNotifier {
  _FixedLocalOpenListNotifier(this._running);

  final bool _running;

  @override
  LocalOpenListState build() {
    final init = LocalOpenListState.initial();
    return init.copyWith(
      hydrated: true,
      status: LocalOpenListStatus(
        supported: true,
        phase: _running ? SidecarPhase.running : SidecarPhase.stopped,
        installed: true,
        installedVersion: '4.0.0',
        binaryPath: '/tmp/openlist',
        dataDir: '/tmp/data',
        port: 15244,
        bindLan: false,
        autoStart: false,
        localUrl: 'http://127.0.0.1:15244',
        lanUrl: '',
        mirrorPrefix: '',
        existing5244Detected: false,
        lastError: null,
        recentLogs: const <String>[],
        downloadDoneBytes: 0,
        downloadTotalBytes: 0,
      ),
    );
  }
}

class _FakeDragHandle implements DesktopDragHandle {
  bool cancelled = false;

  @override
  void cancelFromOutside() {
    cancelled = true;
    DesktopDragSession.isActive.value = false;
  }

  @override
  void rehitTest() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('D-MENU-01 & P1-1: Parameterized multi-select menu dispatch parity', () {
    for (final paneId in BrowserPaneId.values) {
      testWidgets(
        '${paneId.name}: right-click Trash & Delete Permanently operate on ALL selected targets',
        (tester) async {
          final a = _file('/local/a.txt');
          final b = _file('/local/b.txt');
          final c = _file('/local/c.txt');
          final d = _file('/local/d.txt');
          final repo = FakeCoreRepository(
            tree: <String, List<FileEntry>>{
              '/local': <FileEntry>[a, b, c, d],
            },
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await repo.dispose();
          });
          final trashedCalls = <List<String>>[];

          late WidgetRef capturedRef;
          late BuildContext capturedCtx;
          var cleared = 0;

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                libraryStorageProvider.overrideWithValue(
                  MemoryLibraryStorage(),
                ),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
                isAndroidHostProvider.overrideWithValue(false),
                initialLocalRootsProvider.overrideWithValue(
                  const <LocalRootEntry>[
                    LocalRootEntry(name: 'Local', path: '/local', kind: 'home'),
                  ],
                ),
                osTrashHandlerProvider.overrideWithValue((paths) async {
                  trashedCalls.add(List<String>.of(paths));
                }),
              ],
              child: MaterialApp(
                home: Scaffold(
                  body: Consumer(
                    builder: (context, ref, _) {
                      capturedCtx = context;
                      capturedRef = ref;
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await capturedRef
              .read(directoryPaneProvider(paneId).notifier)
              .openLocation(kLocalServerId, '/local');

          final selected = <FileEntry>[a, b, c];
          DesktopPaneEntryMenuContext buildMenu(FileEntry clicked) =>
              DesktopPaneEntryMenuContext(
                paneId: paneId,
                serverId: kLocalServerId,
                entry: clicked,
                perms: defaultAccountPermissions,
                showInspect: paneId == BrowserPaneId.primary,
                canCopyToOtherPane: false,
                canMoveToOtherPane: false,
                copyToOtherLabel: 'Copy',
                moveToOtherLabel: 'Move',
                getSelectedEntries: (_) => selected,
                onOpen: (_) {},
                onPreview: (_) {},
                onPasteClipboard: () async {},
                onPromptMoveOrCopy: (_, {required isCopy}) async {},
                onTransferToOtherPane: (_, {required isMove}) async {},
                onClearSelection: () => cleared += 1,
              );

          // 1. Clicking one of 3 selected items -> Delete (OS Trash) gets ALL 3.
          await dispatchDesktopEntryMenuAction(
            context: capturedCtx,
            ref: capturedRef,
            action: DesktopEntryMenuAction.delete,
            menu: buildMenu(a),
          );
          await tester.pumpAndSettle();
          expect(trashedCalls, hasLength(1));
          expect(trashedCalls.single, hasLength(3));
          expect(
            trashedCalls.single,
            containsAll(<String>[
              '/local/a.txt',
              '/local/b.txt',
              '/local/c.txt',
            ]),
          );
          expect(cleared, 1);

          // 2. Clicking an UNSELECTED 4th item -> acts on ONLY [d].
          trashedCalls.clear();
          await dispatchDesktopEntryMenuAction(
            context: capturedCtx,
            ref: capturedRef,
            action: DesktopEntryMenuAction.delete,
            menu: buildMenu(d),
          );
          await tester.pumpAndSettle();
          expect(trashedCalls.single, <String>['/local/d.txt']);

          // 3. Delete Permanently on selected item -> confirms & deletes ALL 3.
          final permFuture = dispatchDesktopEntryMenuAction(
            context: capturedCtx,
            ref: capturedRef,
            action: DesktopEntryMenuAction.deletePermanent,
            menu: buildMenu(b),
          );
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
          await tester.pumpAndSettle();
          await permFuture;
          final remaining = await repo.listDirectory(
            serverId: kLocalServerId,
            path: '/local',
            page: 1,
            perPage: 200,
            refresh: true,
          );
          expect(remaining.entries.map((e) => e.name), <String>['d.txt']);
        },
      );
    }
  });

  group('D-UNDO-06 & P1-4: Overwrite-move relocates source in panes & tabs', () {
    test(
      'emits movedRelocations and reconciles inactive tabs + secondary pane',
      () async {
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            isAndroidHostProvider.overrideWithValue(false),
          ],
        );
        addTearDown(container.dispose);

        const outcome = TransferConflictOutcome(
          cancelled: false,
          executedCount: 1,
          skippedCount: 0,
          queuedTasks: 0,
          hasError: false,
          executedGroups: <({String srcDir, List<ResolvedTransferItem> items})>[
            (
              srcDir: '/a',
              items: <ResolvedTransferItem>[
                ResolvedTransferItem(
                  srcName: 'src_dir',
                  dstName: 'dst_dir',
                  overwrite: true,
                ),
              ],
            ),
          ],
        );

        final action = await recordUndoableFileTransferWith(
          undoNotifier: container.read(fileUndoProvider.notifier),
          repo: repo,
          srcServerId: 'srv-1',
          dstServerId: 'srv-1',
          dstDir: '/b',
          isMove: true,
          outcome: outcome,
        );
        expect(action, isNull);

        final undoState = container.read(fileUndoProvider);
        expect(undoState.lastRemovedDirs, contains('/b/dst_dir'));
        expect(
          undoState.lastRelocatedDirs,
          contains((oldPath: '/a/src_dir', newPath: '/b/dst_dir')),
        );

        // Secondary Pane browsing inside moved source relocates cleanly.
        final secBack = <SecondaryPaneLocation>[
          (serverId: 'srv-1', path: '/a/src_dir'),
        ];
        final secForward = <SecondaryPaneLocation>[
          (serverId: 'srv-1', path: '/a/src_dir/deep/leaf'),
        ];
        final secRes = reconcileSecondaryPaneState(
          currentServerId: 'srv-1',
          livePanePath: '/a/src_dir/sub',
          trackedLocation: (serverId: 'srv-1', path: '/a/src_dir/sub'),
          backStack: secBack,
          forwardStack: secForward,
          mutationServerId: 'srv-1',
          removedDirs: undoState.lastRemovedDirs,
          relocatedDirs: undoState.lastRelocatedDirs,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
          caseInsensitive: false,
        );
        expect(secRes.targetPath, '/b/dst_dir/sub');
        expect(secBack, <SecondaryPaneLocation>[
          (serverId: 'srv-1', path: '/b/dst_dir'),
        ]);
        expect(secForward, <SecondaryPaneLocation>[
          (serverId: 'srv-1', path: '/b/dst_dir/deep/leaf'),
        ]);

        // Secondary Pane browsing inside overwritten destination clamps to /b.
        final dstRes = reconcileSecondaryPaneState(
          currentServerId: 'srv-1',
          livePanePath: '/b/dst_dir/old_sub',
          trackedLocation: (serverId: 'srv-1', path: '/b/dst_dir/old_sub'),
          backStack: <SecondaryPaneLocation>[],
          forwardStack: <SecondaryPaneLocation>[],
          mutationServerId: 'srv-1',
          removedDirs: undoState.lastRemovedDirs,
          relocatedDirs: undoState.lastRelocatedDirs,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
          caseInsensitive: false,
        );
        expect(dstRes.targetPath, '/b');
      },
    );
  });

  group('P1-2 & P1-5 & P2-8: Inactive tab dir updates, server deletion & search cleanup', () {
    test(
      'invalidateInactiveTabsForDirUpdate drops stale snapshots & search state',
      () {
        final tabActive = DesktopBrowserTab(
          id: 1,
          serverId: 'srv-1',
          path: '/photos',
        )..snapshot = const BrowserState(path: '/photos', hasLoaded: true);
        final tabInactiveMatch = DesktopBrowserTab(
          id: 2,
          serverId: 'srv-1',
          path: '/photos',
        )..snapshot = const BrowserState(path: '/photos', hasLoaded: true);
        final tabInactiveSearch =
            DesktopBrowserTab(id: 3, serverId: 'srv-1', path: '/docs')
              ..searchText = 'invoice'
              ..localFilter = 'invoice'
              ..snapshot = const BrowserState(
                path: '/docs',
                hasLoaded: true,
                isSearching: true,
                searchKeyword: 'invoice',
              );
        final tabOtherServer = DesktopBrowserTab(
          id: 4,
          serverId: 'srv-2',
          path: '/photos',
        )..snapshot = const BrowserState(path: '/photos', hasLoaded: true);

        final changed = invalidateInactiveTabsForDirUpdate(
          tabs: <DesktopBrowserTab>[
            tabActive,
            tabInactiveMatch,
            tabInactiveSearch,
            tabOtherServer,
          ],
          activeTabIndex: 0,
          event: const DirUpdatedEvent(
            serverId: 'srv-1',
            path: '/photos',
            total: 3,
            updatedAt: 0,
          ),
        );

        expect(changed, isTrue);
        expect(tabActive.snapshot, isNotNull);
        expect(tabInactiveMatch.snapshot, isNull);
        expect(tabInactiveSearch.snapshot, isNull);
        expect(tabInactiveSearch.searchText, isEmpty);
        expect(tabInactiveSearch.localFilter, isEmpty);
        expect(tabOtherServer.snapshot, isNotNull);
      },
    );

    test('reconcileDesktopTabsForServerList prunes deleted servers across all tabs & stacks', () {
      final tabA = DesktopBrowserTab(id: 1, serverId: 'srv-keep', path: '/a')
        ..navBackStack.addAll(<DesktopNavEntry>[
          const DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: 'srv-dead',
            path: '/old',
          ),
          const DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: 'srv-keep',
            path: '/root',
          ),
        ]);
      final tabDead = DesktopBrowserTab(
        id: 2,
        serverId: 'srv-dead',
        path: '/secret',
      )..snapshot = const BrowserState(path: '/secret', hasLoaded: true);

      final res = reconcileDesktopTabsForServerList(
        tabs: <DesktopBrowserTab>[tabA, tabDead],
        activeTabIndex: 0,
        validServerIds: const <String>{kLocalServerId, 'srv-keep'},
        fallbackLocalPath: '/home',
      );

      expect(res.changedUiState, isTrue);
      expect(res.activeTabReset, isFalse);
      expect(tabA.navBackStack, hasLength(1));
      expect(tabA.navBackStack.single.serverId, 'srv-keep');
      expect(tabDead.serverId, kLocalServerId);
      expect(tabDead.path, '/home');
      expect(tabDead.snapshot, isNull);
    });

    testWidgets(
      'reconcileDesktopTabsForMutations clears searchText, localFilter & focus on clamped/relocated inactive tabs',
      (tester) async {
        final repo = FakeCoreRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            isAndroidHostProvider.overrideWithValue(false),
          ],
        );
        addTearDown(repo.dispose);
        addTearDown(container.dispose);

        final activeTab = DesktopBrowserTab(
          id: 1,
          serverId: 'srv-1',
          path: '/root',
        );
        final removedTab =
            DesktopBrowserTab(id: 2, serverId: 'srv-1', path: '/docs/gone')
              ..searchText = 'old_query'
              ..localFilter = 'old_query'
              ..selectionAnchorPath = '/docs/gone/a.txt'
              ..focusedIndex = 2
              ..selectedPaths.add('/docs/gone/a.txt')
              ..snapshot = const BrowserState(
                path: '/docs/gone',
                hasLoaded: true,
              );
        final relocatedTab =
            DesktopBrowserTab(id: 3, serverId: 'srv-1', path: '/a/moved/sub')
              ..searchText = 'filter_x'
              ..localFilter = 'filter_x'
              ..selectionAnchorPath = '/a/moved/sub/b.txt'
              ..focusedIndex = 1
              ..selectedPaths.add('/a/moved/sub/b.txt')
              ..snapshot = const BrowserState(
                path: '/a/moved/sub',
                hasLoaded: true,
              );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  reconcileDesktopTabsForMutations(
                    ref,
                    tabs: <DesktopBrowserTab>[
                      activeTab,
                      removedTab,
                      relocatedTab,
                    ],
                    activeTabIndex: 0,
                    currentActiveTab: () => activeTab,
                    serverId: 'srv-1',
                    affectedDirs: const <String>{'/docs', '/a', '/b'},
                    removedDirs: const <String>{'/docs/gone'},
                    relocatedDirs: const <UndoRelocatedDir>[
                      (oldPath: '/a/moved', newPath: '/b/moved'),
                    ],
                    isMounted: () => true,
                  );
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(removedTab.path, '/docs');
        expect(removedTab.searchText, isEmpty);
        expect(removedTab.localFilter, isEmpty);
        expect(removedTab.selectionAnchorPath, isNull);
        expect(removedTab.focusedIndex, isNull);
        expect(removedTab.selectedPaths, isEmpty);

        expect(relocatedTab.path, '/b/moved/sub');
        expect(relocatedTab.searchText, isEmpty);
        expect(relocatedTab.localFilter, isEmpty);
        expect(relocatedTab.selectionAnchorPath, isNull);
        expect(relocatedTab.focusedIndex, isNull);
        expect(relocatedTab.selectedPaths, isEmpty);
      },
    );
  });

  group('P1-3, P1-5, P2-8, P2-11: Pane isolation, sort sync, search sync & sidecar gating', () {
    testWidgets(
      'Secondary transfer error writes to Secondary state, NOT Primary',
      (tester) async {
        final repo = _FailingTransferRepo(
          servers: <ServerConfig>[
            _openListServer('srv-1', 'PrimarySite'),
            _openListServer('srv-2', 'SecondarySite'),
          ],
          tree: <String, List<FileEntry>>{
            '/left': <FileEntry>[_file('/left/p.txt')],
            '/right': <FileEntry>[_file('/right/s.txt')],
            '/dest': <FileEntry>[],
          },
        )..failTransfers = true;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await repo.dispose();
        });

        late WidgetRef capturedRef;
        late BuildContext capturedCtx;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
              isAndroidHostProvider.overrideWithValue(false),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    capturedCtx = context;
                    capturedRef = ref;
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await capturedRef
            .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
            .openLocation('srv-1', '/left');
        await capturedRef
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation('srv-2', '/right');

        final outcome =
            await BrowserEntryActions.transferGroupsWithConflictResolution(
              capturedCtx,
              capturedRef,
              srcServerId: 'srv-2',
              entriesByDir: const <String, List<String>>{
                '/right': <String>['s.txt'],
              },
              dstServerId: 'srv-2',
              dstDir: '/dest',
              isMove: false,
              paneId: BrowserPaneId.secondary,
            );
        expect(outcome.hasError, isTrue);
        expect(
          capturedRef
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .errorMessage,
          contains('Simulated transfer error'),
        );
        expect(
          capturedRef
              .read(directoryPaneProvider(BrowserPaneId.primary))
              .errorMessage,
          isNull,
        );
      },
    );

    test('Secondary initializes from saved sort & restoreSnapshot re-sorts stale tab', () async {
      final small = _file('/dir/b_small.txt', size: 10);
      final big = _file('/dir/a_big.txt', size: 9999);
      final repo = FakeCoreRepository(
        servers: <ServerConfig>[_openListServer('srv-1', 'Site')],
        tree: <String, List<FileEntry>>{
          '/dir': <FileEntry>[big, small],
        },
      );
      addTearDown(repo.dispose);
      final settingsStorage = MemorySettingsStorage();

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(settingsStorage),
          isAndroidHostProvider.overrideWithValue(false),
        ],
      );
      addTearDown(container.dispose);

      // Wait for AppSettingsNotifier async hydration before reading pane sort.
      container.read(appSettingsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      container
          .read(appSettingsProvider.notifier)
          .setBrowserSort(field: 'size', ascending: false);

      // Secondary inherits persisted sortField & ascending on build.
      final secState = container.read(
        directoryPaneProvider(BrowserPaneId.secondary),
      );
      expect(secState.sortField, SortField.size);
      expect(secState.ascending, isFalse);

      // Stale snapshot sorted by name ascending is re-sorted to size descending.
      final primaryNotifier = container.read(
        directoryPaneProvider(BrowserPaneId.primary).notifier,
      );
      await primaryNotifier.openLocation('srv-1', '/dir');
      primaryNotifier.restoreSnapshot(
        BrowserState(
          path: '/dir',
          entries: <FileEntry>[small, big],
          hasLoaded: true,
          sortField: SortField.name,
          ascending: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final restored = container.read(
        directoryPaneProvider(BrowserPaneId.primary),
      );
      expect(restored.sortField, SortField.size);
      expect(restored.ascending, isFalse);
      expect(restored.entries.first.name, 'a_big.txt');
    });

    test('Sidecar stopped gates write permissions on BOTH panes & serverSessionEpoch auto-retries 2FA', () async {
      final repo = _FailingTransferRepo(
        servers: <ServerConfig>[
          _openListServer('srv-1', 'OpenList'),
          _openListServer(kLocalOpenListServerId, 'LocalOL'),
        ],
        tree: <String, List<FileEntry>>{
          '/vault': <FileEntry>[_file('/vault/a.txt')],
        },
      )..failNext2fa = true;
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          isAndroidHostProvider.overrideWithValue(false),
          localOpenListProvider.overrideWith(
            () => _FixedLocalOpenListNotifier(false),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Stopped sidecar forces read-only permissions for both panes.
      container
          .read(activeServerIdProvider.notifier)
          .select(kLocalOpenListServerId);
      container
          .read(secondaryPaneServerIdProvider.notifier)
          .select(kLocalOpenListServerId);
      for (final paneId in BrowserPaneId.values) {
        final perms = container.read(paneDirectoryPermissionsProvider(paneId));
        expect(perms.canWrite, isFalse);
        expect(perms.isReadOnly, isTrue);
      }

      // Both panes hit 2FA on srv-1; bumping serverSessionEpoch recovers BOTH.
      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .openLocation('srv-1', '/vault');
      await container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .openLocation('srv-1', '/vault');
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.primary))
            .requires2fa,
        isTrue,
      );
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .requires2fa,
        isTrue,
      );

      repo.failNext2fa = false;
      container.read(serverSessionEpochProvider.notifier).bump('srv-1');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.primary))
            .requires2fa,
        isFalse,
      );
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .requires2fa,
        isFalse,
      );
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .entries
            .map((e) => e.name),
        <String>['a.txt'],
      );
    });

    test('Opposite pane in Search Mode re-runs search when in-scope entry is deleted', () async {
      final report = _file('/work/sub/report.txt');
      final repo = FakeCoreRepository(
        servers: <ServerConfig>[_openListServer('srv-1', 'Site')],
        tree: <String, List<FileEntry>>{
          '/work': <FileEntry>[_dir('/work/sub')],
          '/work/sub': <FileEntry>[report],
        },
      );
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          isAndroidHostProvider.overrideWithValue(false),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .openLocation('srv-1', '/work/sub');
      await container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .openLocation('srv-1', '/work');
      await container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .search('report');
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .entries
            .map((e) => e.name),
        <String>['report.txt'],
      );

      // Delete from Primary -> Secondary Search Mode must refresh & drop ghost row.
      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .delete(<FileEntry>[report]);
      expect(
        container.read(directoryPaneProvider(BrowserPaneId.secondary)).entries,
        isEmpty,
      );
    });
  });

  group('P2-5: Parameterized shared pane shortcut parity', () {
    for (final paneId in BrowserPaneId.values) {
      testWidgets(
        '${paneId.name}: Ctrl+Shift+V, blocked Ctrl+V SnackBar, Enter scope fallback & Escape-during-drag',
        (tester) async {
          final repo = FakeCoreRepository();
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await repo.dispose();
          });
          final entry = _file('/dir/readme.txt');
          final searchCtrl = TextEditingController();
          final searchFocus = FocusNode();
          final viewportFocus = FocusNode();
          final scopeNode = FocusScopeNode();
          addTearDown(() {
            searchCtrl.dispose();
            searchFocus.dispose();
            viewportFocus.dispose();
            scopeNode.dispose();
          });

          var toggledView = 0;
          var clearedSel = 0;
          FileEntry? openedEntry;
          late WidgetRef capturedRef;
          late BuildContext capturedCtx;

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
              child: MaterialApp(
                home: Scaffold(
                  body: FocusScope(
                    node: scopeNode,
                    child: Consumer(
                      builder: (context, ref, _) {
                        capturedCtx = context;
                        capturedRef = ref;
                        return const SizedBox.shrink();
                      },
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Stage clipboard item so blocked Ctrl+V triggers localized SnackBar.
          capturedRef
              .read(remoteClipboardProvider.notifier)
              .setEntries(
                serverId: 'srv-1',
                fallbackDir: '/src',
                entries: <FileEntry>[entry],
                isCut: false,
              );

          DesktopPaneKeyContext keyCtx() => DesktopPaneKeyContext(
            ref: capturedRef,
            paneId: paneId,
            serverId: 'srv-1',
            state: BrowserState(
              path: '/dir',
              entries: <FileEntry>[entry],
              hasLoaded: true,
            ),
            perms: loadingReadOnlyPermissions,
            searchController: searchCtrl,
            searchFocus: searchFocus,
            viewportFocus: viewportFocus,
            paneScopeNode: scopeNode,
            narrowSearchOpen: false,
            localFilter: '',
            selectedPaths: <String>{entry.path},
            selectedEntries: <FileEntry>[entry],
            onClearSearchAndFilter: () {},
            onCloseNarrowSearch: () {},
            onFocusSearch: () {},
            onToggleViewMode: () => toggledView += 1,
            onNavigateBack: () {},
            onNavigateForward: () {},
            onGoUp: () {},
            onRefresh: () {},
            onClearSelection: () => clearedSel += 1,
            onSelectAll: () {},
            onPasteClipboard: () {},
            onOpenEntry: (e) => openedEntry = e,
          );

          // 1. Ctrl+Shift+V toggles view mode in BOTH panes.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          final viewRes = handleDesktopPaneKeyEvent(
            capturedCtx,
            const KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.keyV,
              logicalKey: LogicalKeyboardKey.keyV,
              timeStamp: Duration.zero,
            ),
            keyCtx(),
          );
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          expect(viewRes, KeyEventResult.handled);
          expect(toggledView, 1);

          // 2. Blocked Ctrl+V shows localized SnackBar in BOTH panes.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          final pasteRes = handleDesktopPaneKeyEvent(
            capturedCtx,
            const KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.keyV,
              logicalKey: LogicalKeyboardKey.keyV,
              timeStamp: Duration.zero,
            ),
            keyCtx(),
          );
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump();
          expect(pasteRes, KeyEventResult.handled);
          expect(find.byType(SnackBar), findsOneWidget);

          // 3. Enter fallback activates single selected entry when pane scope holds focus.
          scopeNode.requestFocus();
          await tester.pump();
          final enterRes = handleDesktopPaneKeyEvent(
            capturedCtx,
            const KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.enter,
              logicalKey: LogicalKeyboardKey.enter,
              timeStamp: Duration.zero,
            ),
            keyCtx(),
          );
          expect(enterRes, KeyEventResult.handled);
          expect(openedEntry?.path, entry.path);

          // 4. Escape during active drag cancels drag WITHOUT clearing selection!
          final dragHandle = _FakeDragHandle();
          DesktopDragSession.beginDrag(dragHandle, Offset.zero);
          final escDragRes = handleDesktopPaneKeyEvent(
            capturedCtx,
            const KeyDownEvent(
              physicalKey: PhysicalKeyboardKey.escape,
              logicalKey: LogicalKeyboardKey.escape,
              timeStamp: Duration.zero,
            ),
            keyCtx(),
          );
          DesktopDragSession.endDrag(dragHandle);
          expect(escDragRes, KeyEventResult.handled);
          expect(dragHandle.cancelled, isTrue);
          expect(clearedSel, 0);
        },
      );
    }
  });

  group(
    'P2-6: TrashUnavailable cancel skips false clamp for still-existing files',
    () {
      testWidgets(
        'cancelling TrashUnavailable preserves undo epoch when file still exists on disk',
        (tester) async {
          final folder = _dir('/usb/keep_me');
          final repo = FakeCoreRepository(
            tree: <String, List<FileEntry>>{
              '/usb': <FileEntry>[folder],
            },
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await repo.dispose();
          });

          late WidgetRef capturedRef;
          late BuildContext capturedCtx;

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
                isAndroidHostProvider.overrideWithValue(false),
                osTrashHandlerProvider.overrideWithValue((_) async {
                  throw const TrashUnavailableException('no trash on volume');
                }),
                osPathExistsCheckerProvider.overrideWithValue(
                  (_) async => true,
                ),
              ],
              child: MaterialApp(
                home: Scaffold(
                  body: Consumer(
                    builder: (context, ref, _) {
                      capturedCtx = context;
                      capturedRef = ref;
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await capturedRef
              .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
              .openLocation(kLocalServerId, '/usb');
          final beforeEpoch = capturedRef
              .read(desktopFileUndoProvider)
              .lastMutationEpoch;

          final trashFuture = DesktopPaneActionCoordinator.confirmAndDelete(
            capturedCtx,
            capturedRef,
            paneId: BrowserPaneId.primary,
            entries: <FileEntry>[folder],
            serverId: kLocalServerId,
          );
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
          await tester.pumpAndSettle();
          await trashFuture;

          expect(
            capturedRef.read(desktopFileUndoProvider).lastMutationEpoch,
            beforeEpoch,
          );
        },
      );
    },
  );

  group('P2-7: ImagePreviewPage Secondary gallery discovery', () {
    testWidgets(
      'discovers sibling images from Secondary pane & repository fallback',
      (tester) async {
        final img1 = _file('/pics/1.jpg', type: FileType.image);
        final img2 = _file('/pics/2.jpg', type: FileType.image);
        final img3 = _file('/pics/3.jpg', type: FileType.image);
        final repo = FakeCoreRepository(
          servers: <ServerConfig>[
            _openListServer('srv-1', 'Primary'),
            _openListServer('srv-2', 'Secondary'),
          ],
          tree: <String, List<FileEntry>>{
            '/pics': <FileEntry>[img1, img2, img3],
          },
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await repo.dispose();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: const MaterialApp(
              home: ImagePreviewPage(
                serverId: 'srv-2',
                remotePath: '/pics/2.jpg',
                displayName: '2.jpg',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('2 / 3'), findsOneWidget);
      },
    );

    testWidgets(
      'stale in-flight _resolveIndex(0) cannot overwrite slide 0 after sibling gallery hydration',
      (tester) async {
        final img1 = _file('/pics/1.jpg', type: FileType.image);
        final img2 = _file('/pics/2.jpg', type: FileType.image);
        final img3 = _file('/pics/3.jpg', type: FileType.image);
        final repo = _DelayedImageResolveRepo(
          servers: <ServerConfig>[_openListServer('srv-2', 'Secondary')],
          tree: <String, List<FileEntry>>{
            '/pics': <FileEntry>[img1, img2, img3],
          },
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await repo.dispose();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: const MaterialApp(
              home: ImagePreviewPage(
                serverId: 'srv-2',
                remotePath: '/pics/2.jpg',
                displayName: '2.jpg',
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('2 / 3'), findsOneWidget);

        // Complete the stale initial resolve for index 0 (which was 2.jpg).
        repo.firstResolveCompleter.complete('http://127.0.0.1:1/STALE_2_JPG');
        await tester.pump();
        await tester.pump();

        // Navigate left to slide 1 / 3 (1.jpg) and verify its URL is fresh 1.jpg,
        // NOT corrupted by the stale 2.jpg URL!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(find.text('1 / 3'), findsOneWidget);

        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        final urls = images
            .map((img) => img.image)
            .whereType<ResizeImage>()
            .map((r) => r.imageProvider)
            .whereType<NetworkImage>()
            .map((n) => n.url)
            .toList(growable: false);
        final directUrls = images
            .map((img) => img.image)
            .whereType<NetworkImage>()
            .map((n) => n.url)
            .toList(growable: false);
        final allUrls = <String>[...urls, ...directUrls];
        expect(allUrls, contains('http://127.0.0.1:1/fresh/pics/1.jpg'));
        expect(allUrls.where((u) => u.contains('STALE_2_JPG')), isEmpty);
      },
    );
  });

  group('P2-1, P2-2 & P2-9: DesktopShell filter selection bar & Offstage Split preservation', () {
    testWidgets(
      'hiding selected item via filter removes selection bar & Hub round-trip preserves Split pane state',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository(
          servers: <ServerConfig>[_openListServer('srv-1', 'AlphaSite')],
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_file('/alpha.txt'), _file('/beta.txt')],
            '/local': <FileEntry>[_dir('/local/Sub')],
            '/local/Sub': <FileEntry>[_file('/local/Sub/inside.txt')],
          },
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await repo.dispose();
        });

        late WidgetRef shellRef;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
              isAndroidHostProvider.overrideWithValue(false),
              initialLocalRootsProvider.overrideWithValue(
                const <LocalRootEntry>[
                  LocalRootEntry(name: 'Local', path: '/local', kind: 'home'),
                ],
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Consumer(
                builder: (context, ref, _) {
                  shellRef = ref;
                  return DesktopShell(onOpenEntry: (_) {});
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Select alpha.txt -> selection bar appears.
        await tester.tap(find.text('alpha.txt'));
        await tester.pumpAndSettle();
        expect(find.text('1 selected'), findsOneWidget);

        // Filter to 'beta' -> alpha.txt hidden -> selection bar disappears (no "0 selected"!).
        final primarySearchField = find.byType(TextField).first;
        await tester.enterText(primarySearchField, 'beta');
        await tester.pumpAndSettle();
        expect(find.text('0 selected'), findsNothing);
        expect(find.text('1 selected'), findsNothing);

        // Open Split View and navigate Secondary into /local/Sub.
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        await shellRef
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation(kLocalServerId, '/local/Sub');
        await tester.pumpAndSettle();
        expect(find.text('inside.txt'), findsOneWidget);

        // Switch Primary to All Locations Hub -> Secondary goes Offstage (not visible).
        await tester.tap(find.text('All Locations').first);
        await tester.pumpAndSettle();
        expect(find.text('inside.txt').hitTestable(), findsNothing);

        // Switch Primary back to AlphaSite -> Secondary is STILL at /local/Sub!
        await tester.tap(find.text('AlphaSite').first);
        await tester.pumpAndSettle();
        expect(
          shellRef.read(directoryPaneProvider(BrowserPaneId.secondary)).path,
          '/local/Sub',
        );
        expect(find.text('inside.txt'), findsOneWidget);
      },
    );
  });
}
