import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_external_drop_handler.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_inspector_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_controller.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Left frosted sidebar panel wrapper for [DesktopShell].
class DesktopSidebarPanelHost extends ConsumerWidget {
  /// Creates the sidebar panel host.
  const DesktopSidebarPanelHost({
    required this.activeServerId,
    required this.drawerOpen,
    required this.libraryState,
    required this.tabController,
    required this.searchController,
    required this.scrollController,
    required this.onClearFilter,
    required this.onClearSecondarySelection,
    required this.onToggleTransfers,
    required this.isMounted,
    super.key,
  });

  final String? activeServerId;
  final bool drawerOpen;
  final LibraryState libraryState;
  final DesktopTabController tabController;
  final TextEditingController searchController;
  final ScrollController scrollController;
  final void Function({required bool reloadIfSearching}) onClearFilter;
  final VoidCallback onClearSecondarySelection;
  final VoidCallback onToggleTransfers;
  final bool Function() isMounted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SizedBox(
      width: 238,
      child: AppTheme.frostedPanel(
        context,
        enableBlur: false,
        child: DesktopSiteSidebar(
          section: tabController.section,
          transfersOpen: drawerOpen,
          onSelectSection: (next) => tabController.openSection(
            ref,
            next,
            onClearFilter: onClearFilter,
            isMounted: isMounted,
          ),
          onOpenLocation: (sid, path) => tabController.openLocation(
            ref,
            sid,
            path,
            onClearFilter: onClearFilter,
            isMounted: isMounted,
          ),
          onMiddleClickLocation: (sid, path) =>
              tabController.openFolderInNewTab(
                ref,
                serverId: sid,
                path: path,
                searchController: searchController,
                scrollController: scrollController,
              ),
          onDropToLocation: (payload, dstSid, dstDir, isMove) =>
              DesktopPaneActionCoordinator.handlePaneDrop(
                context,
                ref,
                payload: payload,
                dstServerId: dstSid,
                dstDir: dstDir,
                isMove: isMove,
                targetPane: BrowserPaneId.primary,
                isSidebarTarget: true,
                onClearSelection: payload.sourcePane == BrowserPaneId.primary
                    ? tabController.clearSelection
                    : onClearSecondarySelection,
              ),
          onToggleTransfers: onToggleTransfers,
          pinnedFolders: libraryState
              .favoritesFor(activeServerId)
              .where((f) => f.isDir)
              .map((f) => f.toFileEntry())
              .toList(growable: false),
          onOpenPinned: (path) {
            final sid = activeServerId;
            if (sid != null) {
              tabController.openLocation(
                ref,
                sid,
                path,
                onClearFilter: onClearFilter,
                isMounted: isMounted,
              );
            }
          },
        ),
      ),
    );
  }
}

/// Primary pane contextual selection action bar wired to [DesktopPaneActionCoordinator].
class DesktopPrimarySelectionBar extends ConsumerWidget {
  /// Creates the primary selection bar.
  const DesktopPrimarySelectionBar({
    required this.selected,
    required this.state,
    required this.perms,
    required this.canCopyToSplit,
    required this.canMoveToSplit,
    required this.onTransferToSplit,
    required this.onClearSelection,
    super.key,
  });

