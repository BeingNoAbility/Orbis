import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;
import 'package:orbis/l10n/app_localizations.dart';

/// Maximum number of reversible file actions retained per session.
const int kMaxUndoHistory = 20;

/// Default SnackBar duration for Desktop `[Undo]` prompts.
const Duration kDesktopUndoSnackBarDuration = Duration(seconds: 5);

/// Default SnackBar duration for Mobile `[Undo]` prompts (wider window for
/// touch ergonomics).
const Duration kMobileUndoSnackBarDuration = Duration(seconds: 6);

/// Default SnackBar duration for post-Undo `[Redo]` recovery prompts.
const Duration kRedoSnackBarDuration = Duration(seconds: 5);

/// One moved item inside an [UndoableMoveAction].
typedef UndoMoveItem = ({
  String srcDir,
  String srcName,
  String dstDir,
  String dstName,
});

/// One copied regular file inside an [UndoableCopyAction], carrying the freshly
/// created destination file's `(size, modifiedAt)` snapshot so Undo refuses to
/// permanently delete any copy modified externally.
typedef UndoCopyItem = ({
  String srcDir,
  String srcName,
  String dstDir,
  String dstName,
  int size,
  int modifiedAt,
});

/// Directory relocation `(oldPath -> newPath)` emitted when a Rename or Move
/// (or its Undo/Redo) moves a path that may be open in a pane or tab history.
typedef UndoRelocatedDir = ({String oldPath, String newPath});

String _joinUndoPath(String dir, String name) {
  final normDir = normalizeBoundaryPath(dir);
  return normDir == '/' ? '/$name' : '$normDir/$name';
}

/// True when [path] equals [targetDir] or resides inside [targetDir] on a
/// path-segment boundary. Strictly returns `false` when [targetDir] is `'/'`
/// so root-level mutations never treat the entire filesystem as removed or
/// relocated.
bool isSameOrInsideStrictDir(
  String path,
  String targetDir, {
  required bool caseInsensitive,
}) {
  final normPath = normalizeBoundaryPath(path);
  final normTarget = normalizeBoundaryPath(targetDir);
  if (normTarget == '/') return false;
  final pathSegs = normPath.split('/').where((s) => s.isNotEmpty).toList();
  final targetSegs = normTarget.split('/').where((s) => s.isNotEmpty).toList();
  if (targetSegs.isEmpty || pathSegs.length < targetSegs.length) return false;
  for (var i = 0; i < targetSegs.length; i += 1) {
    final matches = caseInsensitive
        ? pathSegs[i].toLowerCase() == targetSegs[i].toLowerCase()
        : pathSegs[i] == targetSegs[i];
    if (!matches) return false;
  }
  return true;
}

/// Rewrites [path] if it equals or sits inside [oldDir] (strictly excluding `'/'`)
/// onto [newDir], preserving any relative descendant segments verbatim.
String? rewritePathUnderRelocatedDir(
  String path, {
  required String oldDir,
  required String newDir,
  required bool caseInsensitive,
}) {
  final normPath = normalizeBoundaryPath(path);
  final normOld = normalizeBoundaryPath(oldDir);
  final normNew = normalizeBoundaryPath(newDir);
  if (normOld == '/') return null;
  final pathSegs = normPath.split('/').where((s) => s.isNotEmpty).toList();
  final oldSegs = normOld.split('/').where((s) => s.isNotEmpty).toList();
  if (oldSegs.isEmpty || pathSegs.length < oldSegs.length) return null;
  for (var i = 0; i < oldSegs.length; i += 1) {
    final matches = caseInsensitive
        ? pathSegs[i].toLowerCase() == oldSegs[i].toLowerCase()
        : pathSegs[i] == oldSegs[i];
    if (!matches) return null;
  }
  final remainder = pathSegs.sublist(oldSegs.length);
  if (remainder.isEmpty) return normNew;
  return normalizeBoundaryPath(
    normNew == '/'
        ? '/${remainder.join('/')}'
        : '$normNew/${remainder.join('/')}',
  );
}

/// Rewrites [path] against the most specific (longest `oldPath`) matching
/// relocation in [relocatedDirs], returning `null` if none match or if the
/// rewritten path is unchanged.
String? resolveRelocatedPath(
  String path,
  Iterable<UndoRelocatedDir> relocatedDirs, {
  required bool caseInsensitive,
}) {
  final normPath = normalizeBoundaryPath(path);
  String? bestCandidate;
  var bestOldLen = -1;
  for (final reloc in relocatedDirs) {
    final normOld = normalizeBoundaryPath(reloc.oldPath);
    final candidate = rewritePathUnderRelocatedDir(
      normPath,
      oldDir: normOld,
      newDir: reloc.newPath,
      caseInsensitive: caseInsensitive,
    );
    if (candidate != null &&
        candidate != normPath &&
        normOld.length > bestOldLen) {
      bestOldLen = normOld.length;
      bestCandidate = candidate;
    }
  }
  return bestCandidate;
}

bool _isSameOrInsideDeletedPath(
  String candidate,
  String deletedPath, {
  required bool caseInsensitive,
}) {
  final normDel = normalizeBoundaryPath(deletedPath);
  if (normDel == '/') return true;
  return isSameOrInsideStrictDir(
    candidate,
    normDel,
    caseInsensitive: caseInsensitive,
  );
}

/// Base class for in-session cross-shell file actions supported by Undo/Redo.
@immutable
sealed class UndoableFileAction {
  /// Creates an undoable file action.
  const UndoableFileAction({required this.id, required this.serverId});

  /// Monotonically increasing session-unique action identifier (guards Toast Undo/Redo).
  final int id;

  /// Owning server ID (`kLocalServerId` or configured remote site ID).
  final String serverId;

  /// All parent directory paths affected by this action.
  Set<String> get affectedDirs;

  /// True when any source or destination path referenced by this action equals
  /// or resides inside [deletedPath].
  bool referencesPathOrSubtree(
    String deletedPath, {
    required bool caseInsensitive,
  });
}

/// Reversible same-site or local Move batch (supports multi-parent search moves
/// and Keep-Both auto-renamed destinations).
@immutable
class UndoableMoveAction extends UndoableFileAction {
  /// Creates a reversible Move action.
  const UndoableMoveAction({
    required super.id,
    required super.serverId,
    required this.items,
  });

  /// Individual `(srcDir, srcName) -> (dstDir, dstName)` moves.
  final List<UndoMoveItem> items;

  @override
  Set<String> get affectedDirs => <String>{
    for (final item in items) ...<String>[
      normalizeBoundaryPath(item.srcDir),
      normalizeBoundaryPath(item.dstDir),
    ],
  };

  @override
  bool referencesPathOrSubtree(
    String deletedPath, {
    required bool caseInsensitive,
  }) {
    for (final item in items) {
      final srcPath = _joinUndoPath(item.srcDir, item.srcName);
      final dstPath = _joinUndoPath(item.dstDir, item.dstName);
      if (_isSameOrInsideDeletedPath(
            srcPath,
            deletedPath,
            caseInsensitive: caseInsensitive,
          ) ||
          _isSameOrInsideDeletedPath(
            dstPath,
            deletedPath,
            caseInsensitive: caseInsensitive,
          )) {
        return true;
      }
    }
    return false;
  }
}

