import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/controllers/file_undo_executor.dart';
import 'package:orbis/features/browser/controllers/file_undo_models.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/src/rust/models.dart';

export 'file_undo_models.dart'
    hide
        UndoActionExecutionReport,
        computeUndoDirectoryTransitions,
        isSameUndoItemPath,
        joinUndoPath,
        undoParentDirOf;

/// Shared cross-shell session Undo/Redo controller across Mobile, Desktop
/// Primary, and Desktop Split Secondary panes.
class FileUndoNotifier extends Notifier<FileUndoState> {
  int _nextActionId = 1;

  /// Optional test hook overriding Windows/macOS/iOS/Android local
  /// case-insensitivity detection.
  @visibleForTesting
  static bool? get caseInsensitiveLocalOverride =>
      caseInsensitiveLocalPathOverride;

  /// Sets [caseInsensitiveLocalPathOverride] for headless tests.
  @visibleForTesting
  static set caseInsensitiveLocalOverride(bool? value) {
    caseInsensitiveLocalPathOverride = value;
  }

  /// True when [serverId] is local storage on an OS whose user-facing volumes
  /// are case-insensitive (Windows NTFS, macOS/iOS APFS, Android `/storage/`).
  static bool isCaseInsensitiveLocalForServer(String serverId) {
    if (serverId != kLocalServerId) return false;
    return isCaseInsensitiveLocalPlatform();
  }

  /// Resolves the safe parent directory to navigate to when [removedDir] is
  /// deleted, clamping to Android volume boundaries so navigation never escapes
  /// into unreadable `/storage/emulated`, `/storage`, or `/`.
  static String clampParentForRemovedDir({
    required String serverId,
    required String removedDir,
    required List<LocalRootEntry> localRoots,
    required bool isAndroid,
  }) {
    final normRemoved = normalizeBoundaryPath(removedDir);
    final parent = undoParentDirOf(normRemoved);
    final effectiveRoot = resolveEffectiveRootPath(
      serverId: serverId,
      currentPath: normRemoved,
      localRoots: localRoots,
      isAndroid: isAndroid,
    );
    if (effectiveRoot != '/' && !isPathWithinBoundary(parent, effectiveRoot)) {
      return effectiveRoot;
    }
    return parent;
  }

  @override
  FileUndoState build() {
    ref.listen<AsyncValue<List<ServerConfig>>>(serverListProvider, (
      previous,
      next,
    ) {
      final list = next.value;
      if (list == null) return;
      final validRemoteIds = <String>{for (final s in list) s.id};
      final prevList = previous?.value;
      final removedIds = <String>{};
      if (prevList != null) {
        for (final s in prevList) {
          if (!validRemoteIds.contains(s.id)) {
            removedIds.add(s.id);
          }
        }
      }
      for (final action in <UndoableFileAction>[
        ...state.undoStack,
        ...state.redoStack,
      ]) {
        if (action.serverId != kLocalServerId &&
            !validRemoteIds.contains(action.serverId)) {
          removedIds.add(action.serverId);
        }
      }
      for (final id in removedIds) {
        clearForServer(id);
      }
    });
    return const FileUndoState();
  }

  /// Records a reversible Move action and returns it.
  UndoableMoveAction recordMove({
    required String serverId,
    required List<UndoMoveItem> items,
  }) {
    final action = UndoableMoveAction(
      id: _nextActionId++,
      serverId: serverId,
      items: List<UndoMoveItem>.unmodifiable(items),
    );
    record(action);
    return action;
  }

  /// Records a reversible regular-file Copy action and returns it.
  UndoableCopyAction recordCopy({
    required String serverId,
    required List<UndoCopyItem> items,
  }) {
    final action = UndoableCopyAction(
      id: _nextActionId++,
      serverId: serverId,
      items: List<UndoCopyItem>.unmodifiable(items),
    );
    record(action);
    return action;
  }

  /// Records a reversible Rename action and returns it.
  UndoableRenameAction recordRename({
    required String serverId,
    required String parentDir,
    required String oldName,
    required String newName,
  }) {
    final action = UndoableRenameAction(
      id: _nextActionId++,
      serverId: serverId,
      parentDir: normalizeBoundaryPath(parentDir),
      oldName: oldName,
      newName: newName,
    );
    record(action);
    return action;
  }

