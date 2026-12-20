import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/controllers/file_undo_controller.dart';

export 'package:orbis/features/browser/controllers/file_undo_controller.dart';

/// Backward-compatible Desktop alias for [FileUndoState].
typedef DesktopFileUndoState = FileUndoState;

/// Backward-compatible Desktop alias for [FileUndoNotifier].
typedef DesktopFileUndoNotifier = FileUndoNotifier;

/// Backward-compatible Desktop alias pointing to the shared cross-shell
/// [fileUndoProvider] singleton.
final desktopFileUndoProvider = fileUndoProvider;

/// Backward-compatible Desktop alias for [recordUndoableFileTransfer].
Future<UndoableFileAction?> recordUndoableDesktopTransfer(
  WidgetRef ref, {
  required String srcServerId,
  required String dstServerId,
  required String dstDir,
  required bool isMove,
  required TransferConflictOutcome outcome,
}) {
  return recordUndoableFileTransfer(
    ref,
    srcServerId: srcServerId,
    dstServerId: dstServerId,
    dstDir: dstDir,
    isMove: isMove,
    outcome: outcome,
  );
}

/// Backward-compatible Desktop alias for [recordUndoableFileTransferWith].
Future<UndoableFileAction?> recordUndoableDesktopTransferWith({
  required FileUndoNotifier undoNotifier,
  required CoreRepository repo,
  required String srcServerId,
  required String dstServerId,
  required String dstDir,
  required bool isMove,
  required TransferConflictOutcome outcome,
}) {
  return recordUndoableFileTransferWith(
    undoNotifier: undoNotifier,
    repo: repo,
    srcServerId: srcServerId,
    dstServerId: dstServerId,
    dstDir: dstDir,
    isMove: isMove,
    outcome: outcome,
  );
}

/// Backward-compatible Desktop alias for [executeFileUndoWithFeedback].
Future<UndoExecutionResult> executeDesktopUndoWithFeedback({
  required BuildContext context,
  required WidgetRef ref,
  int? expectedTopActionId,
  bool allowRedoOnUndo = true,
}) {
  return executeFileUndoWithFeedback(
    context: context,
    ref: ref,
    expectedTopActionId: expectedTopActionId,
    allowRedoOnUndo: allowRedoOnUndo,
  );
}

/// Backward-compatible Desktop alias for [executeFileRedoWithFeedback].
Future<UndoExecutionResult> executeDesktopRedoWithFeedback({
  required BuildContext context,
  required WidgetRef ref,
  int? expectedTopActionId,
}) {
  return executeFileRedoWithFeedback(
    context: context,
    ref: ref,
    expectedTopActionId: expectedTopActionId,
  );
}
