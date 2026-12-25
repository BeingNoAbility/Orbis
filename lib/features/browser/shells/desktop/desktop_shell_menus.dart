import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_controller.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Displays the Primary pane entry context menu and dispatches the selected action.
Future<void> showPrimaryEntryContextMenuAndHandle({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required FileEntry entry,
  required bool splitViewOpen,
  required bool showHiddenFiles,
  required DesktopTabController tabController,
  required ValueChanged<FileEntry> onOpen,
  required ValueChanged<FileEntry> onPreview,
  required ValueChanged<FileEntry> onInspect,
  required Future<void> Function(
    BuildContext context,
    List<FileEntry> targets, {
    required bool isMove,
  })
  onTransferToSplitPane,
}) async {
  final strings = ref.read(appLocalizationsProvider);
  final activeServerId = ref.read(activeServerIdProvider);
  final perms = ref.read(activeDirectoryPermissionsProvider);
  final splitServerId =
      ref.read(secondaryPaneServerIdProvider) ?? kLocalServerId;
  final splitPath = ref
      .read(directoryPaneProvider(BrowserPaneId.secondary))
      .path;
  final secondaryPerms = splitViewOpen
      ? (ref
                .read(
                  pathPermissionsProvider((
                    serverId: splitServerId,
                    path: splitPath,
                  )),
                )
                .value ??
            loadingReadOnlyPermissions)
      : loadingReadOnlyPermissions;
  final canCopyToSplit =
      splitViewOpen &&
      activeServerId != null &&
      canAcceptTransferInto(
        srcServerId: activeServerId,
        dstServerId: splitServerId,
        isMove: false,
        dstPerms: secondaryPerms,
      );
  final canMoveToSplit =
      splitViewOpen &&
      activeServerId != null &&
      perms.canMove &&
      canAcceptTransferInto(
        srcServerId: activeServerId,
        dstServerId: splitServerId,
        isMove: true,
        dstPerms: secondaryPerms,
      );
  final action = await showDesktopEntryContextMenu(
    context: context,
    ref: ref,
    globalPosition: globalPosition,
    entry: entry,
    canCopyToOtherPane: canCopyToSplit,
    canMoveToOtherPane: canMoveToSplit,
    copyToOtherLabel: strings.copyToRightPane,
    moveToOtherLabel: strings.moveToRightPane,
  );
  if (!context.mounted || action == null) return;
  await _dispatchPrimaryEntryAction(
    context: context,
    ref: ref,
    entry: entry,
    action: action,
    showHiddenFiles: showHiddenFiles,
    tabController: tabController,
    onOpen: onOpen,
    onPreview: onPreview,
    onInspect: onInspect,
    onTransferToSplitPane: onTransferToSplitPane,
  );
}

Future<void> _dispatchPrimaryEntryAction({
  required BuildContext context,
  required WidgetRef ref,
  required FileEntry entry,
  required String action,
  required bool showHiddenFiles,
  required DesktopTabController tabController,
  required ValueChanged<FileEntry> onOpen,
  required ValueChanged<FileEntry> onPreview,
  required ValueChanged<FileEntry> onInspect,
  required Future<void> Function(
    BuildContext context,
    List<FileEntry> targets, {
    required bool isMove,
  })
  onTransferToSplitPane,
}) async {
  final state = ref.read(browserProvider);
  final isLocal = ref.read(isLocalStorageActiveProvider);
  final activeSid = ref.read(activeServerIdProvider);
  final sel = tabController.selectedEntries(
    state,
    isLocal: isLocal,
    showHiddenFiles: showHiddenFiles,
  );
  final targets = sel.any((e) => e.path == entry.path)
      ? sel
      : <FileEntry>[entry];

  switch (action) {
    case 'open':
      onOpen(entry);
    case 'preview':
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      onPreview(entry);
    case 'pin':
      if (activeSid != null) {
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: activeSid, entry: entry);
      }
    case 'inspect':
      onInspect(entry);
    case 'remote_copy' ||
        'remote_cut' ||
        'remote_paste' ||
        'remote_move' ||
        'remote_copy_to' ||
        'copy_to_other_pane' ||
        'move_to_other_pane':
      await _dispatchPrimaryTransferAction(
        context: context,
        ref: ref,
        action: action,
        activeSid: activeSid,
        fallbackDir: state.path,
        targets: targets,
        tabController: tabController,
        onTransferToSplitPane: onTransferToSplitPane,
      );
    case 'open_external':
      await BrowserEntryActions.openExternally(
        context,
        ref,
        entry,
        openTransferDrawerOnDownload: true,
      );
    case 'share_link':
      await DesktopPaneActionCoordinator.openShareDialog(
        context,
        ref,
        serverId: activeSid,
        entry: entry,
      );
    case 'copy_link':
      await DesktopPaneActionCoordinator.copyStreamLink(
        context,
        ref,
        serverId: activeSid,
        entry: entry,
      );
    case 'download':
      await BrowserEntryActions.downloadEntries(
        context,
        ref,
        entries: <FileEntry>[entry],
        fallbackSrcDir: state.path,
        openTransferDrawer: true,
      );
    case 'rename':
      await DesktopPaneActionCoordinator.promptRename(
        context,
        ref,
        paneId: BrowserPaneId.primary,
        entry: entry,
      );
    case 'delete':
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: BrowserPaneId.primary,
        entries: <FileEntry>[entry],
        serverId: activeSid,
        onDeleted: tabController.clearSelection,
      );
    case 'delete_permanent':
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: BrowserPaneId.primary,
        entries: <FileEntry>[entry],
        serverId: activeSid,
        forcePermanent: true,
        onDeleted: tabController.clearSelection,
      );
  }
}