  /// Records a reversible single-segment New Folder action and returns it.
  UndoableCreateFolderAction recordCreateFolder({
    required String serverId,
    required String parentDir,
    required String folderName,
  }) {
    final action = UndoableCreateFolderAction(
      id: _nextActionId++,
      serverId: serverId,
      parentDir: normalizeBoundaryPath(parentDir),
      folderName: folderName,
    );
    record(action);
    return action;
  }

  /// Pushes [action] onto the Undo stack, trimming to [kMaxUndoHistory] and
  /// clearing the Redo stack.
  void record(UndoableFileAction action) {
    if (action.id >= _nextActionId) {
      _nextActionId = action.id + 1;
    }
    final nextUndo = <UndoableFileAction>[...state.undoStack, action];
    if (nextUndo.length > kMaxUndoHistory) {
      nextUndo.removeRange(0, nextUndo.length - kMaxUndoHistory);
    }
    final transitions = computeUndoDirectoryTransitions(action, isRedo: true);
    state = state.copyWith(
      undoStack: List<UndoableFileAction>.unmodifiable(nextUndo),
      redoStack: const <UndoableFileAction>[],
      lastMutationEpoch: state.lastMutationEpoch + 1,
      lastMutationServerId: action.serverId,
      lastMutationDirs: Set<String>.unmodifiable(action.affectedDirs),
      lastRemovedDirs: const <String>{},
      lastRelocatedDirs: List<UndoRelocatedDir>.unmodifiable(
        transitions.relocatedDirs,
      ),
    );
  }

  /// Emits a cache-invalidation mutation pulse for non-undoable operations
  /// so inactive tabs drop stale snapshots and relocate moved paths.
  void notifyDirectoryMutation({
    required String serverId,
    required Iterable<String> affectedDirs,
    List<UndoRelocatedDir> relocatedDirs = const <UndoRelocatedDir>[],
  }) {
    final dirs = <String>{
      for (final d in affectedDirs) normalizeBoundaryPath(d),
    };
    if (dirs.isEmpty && relocatedDirs.isEmpty) return;
    state = state.copyWith(
      lastMutationEpoch: state.lastMutationEpoch + 1,
      lastMutationServerId: serverId,
      lastMutationDirs: Set<String>.unmodifiable(dirs),
      lastRemovedDirs: const <String>{},
      lastRelocatedDirs: List<UndoRelocatedDir>.unmodifiable(relocatedDirs),
    );
  }

  /// Removes every Undo/Redo entry targeting [serverId].
  void clearForServer(String serverId) {
    final nextUndo = state.undoStack
        .where((a) => a.serverId != serverId)
        .toList(growable: false);
    final nextRedo = state.redoStack
        .where((a) => a.serverId != serverId)
        .toList(growable: false);
    if (nextUndo.length == state.undoStack.length &&
        nextRedo.length == state.redoStack.length) {
      return;
    }
    state = state.copyWith(
      undoStack: List<UndoableFileAction>.unmodifiable(nextUndo),
      redoStack: List<UndoableFileAction>.unmodifiable(nextRedo),
    );
  }

