import 'package:flutter/foundation.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/features/browser/controllers/file_undo_models.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

typedef _MoveStep = ({
  int index,
  String fromDir,
  String fromName,
  String toDir,
  String toName,
});

/// Executes inverse/forward file operations for [UndoableFileAction] with
/// preflight conflict and integrity checks.
abstract final class FileUndoExecutor {
  /// Executes [action] against [repo] in reverse (`isRedo: false`) or forward
  /// (`isRedo: true`) direction.
  static Future<UndoActionExecutionReport> executeAction(
    CoreRepository repo,
    UndoableFileAction action, {
    required bool isRedo,
    required bool caseInsensitive,
  }) async {
    switch (action) {
      case UndoableMoveAction():
        return _executeMove(
          repo,
          action,
          isRedo: isRedo,
          caseInsensitive: caseInsensitive,
        );
      case UndoableRenameAction():
        final res = await _executeRename(
          repo,
          action,
          isRedo: isRedo,
          caseInsensitive: caseInsensitive,
        );
        return UndoActionExecutionReport(result: res);
      case UndoableCreateFolderAction():
        final res = await _executeCreateFolder(repo, action, isRedo: isRedo);
        return UndoActionExecutionReport(result: res);
      case UndoableCopyAction():
        return _executeCopy(
          repo,
          action,
          isRedo: isRedo,
          caseInsensitive: caseInsensitive,
        );
    }
  }