Future<void> _dispatchPrimaryTransferAction({
  required BuildContext context,
  required WidgetRef ref,
  required String action,
  required String? activeSid,
  required String fallbackDir,
  required List<FileEntry> targets,
  required DesktopTabController tabController,
  required Future<void> Function(
    BuildContext context,
    List<FileEntry> targets, {
    required bool isMove,
  })
  onTransferToSplitPane,
}) async {
  switch (action) {
    case 'remote_copy':
      DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: activeSid,
        fallbackDir: fallbackDir,
        targets: targets,
        isCut: false,
      );
    case 'remote_cut':
      DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: activeSid,
        fallbackDir: fallbackDir,
        targets: targets,
        isCut: true,
      );
    case 'remote_paste':
      await DesktopPaneActionCoordinator.pasteRemoteClipboard(context, ref);
    case 'remote_move':
      await DesktopPaneActionCoordinator.promptMoveOrCopy(
        context,
        ref,
        targets: targets,
        isCopy: false,
        onCompleted: tabController.clearSelection,
      );
    case 'remote_copy_to':
      await DesktopPaneActionCoordinator.promptMoveOrCopy(
        context,
        ref,
        targets: targets,
        isCopy: true,
        onCompleted: tabController.clearSelection,
      );
    case 'copy_to_other_pane':
      await onTransferToSplitPane(context, targets, isMove: false);
    case 'move_to_other_pane':
      await onTransferToSplitPane(context, targets, isMove: true);
  }
}

/// Displays the Primary pane blank-area context menu and executes the selection.
Future<void> showPrimaryBlankContextMenuAndHandle({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required DesktopViewMode viewMode,
  required bool showHiddenFiles,
  required DesktopTabController tabController,
  required VoidCallback onToggleViewMode,
}) async {
  final settings = ref.read(appSettingsProvider);
  final supportsOfflineDl = ref.read(activeOfflineToolsProvider).isNotEmpty;
  final caps = PlatformCapabilities.resolve(
    formFactor: AppFormFactor.desktop,
    platform: Theme.of(context).platform,
  );
  final isLocal = ref.read(isLocalStorageActiveProvider);
  final action = await showDesktopBlankContextMenu(
    context: context,
    ref: ref,
    globalPosition: globalPosition,
    viewMode: viewMode,
    supportsOfflineDl: supportsOfflineDl,
    supportsUploadFolder: !isLocal && !caps.isTouchPrimary,
  );
  if (!context.mounted || action == null) return;
  final state = ref.read(browserProvider);
  switch (action) {
    case 'refresh':
      await ref.read(browserProvider.notifier).refresh();
    case 'remote_paste':
      await DesktopPaneActionCoordinator.pasteRemoteClipboard(context, ref);
    case 'new_folder':
      await DesktopPaneActionCoordinator.promptNewFolder(
        context,
        ref,
        paneId: BrowserPaneId.primary,
      );
    case 'upload':
      await BrowserEntryActions.promptUpload(
        context,
        ref,
        currentDir: state.path,
        allowManualPathFallback: true,
        openTransferDrawer: true,
      );
    case 'upload_folder':
      await BrowserEntryActions.promptUploadFolder(
        context,
        ref,
        currentDir: state.path,
        openTransferDrawer: true,
      );
    case 'offline_download':
      await showOfflineDownloadDialog(
        context: context,
        ref: ref,
        targetPath: state.path,
        serverId: ref.read(activeServerIdProvider),
      );
    case 'toggle_view':
      onToggleViewMode();
    case 'toggle_grid_preview':
      ref
          .read(appSettingsProvider.notifier)
          .setGridInlinePreview(!settings.gridInlinePreview);
    case 'select_all':
      tabController.selectAll(
        state,
        isLocal: isLocal,
        showHiddenFiles: showHiddenFiles,
      );
  }
}
