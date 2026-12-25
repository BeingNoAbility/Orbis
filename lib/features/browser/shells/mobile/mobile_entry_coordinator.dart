import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/controllers/file_undo_controller.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Orchestrates Mobile file-entry interactions (opening, action popover,
/// copy/move/paste with undo snackbars, rename, new folder, upload, download,
/// and external-app handoff) so [MobileShell] stays focused on navigation state.
class MobileEntryCoordinator {
  /// Creates a mobile entry coordinator.
  const MobileEntryCoordinator({
    required this.ref,
    required this.onOpenEntryOverride,
    required this.onEnteredDir,
    required this.isMounted,
  });

  final WidgetRef ref;
  final void Function(FileEntry entry)? onOpenEntryOverride;
  final VoidCallback onEnteredDir;
  final bool Function() isMounted;

  /// Opens a file entry or enters a directory.
  void openEntry(BuildContext context, FileEntry entry) {
    if (!entry.isDir) {
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    }
    BrowserEntryActions.openEntry(
      context,
      ref,
      entry,
      onOpenEntry: onOpenEntryOverride,
      onEnteredDir: () {
        if (isMounted()) {
          onEnteredDir();
        }
      },
    );
  }

  /// Opens the anchored frosted entry action popover for [entry].
  void openEntrySheet(
    BuildContext context,
    AppLocalizations strings,
    FileEntry entry, {
    Offset? anchorPosition,
  }) {
    unawaited(
      showMobileEntryActionSheet(
        context: context,
        ref: ref,
        strings: strings,
        entry: entry,
        anchorPosition: anchorPosition,
        onOpen: () => openEntry(context, entry),
        onMove: () => unawaited(promptMoveOrCopy(context, strings, entry)),
        onCopyTo: () =>
            unawaited(promptMoveOrCopy(context, strings, entry, isCopy: true)),
        onShare: entry.isDir
            ? null
            : () {
                final sid = ref.read(activeServerIdProvider);
                if (sid == null) return;
                unawaited(
                  showOrbisShareDialog(
                    context: context,
                    ref: ref,
                    serverId: sid,
                    entry: entry,
                  ),
                );
              },
        onRename: () => unawaited(promptRename(context, strings, entry)),
        onOpenExternally: () => unawaited(openExternally(context, entry)),
        onDownload: () => unawaited(enqueueDownload(context, entry)),
      ),
    );
  }

  /// Pastes the active remote clipboard with conflict resolution and undo toast.
  Future<void> pasteRemoteClipboard(BuildContext context) async {
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    await BrowserEntryActions.pasteClipboardWithConflictResolution(
      context,
      ref,
      openTransferDrawer: false,
      suppressSuccessToast: true,
      onTransferSucceeded:
          ({
            required srcServerId,
            required dstServerId,
            required dstDir,
            required isMove,
            required outcome,
          }) async {
            final undoAction = await recordUndoableFileTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError ||
                messenger == null ||
                !messenger.mounted ||
                container == null) {
              return;
            }
            final liveStrings = container.read(appLocalizationsProvider);
            final crossSite = srcServerId != dstServerId;
            final message = crossSite || outcome.queuedTasks > 0
                ? liveStrings.queuedItemSForTransfer(outcome.executedCount)
                : isMove
                ? liveStrings.movedItemSHere(outcome.executedCount)
                : liveStrings.copiedItemSHere(outcome.executedCount);
            showMobileActionSnackBar(
              messenger: messenger,
              container: container,
              message: message,
              undoAction: undoAction,
            );
          },
    );
  }

  /// Enqueues a single entry for download.
  Future<void> enqueueDownload(BuildContext context, FileEntry entry) =>
      downloadEntries(context, <FileEntry>[entry]);

  /// Enqueues [entries] for download on mobile.
  Future<void> downloadEntries(BuildContext context, List<FileEntry> entries) =>
      BrowserEntryActions.downloadEntries(
        context,
        ref,
        entries: entries,
        fallbackSrcDir: ref.read(browserProvider).path,
        isMobileOverride: true,
      );

  /// Launches the mobile file upload picker for the active directory.
  Future<void> promptUpload(BuildContext context) =>
      BrowserEntryActions.promptUpload(
        context,
        ref,
        currentDir: ref.read(browserProvider).path,
      );

  /// Prompts for a new folder name and records an undoable create action.
  Future<void> promptNewFolder(
    BuildContext context,
    AppLocalizations strings,
  ) async {
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    final created = await BrowserEntryActions.promptNewFolder(
      context,
      ref,
      checkExistenceBeforeCreate: true,
    );
    if (created == null) return;
    if (!created.existedBefore &&
        BrowserEntryActions.isSingleSegmentFolderName(created.folderName)) {
      final action = undoNotifier.recordCreateFolder(
        serverId: created.serverId,
        parentDir: created.parentDir,
        folderName: created.folderName,
      );
      if (messenger == null || !messenger.mounted || container == null) return;
      final liveStrings = container.read(appLocalizationsProvider);
      showMobileActionSnackBar(
        messenger: messenger,
        container: container,
        message: liveStrings.createdFolderToast(created.folderName),
        undoAction: action,
      );
    } else {
      undoNotifier.notifyDirectoryMutation(
        serverId: created.serverId,
        affectedDirs: <String>[created.parentDir],
      );
    }
  }

  /// Prompts to rename [entry] and records an undoable rename action.
  Future<void> promptRename(
    BuildContext context,
    AppLocalizations strings,
    FileEntry entry,
  ) async {
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    final renamed = await BrowserEntryActions.promptRename(context, ref, entry);
    if (renamed == null) return;
    final action = undoNotifier.recordRename(
      serverId: renamed.serverId,
      parentDir: renamed.parentDir,
      oldName: renamed.oldName,
      newName: renamed.newName,
    );
    if (messenger == null || !messenger.mounted || container == null) return;
    final liveStrings = container.read(appLocalizationsProvider);
    showMobileActionSnackBar(
      messenger: messenger,
      container: container,
      message: liveStrings.renamedItemToast(renamed.newName),
      undoAction: action,
    );
  }

  /// Prompts for a Copy-to or Move-to destination and shows an undo toast.
  Future<void> promptMoveOrCopy(
    BuildContext context,
    AppLocalizations strings,
    FileEntry entry, {
    bool isCopy = false,
  }) {
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    return BrowserEntryActions.promptMoveOrCopy(
      context,
      ref,
      targets: <FileEntry>[entry],
      isCopy: isCopy,
      suppressSuccessToast: true,
      onTransferSucceeded:
          ({
            required srcServerId,
            required dstServerId,
            required dstServerName,
            required dstDir,
            required isMove,
            required outcome,
          }) async {
            final undoAction = await recordUndoableFileTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError ||
                messenger == null ||
                !messenger.mounted ||
                container == null) {
              return;
            }
            final liveStrings = container.read(appLocalizationsProvider);
            final message = outcome.queuedTasks > 0
                ? liveStrings.queuedTransferS(
                    outcome.queuedTasks,
                    dstServerName,
                  )
                : isMove
                ? liveStrings.movedItemSTo(
                    outcome.executedCount,
                    dstServerName,
                    dstDir,
                  )
                : liveStrings.copiedItemSTo(
                    outcome.executedCount,
                    dstServerName,
                    dstDir,
                  );
            showMobileActionSnackBar(
              messenger: messenger,
              container: container,
              message: message,
              undoAction: undoAction,
            );
          },
    );
  }

  /// Hands [entry] off to an external OS app.
  Future<void> openExternally(BuildContext context, FileEntry entry) =>
      BrowserEntryActions.openExternally(context, ref, entry);

  /// Displays either an undo-capable snackbar or a plain toast.
  void showMobileActionSnackBar({
    required ScaffoldMessengerState messenger,
    required ProviderContainer container,
    required String message,
    UndoableFileAction? undoAction,
  }) {
    if (!messenger.mounted) return;
    if (undoAction != null) {
      showUndoableActionSnackBarWithMessenger(
        messenger: messenger,
        container: container,
        message: message,
        action: undoAction,
        duration: kMobileUndoSnackBarDuration,
        allowRedoOnUndo: true,
      );
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}
