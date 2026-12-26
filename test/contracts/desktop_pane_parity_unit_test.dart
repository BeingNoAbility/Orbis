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
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_mutation_sync.dart';
import 'package:orbis/src/rust/models.dart';

import '../fakes/fake_core_repository.dart';

FileEntry _file(String path) => FileEntry(
  name: path.split('/').where((s) => s.isNotEmpty).last,
  path: path,
  isDir: false,
  size: 64,
  modifiedAt: 100,
  fileType: FileType.text,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('D-MENU-01: Unified entry menu multi-select target forwarding', () {
    for (final paneId in BrowserPaneId.values) {
      testWidgets(
        '${paneId.name}: DesktopEntryMenuAction.delete forwards ALL selected targets',
        (tester) async {
          final a = _file('/local/a.txt');
          final b = _file('/local/b.txt');
          final c = _file('/local/c.txt');
          final repo = FakeCoreRepository(
            tree: <String, List<FileEntry>>{
              '/local': <FileEntry>[a, b, c],
            },
          );
          final trashed = <List<String>>[];
          final container = ProviderContainer(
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
              osTrashHandlerProvider.overrideWithValue((paths) async {
                trashed.add(List<String>.of(paths));
              }),
            ],
          );
          // LIFO tearDown: dispose container first so stream listeners cancel
          // before repo.dispose() closes its StreamControllers.
          addTearDown(repo.dispose);
          addTearDown(container.dispose);

          late WidgetRef capturedRef;
          late BuildContext capturedCtx;

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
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
          await tester.pump();
          await container
              .read(directoryPaneProvider(paneId).notifier)
              .openLocation(kLocalServerId, '/local');

          await dispatchDesktopEntryMenuAction(
            context: capturedCtx,
            ref: capturedRef,
            action: DesktopEntryMenuAction.delete,
            menu: DesktopPaneEntryMenuContext(
              paneId: paneId,
              serverId: kLocalServerId,
              entry: a,
              perms: defaultAccountPermissions,
              showInspect: paneId == BrowserPaneId.primary,
              canCopyToOtherPane: false,
              canMoveToOtherPane: false,
              copyToOtherLabel: 'Copy',
              moveToOtherLabel: 'Move',
              getSelectedEntries: (_) => <FileEntry>[a, b, c],
              onOpen: (_) {},
              onPreview: (_) {},
              onPasteClipboard: () async {},
              onPromptMoveOrCopy: (_, {required isCopy}) async {},
              onTransferToOtherPane: (_, {required isMove}) async {},
              onClearSelection: () {},
            ),
          );
          await tester.pump();

          expect(trashed, hasLength(1));
          expect(trashed.single, <String>[
            '/local/a.txt',
            '/local/b.txt',
            '/local/c.txt',
          ]);
        },
      );
    }
  });

  group('D-UNDO-06: Overwrite-move emits relocatedDirs for panes & tabs', () {
    test(
      'recordUndoableFileTransferWith emits moved source relocation',
      () async {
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

        final state = container.read(fileUndoProvider);
        expect(state.lastRemovedDirs, contains('/b/dst_dir'));
        expect(
          state.lastRelocatedDirs,
          contains((oldPath: '/a/src_dir', newPath: '/b/dst_dir')),
        );

        final secRes = reconcileSecondaryPaneState(
          currentServerId: 'srv-1',
          livePanePath: '/a/src_dir/sub',
          trackedLocation: (serverId: 'srv-1', path: '/a/src_dir/sub'),
          backStack: <SecondaryPaneLocation>[],
          forwardStack: <SecondaryPaneLocation>[],
          mutationServerId: 'srv-1',
          removedDirs: state.lastRemovedDirs,
          relocatedDirs: state.lastRelocatedDirs,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
          caseInsensitive: false,
        );
        expect(secRes.targetPath, '/b/dst_dir/sub');
      },
    );
  });
}