  /// Invalidates all Undo/Redo entries whose source or destination hits any
  /// permanently deleted path (or lies within a deleted folder subtree), and
  /// atomically publishes affected, removed, and optionally relocated dirs.
  void invalidateDeletedPaths(
    String serverId,
    List<String> deletedPaths, {
    List<UndoRelocatedDir> relocatedDirs = const <UndoRelocatedDir>[],
    Iterable<String> extraAffectedDirs = const <String>[],
    List<String> extraInvalidatedPaths = const <String>[],
  }) {
    if (deletedPaths.isEmpty &&
        relocatedDirs.isEmpty &&
        extraAffectedDirs.isEmpty) {
      return;
    }
    final caseInsensitive = isCaseInsensitiveLocalForServer(serverId);
    final normDeleted = deletedPaths
        .map(normalizeBoundaryPath)
        .toList(growable: false);
    final normInvalidated = <String>[
      ...normDeleted,
      for (final extra in extraInvalidatedPaths) normalizeBoundaryPath(extra),
    ];
    bool affected(UndoableFileAction action) {
      if (action.serverId != serverId) return false;
      for (final del in normInvalidated) {
        if (action.referencesPathOrSubtree(
          del,
          caseInsensitive: caseInsensitive,
        )) {
          return true;
        }
      }
      return false;
    }

    final nextUndo = state.undoStack
        .where((a) => !affected(a))
        .toList(growable: false);
    final nextRedo = state.redoStack
        .where((a) => !affected(a))
        .toList(growable: false);
    final touchedDirs = <String>{
      for (final del in normDeleted) ...<String>[del, undoParentDirOf(del)],
      for (final d in extraAffectedDirs) normalizeBoundaryPath(d),
    };
    final removedDirs = <String>{
      for (final del in normDeleted)
        if (del != '/') del,
    };
    state = state.copyWith(
      undoStack: List<UndoableFileAction>.unmodifiable(nextUndo),
      redoStack: List<UndoableFileAction>.unmodifiable(nextRedo),
      lastMutationEpoch: state.lastMutationEpoch + 1,
      lastMutationServerId: serverId,
      lastMutationDirs: Set<String>.unmodifiable(touchedDirs),
      lastRemovedDirs: Set<String>.unmodifiable(removedDirs),
      lastRelocatedDirs: List<UndoRelocatedDir>.unmodifiable(relocatedDirs),
    );
  }

  /// Undoes the top action ONLY if its unique [UndoableFileAction.id] matches
  /// [expectedActionId].
  Future<UndoExecutionResult> undoIfTop(int expectedActionId) {
    if (state.isExecuting) {
      return Future<UndoExecutionResult>.value(
        const UndoExecutionResult(status: UndoExecutionStatus.busy),
      );
    }
    if (state.undoStack.isEmpty ||
        state.undoStack.last.id != expectedActionId) {
      return Future<UndoExecutionResult>.value(
        const UndoExecutionResult(status: UndoExecutionStatus.empty),
      );
    }
    return undo();
  }

  /// Redoes the top action ONLY if its unique [UndoableFileAction.id] matches
  /// [expectedActionId].
  Future<UndoExecutionResult> redoIfTop(int expectedActionId) {
    if (state.isExecuting) {
      return Future<UndoExecutionResult>.value(
        const UndoExecutionResult(status: UndoExecutionStatus.busy),
      );
    }
    if (state.redoStack.isEmpty ||
        state.redoStack.last.id != expectedActionId) {
      return Future<UndoExecutionResult>.value(
        const UndoExecutionResult(status: UndoExecutionStatus.empty),
      );
    }
    return redo();
  }

  /// Executes the inverse of the top action on `undoStack`.
  Future<UndoExecutionResult> undo() => _runExecution(isRedo: false);

  /// Re-executes the top action on `redoStack`.
  Future<UndoExecutionResult> redo() => _runExecution(isRedo: true);