  final List<FileEntry> selected;
  final BrowserState state;
  final AccountPermissions perms;
  final bool canCopyToSplit;
  final bool canMoveToSplit;
  final Future<void> Function(List<FileEntry> targets, {required bool isMove})
  onTransferToSplit;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeSid = ref.read(activeServerIdProvider);
    return DesktopSelectionBar(
      selected: selected,
      canRename: perms.canRename,
      canMove: perms.canMove,
      canDelete: perms.canDelete,
      onCopy: () => DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: activeSid,
        fallbackDir: state.path,
        targets: selected,
        isCut: false,
      ),
      onCopyTo: selected.isNotEmpty
          ? () => unawaited(
              DesktopPaneActionCoordinator.promptMoveOrCopy(
                context,
                ref,
                targets: selected,
                isCopy: true,
                onCompleted: onClearSelection,
              ),
            )
          : null,
      onCut: () => DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: activeSid,
        fallbackDir: state.path,
        targets: selected,
        isCut: true,
      ),
      onMoveTo: selected.isNotEmpty
          ? () => unawaited(
              DesktopPaneActionCoordinator.promptMoveOrCopy(
                context,
                ref,
                targets: selected,
                isCopy: false,
                onCompleted: onClearSelection,
              ),
            )
          : null,
      onCopyToSplit: canCopyToSplit && selected.isNotEmpty
          ? () => unawaited(onTransferToSplit(selected, isMove: false))
          : null,
      onMoveToSplit: canMoveToSplit && selected.isNotEmpty
          ? () => unawaited(onTransferToSplit(selected, isMove: true))
          : null,
      onDownload: () => unawaited(
        BrowserEntryActions.downloadEntries(
          context,
          ref,
          entries: selected,
          fallbackSrcDir: state.path,
          openTransferDrawer: true,
        ),
      ),
      onRename: (entry) => unawaited(
        DesktopPaneActionCoordinator.promptRename(
          context,
          ref,
          paneId: BrowserPaneId.primary,
          entry: entry,
        ),
      ),
      onDelete: () => unawaited(
        DesktopPaneActionCoordinator.confirmAndDelete(
          context,
          ref,
          paneId: BrowserPaneId.primary,
          entries: selected,
          serverId: activeSid,
          onDeleted: onClearSelection,
        ),
      ),
      onClear: onClearSelection,
    );
  }
}

/// Center split-view container hosting Primary pane, draggable splitter,
/// external OS drop overlays, and Offstage-preserved Secondary Split pane.
class DesktopCenterSplitHost extends ConsumerWidget {
  /// Creates the center split host.
  const DesktopCenterSplitHost({
    required this.paneConstraints,
    required this.strings,
    required this.state,
    required this.inFiles,
    required this.mountSplit,
    required this.showSplit,
    required this.showHiddenFiles,
    required this.dragSplitRatio,
    required this.splitScopeNode,
    required this.clearSecondarySelectionTrigger,
    required this.primaryPane,
    required this.onResizeSplitRatio,
    required this.onResetSplitRatio,
    required this.onOpenFolderInNewTab,
    required this.onOpenPrimaryEntry,
    required this.onCloseSplit,
    super.key,
  });