/// Reversible same-site or local Copy batch of **regular files only**
/// (directories are strictly excluded to prevent silent recursive deletes).
@immutable
class UndoableCopyAction extends UndoableFileAction {
  /// Creates a reversible regular-file Copy action.
  const UndoableCopyAction({
    required super.id,
    required super.serverId,
    required this.items,
  });

  /// Individual copied regular files with post-copy `(size, modifiedAt)` snapshots.
  final List<UndoCopyItem> items;

  @override
  Set<String> get affectedDirs => <String>{
    for (final item in items) ...<String>[
      normalizeBoundaryPath(item.srcDir),
      normalizeBoundaryPath(item.dstDir),
    ],
  };

  @override
  bool referencesPathOrSubtree(
    String deletedPath, {
    required bool caseInsensitive,
  }) {
    for (final item in items) {
      final srcPath = _joinUndoPath(item.srcDir, item.srcName);
      final dstPath = _joinUndoPath(item.dstDir, item.dstName);
      if (_isSameOrInsideDeletedPath(
            srcPath,
            deletedPath,
            caseInsensitive: caseInsensitive,
          ) ||
          _isSameOrInsideDeletedPath(
            dstPath,
            deletedPath,
            caseInsensitive: caseInsensitive,
          )) {
        return true;
      }
    }
    return false;
  }
}

/// Reversible single-entry Rename action (supports search-mode cross-subfolder
/// renames and Windows/macOS/iOS/Android case-only renames).
@immutable
class UndoableRenameAction extends UndoableFileAction {
  /// Creates a reversible Rename action.
  const UndoableRenameAction({
    required super.id,
    required super.serverId,
    required this.parentDir,
    required this.oldName,
    required this.newName,
  });

  /// Normalized parent directory containing the renamed item.
  final String parentDir;

  /// Original name before rename.
  final String oldName;

  /// New name after rename.
  final String newName;

  @override
  Set<String> get affectedDirs => <String>{normalizeBoundaryPath(parentDir)};

  @override
  bool referencesPathOrSubtree(
    String deletedPath, {
    required bool caseInsensitive,
  }) {
    final oldPath = _joinUndoPath(parentDir, oldName);
    final newPath = _joinUndoPath(parentDir, newName);
    return _isSameOrInsideDeletedPath(
          oldPath,
          deletedPath,
          caseInsensitive: caseInsensitive,
        ) ||
        _isSameOrInsideDeletedPath(
          newPath,
          deletedPath,
          caseInsensitive: caseInsensitive,
        );
  }
}

/// Reversible newly created single-segment empty folder action.
@immutable
class UndoableCreateFolderAction extends UndoableFileAction {
  /// Creates a reversible New Folder action.
  const UndoableCreateFolderAction({
    required super.id,
    required super.serverId,
    required this.parentDir,
    required this.folderName,
  });

  /// Normalized parent directory where [folderName] was created.
  final String parentDir;

  /// Newly created single-segment directory name.
  final String folderName;

  @override
  Set<String> get affectedDirs => <String>{normalizeBoundaryPath(parentDir)};

  @override
  bool referencesPathOrSubtree(
    String deletedPath, {
    required bool caseInsensitive,
  }) {
    final folderPath = _joinUndoPath(parentDir, folderName);
    return _isSameOrInsideDeletedPath(
      folderPath,
      deletedPath,
      caseInsensitive: caseInsensitive,
    );
  }
}

/// Outcome category for an Undo or Redo attempt.
enum UndoExecutionStatus {
  /// Nothing available to undo/redo (or top action ID mismatch on Toast Undo/Redo).
  empty,

  /// Another Undo/Redo execution is already in flight.
  busy,

  /// Inverse/forward operation completed safely and views were refreshed.
  succeeded,

  /// Source item no longer exists (stale entry automatically popped).
  sourceMissing,

  /// Target name already exists (entry kept on top; never overwrites).
  conflict,

  /// Newly created folder is no longer empty (refused to delete).
  folderNotEmpty,

  /// Copied file's size or modified time changed externally (refused to delete).
  modifiedExternally,

  /// Destination is read-only or core returned permission denied.
  permissionDenied,

  /// Unexpected core or network error.
  failed,
}

/// Structured execution result returned by [FileUndoNotifier.undo] / [redo].
@immutable
class UndoExecutionResult {
  /// Creates a result.
  const UndoExecutionResult({
    required this.status,
    this.action,
    this.isRedo = false,
    this.detail,
  });

  /// Status code.
  final UndoExecutionStatus status;

  /// Action attempted, if any.
  final UndoableFileAction? action;

  /// True for Redo, false for Undo.
  final bool isRedo;

  /// Optional raw error detail for [UndoExecutionStatus.failed].
  final String? detail;

  /// True when [status] is [UndoExecutionStatus.succeeded].
  bool get isSuccess => status == UndoExecutionStatus.succeeded;
}

/// Immutable snapshot of the shared cross-shell session Undo/Redo stacks.
@immutable
class FileUndoState {
  /// Creates an undo state snapshot.
  const FileUndoState({
    this.undoStack = const <UndoableFileAction>[],
    this.redoStack = const <UndoableFileAction>[],
    this.isExecuting = false,
    this.lastMutationEpoch = 0,
    this.lastMutationServerId,
    this.lastMutationDirs = const <String>{},
    this.lastRemovedDirs = const <String>{},
    this.lastRelocatedDirs = const <UndoRelocatedDir>[],
  });

  /// Stack of actions available for Undo (last element = most recent).
  final List<UndoableFileAction> undoStack;

  /// Stack of undone actions available for Redo (last element = next to redo).
  final List<UndoableFileAction> redoStack;

  /// Re-entrancy lock while an Undo/Redo RPC sequence is running.
  final bool isExecuting;

  /// Monotonic counter bumped whenever file mutations/undo/redo occur so
  /// adaptive shells can invalidate stale cached snapshots and sync nav stacks.
  final int lastMutationEpoch;

  /// Server ID touched by the latest mutation (if any).
  final String? lastMutationServerId;

  /// Normalized directory paths touched by the latest mutation.
  final Set<String> lastMutationDirs;

  /// Normalized directory paths removed during the latest mutation (never `'/'`).
  final Set<String> lastRemovedDirs;

  /// Directory relocations `(oldPath -> newPath)` performed during the latest
  /// mutation (never `'/'`), allowing shells to rewrite tab paths & nav stacks.
  final List<UndoRelocatedDir> lastRelocatedDirs;

  /// Whether at least one action can be undone.
  bool get canUndo => undoStack.isNotEmpty && !isExecuting;

  /// Whether at least one action can be redone.
  bool get canRedo => redoStack.isNotEmpty && !isExecuting;

