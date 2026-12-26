import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_context_menus.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/src/rust/models.dart';

/// State & callbacks passed to [handleDesktopSplitPaneKeyEvent].
class DesktopSplitPaneKeyContext {
  /// Creates a secondary pane keyboard context.
  const DesktopSplitPaneKeyContext({
    required this.ref,
    required this.state,
    required this.serverId,
    required this.perms,
    required this.searchFocus,
    required this.viewportFocus,
    required this.narrowSearchExpanded,
    required this.localFilter,
    required this.selectedPaths,
    required this.selectedEntries,
    required this.onClearSearchAndFilter,
    required this.onCloseNarrowSearch,
    required this.onExpandNarrowSearch,
    required this.onClearSelection,
    required this.onSelectAll,
    required this.onGoBack,
    required this.onGoForward,
    required this.onGoUp,
    required this.onRefresh,
    required this.onPasteClipboard,
  });

  final WidgetRef ref;
  final BrowserState state;
  final String serverId;
  final AccountPermissions perms;
  final FocusNode searchFocus;
  final FocusNode viewportFocus;
  final bool narrowSearchExpanded;
  final String localFilter;
  final Set<String> selectedPaths;
  final List<FileEntry> selectedEntries;
  final VoidCallback onClearSearchAndFilter;
  final VoidCallback onCloseNarrowSearch;
  final VoidCallback onExpandNarrowSearch;
  final VoidCallback onClearSelection;
  final VoidCallback onSelectAll;
  final VoidCallback onGoBack;
  final VoidCallback onGoForward;
  final VoidCallback onGoUp;
  final VoidCallback onRefresh;
  final VoidCallback onPasteClipboard;
}

/// Scoped keyboard shortcut handler for [DesktopSecondaryPane].
KeyEventResult handleDesktopSplitPaneKeyEvent(
  BuildContext context,
  KeyEvent event,
  DesktopSplitPaneKeyContext ctx,
) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  if (ModalRoute.of(context)?.isCurrent == false) {
    return KeyEventResult.ignored;
  }
  final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
  final editingText =
      ctx.searchFocus.hasFocus ||
      focusedWidget is EditableText ||
      FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<EditableText>() !=
          null;
  if (editingText) {
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        ctx.searchFocus.hasFocus) {
      ctx.onClearSearchAndFilter();
      if (ctx.narrowSearchExpanded) ctx.onCloseNarrowSearch();
      ctx.viewportFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  final shortcuts = ctx.ref.read(appSettingsProvider).shortcuts;
  final navResult = _handleSplitNavigationKey(context, event, ctx, shortcuts);
  if (navResult != null) return navResult;
  return _handleSplitMutationKey(context, event, ctx, shortcuts);
}