  Future<UndoExecutionResult> _runExecution({required bool isRedo}) async {
    if (state.isExecuting) {
      return const UndoExecutionResult(status: UndoExecutionStatus.busy);
    }
    final sourceStack = isRedo ? state.redoStack : state.undoStack;
    if (sourceStack.isEmpty) {
      return const UndoExecutionResult(status: UndoExecutionStatus.empty);
    }
    final action = sourceStack.last;
    state = state.copyWith(isExecuting: true);
    try {
      final repo = ref.read(coreRepositoryProvider);
      final exec = await FileUndoExecutor.executeAction(
        repo,
        action,
        isRedo: isRedo,
        caseInsensitive: isCaseInsensitiveLocalForServer(action.serverId),
      );
      if (!ref.mounted) return exec.result;
      await _applyExecutionReport(action: action, exec: exec, isRedo: isRedo);
      return exec.result;
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(isExecuting: false);
      }
      return UndoExecutionResult(
        status: FileUndoExecutor.classifyErrorStatus(error),
        action: action,
        isRedo: isRedo,
        error: error,
      );
    }
  }

  Future<void> _applyExecutionReport({
    required UndoableFileAction action,
    required UndoActionExecutionReport exec,
    required bool isRedo,
  }) async {
    final currentSource = isRedo ? state.redoStack : state.undoStack;
    final currentTarget = isRedo ? state.undoStack : state.redoStack;

    if (exec.result.status == UndoExecutionStatus.succeeded) {
      final stillTracked = currentSource.any((a) => a.id == action.id);
      final nextSource = List<UndoableFileAction>.of(currentSource)
        ..removeWhere((a) => a.id == action.id);
      final nextTarget = List<UndoableFileAction>.of(currentTarget);
      if (stillTracked) {
        nextTarget.add(exec.updatedAction ?? action);
        if (nextTarget.length > kMaxUndoHistory) {
          nextTarget.removeRange(0, nextTarget.length - kMaxUndoHistory);
        }
      }
      final transitions = computeUndoDirectoryTransitions(
        action,
        isRedo: isRedo,
      );
      state = state.copyWith(
        undoStack: List<UndoableFileAction>.unmodifiable(
          isRedo ? nextTarget : nextSource,
        ),
        redoStack: List<UndoableFileAction>.unmodifiable(
          isRedo ? nextSource : nextTarget,
        ),
        isExecuting: false,
        lastMutationEpoch: state.lastMutationEpoch + 1,
        lastMutationServerId: action.serverId,
        lastMutationDirs: Set<String>.unmodifiable(action.affectedDirs),
        lastRemovedDirs: Set<String>.unmodifiable(transitions.removedDirs),
        lastRelocatedDirs: List<UndoRelocatedDir>.unmodifiable(
          transitions.relocatedDirs,
        ),
      );
      await _refreshAfterMutation(
        serverId: action.serverId,
        affectedDirs: action.affectedDirs,
        action: action,
        isRedo: isRedo,
        removedDirsOverride: transitions.removedDirs,
        relocatedDirsOverride: transitions.relocatedDirs,
      );
      return;
    }

    if (exec.result.status == UndoExecutionStatus.sourceMissing &&
        exec.partialAffectedDirs.isEmpty) {
      final nextSource = List<UndoableFileAction>.of(currentSource)
        ..removeWhere((a) => a.id == action.id);
      state = state.copyWith(
        undoStack: isRedo
            ? state.undoStack
            : List<UndoableFileAction>.unmodifiable(nextSource),
        redoStack: isRedo
            ? List<UndoableFileAction>.unmodifiable(nextSource)
            : state.redoStack,
        isExecuting: false,
      );
      return;
    }

    if (exec.remainingOnFailure != null ||
        exec.partialAffectedDirs.isNotEmpty) {
      final nextSource = List<UndoableFileAction>.of(currentSource);
      if (exec.remainingOnFailure != null) {
        final idx = nextSource.indexWhere((a) => a.id == action.id);
        if (idx >= 0) {
          nextSource[idx] = exec.remainingOnFailure!;
        }
      }
      final touched = exec.partialAffectedDirs;
      final partialRelocs = exec.partialRelocatedDirs;
      state = state.copyWith(
        undoStack: isRedo
            ? state.undoStack
            : List<UndoableFileAction>.unmodifiable(nextSource),
        redoStack: isRedo
            ? List<UndoableFileAction>.unmodifiable(nextSource)
            : state.redoStack,
        isExecuting: false,
        lastMutationEpoch: touched.isNotEmpty
            ? state.lastMutationEpoch + 1
            : state.lastMutationEpoch,
        lastMutationServerId: touched.isNotEmpty
            ? action.serverId
            : state.lastMutationServerId,
        lastMutationDirs: touched.isNotEmpty
            ? Set<String>.unmodifiable(touched)
            : state.lastMutationDirs,
        lastRemovedDirs: touched.isNotEmpty
            ? const <String>{}
            : state.lastRemovedDirs,
        lastRelocatedDirs: touched.isNotEmpty
            ? List<UndoRelocatedDir>.unmodifiable(partialRelocs)
            : state.lastRelocatedDirs,
      );
      if (touched.isNotEmpty) {
        await _refreshAfterMutation(
          serverId: action.serverId,
          affectedDirs: touched,
          action: action,
          isRedo: isRedo,
          removedDirsOverride: const <String>{},
          relocatedDirsOverride: partialRelocs,
        );
      }
      return;
    }

    state = state.copyWith(isExecuting: false);
  }

  Future<void> _refreshAfterMutation({
    required String serverId,
    required Set<String> affectedDirs,
    required UndoableFileAction action,
    required bool isRedo,
    Set<String>? removedDirsOverride,
    List<UndoRelocatedDir>? relocatedDirsOverride,
  }) async {
    if (!ref.mounted) return;
    final transitions =
        removedDirsOverride != null && relocatedDirsOverride != null
        ? (
            removedDirs: removedDirsOverride,
            relocatedDirs: relocatedDirsOverride,
          )
        : computeUndoDirectoryTransitions(action, isRedo: isRedo);
    final removedDirs = transitions.removedDirs;
    final relocatedDirs = transitions.relocatedDirs;

    for (final dir in affectedDirs) {
      ref
          .read(artworkCacheEpochProvider.notifier)
          .invalidate(serverId: serverId, dirPrefix: dir);
    }
    for (final dir in removedDirs) {
      ref
          .read(artworkCacheEpochProvider.notifier)
          .invalidate(serverId: serverId, dirPrefix: dir);
    }
    for (final reloc in relocatedDirs) {
      ref
          .read(artworkCacheEpochProvider.notifier)
          .invalidate(serverId: serverId, dirPrefix: reloc.oldPath);
      ref
          .read(artworkCacheEpochProvider.notifier)
          .invalidate(serverId: serverId, dirPrefix: reloc.newPath);
    }
    ref.read(storageSpaceEpochProvider.notifier).bump(serverId);

    final caseInsensitive = isCaseInsensitiveLocalForServer(serverId);
    final localRoots = ref.read(localRootsProvider);
    final isAndroid = ref.read(isAndroidHostProvider);

    for (final pane in BrowserPaneId.values) {
      if (!ref.mounted) return;
      final paneServerId = ref.read(paneServerIdProvider(pane));
      if (paneServerId != serverId) continue;
      final paneState = ref.read(directoryPaneProvider(pane));
      final normPanePath = normalizeBoundaryPath(paneState.path);
      final paneNotifier = ref.read(directoryPaneProvider(pane).notifier);

      String? matchingRemoved;
      for (final removed in removedDirs) {
        if (isSameOrInsideStrictDir(
          normPanePath,
          removed,
          caseInsensitive: caseInsensitive,
        )) {
          if (matchingRemoved == null ||
              removed.length < matchingRemoved.length) {
            matchingRemoved = removed;
          }
        }
      }
      if (matchingRemoved != null) {
        final targetParent = clampParentForRemovedDir(
          serverId: serverId,
          removedDir: matchingRemoved,
          localRoots: localRoots,
          isAndroid: isAndroid,
        );
        await paneNotifier.load(path: targetParent, refresh: true);
        continue;
      }

      final rewrittenPath = resolveRelocatedPath(
        normPanePath,
        relocatedDirs,
        caseInsensitive: caseInsensitive,
      );
      if (rewrittenPath != null) {
        await paneNotifier.load(path: rewrittenPath, refresh: true);
        continue;
      }

      final touchesPane =
          paneState.isSearching ||
          affectedDirs.any((dir) {
            final normDir = normalizeBoundaryPath(dir);
            if (caseInsensitive) {
              if (normDir.toLowerCase() == normPanePath.toLowerCase()) {
                return true;
              }
            } else if (normDir == normPanePath) {
              return true;
            }
            return isSameOrInsideStrictDir(
              normPanePath,
              normDir,
              caseInsensitive: caseInsensitive,
            );
          });
      if (touchesPane) {
        await paneNotifier.refresh();
      }
    }
  }
}

