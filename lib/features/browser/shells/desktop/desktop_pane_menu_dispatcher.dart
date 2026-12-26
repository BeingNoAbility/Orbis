import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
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
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Shared entry context-menu parameters for Primary and Secondary Desktop panes.
class DesktopPaneEntryMenuContext {
  /// Creates an entry menu dispatch context.
  const DesktopPaneEntryMenuContext({
    required this.paneId,
    required this.serverId,
    required this.entry,
    required this.perms,
    required this.showInspect,
    required this.canCopyToOtherPane,
    required this.canMoveToOtherPane,
    required this.copyToOtherLabel,
    required this.moveToOtherLabel,
    required this.getSelectedEntries,
    required this.onOpen,
    required this.onPreview,
    required this.onPasteClipboard,
    required this.onPromptMoveOrCopy,
    required this.onTransferToOtherPane,
    required this.onClearSelection,
    this.onInspect,
  });

  final BrowserPaneId paneId;
  final String? serverId;
  final FileEntry entry;
  final AccountPermissions perms;
  final bool showInspect;
  final bool canCopyToOtherPane;
  final bool canMoveToOtherPane;
  final String copyToOtherLabel;
  final String moveToOtherLabel;
  final List<FileEntry> Function(BrowserState state) getSelectedEntries;
  final ValueChanged<FileEntry> onOpen;
  final ValueChanged<FileEntry> onPreview;
  final Future<void> Function() onPasteClipboard;
  final Future<void> Function(List<FileEntry> targets, {required bool isCopy})
  onPromptMoveOrCopy;
  final Future<void> Function(List<FileEntry> targets, {required bool isMove})
  onTransferToOtherPane;
  final VoidCallback onClearSelection;
  final ValueChanged<FileEntry>? onInspect;
}

/// Shared blank-area context-menu parameters for Primary and Secondary Desktop panes.
class DesktopPaneBlankMenuContext {
  /// Creates a blank-area menu dispatch context.
  const DesktopPaneBlankMenuContext({
    required this.paneId,
    required this.serverId,
    required this.perms,
    required this.viewMode,
    required this.onPasteClipboard,
    required this.onToggleViewMode,
    required this.onSelectAll,
  });

  final BrowserPaneId paneId;
  final String? serverId;
  final AccountPermissions perms;
  final DesktopViewMode viewMode;
  final Future<void> Function() onPasteClipboard;
  final VoidCallback onToggleViewMode;
  final void Function(BrowserState state) onSelectAll;
}

/// Resolves whether [serverId] is an OpenList site with at least one available
/// server-side offline download tool.
bool supportsOfflineDownloadForServer(
  WidgetRef ref,
  String? serverId, {
  bool watch = false,
}) {
  if (serverId == null || serverId == kLocalServerId) return false;
  final servers =
      (watch ? ref.watch(serverListProvider) : ref.read(serverListProvider))
          .value ??
      const <ServerConfig>[];
  ServerConfig? match;
  for (final s in servers) {
    if (s.id == serverId) {
      match = s;
      break;
    }
  }
  if (match == null || match.serverType != ServerType.openList) return false;
  final tools =
      (watch
              ? ref.watch(offlineDownloadToolsProvider(serverId))
              : ref.read(offlineDownloadToolsProvider(serverId)))
          .value ??
      const <String>[];
  return tools.isNotEmpty;
}

/// Computes whether entries in one Desktop Split View pane can be copied or
/// moved directly into the opposite pane's current location.
({bool canCopy, bool canMove}) resolveCrossPaneTransferCapabilities(
  WidgetRef ref, {
  required String? srcServerId,
  required AccountPermissions srcPerms,
  required String? dstServerId,
  required String dstPath,
  required bool splitOpen,
  bool watch = false,
}) {
  if (!splitOpen || srcServerId == null || dstServerId == null) {
    return (canCopy: false, canMove: false);
  }
  final dstAsync = watch
      ? ref.watch(
          pathPermissionsProvider((serverId: dstServerId, path: dstPath)),
        )
      : ref.read(
          pathPermissionsProvider((serverId: dstServerId, path: dstPath)),
        );
  final dstPerms = dstAsync.value ?? loadingReadOnlyPermissions;
  return (
    canCopy: canAcceptTransferInto(
      srcServerId: srcServerId,
      dstServerId: dstServerId,
      isMove: false,
      dstPerms: dstPerms,
    ),
    canMove:
        srcPerms.canMove &&
        canAcceptTransferInto(
          srcServerId: srcServerId,
          dstServerId: dstServerId,
          isMove: true,
          dstPerms: dstPerms,
        ),
  );
}