  /// Copy with overrides.
  FileUndoState copyWith({
    List<UndoableFileAction>? undoStack,
    List<UndoableFileAction>? redoStack,
    bool? isExecuting,
    int? lastMutationEpoch,
    String? lastMutationServerId,
    Set<String>? lastMutationDirs,
    Set<String>? lastRemovedDirs,
    List<UndoRelocatedDir>? lastRelocatedDirs,
  }) => FileUndoState(
    undoStack: undoStack ?? this.undoStack,
    redoStack: redoStack ?? this.redoStack,
    isExecuting: isExecuting ?? this.isExecuting,
    lastMutationEpoch: lastMutationEpoch ?? this.lastMutationEpoch,
    lastMutationServerId: lastMutationServerId ?? this.lastMutationServerId,
    lastMutationDirs: lastMutationDirs ?? this.lastMutationDirs,
    lastRemovedDirs: lastRemovedDirs ?? this.lastRemovedDirs,
    lastRelocatedDirs: lastRelocatedDirs ?? this.lastRelocatedDirs,
  );
}

/// Shared cross-shell session Undo/Redo controller across Mobile, Desktop
/// Primary, and Desktop Split Secondary panes.
class FileUndoNotifier extends Notifier<FileUndoState> {
  int _nextActionId = 1;

  /// Optional test hook overriding Windows/macOS/iOS/Android local
  /// case-insensitivity detection.
  @visibleForTesting
  static bool? caseInsensitiveLocalOverride;

  /// True when [serverId] is local storage on an OS whose user-facing volumes
  /// are case-insensitive (Windows NTFS, macOS/iOS APFS, Android `/storage/`).
  static bool isCaseInsensitiveLocalForServer(String serverId) {
    if (serverId != kLocalServerId) return false;
    final override = caseInsensitiveLocalOverride;
    if (override != null) return override;
    return !kIsWeb &&
        (Platform.isWindows ||
            Platform.isMacOS ||
            Platform.isIOS ||
            Platform.isAndroid);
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
    final parent = _parentDirOf(normRemoved);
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
      // Also prune any stacked remote server ID that no longer exists.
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

  /// Records a reversible Move action and returns it (with its unique [UndoableFileAction.id]).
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
    final transitions = _computeDirectoryTransitions(action, isRedo: true);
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
  /// (e.g. Overwrite transfers or folder copies) so inactive tabs drop stale snapshots.
  void notifyDirectoryMutation({
    required String serverId,
    required Iterable<String> affectedDirs,
  }) {
    final dirs = <String>{
      for (final d in affectedDirs) normalizeBoundaryPath(d),
    };
    if (dirs.isEmpty) return;
    state = state.copyWith(
      lastMutationEpoch: state.lastMutationEpoch + 1,
      lastMutationServerId: serverId,
      lastMutationDirs: Set<String>.unmodifiable(dirs),
      lastRemovedDirs: const <String>{},
      lastRelocatedDirs: const <UndoRelocatedDir>[],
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
  /// permanently deleted path (or lies within a deleted folder subtree).
  void invalidateDeletedPaths(String serverId, List<String> deletedPaths) {
    if (deletedPaths.isEmpty) return;
    final caseInsensitive = isCaseInsensitiveLocalForServer(serverId);
    final normDeleted = deletedPaths
        .map(normalizeBoundaryPath)
        .toList(growable: false);
    bool affected(UndoableFileAction action) {
      if (action.serverId != serverId) return false;
      for (final del in normDeleted) {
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
      for (final del in normDeleted) ...<String>[del, _parentDirOf(del)],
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
      lastRelocatedDirs: const <UndoRelocatedDir>[],
    );
  }

  /// Undoes the top action ONLY if its unique [UndoableFileAction.id] matches
  /// [expectedActionId] (prevents stale Toast Undo buttons from undoing newer ops).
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
  /// [expectedActionId] (prevents stale Toast Redo buttons from redoing newer ops).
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
  Future<UndoExecutionResult> undo() async {
    if (state.isExecuting) {
      return const UndoExecutionResult(status: UndoExecutionStatus.busy);
    }
    if (state.undoStack.isEmpty) {
      return const UndoExecutionResult(status: UndoExecutionStatus.empty);
    }
    final action = state.undoStack.last;
    state = state.copyWith(isExecuting: true);
    try {
      final exec = await _executeAction(action, isRedo: false);
      if (!ref.mounted) return exec.result;
      if (exec.result.status == UndoExecutionStatus.succeeded) {
        final stillTracked = state.undoStack.any((a) => a.id == action.id);
        final nextUndo = List<UndoableFileAction>.of(state.undoStack)
          ..removeWhere((a) => a.id == action.id);
        final nextRedo = List<UndoableFileAction>.of(state.redoStack);
        if (stillTracked) {
          nextRedo.add(exec.updatedAction ?? action);
          if (nextRedo.length > kMaxUndoHistory) {
            nextRedo.removeRange(0, nextRedo.length - kMaxUndoHistory);
          }
        }
        final transitions = _computeDirectoryTransitions(action, isRedo: false);
        state = state.copyWith(
          undoStack: List<UndoableFileAction>.unmodifiable(nextUndo),
          redoStack: List<UndoableFileAction>.unmodifiable(nextRedo),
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
          isRedo: false,
          removedDirsOverride: transitions.removedDirs,
          relocatedDirsOverride: transitions.relocatedDirs,
        );
      } else if (exec.result.status == UndoExecutionStatus.sourceMissing &&
          exec.partialAffectedDirs.isEmpty) {
        // Pop stale action by ID so earlier valid history is never permanently
        // blocked and concurrent mutations cannot cause a RangeError or wrong pop.
        final nextUndo = List<UndoableFileAction>.of(state.undoStack)
          ..removeWhere((a) => a.id == action.id);
        state = state.copyWith(
          undoStack: List<UndoableFileAction>.unmodifiable(nextUndo),
          isExecuting: false,
        );
      } else if (exec.remainingOnFailure != null ||
          exec.partialAffectedDirs.isNotEmpty) {
        final nextUndo = List<UndoableFileAction>.of(state.undoStack);
        if (exec.remainingOnFailure != null) {
          final idx = nextUndo.indexWhere((a) => a.id == action.id);
          if (idx >= 0) {
            nextUndo[idx] = exec.remainingOnFailure!;
          }
        }
        final touched = exec.partialAffectedDirs;
        final partialRelocs = exec.partialRelocatedDirs;
        state = state.copyWith(
          undoStack: List<UndoableFileAction>.unmodifiable(nextUndo),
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
            isRedo: false,
            removedDirsOverride: const <String>{},
            relocatedDirsOverride: partialRelocs,
          );
        }
      } else {
        state = state.copyWith(isExecuting: false);
      }
      return exec.result;
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(isExecuting: false);
      }
      return UndoExecutionResult(
        status: _classifyErrorStatus(error),
        action: action,
        isRedo: false,
        detail: error.toString(),
      );
    }
  }

  /// Re-executes the top action on `redoStack`.
  Future<UndoExecutionResult> redo() async {
    if (state.isExecuting) {
      return const UndoExecutionResult(status: UndoExecutionStatus.busy);
    }
    if (state.redoStack.isEmpty) {
      return const UndoExecutionResult(status: UndoExecutionStatus.empty);
    }
    final action = state.redoStack.last;
    state = state.copyWith(isExecuting: true);
    try {
      final exec = await _executeAction(action, isRedo: true);
      if (!ref.mounted) return exec.result;
      if (exec.result.status == UndoExecutionStatus.succeeded) {
        final stillTracked = state.redoStack.any((a) => a.id == action.id);
        final nextRedo = List<UndoableFileAction>.of(state.redoStack)
          ..removeWhere((a) => a.id == action.id);
        final nextUndo = List<UndoableFileAction>.of(state.undoStack);
        if (stillTracked) {
          nextUndo.add(exec.updatedAction ?? action);
          if (nextUndo.length > kMaxUndoHistory) {
            nextUndo.removeRange(0, nextUndo.length - kMaxUndoHistory);
          }
        }
        final transitions = _computeDirectoryTransitions(action, isRedo: true);
        state = state.copyWith(
          undoStack: List<UndoableFileAction>.unmodifiable(nextUndo),
          redoStack: List<UndoableFileAction>.unmodifiable(nextRedo),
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
          isRedo: true,
          removedDirsOverride: transitions.removedDirs,
          relocatedDirsOverride: transitions.relocatedDirs,
        );
      } else if (exec.result.status == UndoExecutionStatus.sourceMissing &&
          exec.partialAffectedDirs.isEmpty) {
        final nextRedo = List<UndoableFileAction>.of(state.redoStack)
          ..removeWhere((a) => a.id == action.id);
        state = state.copyWith(
          redoStack: List<UndoableFileAction>.unmodifiable(nextRedo),
          isExecuting: false,
        );
      } else if (exec.remainingOnFailure != null ||
          exec.partialAffectedDirs.isNotEmpty) {
        final nextRedo = List<UndoableFileAction>.of(state.redoStack);
        if (exec.remainingOnFailure != null) {
          final idx = nextRedo.indexWhere((a) => a.id == action.id);
          if (idx >= 0) {
            nextRedo[idx] = exec.remainingOnFailure!;
          }
        }
        final touched = exec.partialAffectedDirs;
        final partialRelocs = exec.partialRelocatedDirs;
        state = state.copyWith(
          redoStack: List<UndoableFileAction>.unmodifiable(nextRedo),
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
            isRedo: true,
            removedDirsOverride: const <String>{},
            relocatedDirsOverride: partialRelocs,
          );
        }
      } else {
        state = state.copyWith(isExecuting: false);
      }
      return exec.result;
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(isExecuting: false);
      }
      return UndoExecutionResult(
        status: _classifyErrorStatus(error),
        action: action,
        isRedo: true,
        detail: error.toString(),
      );
    }
  }