/// Shared cross-shell file-operation Undo/Redo stack provider.
final fileUndoProvider = NotifierProvider<FileUndoNotifier, FileUndoState>(
  FileUndoNotifier.new,
);

/// Evaluates whether a completed transfer [outcome] is eligible to enter the
/// shared Undo stack and records it (returning the recorded action or `null`).
Future<UndoableFileAction?> recordUndoableFileTransfer(
  WidgetRef ref, {
  required String srcServerId,
  required String dstServerId,
  required String dstDir,
  required bool isMove,
  required TransferConflictOutcome outcome,
}) {
  return recordUndoableFileTransferWith(
    undoNotifier: ref.read(fileUndoProvider.notifier),
    repo: ref.read(coreRepositoryProvider),
    srcServerId: srcServerId,
    dstServerId: dstServerId,
    dstDir: dstDir,
    isMove: isMove,
    outcome: outcome,
  );
}

/// Disposing-safe core implementation of [recordUndoableFileTransfer] that
/// operates on pre-captured [undoNotifier] and [repo] references.
Future<UndoableFileAction?> recordUndoableFileTransferWith({
  required FileUndoNotifier undoNotifier,
  required CoreRepository repo,
  required String srcServerId,
  required String dstServerId,
  required String dstDir,
  required bool isMove,
  required TransferConflictOutcome outcome,
}) async {
  final normDst = normalizeBoundaryPath(dstDir);
  final touchedDirs = <String>{
    normDst,
    for (final g in outcome.executedGroups) normalizeBoundaryPath(g.srcDir),
  };

  final movedRelocations = <UndoRelocatedDir>[
    if (isMove && srcServerId == dstServerId && outcome.queuedTasks == 0)
      for (final group in outcome.executedGroups)
        for (final item in group.items)
          if (joinUndoPath(normalizeBoundaryPath(group.srcDir), item.srcName) !=
              joinUndoPath(normDst, item.dstName))
            (
              oldPath: joinUndoPath(
                normalizeBoundaryPath(group.srcDir),
                item.srcName,
              ),
              newPath: joinUndoPath(normDst, item.dstName),
            ),
  ];

  final overwrittenDstPaths = <String>[
    for (final group in outcome.executedGroups)
      for (final item in group.items)
        if (item.overwrite) joinUndoPath(normDst, item.dstName),
  ];
  if (overwrittenDstPaths.isNotEmpty) {
    undoNotifier.invalidateDeletedPaths(
      dstServerId,
      overwrittenDstPaths,
      relocatedDirs: movedRelocations,
      extraAffectedDirs: outcome.queuedTasks == 0
          ? touchedDirs
          : const <String>{},
      extraInvalidatedPaths: movedRelocations
          .map((r) => r.oldPath)
          .toList(growable: false),
    );
    return null;
  }

  if (srcServerId != dstServerId ||
      outcome.cancelled ||
      outcome.hasError ||
      outcome.preflightProbeFailed ||
      outcome.queuedTasks > 0 ||
      outcome.executedGroups.isEmpty) {
    if (outcome.executedCount > 0 && outcome.queuedTasks == 0) {
      undoNotifier.notifyDirectoryMutation(
        serverId: dstServerId,
        affectedDirs: touchedDirs,
        relocatedDirs: movedRelocations,
      );
    }
    return null;
  }

  if (isMove) {
    final moveItems = <UndoMoveItem>[];
    for (final group in outcome.executedGroups) {
      final normSrc = normalizeBoundaryPath(group.srcDir);
      for (final item in group.items) {
        if (normSrc == normDst && item.srcName == item.dstName) continue;
        moveItems.add((
          srcDir: normSrc,
          srcName: item.srcName,
          dstDir: normDst,
          dstName: item.dstName,
        ));
      }
    }
    if (moveItems.isEmpty) return null;
    return undoNotifier.recordMove(serverId: dstServerId, items: moveItems);
  }

  return _recordSameSiteCopyUndo(
    undoNotifier: undoNotifier,
    repo: repo,
    dstServerId: dstServerId,
    normDst: normDst,
    touchedDirs: touchedDirs,
    outcome: outcome,
  );
}