/// Resolves the target entry list for a context menu action on [entry].
///
/// When [entry] belongs to [selectedEntries], returns the full multi-selection;
/// otherwise operates solely on `[entry]`.
List<FileEntry> resolveDesktopMenuTargets({
  required FileEntry entry,
  required List<FileEntry> selectedEntries,
}) {
  return selectedEntries.any((e) => e.path == entry.path)
      ? selectedEntries
      : <FileEntry>[entry];
}

/// Displays the unified Desktop entry context menu for either Primary or
/// Secondary pane and dispatches the selected [DesktopEntryMenuAction].
Future<void> showAndDispatchDesktopEntryContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required DesktopPaneEntryMenuContext menu,
}) async {
  final action = await showDesktopEntryContextMenu(
    context: context,
    ref: ref,
    globalPosition: globalPosition,
    entry: menu.entry,
    serverIdOverride: menu.serverId,
    permissionsOverride: menu.perms,
    showInspect: menu.showInspect,
    canCopyToOtherPane: menu.canCopyToOtherPane,
    canMoveToOtherPane: menu.canMoveToOtherPane,
    copyToOtherLabel: menu.copyToOtherLabel,
    moveToOtherLabel: menu.moveToOtherLabel,
  );
  if (!context.mounted || action == null) return;
  await dispatchDesktopEntryMenuAction(
    context: context,
    ref: ref,
    action: action,
    menu: menu,
  );
}

/// Exhaustively dispatches a typed [DesktopEntryMenuAction] for either Primary
/// or Secondary Desktop pane with identical multi-select target propagation.
Future<void> dispatchDesktopEntryMenuAction({
  required BuildContext context,
  required WidgetRef ref,
  required DesktopEntryMenuAction action,
  required DesktopPaneEntryMenuContext menu,
}) async {
  final state = ref.read(directoryPaneProvider(menu.paneId));
  final selected = menu.getSelectedEntries(state);
  final targets = resolveDesktopMenuTargets(
    entry: menu.entry,
    selectedEntries: selected,
  );

  switch (action) {
    case DesktopEntryMenuAction.open:
      menu.onOpen(menu.entry);
    case DesktopEntryMenuAction.preview:
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      menu.onPreview(menu.entry);
    case DesktopEntryMenuAction.openExternal:
      await BrowserEntryActions.openExternally(
        context,
        ref,
        menu.entry,
        serverIdOverride: menu.serverId,
        openTransferDrawerOnDownload: true,
      );
    case DesktopEntryMenuAction.remoteCopy:
      DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: menu.serverId,
        fallbackDir: state.path,
        targets: targets,
        isCut: false,
      );
    case DesktopEntryMenuAction.remoteCut:
      DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: menu.serverId,
        fallbackDir: state.path,
        targets: targets,
        isCut: true,
      );
    case DesktopEntryMenuAction.remotePaste:
      await menu.onPasteClipboard();
    case DesktopEntryMenuAction.remoteCopyTo:
      await menu.onPromptMoveOrCopy(targets, isCopy: true);
    case DesktopEntryMenuAction.remoteMove:
      await menu.onPromptMoveOrCopy(targets, isCopy: false);
    case DesktopEntryMenuAction.copyToOtherPane:
      await menu.onTransferToOtherPane(targets, isMove: false);
    case DesktopEntryMenuAction.moveToOtherPane:
      await menu.onTransferToOtherPane(targets, isMove: true);
    case DesktopEntryMenuAction.download:
      await BrowserEntryActions.downloadEntries(
        context,
        ref,
        entries: targets,
        paneId: menu.paneId,
        serverIdOverride: menu.serverId,
        fallbackSrcDir: state.path,
        openTransferDrawer: true,
      );
    case DesktopEntryMenuAction.shareLink:
      await DesktopPaneActionCoordinator.openShareDialog(
        context,
        ref,
        serverId: menu.serverId,
        entry: menu.entry,
      );
    case DesktopEntryMenuAction.copyLink:
      await DesktopPaneActionCoordinator.copyStreamLink(
        context,
        ref,
        serverId: menu.serverId,
        entry: menu.entry,
      );
    case DesktopEntryMenuAction.pin:
      if (menu.serverId != null) {
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: menu.serverId!, entry: menu.entry);
      }
    case DesktopEntryMenuAction.inspect:
      menu.onInspect?.call(menu.entry);
    case DesktopEntryMenuAction.rename:
      await DesktopPaneActionCoordinator.promptRename(
        context,
        ref,
        paneId: menu.paneId,
        entry: menu.entry,
        serverIdOverride: menu.serverId,
      );
    case DesktopEntryMenuAction.delete:
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: menu.paneId,
        entries: targets,
        serverId: menu.serverId,
        onDeleted: menu.onClearSelection,
      );
    case DesktopEntryMenuAction.deletePermanent:
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: menu.paneId,
        entries: targets,
        serverId: menu.serverId,
        forcePermanent: true,
        onDeleted: menu.onClearSelection,
      );
  }
}

