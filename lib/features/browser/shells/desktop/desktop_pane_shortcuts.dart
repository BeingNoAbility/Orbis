import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/src/rust/models.dart';

/// Shared state & delegate contract for pane-scoped Desktop keyboard shortcuts
/// across both Primary Explorer and Secondary Split View panes.
class DesktopPaneKeyContext {
  /// Creates a pane-scoped shortcut dispatch context.
  const DesktopPaneKeyContext({
    required this.ref,
    required this.paneId,
    required this.serverId,
    required this.state,
    required this.perms,
    required this.searchController,
    required this.searchFocus,
    required this.viewportFocus,
    required this.paneScopeNode,
    required this.narrowSearchOpen,
    required this.localFilter,
    required this.selectedPaths,
    required this.selectedEntries,
    required this.onClearSearchAndFilter,
    required this.onCloseNarrowSearch,
    required this.onFocusSearch,
    required this.onToggleViewMode,
    required this.onNavigateBack,
    required this.onNavigateForward,
    required this.onGoUp,
    required this.onRefresh,
    required this.onClearSelection,
    required this.onSelectAll,
    required this.onPasteClipboard,
    required this.onOpenEntry,
    this.extraEnterFocusNodes = const <FocusNode>[],
  });

  final WidgetRef ref;
  final BrowserPaneId paneId;
  final String? serverId;
  final BrowserState state;
  final AccountPermissions perms;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final FocusNode viewportFocus;
  final FocusScopeNode paneScopeNode;
  final bool narrowSearchOpen;
  final String localFilter;
  final Set<String> selectedPaths;
  final List<FileEntry> selectedEntries;
  final VoidCallback onClearSearchAndFilter;
  final VoidCallback onCloseNarrowSearch;
  final VoidCallback onFocusSearch;
  final VoidCallback onToggleViewMode;
  final VoidCallback onNavigateBack;
  final VoidCallback onNavigateForward;
  final VoidCallback onGoUp;
  final VoidCallback onRefresh;
  final VoidCallback onClearSelection;
  final VoidCallback onSelectAll;
  final VoidCallback onPasteClipboard;
  final ValueChanged<FileEntry> onOpenEntry;
  final List<FocusNode> extraEnterFocusNodes;
}

/// Unified pane-scoped keyboard shortcut dispatcher shared by BOTH Primary
/// and Secondary Desktop file panes so shortcuts never drift between panes.
KeyEventResult handleDesktopPaneKeyEvent(
  BuildContext context,
  KeyEvent event,
  DesktopPaneKeyContext ctx,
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
      if (ctx.narrowSearchOpen) ctx.onCloseNarrowSearch();
      ctx.viewportFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  final shortcuts = ctx.ref.read(appSettingsProvider).shortcuts;
  final navResult = _handlePaneNavigationShortcuts(
    context,
    event,
    ctx,
    shortcuts,
  );
  if (navResult != null) return navResult;
  return _handlePaneMutationShortcuts(context, event, ctx, shortcuts);
}

KeyEventResult? _handlePaneNavigationShortcuts(
  BuildContext context,
  KeyDownEvent event,
  DesktopPaneKeyContext ctx,
  Map<String, String> shortcuts,
) {
  bool hit(String id, String fallback) =>
      ShortcutMatcher.matchesEvent(event, shortcuts[id] ?? fallback);

  if (event.logicalKey == LogicalKeyboardKey.escape) {
    if (DesktopDragSession.isActive.value) {
      DesktopDragSession.cancelActiveDrag();
      return KeyEventResult.handled;
    }
    if (ctx.selectedPaths.isNotEmpty) {
      ctx.onClearSelection();
      return KeyEventResult.handled;
    }
    if (ctx.searchController.text.isNotEmpty ||
        ctx.localFilter.isNotEmpty ||
        ctx.state.isSearching) {
      ctx.onClearSearchAndFilter();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
      HardwareKeyboard.instance.isAltPressed) {
    ctx.onNavigateBack();
    return KeyEventResult.handled;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
      HardwareKeyboard.instance.isAltPressed) {
    ctx.onNavigateForward();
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
  if (hit('refresh', 'F5')) {
    ctx.onRefresh();
    return KeyEventResult.handled;
  }
  if (hit('focusSearch', 'Ctrl+F')) {
    ctx.onFocusSearch();
    return KeyEventResult.handled;
  }
  if (hit('toggleViewMode', 'Ctrl+Shift+V')) {
    ctx.onToggleViewMode();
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
  if (event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.numpadEnter) {
    final primaryFocus = FocusManager.instance.primaryFocus;
    final inPaneScope =
        primaryFocus == null ||
        primaryFocus == ctx.viewportFocus ||
        primaryFocus == ctx.paneScopeNode ||
        ctx.extraEnterFocusNodes.contains(primaryFocus);
    if (inPaneScope && ctx.selectedEntries.length == 1) {
      ctx.onOpenEntry(ctx.selectedEntries.first);
      return KeyEventResult.handled;
    }
  }
  return null;
}

KeyEventResult _handlePaneMutationShortcuts(
  BuildContext context,
  KeyDownEvent event,
  DesktopPaneKeyContext ctx,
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
  if (hit('cut', 'Ctrl+X') && ctx.selectedPaths.isNotEmpty) {
    if (ctx.perms.canMove) {
      DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ctx.ref,
        serverId: ctx.serverId,
        fallbackDir: ctx.state.path,
        targets: ctx.selectedEntries,
        isCut: true,
      );
    }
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
    } else if (clip != null && context.mounted) {
      final strings = ctx.ref.read(appLocalizationsProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !ctx.perms.canWrite
                ? strings.currentFolderOrSiteIs
                : strings.cannotPasteClipboardItemsHere,
          ),
        ),
      );
    }
    return KeyEventResult.handled;
  }
  if (hit('newFolder', 'Ctrl+Shift+N')) {
    if (ctx.perms.canWrite) {
      unawaited(
        DesktopPaneActionCoordinator.promptNewFolder(
          context,
          ctx.ref,
          paneId: ctx.paneId,
          serverIdOverride: ctx.serverId,
        ),
      );
    }
    return KeyEventResult.handled;
  }
  if (hit('rename', 'F2')) {
    if (ctx.selectedEntries.length == 1 && ctx.perms.canRename) {
      unawaited(
        DesktopPaneActionCoordinator.promptRename(
          context,
          ctx.ref,
          paneId: ctx.paneId,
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
  if (isShiftDelete) {
    if (ctx.selectedEntries.isNotEmpty && ctx.perms.canDelete) {
      unawaited(
        DesktopPaneActionCoordinator.confirmAndDelete(
          context,
          ctx.ref,
          paneId: ctx.paneId,
          entries: ctx.selectedEntries,
          serverId: ctx.serverId,
          forcePermanent: true,
          onDeleted: ctx.onClearSelection,
        ),
      );
    }
    return KeyEventResult.handled;
  }
  if (hit('delete', 'Delete')) {
    if (ctx.selectedEntries.isNotEmpty && ctx.perms.canDelete) {
      unawaited(
        DesktopPaneActionCoordinator.confirmAndDelete(
          context,
          ctx.ref,
          paneId: ctx.paneId,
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