  final BoxConstraints paneConstraints;
  final AppLocalizations strings;
  final BrowserState state;
  final bool inFiles;
  final bool mountSplit;
  final bool showSplit;
  final bool showHiddenFiles;
  final ValueListenable<double?> dragSplitRatio;
  final FocusScopeNode splitScopeNode;
  final ValueListenable<int> clearSecondarySelectionTrigger;
  final Widget primaryPane;
  final void Function({
    required double dx,
    required double splitTotalWidth,
    required double effectiveMin,
  })
  onResizeSplitRatio;
  final VoidCallback onResetSplitRatio;
  final void Function(String serverId, String path) onOpenFolderInNewTab;
  final ValueChanged<FileEntry> onOpenPrimaryEntry;
  final VoidCallback onCloseSplit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final persistedSplitRatio = ref.watch(
      appSettingsProvider.select((s) => s.desktopSplitRatio),
    );
    return ValueListenableBuilder<double?>(
      valueListenable: dragSplitRatio,
      builder: (context, dragRatio, _) {
        const handleW = AppTheme.gutter;
        final splitTotalWidth = math.max(
          0.0,
          paneConstraints.maxWidth - handleW,
        );
        final effectiveMin = math.min(280.0, splitTotalWidth / 2);
        final ratio = (dragRatio ?? persistedSplitRatio).clamp(0.25, 0.75);
        final renderedPrimaryW = showSplit
            ? (splitTotalWidth * ratio).clamp(
                effectiveMin,
                splitTotalWidth - effectiveMin,
              )
            : paneConstraints.maxWidth;
        final renderedSecondaryW = showSplit
            ? math.max(0.0, splitTotalWidth - renderedPrimaryW)
            : math.max(280.0, splitTotalWidth * (1 - ratio));
        return DesktopExternalDropHost(
          showSplit: showSplit,
          primaryInFiles: inFiles,
          builder: (context, primaryKey, secondaryKey, wrapPane) => Row(
            children: [
              SizedBox(
                key: primaryKey,
                width: renderedPrimaryW,
                child: wrapPane(BrowserPaneId.primary, primaryPane),
              ),
              if (mountSplit) ...[
                Offstage(
                  key: const ValueKey<String>('desktop-split-handle-slot'),
                  offstage: !showSplit,
                  child: DesktopSplitResizeHandle(
                    width: handleW,
                    tooltip: strings.dragToResizeSplitPanes,
                    onDragDelta: (dx) => onResizeSplitRatio(
                      dx: dx,
                      splitTotalWidth: splitTotalWidth,
                      effectiveMin: effectiveMin,
                    ),
                    onReset: onResetSplitRatio,
                  ),
                ),
                Offstage(
                  key: const ValueKey<String>('desktop-secondary-split-slot'),
                  offstage: !showSplit,
                  child: ExcludeFocus(
                    excluding: !showSplit,
                    child: TickerMode(
                      enabled: showSplit,
                      child: SizedBox(
                        key: secondaryKey,
                        width: renderedSecondaryW,
                        child: wrapPane(
                          BrowserPaneId.secondary,
                          DesktopSecondarySplitHost(
                            state: state,
                            showHiddenFiles: showHiddenFiles,
                            splitScopeNode: splitScopeNode,
                            clearSelectionTrigger:
                                clearSecondarySelectionTrigger,
                            onOpenFolderInNewTab: onOpenFolderInNewTab,
                            onOpenPrimaryEntry: onOpenPrimaryEntry,
                            onClose: onCloseSplit,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Secondary Split View panel host wired to Primary transfer callbacks.
class DesktopSecondarySplitHost extends ConsumerWidget {
  /// Creates the secondary split host.
  const DesktopSecondarySplitHost({
    required this.state,
    required this.showHiddenFiles,
    required this.splitScopeNode,
    required this.clearSelectionTrigger,
    required this.onOpenFolderInNewTab,
    required this.onOpenPrimaryEntry,
    required this.onClose,
    super.key,
  });

  final BrowserState state;
  final bool showHiddenFiles;
  final FocusScopeNode splitScopeNode;
  final ValueListenable<int> clearSelectionTrigger;
  final void Function(String serverId, String path) onOpenFolderInNewTab;
  final ValueChanged<FileEntry> onOpenPrimaryEntry;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppTheme.frostedPanel(
      context,
      elevated: true,
      enableBlur: false,
      child: DesktopSecondaryPane(
        primaryServerId: ref.watch(activeServerIdProvider),
        primaryPath: state.path,
        showHiddenFiles: showHiddenFiles,
        focusScopeNode: splitScopeNode,
        clearSelectionTrigger: clearSelectionTrigger,
        onOpenFolderInNewTab: onOpenFolderInNewTab,
        onOpenEntry: (sid, entry) {
          if (!entry.isDir) {
            ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
          }
          if (sid == ref.read(activeServerIdProvider)) {
            onOpenPrimaryEntry(entry);
          } else if (GoRouter.maybeOf(context) != null) {
            BrowserEntryActions.openEntry(
              context,
              ref,
              entry,
              serverIdOverride: sid,
            );
          } else {
            onOpenPrimaryEntry(entry);
          }
        },
        onLocationChanged: (_, _) {},
        onTransferToPrimary:
            ({
              required String srcServerId,
              required String srcDir,
              required List<String> names,
              required bool isMove,
            }) {
              final dstSid = ref.read(activeServerIdProvider);
              if (dstSid == null) return Future<bool>.value(false);
              return DesktopPaneActionCoordinator.transferBetweenPanes(
                context,
                ref,
                srcServerId: srcServerId,
                entriesByDir: <String, List<String>>{srcDir: names},
                dstServerId: dstSid,
                dstDir: ref.read(browserProvider).path,
                isMove: isMove,
                targetIsRightPane: false,
              );
            },
        onTransferGroupsToPrimary:
            ({
              required String srcServerId,
              required Map<String, List<String>> entriesByDir,
              required bool isMove,
            }) {
              final dstSid = ref.read(activeServerIdProvider);
              if (dstSid == null) return Future<bool>.value(false);
              return DesktopPaneActionCoordinator.transferBetweenPanes(
                context,
                ref,
                srcServerId: srcServerId,
                entriesByDir: entriesByDir,
                dstServerId: dstSid,
                dstDir: ref.read(browserProvider).path,
                isMove: isMove,
                targetIsRightPane: false,
              );
            },
        onClose: onClose,
      ),
    );
  }
}

/// Right-hand Inspector panel host for [DesktopShell].
class DesktopInspectorPanelHost extends ConsumerWidget {
  /// Creates the inspector panel host.
  const DesktopInspectorPanelHost({
    required this.inspectedEntry,
    required this.selected,
    required this.perms,
    required this.activeServerId,
    required this.libraryState,
    required this.state,
    required this.onClose,
    required this.onOpen,
    required this.onClearSelection,
    super.key,
  });

  final FileEntry? inspectedEntry;
  final List<FileEntry> selected;
  final AccountPermissions perms;
  final String? activeServerId;
  final LibraryState libraryState;
  final BrowserState state;
  final VoidCallback onClose;
  final ValueChanged<FileEntry> onOpen;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final entry = inspectedEntry;
    return SizedBox(
      width: 284,
      child: AppTheme.frostedPanel(
        context,
        enableBlur: false,
        child: DesktopInspectorPane(
          entry: entry,
          selectedEntries: selected,
          canRename: perms.canRename,
          canDelete: perms.canDelete,
          onClose: onClose,
          onOpen: entry == null ? null : () => onOpen(entry),
          onDownload: entry == null || isLocal
              ? null
              : () => unawaited(
                  BrowserEntryActions.downloadEntries(
                    context,
                    ref,
                    entries: <FileEntry>[entry],
                    fallbackSrcDir: state.path,
                    openTransferDrawer: true,
                  ),
                ),
          onShare: entry == null || entry.isDir
              ? null
              : () => unawaited(
                  DesktopPaneActionCoordinator.openShareDialog(
                    context,
                    ref,
                    serverId: activeServerId,
                    entry: entry,
                  ),
                ),
          isFavorite:
              entry != null &&
              activeServerId != null &&
              libraryState.isFavorite(activeServerId, entry.path),
          onToggleFavorite: entry == null || activeServerId == null
              ? null
              : () {
                  final sid = activeServerId;
                  if (sid == null) return;
                  ref
                      .read(libraryProvider.notifier)
                      .toggleFavorite(serverId: sid, entry: entry);
                },
          onRename: entry == null
              ? null
              : () => unawaited(
                  DesktopPaneActionCoordinator.promptRename(
                    context,
                    ref,
                    paneId: BrowserPaneId.primary,
                    entry: entry,
                  ),
                ),
          onDelete: entry == null
              ? null
              : () => unawaited(
                  DesktopPaneActionCoordinator.confirmAndDelete(
                    context,
                    ref,
                    paneId: BrowserPaneId.primary,
                    entries: <FileEntry>[entry],
                    serverId: activeServerId,
                    onDeleted: onClearSelection,
                  ),
                ),
          onBatchDownload: isLocal
              ? null
              : () => unawaited(
                  BrowserEntryActions.downloadEntries(
                    context,
                    ref,
                    entries: selected,
                    fallbackSrcDir: state.path,
                    openTransferDrawer: true,
                  ),
                ),
          onBatchDelete: () => unawaited(
            DesktopPaneActionCoordinator.confirmAndDelete(
              context,
              ref,
              paneId: BrowserPaneId.primary,
              entries: selected,
              serverId: activeServerId,
              onDeleted: onClearSelection,
            ),
          ),
        ),
      ),
    );
  }
}