/// Displays the unified Desktop blank-area context menu for either Primary or
/// Secondary pane and dispatches the selected [DesktopBlankMenuAction].
Future<void> showAndDispatchDesktopBlankContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required DesktopPaneBlankMenuContext menu,
}) async {
  final caps = PlatformCapabilities.resolve(
    formFactor: AppFormFactor.desktop,
    platform: Theme.of(context).platform,
  );
  final supportsOfflineDl = supportsOfflineDownloadForServer(
    ref,
    menu.serverId,
  );
  final action = await showDesktopBlankContextMenu(
    context: context,
    ref: ref,
    globalPosition: globalPosition,
    viewMode: menu.viewMode,
    supportsOfflineDl: supportsOfflineDl,
    supportsUploadFolder:
        menu.serverId != null &&
        menu.serverId != kLocalServerId &&
        !caps.isTouchPrimary,
    serverIdOverride: menu.serverId,
    permissionsOverride: menu.perms,
  );
  if (!context.mounted || action == null) return;
  await dispatchDesktopBlankMenuAction(
    context: context,
    ref: ref,
    action: action,
    menu: menu,
  );
}

/// Exhaustively dispatches a typed [DesktopBlankMenuAction] for either Primary
/// or Secondary Desktop pane.
Future<void> dispatchDesktopBlankMenuAction({
  required BuildContext context,
  required WidgetRef ref,
  required DesktopBlankMenuAction action,
  required DesktopPaneBlankMenuContext menu,
}) async {
  final state = ref.read(directoryPaneProvider(menu.paneId));
  final settings = ref.read(appSettingsProvider);

  switch (action) {
    case DesktopBlankMenuAction.refresh:
      await ref.read(directoryPaneProvider(menu.paneId).notifier).refresh();
    case DesktopBlankMenuAction.remotePaste:
      await menu.onPasteClipboard();
    case DesktopBlankMenuAction.newFolder:
      await DesktopPaneActionCoordinator.promptNewFolder(
        context,
        ref,
        paneId: menu.paneId,
        serverIdOverride: menu.serverId,
      );
    case DesktopBlankMenuAction.upload:
      await BrowserEntryActions.promptUpload(
        context,
        ref,
        currentDir: state.path,
        serverIdOverride: menu.serverId,
        allowManualPathFallback: true,
        openTransferDrawer: true,
      );
    case DesktopBlankMenuAction.uploadFolder:
      await BrowserEntryActions.promptUploadFolder(
        context,
        ref,
        currentDir: state.path,
        paneId: menu.paneId,
        serverIdOverride: menu.serverId,
        openTransferDrawer: true,
      );
    case DesktopBlankMenuAction.offlineDownload:
      await showOfflineDownloadDialog(
        context: context,
        ref: ref,
        targetPath: state.path,
        serverId: menu.serverId,
      );
    case DesktopBlankMenuAction.toggleView:
      menu.onToggleViewMode();
    case DesktopBlankMenuAction.toggleGridPreview:
      ref
          .read(appSettingsProvider.notifier)
          .setGridInlinePreview(!settings.gridInlinePreview);
    case DesktopBlankMenuAction.selectAll:
      menu.onSelectAll(state);
  }
}