KeyEventResult? _handleSplitNavigationKey(
  BuildContext context,
  KeyDownEvent event,
  DesktopSplitPaneKeyContext ctx,
  Map<String, String> shortcuts,
) {
  bool hit(String id, String fallback) =>
      ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

  if (event.logicalKey == LogicalKeyboardKey.escape) {
    if (ctx.selectedPaths.isNotEmpty) {
      ctx.onClearSelection();
      return KeyEventResult.handled;
    }
    if (ctx.localFilter.isNotEmpty || ctx.state.isSearching) {
      ctx.onClearSearchAndFilter();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
      HardwareKeyboard.instance.isAltPressed) {
    ctx.onGoBack();
    return KeyEventResult.handled;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
      HardwareKeyboard.instance.isAltPressed) {
    ctx.onGoForward();
    return KeyEventResult.handled;
  }
  if (hit('refresh', 'F5')) {
    ctx.onRefresh();
    return KeyEventResult.handled;
  }
  if (hit('undo', 'Ctrl+Z')) {
    unawaited(executeDesktopUndoWithFeedback(context: context, ref: ctx.ref));
    return KeyEventResult.handled;
  }
  if (hit('redo', 'Ctrl+Y') || matchesDesktopRedoAlias(event, shortcuts)) {
    unawaited(executeDesktopRedoWithFeedback(context: context, ref: ctx.ref));
    return KeyEventResult.handled;
  }
  if (hit('focusSearch', 'Ctrl+F')) {
    ctx.onExpandNarrowSearch();
    return KeyEventResult.handled;
  }
  if (hit('selectAll', 'Ctrl+A')) {
    ctx.onSelectAll();
    return KeyEventResult.handled;
  }
  if (hit('goUp', 'Backspace')) {
    ctx.onGoUp();
    return KeyEventResult.handled;
  }
  return null;
}

KeyEventResult _handleSplitMutationKey(
  BuildContext context,
  KeyDownEvent event,
  DesktopSplitPaneKeyContext ctx,
  Map<String, String> shortcuts,
) {
  bool hit(String id, String fallback) =>
      ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

  if (hit('copy', 'Ctrl+C') && ctx.selectedPaths.isNotEmpty) {
    DesktopPaneActionCoordinator.stageEntriesToClipboard(
      context,
      ctx.ref,
      serverId: ctx.serverId,
      fallbackDir: ctx.state.path,
      targets: ctx.selectedEntries,
      isCut: false,
    );
    return KeyEventResult.handled;
  }
  if (hit('cut', 'Ctrl+X') &&
      ctx.selectedPaths.isNotEmpty &&
      ctx.perms.canMove) {
    DesktopPaneActionCoordinator.stageEntriesToClipboard(
      context,
      ctx.ref,
      serverId: ctx.serverId,
      fallbackDir: ctx.state.path,
      targets: ctx.selectedEntries,
      isCut: true,
    );
    return KeyEventResult.handled;
  }
  if (hit('paste', 'Ctrl+V')) {
    final clip = ctx.ref.read(remoteClipboardProvider);
    if (canPasteRemoteClipboard(
      clip: clip,
      activeServerId: ctx.serverId,
      activePerms: ctx.perms,
    )) {
      ctx.onPasteClipboard();
    }
    return KeyEventResult.handled;
  }
  if (hit('newFolder', 'Ctrl+Shift+N') && ctx.perms.canWrite) {
    unawaited(
      DesktopPaneActionCoordinator.promptNewFolder(
        context,
        ctx.ref,
        paneId: BrowserPaneId.secondary,
        serverIdOverride: ctx.serverId,
      ),
    );
    return KeyEventResult.handled;
  }
  if (hit('rename', 'F2') && ctx.perms.canRename) {
    if (ctx.selectedEntries.length == 1) {
      unawaited(
        DesktopPaneActionCoordinator.promptRename(
          context,
          ctx.ref,
          paneId: BrowserPaneId.secondary,
          entry: ctx.selectedEntries.first,
          serverIdOverride: ctx.serverId,
        ),
      );
    }
    return KeyEventResult.handled;
  }
  final kb = HardwareKeyboard.instance;
  final isShiftDelete =
      event.logicalKey == LogicalKeyboardKey.delete &&
      kb.isShiftPressed &&
      !kb.isControlPressed &&
      !kb.isMetaPressed &&
      !kb.isAltPressed;
  if (isShiftDelete && ctx.perms.canDelete) {
    if (ctx.selectedEntries.isNotEmpty) {
      unawaited(
        DesktopPaneActionCoordinator.confirmAndDelete(
          context,
          ctx.ref,
          paneId: BrowserPaneId.secondary,
          entries: ctx.selectedEntries,
          serverId: ctx.serverId,
          forcePermanent: true,
          onDeleted: ctx.onClearSelection,
        ),
      );
    }
    return KeyEventResult.handled;
  }
  if (hit('delete', 'Delete') && ctx.perms.canDelete) {
    if (ctx.selectedEntries.isNotEmpty) {
      unawaited(
        DesktopPaneActionCoordinator.confirmAndDelete(
          context,
          ctx.ref,
          paneId: BrowserPaneId.secondary,
          entries: ctx.selectedEntries,
          serverId: ctx.serverId,
          onDeleted: ctx.onClearSelection,
        ),
      );
    }
    return KeyEventResult.handled;
  }
  return KeyEventResult.ignored;
}

/// Displays the Secondary Split View entry context menu and dispatches the selection.
Future<void> showSecondaryEntryContextMenuAndHandle({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required FileEntry entry,
  required String serverId,
  required AccountPermissions secondaryPerms,
  required bool canCopyLeft,
  required bool canMoveLeft,
  required List<FileEntry> Function(BrowserState state, String serverId)
  getSelectedEntries,
  required ValueChanged<FileEntry> onOpenEntry,
  required Future<void> Function() onPasteClipboard,
  required Future<void> Function(
    List<FileEntry> targets, {
    required bool isCopy,
  })
  onPromptMoveOrCopy,
  required Future<void> Function(
    List<FileEntry> targets, {
    required bool isMove,
  })
  onTransferToLeft,
  required VoidCallback onClearSelection,
}) async {
  final strings = ref.read(appLocalizationsProvider);
  final action = await showDesktopEntryContextMenu(
    context: context,
    ref: ref,
    globalPosition: globalPosition,
    entry: entry,
    serverIdOverride: serverId,
    permissionsOverride: secondaryPerms,
    showInspect: false,
    canCopyToOtherPane: canCopyLeft,
    canMoveToOtherPane: canMoveLeft,
    copyToOtherLabel: strings.copyToLeftPane,
    moveToOtherLabel: strings.moveToLeftPane,
  );
  if (!context.mounted || action == null) return;
  final state = ref.read(directoryPaneProvider(BrowserPaneId.secondary));
  final selected = getSelectedEntries(state, serverId);
  final targets = selected.any((e) => e.path == entry.path)
      ? selected
      : <FileEntry>[entry];

  switch (action) {
    case 'open' || 'preview':
      onOpenEntry(entry);
    case 'open_external':
      await BrowserEntryActions.openExternally(
        context,
        ref,
        entry,
        serverIdOverride: serverId,
        openTransferDrawerOnDownload: true,
      );
    case 'remote_copy':
      DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: serverId,
        fallbackDir: state.path,
        targets: targets,
        isCut: false,
      );
    case 'remote_cut':
      DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: serverId,
        fallbackDir: state.path,
        targets: targets,
        isCut: true,
      );
    case 'remote_paste':
      await onPasteClipboard();
    case 'remote_copy_to':
      await onPromptMoveOrCopy(targets, isCopy: true);
    case 'remote_move':
      await onPromptMoveOrCopy(targets, isCopy: false);
    case 'copy_to_other_pane':
      await onTransferToLeft(targets, isMove: false);
    case 'move_to_other_pane':
      await onTransferToLeft(targets, isMove: true);
    case 'download':
      await BrowserEntryActions.downloadEntries(
        context,
        ref,
        entries: targets,
        serverIdOverride: serverId,
        fallbackSrcDir: state.path,
        openTransferDrawer: true,
      );
    case 'share_link':
      await DesktopPaneActionCoordinator.openShareDialog(
        context,
        ref,
        serverId: serverId,
        entry: entry,
      );
    case 'copy_link':
      await DesktopPaneActionCoordinator.copyStreamLink(
        context,
        ref,
        serverId: serverId,
        entry: entry,
      );
    case 'pin':
      ref
          .read(libraryProvider.notifier)
          .toggleFavorite(serverId: serverId, entry: entry);
    case 'rename':
      await DesktopPaneActionCoordinator.promptRename(
        context,
        ref,
        paneId: BrowserPaneId.secondary,
        entry: entry,
        serverIdOverride: serverId,
      );
    case 'delete':
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: BrowserPaneId.secondary,
        entries: targets,
        serverId: serverId,
        onDeleted: onClearSelection,
      );
    case 'delete_permanent':
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: BrowserPaneId.secondary,
        entries: targets,
        serverId: serverId,
        forcePermanent: true,
        onDeleted: onClearSelection,
      );
  }
}