  static ({Set<String> removedDirs, List<UndoRelocatedDir> relocatedDirs})
  _computeDirectoryTransitions(
    UndoableFileAction action, {
    required bool isRedo,
  }) {
    switch (action) {
      case UndoableCreateFolderAction(:final parentDir, :final folderName):
        if (isRedo) {
          return (
            removedDirs: const <String>{},
            relocatedDirs: const <UndoRelocatedDir>[],
          );
        }
        final removed = normalizeBoundaryPath(
          _joinUndoPath(parentDir, folderName),
        );
        return (
          removedDirs: removed == '/' ? const <String>{} : <String>{removed},
          relocatedDirs: const <UndoRelocatedDir>[],
        );
      case UndoableRenameAction(
        :final parentDir,
        :final oldName,
        :final newName,
      ):
        final fromPath = normalizeBoundaryPath(
          _joinUndoPath(parentDir, isRedo ? oldName : newName),
        );
        final toPath = normalizeBoundaryPath(
          _joinUndoPath(parentDir, isRedo ? newName : oldName),
        );
        if (fromPath == '/' || toPath == '/' || fromPath == toPath) {
          return (
            removedDirs: const <String>{},
            relocatedDirs: const <UndoRelocatedDir>[],
          );
        }
        return (
          removedDirs: const <String>{},
          relocatedDirs: <UndoRelocatedDir>[
            (oldPath: fromPath, newPath: toPath),
          ],
        );
      case UndoableMoveAction(:final items):
        final relocs = <UndoRelocatedDir>[];
        for (final item in items) {
          final fromPath = normalizeBoundaryPath(
            isRedo
                ? _joinUndoPath(item.srcDir, item.srcName)
                : _joinUndoPath(item.dstDir, item.dstName),
          );
          final toPath = normalizeBoundaryPath(
            isRedo
                ? _joinUndoPath(item.dstDir, item.dstName)
                : _joinUndoPath(item.srcDir, item.srcName),
          );
          if (fromPath != '/' && toPath != '/' && fromPath != toPath) {
            relocs.add((oldPath: fromPath, newPath: toPath));
          }
        }
        return (removedDirs: const <String>{}, relocatedDirs: relocs);
      case UndoableCopyAction():
        // Regular-file copies never remove or relocate directories.
        return (
          removedDirs: const <String>{},
          relocatedDirs: const <UndoRelocatedDir>[],
        );
    }
  }

  Future<
    ({
      UndoExecutionResult result,
      UndoableFileAction? updatedAction,
      UndoableFileAction? remainingOnFailure,
      Set<String> partialAffectedDirs,
      List<UndoRelocatedDir> partialRelocatedDirs,
    })
  >
  _executeAction(UndoableFileAction action, {required bool isRedo}) async {
    final repo = ref.read(coreRepositoryProvider);
    switch (action) {
      case UndoableMoveAction():
        return _executeMove(repo, action, isRedo: isRedo);
      case UndoableRenameAction():
        final res = await _executeRename(repo, action, isRedo: isRedo);
        return (
          result: res,
          updatedAction: null,
          remainingOnFailure: null,
          partialAffectedDirs: const <String>{},
          partialRelocatedDirs: const <UndoRelocatedDir>[],
        );
      case UndoableCreateFolderAction():
        final res = await _executeCreateFolder(repo, action, isRedo: isRedo);
        return (
          result: res,
          updatedAction: null,
          remainingOnFailure: null,
          partialAffectedDirs: const <String>{},
          partialRelocatedDirs: const <UndoRelocatedDir>[],
        );
      case UndoableCopyAction():
        return _executeCopy(repo, action, isRedo: isRedo);
    }
  }

