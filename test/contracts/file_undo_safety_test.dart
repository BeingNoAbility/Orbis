import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/browser/controllers/file_undo_controller.dart';
import 'package:orbis/features/browser/controllers/file_undo_executor.dart';
import 'package:orbis/src/rust/models.dart';

import '../fakes/fake_core_repository.dart';

class _SpyUndoCoreRepository extends FakeCoreRepository {
  _SpyUndoCoreRepository({super.tree});

  int deleteCallCount = 0;
  final List<List<ResolvedTransferItem>> recordedTransferItems =
      <List<ResolvedTransferItem>>[];
  int? overrideListTotal;
  bool forceEmptyListEntries = false;

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) async {
    final res = await super.listDirectory(
      serverId: serverId,
      path: path,
      page: page,
      perPage: perPage,
      refresh: refresh,
      password: password,
    );
    if (overrideListTotal != null || forceEmptyListEntries) {
      return DirPage(
        path: res.path,
        entries: forceEmptyListEntries ? const <FileEntry>[] : res.entries,
        total: overrideListTotal ?? res.total,
        page: res.page,
        perPage: res.perPage,
        hasMore: res.hasMore,
        fromCache: res.fromCache,
      );
    }
    return res;
  }

  @override
  Future<void> deleteItems({
    required String serverId,
    required String dirPath,
    required List<String> names,
  }) async {
    deleteCallCount += 1;
    await super.deleteItems(serverId: serverId, dirPath: dirPath, names: names);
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
    recordedTransferItems.add(List<ResolvedTransferItem>.of(items));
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

FileEntry _dirEntry(String name, String path) => FileEntry(
  name: name,
  path: path,
  isDir: true,
  size: 0,
  modifiedAt: 1714600000,
  fileType: FileType.directory,
);

FileEntry _fileEntry(
  String name,
  String path, {
  int size = 1024,
  int modifiedAt = 1714600100,
}) => FileEntry(
  name: name,
  path: path,
  isDir: false,
  size: size,
  modifiedAt: modifiedAt,
  fileType: FileType.text,
);

void main() {
  group('D-UNDO-01: Undo createFolder refuses non-empty folder', () {
    test(
      'returns folderNotEmpty and issues zero deletes when entries exist',
      () async {
        final repo = _SpyUndoCoreRepository(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dirEntry('NewFolder', '/NewFolder')],
            '/NewFolder': <FileEntry>[
              _fileEntry('child.txt', '/NewFolder/child.txt'),
            ],
          },
        );
        addTearDown(repo.dispose);

        const action = UndoableCreateFolderAction(
          id: 1,
          serverId: 'srv-openlist',
          parentDir: '/',
          folderName: 'NewFolder',
        );
        final report = await FileUndoExecutor.executeAction(
          repo,
          action,
          isRedo: false,
          caseInsensitive: false,
        );

        expect(report.result.status, UndoExecutionStatus.folderNotEmpty);
        expect(repo.deleteCallCount, 0);
      },
    );

    test('returns folderNotEmpty when page.total > 0 even if entries list is empty', () async {
      final repo =
          _SpyUndoCoreRepository(
              tree: <String, List<FileEntry>>{
                '/': <FileEntry>[_dirEntry('NewFolder', '/NewFolder')],
                '/NewFolder': const <FileEntry>[],
              },
            )
            ..forceEmptyListEntries = true
            ..overrideListTotal = 1;
      addTearDown(repo.dispose);

      const action = UndoableCreateFolderAction(
        id: 2,
        serverId: 'srv-openlist',
        parentDir: '/',
        folderName: 'NewFolder',
      );
      final report = await FileUndoExecutor.executeAction(
        repo,
        action,
        isRedo: false,
        caseInsensitive: false,
      );

      expect(report.result.status, UndoExecutionStatus.folderNotEmpty);
      expect(repo.deleteCallCount, 0);
    });

    test('deletes folder cleanly when verified empty', () async {
      final repo = _SpyUndoCoreRepository(
        tree: <String, List<FileEntry>>{
          '/': <FileEntry>[_dirEntry('EmptyDir', '/EmptyDir')],
          '/EmptyDir': const <FileEntry>[],
        },
      );
      addTearDown(repo.dispose);

      const action = UndoableCreateFolderAction(
        id: 3,
        serverId: 'srv-openlist',
        parentDir: '/',
        folderName: 'EmptyDir',
      );
      final report = await FileUndoExecutor.executeAction(
        repo,
        action,
        isRedo: false,
        caseInsensitive: false,
      );

      expect(report.result.status, UndoExecutionStatus.succeeded);
      expect(repo.deleteCallCount, 1);
    });
  });

  group(
    'D-UNDO-02: Undo createFolder rejects missing target or file replacement',
    () {
      test(
        'returns sourceMissing when folder was replaced by a regular file',
        () async {
          final repo = _SpyUndoCoreRepository(
            tree: <String, List<FileEntry>>{
              '/': <FileEntry>[_fileEntry('Target', '/Target')],
            },
          );
          addTearDown(repo.dispose);

          const action = UndoableCreateFolderAction(
            id: 4,
            serverId: 'srv-openlist',
            parentDir: '/',
            folderName: 'Target',
          );
          final report = await FileUndoExecutor.executeAction(
            repo,
            action,
            isRedo: false,
            caseInsensitive: false,
          );

          expect(report.result.status, UndoExecutionStatus.sourceMissing);
          expect(repo.deleteCallCount, 0);
        },
      );

      test('returns sourceMissing when folder no longer exists', () async {
        final repo = _SpyUndoCoreRepository(
          tree: <String, List<FileEntry>>{'/': const <FileEntry>[]},
        );
        addTearDown(repo.dispose);

        const action = UndoableCreateFolderAction(
          id: 5,
          serverId: 'srv-openlist',
          parentDir: '/',
          folderName: 'GhostDir',
        );
        final report = await FileUndoExecutor.executeAction(
          repo,
          action,
          isRedo: false,
          caseInsensitive: false,
        );

        expect(report.result.status, UndoExecutionStatus.sourceMissing);
        expect(repo.deleteCallCount, 0);
      });
    },
  );

  group('D-UNDO-03: Strict directory containment in file_undo_models', () {
    test(
      'isSameOrInsideStrictDir enforces segment boundaries and excludes root',
      () {
        expect(
          isSameOrInsideStrictDir(
            '/Movies/a.mkv',
            '/Movies',
            caseInsensitive: false,
          ),
          isTrue,
        );
        expect(
          isSameOrInsideStrictDir('/Movies', '/Movies', caseInsensitive: false),
          isTrue,
        );
        expect(
          isSameOrInsideStrictDir(
            '/Movies2/a.mkv',
            '/Movies',
            caseInsensitive: false,
          ),
          isFalse,
        );
        expect(
          isSameOrInsideStrictDir(
            '/movies/a.mkv',
            '/Movies',
            caseInsensitive: false,
          ),
          isFalse,
        );
        expect(
          isSameOrInsideStrictDir(
            '/movies/a.mkv',
            '/Movies',
            caseInsensitive: true,
          ),
          isTrue,
        );
        expect(
          isSameOrInsideStrictDir('/Movies/a.mkv', '/', caseInsensitive: false),
          isFalse,
        );
      },
    );
  });

  group(
    'D-UNDO-04: invalidateDeletedPaths prunes affected undo/redo history',
    () {
      test('removes actions targeting deleted path or subtree while keeping siblings', () {
        final repo = _SpyUndoCoreRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(fileUndoProvider.notifier);
        final affectedMove = notifier.recordMove(
          serverId: 'srv-openlist',
          items: const <UndoMoveItem>[
            (
              srcDir: '/Movies/2025',
              srcName: 'a.mkv',
              dstDir: '/Archive',
              dstName: 'a.mkv',
            ),
          ],
        );
        final unrelatedRename = notifier.recordRename(
          serverId: 'srv-openlist',
          parentDir: '/Movies2',
          oldName: 'b.mkv',
          newName: 'c.mkv',
        );
        final otherServerAction = notifier.recordCreateFolder(
          serverId: 'srv-other',
          parentDir: '/Movies',
          folderName: 'Sub',
        );

        expect(container.read(fileUndoProvider).undoStack.length, 3);

        notifier.invalidateDeletedPaths('srv-openlist', const <String>[
          '/Movies',
        ]);

        final remainingIds = container
            .read(fileUndoProvider)
            .undoStack
            .map((a) => a.id)
            .toList();
        expect(remainingIds, isNot(contains(affectedMove.id)));
        expect(remainingIds, contains(unrelatedRename.id));
        expect(remainingIds, contains(otherServerAction.id));
      });
    },
  );

  group('D-UNDO-05: Move undo/redo and copy redo enforce overwrite: false', () {
    test('move undo refuses silent overwrite when original destination is occupied', () async {
      final repo = _SpyUndoCoreRepository(
        tree: <String, List<FileEntry>>{
          '/Src': <FileEntry>[_fileEntry('doc.txt', '/Src/doc.txt')],
          '/Dst': <FileEntry>[_fileEntry('doc.txt', '/Dst/doc.txt')],
        },
      );
      addTearDown(repo.dispose);

      const action = UndoableMoveAction(
        id: 10,
        serverId: 'srv-openlist',
        items: <UndoMoveItem>[
          (
            srcDir: '/Src',
            srcName: 'doc.txt',
            dstDir: '/Dst',
            dstName: 'doc.txt',
          ),
        ],
      );
      final report = await FileUndoExecutor.executeAction(
        repo,
        action,
        isRedo: false,
        caseInsensitive: false,
      );

      expect(report.result.status, UndoExecutionStatus.conflict);
      expect(repo.recordedTransferItems, isEmpty);
    });

    test(
      'move undo passes overwrite: false on every ResolvedTransferItem',
      () async {
        final repo = _SpyUndoCoreRepository(
          tree: <String, List<FileEntry>>{
            '/Src': const <FileEntry>[],
            '/Dst': <FileEntry>[_fileEntry('doc.txt', '/Dst/doc.txt')],
          },
        );
        addTearDown(repo.dispose);

        const action = UndoableMoveAction(
          id: 11,
          serverId: 'srv-openlist',
          items: <UndoMoveItem>[
            (
              srcDir: '/Src',
              srcName: 'doc.txt',
              dstDir: '/Dst',
              dstName: 'doc.txt',
            ),
          ],
        );
        final report = await FileUndoExecutor.executeAction(
          repo,
          action,
          isRedo: false,
          caseInsensitive: false,
        );

        expect(report.result.status, UndoExecutionStatus.succeeded);
        expect(repo.recordedTransferItems, hasLength(1));
        expect(repo.recordedTransferItems.single.single.overwrite, isFalse);
      },
    );

    test(
      'copy redo passes overwrite: false and refuses conflict overwrite',
      () async {
        final repo = _SpyUndoCoreRepository(
          tree: <String, List<FileEntry>>{
            '/Src': <FileEntry>[_fileEntry('note.txt', '/Src/note.txt')],
            '/Dst': const <FileEntry>[],
          },
        );
        addTearDown(repo.dispose);

        const action = UndoableCopyAction(
          id: 12,
          serverId: 'srv-openlist',
          items: <UndoCopyItem>[
            (
              srcDir: '/Src',
              srcName: 'note.txt',
              dstDir: '/Dst',
              dstName: 'note.txt',
              size: 1024,
              modifiedAt: 1714600100,
            ),
          ],
        );
        final okReport = await FileUndoExecutor.executeAction(
          repo,
          action,
          isRedo: true,
          caseInsensitive: false,
        );
        expect(okReport.result.status, UndoExecutionStatus.succeeded);
        expect(repo.recordedTransferItems.single.single.overwrite, isFalse);

        // Re-running copy redo now that /Dst/note.txt exists must return conflict.
        final conflictReport = await FileUndoExecutor.executeAction(
          repo,
          action,
          isRedo: true,
          caseInsensitive: false,
        );
        expect(conflictReport.result.status, UndoExecutionStatus.conflict);
      },
    );
  });
}