  /// Classifies a thrown core or platform error into an [UndoExecutionStatus].
  static UndoExecutionStatus classifyErrorStatus(Object error) {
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
    final lower = _errorMessageLower(error);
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

  static Future<UndoActionExecutionReport> _executeMove(
    CoreRepository repo,
    UndoableMoveAction action, {
    required bool isRedo,
    required bool caseInsensitive,
  }) async {
    final steps = <_MoveStep>[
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

    final sourceFailure = await _preflightMoveSources(
      repo: repo,
      action: action,
      steps: steps,
      isRedo: isRedo,
    );
    if (sourceFailure != null) return sourceFailure;

    final destinationFailure = await _preflightMoveDestinations(
      repo: repo,
      action: action,
      steps: steps,
      isRedo: isRedo,
      caseInsensitive: caseInsensitive,
    );
    if (destinationFailure != null) return destinationFailure;

    return _executeMoveGroups(
      repo: repo,
      action: action,
      steps: steps,
      isRedo: isRedo,
    );
  }

  static Future<UndoActionExecutionReport?> _preflightMoveSources({
    required CoreRepository repo,
    required UndoableMoveAction action,
    required List<_MoveStep> steps,
    required bool isRedo,
  }) async {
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
          return UndoActionExecutionReport(
            result: UndoExecutionResult(
              status: UndoExecutionStatus.sourceMissing,
              action: action,
              isRedo: isRedo,
            ),
          );
        }
      }
    }
    return null;
  }

  static Future<UndoActionExecutionReport?> _preflightMoveDestinations({
    required CoreRepository repo,
    required UndoableMoveAction action,
    required List<_MoveStep> steps,
    required bool isRedo,
    required bool caseInsensitive,
  }) async {
    final dstByDir = <String, List<String>>{};
    for (final s in steps) {
      if (s.fromDir == s.toDir && s.fromName == s.toName) continue;
      if (_isCaseOnlyNameChange(
        caseInsensitive: caseInsensitive,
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
        return UndoActionExecutionReport(
          result: UndoExecutionResult(
            status: UndoExecutionStatus.conflict,
            action: action,
            isRedo: isRedo,
          ),
        );
      }
    }
    return null;
  }

  static Future<UndoActionExecutionReport> _executeMoveGroups({
    required CoreRepository repo,
    required UndoableMoveAction action,
    required List<_MoveStep> steps,
    required bool isRedo,
  }) async {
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
            joinUndoPath(entry.key.$1, moved.item.srcName),
          );
          final toPath = normalizeBoundaryPath(
            joinUndoPath(entry.key.$2, moved.item.dstName),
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
        return UndoActionExecutionReport(
          result: UndoExecutionResult(
            status: classifyErrorStatus(error),
            action: action,
            isRedo: isRedo,
            error: error,
          ),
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

    return UndoActionExecutionReport(
      result: UndoExecutionResult(
        status: UndoExecutionStatus.succeeded,
        action: action,
        isRedo: isRedo,
      ),
    );
  }

  static Future<UndoExecutionResult> _executeRename(
    CoreRepository repo,
    UndoableRenameAction action, {
    required bool isRedo,
    required bool caseInsensitive,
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
      caseInsensitive: caseInsensitive,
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
      path: joinUndoPath(parentDir, fromName),
      newName: toName,
    );
    return UndoExecutionResult(
      status: UndoExecutionStatus.succeeded,
      action: action,
      isRedo: isRedo,
    );
  }

  static Future<UndoExecutionResult> _executeCreateFolder(
    CoreRepository repo,
    UndoableCreateFolderAction action, {
    required bool isRedo,
  }) async {
    final parentDir = normalizeBoundaryPath(action.parentDir);
    final folderName = action.folderName;
    final folderPath = joinUndoPath(parentDir, folderName);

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
      if (isCoreErrorCode(error, CoreErrorCode.notFound) ||
          _looksLikeNotFound(_errorMessageLower(error))) {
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

  static Future<UndoActionExecutionReport> _executeCopy(
    CoreRepository repo,
    UndoableCopyAction action, {
    required bool isRedo,
    required bool caseInsensitive,
  }) {
    if (!isRedo) {
      return _executeUndoCopy(repo, action, caseInsensitive: caseInsensitive);
    }
    return _executeRedoCopy(repo, action);
  }

  static Future<UndoActionExecutionReport> _executeUndoCopy(
    CoreRepository repo,
    UndoableCopyAction action, {
    required bool caseInsensitive,
  }) async {
    for (final item in action.items) {
      if (isSameUndoItemPath(
        serverId: action.serverId,
        dirA: item.srcDir,
        nameA: item.srcName,
        dirB: item.dstDir,
        nameB: item.dstName,
        caseInsensitive: caseInsensitive,
      )) {
        return UndoActionExecutionReport(
          result: UndoExecutionResult(
            status: UndoExecutionStatus.modifiedExternally,
            action: action,
            isRedo: false,
          ),
        );
      }
    }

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

    final preflightFailure = await _preflightUndoCopyTargets(
      repo: repo,
      action: action,
      byDstDir: byDstDir,
    );
    if (preflightFailure != null) return preflightFailure;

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
        return UndoActionExecutionReport(
          result: UndoExecutionResult(
            status: classifyErrorStatus(error),
            action: action,
            isRedo: false,
            error: error,
          ),
          remainingOnFailure: remainingItems.isEmpty
              ? null
              : UndoableCopyAction(
                  id: action.id,
                  serverId: action.serverId,
                  items: List<UndoCopyItem>.unmodifiable(remainingItems),
                ),
          partialAffectedDirs: completedDirs,
        );
      }
    }
    return UndoActionExecutionReport(
      result: UndoExecutionResult(
        status: UndoExecutionStatus.succeeded,
        action: action,
        isRedo: false,
      ),
    );
  }

  static Future<UndoActionExecutionReport?> _preflightUndoCopyTargets({
    required CoreRepository repo,
    required UndoableCopyAction action,
    required Map<String, List<({int index, UndoCopyItem item})>> byDstDir,
  }) async {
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
          return UndoActionExecutionReport(
            result: UndoExecutionResult(
              status: UndoExecutionStatus.sourceMissing,
              action: action,
              isRedo: false,
            ),
          );
        }
        if (hit.dstIsDir ||
            hit.dstSize != item.size ||
            hit.dstModifiedAt != item.modifiedAt) {
          return UndoActionExecutionReport(
            result: UndoExecutionResult(
              status: UndoExecutionStatus.modifiedExternally,
              action: action,
              isRedo: false,
            ),
          );
        }
      }
    }
    return null;
  }

  static Future<UndoActionExecutionReport> _executeRedoCopy(
    CoreRepository repo,
    UndoableCopyAction action,
  ) async {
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

    final preflightFailure = await _preflightRedoCopy(
      repo: repo,
      action: action,
      srcByDir: srcByDir,
      dstByDir: dstByDir,
    );
    if (preflightFailure != null) return preflightFailure;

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
        return UndoActionExecutionReport(
          result: UndoExecutionResult(
            status: classifyErrorStatus(error),
            action: action,
            isRedo: true,
            error: error,
          ),
          remainingOnFailure: remainingItems.isEmpty
              ? null
              : UndoableCopyAction(
                  id: action.id,
                  serverId: action.serverId,
                  items: List<UndoCopyItem>.unmodifiable(remainingItems),
                ),
          partialAffectedDirs: completedDirs,
        );
      }
    }

    final refreshedAction = await _refreshCopyActionMetadata(
      repo: repo,
      action: action,
      dstByDir: dstByDir,
    );
    return UndoActionExecutionReport(
      result: UndoExecutionResult(
        status: UndoExecutionStatus.succeeded,
        action: action,
        isRedo: true,
      ),
      updatedAction: refreshedAction,
    );
  }

  static Future<UndoActionExecutionReport?> _preflightRedoCopy({
    required CoreRepository repo,
    required UndoableCopyAction action,
    required Map<String, List<String>> srcByDir,
    required Map<String, List<String>> dstByDir,
  }) async {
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
          return UndoActionExecutionReport(
            result: UndoExecutionResult(
              status: UndoExecutionStatus.sourceMissing,
              action: action,
              isRedo: true,
            ),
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
        return UndoActionExecutionReport(
          result: UndoExecutionResult(
            status: UndoExecutionStatus.conflict,
            action: action,
            isRedo: true,
          ),
        );
      }
    }
    return null;
  }

  static Future<UndoableCopyAction> _refreshCopyActionMetadata({
    required CoreRepository repo,
    required UndoableCopyAction action,
    required Map<String, List<String>> dstByDir,
  }) async {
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
      } catch (error) {
        if (kDebugMode) {
          debugPrint('FileUndoExecutor: copy metadata refresh skipped: $error');
        }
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
    return UndoableCopyAction(
      id: action.id,
      serverId: action.serverId,
      items: List<UndoCopyItem>.unmodifiable(refreshedItems),
    );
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
    required bool caseInsensitive,
    required String fromDir,
    required String fromName,
    required String toDir,
    required String toName,
  }) {
    if (!caseInsensitive) return false;
    return normalizeBoundaryPath(fromDir).toLowerCase() ==
            normalizeBoundaryPath(toDir).toLowerCase() &&
        fromName != toName &&
        fromName.toLowerCase() == toName.toLowerCase();
  }

  static String _errorMessageLower(Object error) {
    if (error is CoreFfiError) return error.message.toLowerCase();
    return '$error'.toLowerCase();
  }

  static bool _looksLikeNotFound(String lowerError) {
    return lowerError.contains('not found') ||
        lowerError.contains('404') ||
        lowerError.contains('no such file') ||
        lowerError.contains('enoent');
  }
}