  Future<
    ({
      UndoExecutionResult result,
      UndoableFileAction? updatedAction,
      UndoableFileAction? remainingOnFailure,
      Set<String> partialAffectedDirs,
      List<UndoRelocatedDir> partialRelocatedDirs,
    })
  >
  _executeMove(
    CoreRepository repo,
    UndoableMoveAction action, {
    required bool isRedo,
  }) async {
    final steps =
        <
          ({
            int index,
            String fromDir,
            String fromName,
            String toDir,
            String toName,
          })
        >[
          for (var i = 0; i < action.items.length; i += 1)
            isRedo
                ? (
                    index: i,
                    fromDir: normalizeBoundaryPath(action.items[i].srcDir),
                    fromName: action.items[i].srcName,
                    toDir: normalizeBoundaryPath(action.items[i].dstDir),
                    toName: action.items[i].dstName,
                  )
                : (
                    index: i,
                    fromDir: normalizeBoundaryPath(action.items[i].dstDir),
                    fromName: action.items[i].dstName,
                    toDir: normalizeBoundaryPath(action.items[i].srcDir),
                    toName: action.items[i].srcName,
                  ),
        ];

    // Preflight 1: verify every source still exists (O(k) via probeTransferConflicts).
    final srcByDir = <String, List<String>>{};
    for (final s in steps) {
      srcByDir.putIfAbsent(s.fromDir, () => <String>[]).add(s.fromName);
    }
    for (final g in srcByDir.entries) {
      final hits = await _probeExisting(
        repo,
        serverId: action.serverId,
        dir: g.key,
        names: g.value,
      );
      for (final name in g.value) {
        if (!hits.containsKey(name)) {
          return (
            result: UndoExecutionResult(
              status: UndoExecutionStatus.sourceMissing,
              action: action,
              isRedo: isRedo,
            ),
            updatedAction: null,
            remainingOnFailure: null,
            partialAffectedDirs: const <String>{},
            partialRelocatedDirs: const <UndoRelocatedDir>[],
          );
        }
      }
    }

    // Preflight 2: verify no target collides (skipping case-only local renames).
    final dstByDir = <String, List<String>>{};
    for (final s in steps) {
      if (s.fromDir == s.toDir && s.fromName == s.toName) continue;
      if (_isCaseOnlyNameChange(
        serverId: action.serverId,
        fromDir: s.fromDir,
        fromName: s.fromName,
        toDir: s.toDir,
        toName: s.toName,
      )) {
        continue;
      }
      dstByDir.putIfAbsent(s.toDir, () => <String>[]).add(s.toName);
    }
    for (final g in dstByDir.entries) {
      final hits = await _probeExisting(
        repo,
        serverId: action.serverId,
        dir: g.key,
        names: g.value,
      );
      if (hits.isNotEmpty) {
        return (
          result: UndoExecutionResult(
            status: UndoExecutionStatus.conflict,
            action: action,
            isRedo: isRedo,
          ),
          updatedAction: null,
          remainingOnFailure: null,
          partialAffectedDirs: const <String>{},
          partialRelocatedDirs: const <UndoRelocatedDir>[],
        );
      }
    }

    // Group by (fromDir, toDir) and move with overwrite: false.
    // Track completed indices so a mid-batch failure on group N+1 keeps only
    // the remaining un-moved items on the stack and refreshes already-moved dirs.
    final grouped =
        <(String, String), List<({int index, ResolvedTransferItem item})>>{};
    final completedIndices = <int>{};
    for (final s in steps) {
      if (s.fromDir == s.toDir && s.fromName == s.toName) {
        completedIndices.add(s.index);
        continue;
      }
      grouped
          .putIfAbsent((
            s.fromDir,
            s.toDir,
          ), () => <({int index, ResolvedTransferItem item})>[])
          .add((
            index: s.index,
            item: ResolvedTransferItem(
              srcName: s.fromName,
              dstName: s.toName,
              overwrite: false,
            ),
          ));
    }
    final completedDirs = <String>{};
    final completedRelocs = <UndoRelocatedDir>[];
    for (final entry in grouped.entries) {
      try {
        await repo.transferItemsResolved(
          srcServerId: action.serverId,
          srcDir: entry.key.$1,
          dstServerId: action.serverId,
          dstDir: entry.key.$2,
          items: entry.value.map((e) => e.item).toList(growable: false),
          isMove: true,
        );
        for (final moved in entry.value) {
          completedIndices.add(moved.index);
          final fromPath = normalizeBoundaryPath(
            _joinUndoPath(entry.key.$1, moved.item.srcName),
          );
          final toPath = normalizeBoundaryPath(
            _joinUndoPath(entry.key.$2, moved.item.dstName),
          );
          if (fromPath != '/' && toPath != '/' && fromPath != toPath) {
            completedRelocs.add((oldPath: fromPath, newPath: toPath));
          }
        }
        completedDirs
          ..add(entry.key.$1)
          ..add(entry.key.$2);
      } catch (error) {
        if (completedDirs.isEmpty) rethrow;
        final remainingItems = <UndoMoveItem>[
          for (var i = 0; i < action.items.length; i += 1)
            if (!completedIndices.contains(i)) action.items[i],
        ];
        return (
          result: UndoExecutionResult(
            status: _classifyErrorStatus(error),
            action: action,
            isRedo: isRedo,
            detail: error.toString(),
          ),
          updatedAction: null,
          remainingOnFailure: remainingItems.isEmpty
              ? null
              : UndoableMoveAction(
                  id: action.id,
                  serverId: action.serverId,
                  items: List<UndoMoveItem>.unmodifiable(remainingItems),
                ),
          partialAffectedDirs: completedDirs,
          partialRelocatedDirs: completedRelocs,
        );
      }
    }

    return (
      result: UndoExecutionResult(
        status: UndoExecutionStatus.succeeded,
        action: action,
        isRedo: isRedo,
      ),
      updatedAction: null,
      remainingOnFailure: null,
      partialAffectedDirs: const <String>{},
      partialRelocatedDirs: const <UndoRelocatedDir>[],
    );
  }

  Future<UndoExecutionResult> _executeRename(
    CoreRepository repo,
    UndoableRenameAction action, {
    required bool isRedo,
  }) async {
    final parentDir = normalizeBoundaryPath(action.parentDir);
    final fromName = isRedo ? action.oldName : action.newName;
    final toName = isRedo ? action.newName : action.oldName;

    final srcHits = await _probeExisting(
      repo,
      serverId: action.serverId,
      dir: parentDir,
      names: <String>[fromName],
    );
    if (!srcHits.containsKey(fromName)) {
      return UndoExecutionResult(
        status: UndoExecutionStatus.sourceMissing,
        action: action,
        isRedo: isRedo,
      );
    }

    final isCaseOnly = _isCaseOnlyNameChange(
      serverId: action.serverId,
      fromDir: parentDir,
      fromName: fromName,
      toDir: parentDir,
      toName: toName,
    );
    if (!isCaseOnly) {
      final dstHits = await _probeExisting(
        repo,
        serverId: action.serverId,
        dir: parentDir,
        names: <String>[toName],
      );
      if (dstHits.containsKey(toName)) {
        return UndoExecutionResult(
          status: UndoExecutionStatus.conflict,
          action: action,
          isRedo: isRedo,
        );
      }
    }

    await repo.renameItem(
      serverId: action.serverId,
      path: _joinUndoPath(parentDir, fromName),
      newName: toName,
    );
    return UndoExecutionResult(
      status: UndoExecutionStatus.succeeded,
      action: action,
      isRedo: isRedo,
    );
  }