Future<UndoableFileAction?> _recordSameSiteCopyUndo({
  required FileUndoNotifier undoNotifier,
  required CoreRepository repo,
  required String dstServerId,
  required String normDst,
  required Set<String> touchedDirs,
  required TransferConflictOutcome outcome,
}) async {
  final caseInsensitive = FileUndoNotifier.isCaseInsensitiveLocalForServer(
    dstServerId,
  );
  for (final group in outcome.executedGroups) {
    final normSrc = normalizeBoundaryPath(group.srcDir);
    for (final item in group.items) {
      if (isSameUndoItemPath(
        serverId: dstServerId,
        dirA: normSrc,
        nameA: item.srcName,
        dirB: normDst,
        nameB: item.dstName,
        caseInsensitive: caseInsensitive,
      )) {
        undoNotifier.notifyDirectoryMutation(
          serverId: dstServerId,
          affectedDirs: touchedDirs,
        );
        return null;
      }
    }
  }

  final dstNames = <String>[
    for (final g in outcome.executedGroups)
      for (final item in g.items) item.dstName,
  ];
  if (dstNames.isEmpty) return null;

  try {
    final hits = await repo.probeTransferConflicts(
      srcServerId: dstServerId,
      srcDir: normDst,
      dstServerId: dstServerId,
      dstDir: normDst,
      names: dstNames.toSet().toList(growable: false),
    );
    final byName = <String, TransferConflictInfo>{
      for (final h in hits) h.name: h,
    };
    final copyItems = <UndoCopyItem>[];
    for (final group in outcome.executedGroups) {
      final normSrc = normalizeBoundaryPath(group.srcDir);
      for (final item in group.items) {
        final hit = byName[item.dstName];
        if (hit == null || hit.dstIsDir) {
          undoNotifier.notifyDirectoryMutation(
            serverId: dstServerId,
            affectedDirs: touchedDirs,
          );
          return null;
        }
        copyItems.add((
          srcDir: normSrc,
          srcName: item.srcName,
          dstDir: normDst,
          dstName: item.dstName,
          size: hit.dstSize,
          modifiedAt: hit.dstModifiedAt,
        ));
      }
    }
    if (copyItems.isEmpty) return null;
    return undoNotifier.recordCopy(serverId: dstServerId, items: copyItems);
  } catch (error) {
    if (kDebugMode) {
      debugPrint('FileUndoController: copy snapshot probe failed: $error');
    }
    undoNotifier.notifyDirectoryMutation(
      serverId: dstServerId,
      affectedDirs: touchedDirs,
    );
    return null;
  }
}