/// Computes whether Secondary Split View entries can be copied or moved into
/// the Primary pane's current location.
({bool canCopyLeft, bool canMoveLeft}) resolveSecondaryLeftTransferCapabilities(
  WidgetRef ref, {
  required String? primaryServerId,
  required String primaryPath,
  required String serverId,
  required AccountPermissions secondaryPerms,
}) {
  if (primaryServerId == null) {
    return (canCopyLeft: false, canMoveLeft: false);
  }
  final primaryPerms =
      ref
          .watch(
            pathPermissionsProvider((
              serverId: primaryServerId,
              path: primaryPath,
            )),
          )
          .value ??
      loadingReadOnlyPermissions;
  return (
    canCopyLeft: canAcceptTransferInto(
      srcServerId: serverId,
      dstServerId: primaryServerId,
      isMove: false,
      dstPerms: primaryPerms,
    ),
    canMoveLeft:
        secondaryPerms.canMove &&
        canAcceptTransferInto(
          srcServerId: serverId,
          dstServerId: primaryServerId,
          isMove: true,
          dstPerms: primaryPerms,
        ),
  );
}

/// Displays the Secondary Split View blank-area context menu and executes it.
Future<void> showSecondaryBlankContextMenuAndHandle({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required String serverId,
  required AccountPermissions secondaryPerms,
  required DesktopViewMode viewMode,
  required Future<void> Function() onPasteClipboard,
  required VoidCallback onToggleViewMode,
  required void Function(BrowserState state, String serverId) onSelectAll,
}) async {
  final state = ref.read(directoryPaneProvider(BrowserPaneId.secondary));
  final settings = ref.read(appSettingsProvider);
  final caps = PlatformCapabilities.resolve(
    formFactor: AppFormFactor.desktop,
    platform: Theme.of(context).platform,
  );
  final action = await showDesktopBlankContextMenu(
    context: context,
    ref: ref,
    globalPosition: globalPosition,
    viewMode: viewMode,
    supportsUploadFolder: serverId != kLocalServerId && !caps.isTouchPrimary,
    serverIdOverride: serverId,
    permissionsOverride: secondaryPerms,
  );
  if (!context.mounted || action == null) return;
  switch (action) {
    case 'refresh':
      await ref
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .refresh();
    case 'remote_paste':
      await onPasteClipboard();
    case 'new_folder':
      await DesktopPaneActionCoordinator.promptNewFolder(
        context,
        ref,
        paneId: BrowserPaneId.secondary,
        serverIdOverride: serverId,
      );
    case 'upload':
      await BrowserEntryActions.promptUpload(
        context,
        ref,
        currentDir: state.path,
        serverIdOverride: serverId,
        allowManualPathFallback: true,
        openTransferDrawer: true,
      );
    case 'upload_folder':
      await BrowserEntryActions.promptUploadFolder(
        context,
        ref,
        currentDir: state.path,
        serverIdOverride: serverId,
        openTransferDrawer: true,
      );
    case 'toggle_view':
      onToggleViewMode();
    case 'toggle_grid_preview':
      ref
          .read(appSettingsProvider.notifier)
          .setGridInlinePreview(!settings.gridInlinePreview);
    case 'select_all':
      onSelectAll(state, serverId);
  }
}