  Future<UndoExecutionResult> _executeCreateFolder(
    CoreRepository repo,
    UndoableCreateFolderAction action, {
    required bool isRedo,
  }) async {
    final parentDir = normalizeBoundaryPath(action.parentDir);
    final folderName = action.folderName;
    final folderPath = _joinUndoPath(parentDir, folderName);

    if (isRedo) {
      final hits = await _probeExisting(
        repo,
        serverId: action.serverId,
        dir: parentDir,
        names: <String>[folderName],
      );
      if (hits.containsKey(folderName)) {
        return UndoExecutionResult(
          status: UndoExecutionStatus.conflict,
          action: action,
          isRedo: true,
        );
      }
      await repo.createFolder(serverId: action.serverId, path: folderPath);
      return UndoExecutionResult(
        status: UndoExecutionStatus.succeeded,
        action: action,
        isRedo: true,
      );
    }

    // Undo New Folder: must still exist as a directory AND must still be empty.
    final hits = await _probeExisting(
      repo,
      serverId: action.serverId,
      dir: parentDir,
      names: <String>[folderName],
    );
    final hit = hits[folderName];
    if (hit == null || !hit.dstIsDir) {
      return UndoExecutionResult(
        status: UndoExecutionStatus.sourceMissing,
        action: action,
        isRedo: false,
      );
    }

    try {
      final page = await repo.listDirectory(
        serverId: action.serverId,
        path: folderPath,
        page: 1,
        perPage: 1,
        refresh: true,
      );
      if (page.entries.isNotEmpty || page.total > 0) {
        return UndoExecutionResult(
          status: UndoExecutionStatus.folderNotEmpty,
          action: action,
          isRedo: false,
        );
      }
    } catch (error) {
      final lower = error.toString().toLowerCase();
      if (_looksLikeNotFound(lower)) {
        return UndoExecutionResult(
          status: UndoExecutionStatus.sourceMissing,
          action: action,
          isRedo: false,
        );
      }
      rethrow;
    }

    await repo.deleteItems(
      serverId: action.serverId,
      dirPath: parentDir,
      names: <String>[folderName],
    );
    return UndoExecutionResult(
      status: UndoExecutionStatus.succeeded,
      action: action,
      isRedo: false,
    );
  }