SnackBar _buildActionSnackBar({
  required ScaffoldMessengerState messenger,
  required String message,
  required Duration duration,
  SnackBarAction? action,
}) {
  final accessible =
      messenger.context
          .getInheritedWidgetOfExactType<MediaQuery>()
          ?.data
          .accessibleNavigation ??
      false;
  return SnackBar(
    duration: duration,
    persist: action != null ? accessible : false,
    content: Text(message),
    action: action,
  );
}

/// Shows an `action.id`-guarded `[Undo]` SnackBar using pre-captured
/// [messenger] and [container].
void showUndoableActionSnackBarWithMessenger({
  required ScaffoldMessengerState messenger,
  required ProviderContainer container,
  required String message,
  required UndoableFileAction action,
  Duration duration = kDesktopUndoSnackBarDuration,
  bool allowRedoOnUndo = true,
}) {
  if (!messenger.mounted) return;
  final strings = container.read(appLocalizationsProvider);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      _buildActionSnackBar(
        messenger: messenger,
        message: message,
        duration: duration,
        action: SnackBarAction(
          label: strings.undoAction,
          onPressed: () {
            unawaited(
              executeFileUndoWithMessenger(
                messenger: messenger,
                container: container,
                expectedTopActionId: action.id,
                allowRedoOnUndo: allowRedoOnUndo,
              ),
            );
          },
        ),
      ),
    );
}

