import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:path/path.dart' as p;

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

/// Joins a normalized directory path and a child segment.
String joinUndoPath(String dir, String name) {
  final normDir = normalizeBoundaryPath(dir);
  return normDir == '/' ? '/$name' : '$normDir/$name';
}

/// Computes the normalized POSIX parent directory of [path].
String undoParentDirOf(String path) {
  final norm = normalizeBoundaryPath(path);
  if (norm == '/') return '/';
  final parent = p.posix.dirname(norm);
  return (parent.isEmpty || parent == '.')
      ? '/'
      : normalizeBoundaryPath(parent);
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
      final srcPath = joinUndoPath(item.srcDir, item.srcName);
      final dstPath = joinUndoPath(item.dstDir, item.dstName);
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
      final srcPath = joinUndoPath(item.srcDir, item.srcName);
      final dstPath = joinUndoPath(item.dstDir, item.dstName);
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
    final oldPath = joinUndoPath(parentDir, oldName);
    final newPath = joinUndoPath(parentDir, newName);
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
    final folderPath = joinUndoPath(parentDir, folderName);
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

/// Structured execution result returned by `FileUndoNotifier.undo` / `redo`.
@immutable
class UndoExecutionResult {
  /// Creates a result.
  const UndoExecutionResult({
    required this.status,
    this.action,
    this.isRedo = false,
    this.error,
    this.detail,
  });

  /// Status code.
  final UndoExecutionStatus status;

  /// Action attempted, if any.
  final UndoableFileAction? action;

  /// True for Redo, false for Undo.
  final bool isRedo;

  /// Optional structured error object formatted via [formatCoreError].
  final Object? error;

  /// Optional legacy raw error detail for [UndoExecutionStatus.failed].
  final String? detail;

  /// True when [status] is [UndoExecutionStatus.succeeded].
  bool get isSuccess => status == UndoExecutionStatus.succeeded;
}

/// Internal execution report produced by `FileUndoExecutor`.
@immutable
class UndoActionExecutionReport {
  /// Creates an execution report.
  const UndoActionExecutionReport({
    required this.result,
    this.updatedAction,
    this.remainingOnFailure,
    this.partialAffectedDirs = const <String>{},
    this.partialRelocatedDirs = const <UndoRelocatedDir>[],
  });

  /// Structured outcome for UI feedback.
  final UndoExecutionResult result;

  /// Updated action snapshot (e.g. refreshed copy mtimes after Redo).
  final UndoableFileAction? updatedAction;

  /// Remaining un-applied items after a partial mid-batch failure.
  final UndoableFileAction? remainingOnFailure;

  /// Directories touched before a mid-batch failure.
  final Set<String> partialAffectedDirs;

  /// Relocations completed before a mid-batch failure.
  final List<UndoRelocatedDir> partialRelocatedDirs;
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

/// Computes removed directories and directory relocations for [action].
({Set<String> removedDirs, List<UndoRelocatedDir> relocatedDirs})
computeUndoDirectoryTransitions(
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
        joinUndoPath(parentDir, folderName),
      );
      return (
        removedDirs: removed == '/' ? const <String>{} : <String>{removed},
        relocatedDirs: const <UndoRelocatedDir>[],
      );
    case UndoableRenameAction(:final parentDir, :final oldName, :final newName):
      final fromPath = normalizeBoundaryPath(
        joinUndoPath(parentDir, isRedo ? oldName : newName),
      );
      final toPath = normalizeBoundaryPath(
        joinUndoPath(parentDir, isRedo ? newName : oldName),
      );
      if (fromPath == '/' || toPath == '/' || fromPath == toPath) {
        return (
          removedDirs: const <String>{},
          relocatedDirs: const <UndoRelocatedDir>[],
        );
      }
      return (
        removedDirs: const <String>{},
        relocatedDirs: <UndoRelocatedDir>[(oldPath: fromPath, newPath: toPath)],
      );
    case UndoableMoveAction(:final items):
      final relocs = <UndoRelocatedDir>[];
      for (final item in items) {
        final fromPath = normalizeBoundaryPath(
          isRedo
              ? joinUndoPath(item.srcDir, item.srcName)
              : joinUndoPath(item.dstDir, item.dstName),
        );
        final toPath = normalizeBoundaryPath(
          isRedo
              ? joinUndoPath(item.dstDir, item.dstName)
              : joinUndoPath(item.srcDir, item.srcName),
        );
        if (fromPath != '/' && toPath != '/' && fromPath != toPath) {
          relocs.add((oldPath: fromPath, newPath: toPath));
        }
      }
      return (removedDirs: const <String>{}, relocatedDirs: relocs);
    case UndoableCopyAction():
      return (
        removedDirs: const <String>{},
        relocatedDirs: const <UndoRelocatedDir>[],
      );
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
      final Object? rawError =
          result.error ??
          (result.detail != null && result.detail!.isNotEmpty
              ? result.detail
              : null);
      final formatted = rawError == null
          ? ''
          : formatCoreError(rawError, strings);
      return result.isRedo
          ? l10n.redoFailedGeneric(formatted)
          : l10n.undoFailedGeneric(formatted);
  }
}

/// True when two directory/name pairs resolve to the same item path on [serverId].
bool isSameUndoItemPath({
  required String serverId,
  required String dirA,
  required String nameA,
  required String dirB,
  required String nameB,
  required bool caseInsensitive,
}) {
  final normA = normalizeBoundaryPath(dirA);
  final normB = normalizeBoundaryPath(dirB);
  if (caseInsensitive && serverId == kLocalServerId) {
    return normA.toLowerCase() == normB.toLowerCase() &&
        nameA.toLowerCase() == nameB.toLowerCase();
  }
  return normA == normB && nameA == nameB;
}