  Future<
    ({
      UndoExecutionResult result,
      UndoableFileAction? updatedAction,
      UndoableFileAction? remainingOnFailure,
      Set<String> partialAffectedDirs,
      List<UndoRelocatedDir> partialRelocatedDirs,
    })
  >
  _executeCopy(
    CoreRepository repo,
    UndoableCopyAction action, {
    required bool isRedo,
  }) async {
    if (!isRedo) {
      // Data-safety invariant: Copy Undo must NEVER delete a path identical to
      // its own source file.
      for (final item in action.items) {
        if (_isSameItemPath(
          serverId: action.serverId,
          dirA: item.srcDir,
          nameA: item.srcName,
          dirB: item.dstDir,
          nameB: item.dstName,
        )) {
          return (
            result: UndoExecutionResult(
              status: UndoExecutionStatus.modifiedExternally,
              action: action,
              isRedo: false,
            ),
            updatedAction: null,
            remainingOnFailure: null,
            partialAffectedDirs: const <String>{},
            partialRelocatedDirs: const <UndoRelocatedDir>[],
          );
        }
      }

      // Undo Copy: strictly regular files only; verify each destination copy
      // still exists, is NOT a directory, and has identical (size, modifiedAt).
      final byDstDir = <String, List<({int index, UndoCopyItem item})>>{};
      for (var i = 0; i < action.items.length; i += 1) {
        final item = action.items[i];
        byDstDir
            .putIfAbsent(
              normalizeBoundaryPath(item.dstDir),
              () => <({int index, UndoCopyItem item})>[],
            )
            .add((index: i, item: item));
      }
      for (final g in byDstDir.entries) {
        final hits = await _probeExisting(
          repo,
          serverId: action.serverId,
          dir: g.key,
          names: g.value.map((e) => e.item.dstName).toList(growable: false),
        );
        for (final entry in g.value) {
          final item = entry.item;
          final hit = hits[item.dstName];
          if (hit == null) {
            return (
              result: UndoExecutionResult(
                status: UndoExecutionStatus.sourceMissing,
                action: action,
                isRedo: false,
              ),
              updatedAction: null,
              remainingOnFailure: null,
              partialAffectedDirs: const <String>{},
              partialRelocatedDirs: const <UndoRelocatedDir>[],
            );
          }
          if (hit.dstIsDir ||
              hit.dstSize != item.size ||
              hit.dstModifiedAt != item.modifiedAt) {
            return (
              result: UndoExecutionResult(
                status: UndoExecutionStatus.modifiedExternally,
                action: action,
                isRedo: false,
              ),
              updatedAction: null,
              remainingOnFailure: null,
              partialAffectedDirs: const <String>{},
              partialRelocatedDirs: const <UndoRelocatedDir>[],
            );
          }
        }
      }
      final completedIndices = <int>{};
      final completedDirs = <String>{};
      for (final g in byDstDir.entries) {
        try {
          await repo.deleteItems(
            serverId: action.serverId,
            dirPath: g.key,
            names: g.value.map((e) => e.item.dstName).toList(growable: false),
          );
          for (final deleted in g.value) {
            completedIndices.add(deleted.index);
          }
          completedDirs.add(g.key);
        } catch (error) {
          if (completedDirs.isEmpty) rethrow;
          final remainingItems = <UndoCopyItem>[
            for (var i = 0; i < action.items.length; i += 1)
              if (!completedIndices.contains(i)) action.items[i],
          ];
          return (
            result: UndoExecutionResult(
              status: _classifyErrorStatus(error),
              action: action,
              isRedo: false,
              detail: error.toString(),
            ),
            updatedAction: null,
            remainingOnFailure: remainingItems.isEmpty
                ? null
                : UndoableCopyAction(
                    id: action.id,
                    serverId: action.serverId,
                    items: List<UndoCopyItem>.unmodifiable(remainingItems),
                  ),
            partialAffectedDirs: completedDirs,
            partialRelocatedDirs: const <UndoRelocatedDir>[],
          );
        }
      }
      return (
        result: UndoExecutionResult(
          status: UndoExecutionStatus.succeeded,
          action: action,
          isRedo: false,
        ),
        updatedAction: null,
        remainingOnFailure: null,
        partialAffectedDirs: const <String>{},
        partialRelocatedDirs: const <UndoRelocatedDir>[],
      );
    }

    // Redo Copy: verify all source regular files still exist and no target exists.
    final srcByDir = <String, List<String>>{};
    final dstByDir = <String, List<String>>{};
    for (final item in action.items) {
      srcByDir
          .putIfAbsent(normalizeBoundaryPath(item.srcDir), () => <String>[])
          .add(item.srcName);
      dstByDir
          .putIfAbsent(normalizeBoundaryPath(item.dstDir), () => <String>[])
          .add(item.dstName);
    }
    for (final g in srcByDir.entries) {
      final hits = await _probeExisting(
        repo,
        serverId: action.serverId,
        dir: g.key,
        names: g.value,
      );
      for (final name in g.value) {
        final hit = hits[name];
        if (hit == null || hit.dstIsDir) {
          return (
            result: UndoExecutionResult(
              status: UndoExecutionStatus.sourceMissing,
              action: action,
              isRedo: true,
            ),
            updatedAction: null,
            remainingOnFailure: null,
            partialAffectedDirs: const <String>{},
            partialRelocatedDirs: const <UndoRelocatedDir>[],
          );
        }
      }
    }
    for (final g in dstByDir.entries) {
      final hits = await _probeExisting(
        repo,
        serverId: action.serverId,
        dir: g.key,
        names: g.value,
      );
      if (hits.isNotEmpty) {
        return (
          result: UndoExecutionResult(
            status: UndoExecutionStatus.conflict,
            action: action,
            isRedo: true,
          ),
          updatedAction: null,
          remainingOnFailure: null,
          partialAffectedDirs: const <String>{},
          partialRelocatedDirs: const <UndoRelocatedDir>[],
        );
      }
    }

    final grouped =
        <(String, String), List<({int index, ResolvedTransferItem item})>>{};
    for (var i = 0; i < action.items.length; i += 1) {
      final item = action.items[i];
      final key = (
        normalizeBoundaryPath(item.srcDir),
        normalizeBoundaryPath(item.dstDir),
      );
      grouped
          .putIfAbsent(key, () => <({int index, ResolvedTransferItem item})>[])
          .add((
            index: i,
            item: ResolvedTransferItem(
              srcName: item.srcName,
              dstName: item.dstName,
              overwrite: false,
            ),
          ));
    }
    final completedIndices = <int>{};
    final completedDirs = <String>{};
    for (final entry in grouped.entries) {
      try {
        await repo.transferItemsResolved(
          srcServerId: action.serverId,
          srcDir: entry.key.$1,
          dstServerId: action.serverId,
          dstDir: entry.key.$2,
          items: entry.value.map((e) => e.item).toList(growable: false),
          isMove: false,
        );
        for (final copied in entry.value) {
          completedIndices.add(copied.index);
        }
        completedDirs.add(entry.key.$2);
      } catch (error) {
        if (completedDirs.isEmpty) rethrow;
        final remainingItems = <UndoCopyItem>[
          for (var i = 0; i < action.items.length; i += 1)
            if (!completedIndices.contains(i)) action.items[i],
        ];
        return (
          result: UndoExecutionResult(
            status: _classifyErrorStatus(error),
            action: action,
            isRedo: true,
            detail: error.toString(),
          ),
          updatedAction: null,
          remainingOnFailure: remainingItems.isEmpty
              ? null
              : UndoableCopyAction(
                  id: action.id,
                  serverId: action.serverId,
                  items: List<UndoCopyItem>.unmodifiable(remainingItems),
                ),
          partialAffectedDirs: completedDirs,
          partialRelocatedDirs: const <UndoRelocatedDir>[],
        );
      }
    }

    // Re-capture fresh destination metadata (e.g. new mtime on local copy) so
    // a subsequent Undo after Redo compares against the fresh snapshot.
    final refreshedItems = <UndoCopyItem>[];
    final probedByDir = <String, Map<String, TransferConflictInfo>>{};
    for (final g in dstByDir.entries) {
      try {
        probedByDir[g.key] = await _probeExisting(
          repo,
          serverId: action.serverId,
          dir: g.key,
          names: g.value,
        );
      } catch (_) {
        probedByDir[g.key] = const <String, TransferConflictInfo>{};
      }
    }
    for (final item in action.items) {
      final normDst = normalizeBoundaryPath(item.dstDir);
      final hit = probedByDir[normDst]?[item.dstName];
      refreshedItems.add((
        srcDir: item.srcDir,
        srcName: item.srcName,
        dstDir: item.dstDir,
        dstName: item.dstName,
        size: hit?.dstSize ?? item.size,
        modifiedAt: hit?.dstModifiedAt ?? item.modifiedAt,
      ));
    }

    return (
      result: UndoExecutionResult(
        status: UndoExecutionStatus.succeeded,
        action: action,
        isRedo: true,
      ),
      updatedAction: UndoableCopyAction(
        id: action.id,
        serverId: action.serverId,
        items: List<UndoCopyItem>.unmodifiable(refreshedItems),
      ),
      remainingOnFailure: null,
      partialAffectedDirs: const <String>{},
      partialRelocatedDirs: const <UndoRelocatedDir>[],
    );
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
        : _computeDirectoryTransitions(action, isRedo: isRedo);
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

      // 1. Active pane sits inside a removed directory (e.g. Undo New Folder
      //    after stepping into `/Temp`): jump to the clamped parent with
      //    `refresh: true` so stale SQLite cache is bypassed.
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

      // 2. Active pane sits inside a directory whose prefix was renamed/moved:
      //    rewrite its path prefix using the deepest matching relocation and
      //    reload with `refresh: true`.
      final rewrittenPath = resolveRelocatedPath(
        normPanePath,
        relocatedDirs,
        caseInsensitive: caseInsensitive,
      );
      if (rewrittenPath != null) {
        await paneNotifier.load(path: rewrittenPath, refresh: true);
        continue;
      }

      // 3. Otherwise refresh if searching or touching affected directories
      //    (strictly excluding `'/'` as a catch-all ancestor).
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

  static Future<Map<String, TransferConflictInfo>> _probeExisting(
    CoreRepository repo, {
    required String serverId,
    required String dir,
    required List<String> names,
  }) async {
    final normDir = normalizeBoundaryPath(dir);
    final unique = names.toSet().toList(growable: false);
    if (unique.isEmpty) return const <String, TransferConflictInfo>{};
    final hits = await repo.probeTransferConflicts(
      srcServerId: serverId,
      srcDir: normDir,
      dstServerId: serverId,
      dstDir: normDir,
      names: unique,
    );
    return <String, TransferConflictInfo>{for (final h in hits) h.name: h};
  }

  static bool _isCaseOnlyNameChange({
    required String serverId,
    required String fromDir,
    required String fromName,
    required String toDir,
    required String toName,
  }) {
    if (!isCaseInsensitiveLocalForServer(serverId)) return false;
    return normalizeBoundaryPath(fromDir).toLowerCase() ==
            normalizeBoundaryPath(toDir).toLowerCase() &&
        fromName != toName &&
        fromName.toLowerCase() == toName.toLowerCase();
  }

  static bool _isSameItemPath({
    required String serverId,
    required String dirA,
    required String nameA,
    required String dirB,
    required String nameB,
  }) {
    final normA = normalizeBoundaryPath(dirA);
    final normB = normalizeBoundaryPath(dirB);
    if (isCaseInsensitiveLocalForServer(serverId)) {
      return normA.toLowerCase() == normB.toLowerCase() &&
          nameA.toLowerCase() == nameB.toLowerCase();
    }
    return normA == normB && nameA == nameB;
  }

  static bool _looksLikeNotFound(String lowerError) {
    return lowerError.contains('not found') ||
        lowerError.contains('404') ||
        lowerError.contains('no such file') ||
        lowerError.contains('enoent');
  }

  static UndoExecutionStatus _classifyErrorStatus(Object error) {
    final code = extractCoreErrorCode(error);
    if (code != null) {
      return switch (code) {
        CoreErrorCode.conflict => UndoExecutionStatus.conflict,
        CoreErrorCode.permissionDenied ||
        CoreErrorCode.auth => UndoExecutionStatus.permissionDenied,
        CoreErrorCode.notFound => UndoExecutionStatus.sourceMissing,
        _ => UndoExecutionStatus.failed,
      };
    }
    final lower = error.toString().toLowerCase();
    if (lower.contains('already exists')) {
      return UndoExecutionStatus.conflict;
    }
    if (lower.contains('permission denied') ||
        lower.contains('read-only') ||
        lower.contains('read only') ||
        lower.contains('403')) {
      return UndoExecutionStatus.permissionDenied;
    }
    if (_looksLikeNotFound(lower)) {
      return UndoExecutionStatus.sourceMissing;
    }
    return UndoExecutionStatus.failed;
  }

  static String _parentDirOf(String path) {
    final norm = normalizeBoundaryPath(path);
    if (norm == '/') return '/';
    final parent = p.posix.dirname(norm);
    return (parent.isEmpty || parent == '.')
        ? '/'
        : normalizeBoundaryPath(parent);
  }
}

/// Shared cross-shell file-operation Undo/Redo stack provider.
final fileUndoProvider = NotifierProvider<FileUndoNotifier, FileUndoState>(
  FileUndoNotifier.new,
);

/// Evaluates whether a completed transfer [outcome] is eligible to enter the
/// shared Undo stack and records it (returning the recorded action or `null`).
///
/// Safety redlines enforced here:
/// - Cross-site / queued background transfers never enter the Undo stack.
/// - Any `hasError`, `cancelled`, `preflightProbeFailed`, or `overwrite: true`
///   item blocks recording completely (and overwritten destination paths
///   invalidate older Undo/Redo entries referencing those overwritten targets).
/// - Same-site Copy only enters the Undo stack when EVERY destination item is
///   distinct from its source path AND verified via `probeTransferConflicts`
///   to be a regular file (never a folder), recording its exact post-copy
///   `(size, modifiedAt)` snapshot.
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
/// operates on pre-captured [undoNotifier] and [repo] references so callers
/// whose widgets unmount mid-RPC (e.g. `MobileRemotePasteBar` after Cut-Paste
/// or closing Split View) never crash on a disposed `WidgetRef` and never drop
/// overwrite/cache invalidation.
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