/// Shows an `action.id`-guarded `[Undo]` SnackBar from a live [BuildContext].
void showUndoableActionSnackBar({
  required BuildContext context,
  required WidgetRef ref,
  required String message,
  required UndoableFileAction action,
  Duration duration = kDesktopUndoSnackBarDuration,
  bool allowRedoOnUndo = true,
}) {
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final container = ProviderScope.containerOf(messenger.context, listen: false);
  showUndoableActionSnackBarWithMessenger(
    messenger: messenger,
    container: container,
    message: message,
    action: action,
    duration: duration,
    allowRedoOnUndo: allowRedoOnUndo,
  );
}

/// Executes Undo (or guarded [expectedTopActionId] Undo) via pre-captured
/// [messenger] and [container] and displays localized toast feedback.
Future<UndoExecutionResult> executeFileUndoWithMessenger({
  required ScaffoldMessengerState? messenger,
  required ProviderContainer container,
  int? expectedTopActionId,
  bool allowRedoOnUndo = true,
}) async {
  final notifier = container.read(fileUndoProvider.notifier);
  final result = expectedTopActionId != null
      ? await notifier.undoIfTop(expectedTopActionId)
      : await notifier.undo();
  if (messenger == null || !messenger.mounted) return result;
  final strings = container.read(appLocalizationsProvider);
  final msg = formatUndoExecutionFeedback(result, strings);
  if (msg != null) {
    final undoneAction = result.action;
    final currentRedoStack = container.read(fileUndoProvider).redoStack;
    final attachRedo =
        allowRedoOnUndo &&
        result.isSuccess &&
        undoneAction != null &&
        currentRedoStack.isNotEmpty &&
        currentRedoStack.last.id == undoneAction.id;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        _buildActionSnackBar(
          messenger: messenger,
          message: msg,
          duration: attachRedo
              ? kRedoSnackBarDuration
              : const Duration(seconds: 4),
          action: attachRedo
              ? SnackBarAction(
                  label: strings.redoAction,
                  onPressed: () {
                    unawaited(
                      executeFileRedoWithMessenger(
                        messenger: messenger,
                        container: container,
                        expectedTopActionId: undoneAction.id,
                      ),
                    );
                  },
                )
              : null,
        ),
      );
  }
  return result;
}

/// Executes Undo (or guarded [expectedTopActionId] Undo) and displays localized
/// toast feedback.
Future<UndoExecutionResult> executeFileUndoWithFeedback({
  required BuildContext context,
  required WidgetRef ref,
  int? expectedTopActionId,
  bool allowRedoOnUndo = true,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final container = messenger != null
      ? ProviderScope.containerOf(messenger.context, listen: false)
      : ProviderScope.containerOf(context, listen: false);
  return executeFileUndoWithMessenger(
    messenger: messenger,
    container: container,
    expectedTopActionId: expectedTopActionId,
    allowRedoOnUndo: allowRedoOnUndo,
  );
}

/// Executes Redo (or guarded [expectedTopActionId] Redo) via pre-captured
/// [messenger] and [container] and displays a plain localized confirmation toast.
Future<UndoExecutionResult> executeFileRedoWithMessenger({
  required ScaffoldMessengerState? messenger,
  required ProviderContainer container,
  int? expectedTopActionId,
}) async {
  final notifier = container.read(fileUndoProvider.notifier);
  final result = expectedTopActionId != null
      ? await notifier.redoIfTop(expectedTopActionId)
      : await notifier.redo();
  if (messenger == null || !messenger.mounted) return result;
  final strings = container.read(appLocalizationsProvider);
  final msg = formatUndoExecutionFeedback(result, strings);
  if (msg != null) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        _buildActionSnackBar(
          messenger: messenger,
          message: msg,
          duration: const Duration(seconds: 4),
        ),
      );
  }
  return result;
}

/// Executes Redo (or guarded [expectedTopActionId] Redo) and displays localized
/// toast feedback.
Future<UndoExecutionResult> executeFileRedoWithFeedback({
  required BuildContext context,
  required WidgetRef ref,
  int? expectedTopActionId,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final container = messenger != null
      ? ProviderScope.containerOf(messenger.context, listen: false)
      : ProviderScope.containerOf(context, listen: false);
  return executeFileRedoWithMessenger(
    messenger: messenger,
    container: container,
    expectedTopActionId: expectedTopActionId,
  );
}