  // Any overwritten destination path destroys the previous occupant, so purge
  // older Undo/Redo history targeting those paths even if this batch fails later.
  final overwrittenDstPaths = <String>[
    for (final group in outcome.executedGroups)
      for (final item in group.items)
        if (item.overwrite) _joinUndoPath(normDst, item.dstName),
  ];
  if (overwrittenDstPaths.isNotEmpty) {
    undoNotifier.invalidateDeletedPaths(dstServerId, overwrittenDstPaths);
    if (outcome.executedCount > 0 &&
        outcome.queuedTasks == 0 &&
        touchedDirs.isNotEmpty) {
      undoNotifier.notifyDirectoryMutation(
        serverId: dstServerId,
        affectedDirs: touchedDirs,
      );
    }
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

  // Same-site Copy: never record a no-op copy onto the exact same path (which
  // would otherwise let Undo delete the original source file!), and verify
  // via probeTransferConflicts that ALL created copies are regular files.
  for (final group in outcome.executedGroups) {
    final normSrc = normalizeBoundaryPath(group.srcDir);
    for (final item in group.items) {
      if (FileUndoNotifier._isSameItemPath(
        serverId: dstServerId,
        dirA: normSrc,
        nameA: item.srcName,
        dirB: normDst,
        nameB: item.dstName,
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
        // Fail closed if missing or if any copied item is a directory.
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
  } catch (_) {
    undoNotifier.notifyDirectoryMutation(
      serverId: dstServerId,
      affectedDirs: touchedDirs,
    );
    return null;
  }
}

/// Returns true when `Ctrl+Shift+Z` (or `Cmd+Shift+Z`) should act as a secondary
/// Redo alias: only active while `redo` still uses the default `'Ctrl+Y'` AND
/// no other file-manager shortcut matches [event].
bool matchesDesktopRedoAlias(KeyEvent event, Map<String, String> shortcuts) {
  final configuredRedo = (shortcuts['redo'] ?? 'Ctrl+Y').trim();
  if (configuredRedo.toLowerCase() != 'ctrl+y') return false;
  if (!ShortcutMatcher.matchesEvent(event, 'Ctrl+Shift+Z')) return false;
  for (final id in kFileManagerShortcutIds) {
    final spec = (shortcuts[id] ?? defaultAppShortcuts[id] ?? '').trim();
    if (ShortcutMatcher.matchesEvent(event, spec)) return false;
  }
  return true;
}

/// Formats an [UndoExecutionResult] into a concise localized toast string
/// (`null` for silent no-op results like `empty` or `busy`).
String? formatUndoExecutionFeedback(
  UndoExecutionResult result,
  AppLocalizations strings,
) {
  final l10n = strings;
  final action = result.action;
  switch (result.status) {
    case UndoExecutionStatus.empty || UndoExecutionStatus.busy:
      return null;
    case UndoExecutionStatus.succeeded:
      if (action == null) return null;
      return switch (action) {
        UndoableMoveAction(:final items) =>
          result.isRedo
              ? l10n.redoSucceededMove(items.length)
              : l10n.undoSucceededMove(items.length),
        UndoableCopyAction(:final items) =>
          result.isRedo
              ? l10n.redoSucceededCopy(items.length)
              : l10n.undoSucceededCopy(items.length),
        UndoableRenameAction(:final oldName, :final newName) =>
          result.isRedo
              ? l10n.redoSucceededRename(newName)
              : l10n.undoSucceededRename(oldName),
        UndoableCreateFolderAction(:final folderName) =>
          result.isRedo
              ? l10n.redoSucceededCreateFolder(folderName)
              : l10n.undoSucceededCreateFolder(folderName),
      };
    case UndoExecutionStatus.sourceMissing:
      return result.isRedo
          ? l10n.redoFailedSourceMissing
          : l10n.undoFailedSourceMissing;
    case UndoExecutionStatus.conflict:
      return result.isRedo ? l10n.redoFailedConflict : l10n.undoFailedConflict;
    case UndoExecutionStatus.folderNotEmpty:
      final name = action is UndoableCreateFolderAction
          ? action.folderName
          : '';
      return l10n.undoFailedFolderNotEmpty(name);
    case UndoExecutionStatus.modifiedExternally:
      return l10n.undoFailedModifiedExternally;
    case UndoExecutionStatus.permissionDenied:
      return l10n.undoFailedPermissionDenied;
    case UndoExecutionStatus.failed:
      final formatted = result.detail == null || result.detail!.isEmpty
          ? ''
          : formatCoreError(result.detail!, strings);
      return result.isRedo
          ? l10n.redoFailedGeneric(formatted)
          : l10n.undoFailedGeneric(formatted);
  }
}

/// Builds an action SnackBar whose `persist` respects the host's
/// `accessibleNavigation` flag (read via non-subscribing
/// `getInheritedWidgetOfExactType<MediaQuery>()` so async/event callers never
/// mutate `ScaffoldMessenger`'s inherited dependency table) so `material_ui`
/// 1.12's default `persist = action != null` never pins `[Undo]`/`[Redo]`
/// SnackBars permanently in standard non-screen-reader mode while still
/// conforming to WCAG 2.2.1 under TalkBack/VoiceOver.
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
/// [messenger] and [container] so async callers whose source widgets unmount
/// (e.g. `MobileRemotePasteBar` after Cut-Paste) still surface the toast.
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
///
/// When [allowRedoOnUndo] is `true` and Undo succeeds, attaches a 5-second
/// `action.id`-guarded `[Redo]` button for one-tap recovery from accidental
/// Undo taps; tapping `[Redo]` shows a plain confirmation toast (never looping).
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
