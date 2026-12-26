import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Row 1 of [DesktopSecondaryPane]: storage selector, read-only badge,
/// responsive creation/view controls, and close split pane action.
class DesktopSplitPaneHeaderBar extends ConsumerWidget {
  /// Creates the split pane header bar.
  const DesktopSplitPaneHeaderBar({
    required this.serverId,
    required this.isLocal,
    required this.roots,
    required this.state,
    required this.secondaryPerms,
    required this.strings,
    required this.viewMode,
    required this.showHiddenFiles,
    required this.density,
    required this.isTouchPrimary,
    required this.onSelectServer,
    required this.onToggleHiddenFiles,
    required this.onToggleViewMode,
    required this.onPromptNewFolder,
    required this.onClose,
    super.key,
  });

  final String serverId;
  final bool isLocal;
  final List<LocalRootEntry> roots;
  final BrowserState state;
  final AccountPermissions secondaryPerms;
  final AppLocalizations strings;
  final DesktopViewMode viewMode;
  final bool showHiddenFiles;
  final VisualDensity density;
  final bool isTouchPrimary;
  final ValueChanged<String> onSelectServer;
  final VoidCallback onToggleHiddenFiles;
  final VoidCallback onToggleViewMode;
  final VoidCallback onPromptNewFolder;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasOfflineTools =
        supportsOfflineDownloadForServer(ref, serverId, watch: true) &&
        secondaryPerms.canOfflineDl;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      color: AppTheme.chromeSurface(context),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compactActions = constraints.maxWidth < 390;
          final showReadOnlyBadge =
              secondaryPerms.isReadOnly && constraints.maxWidth >= 320;
          return Row(
            children: [
              Expanded(
                child: OrbisStorageSelector(
                  activeServerId: serverId,
                  isReadOnly: false,
                  compact: true,
                  expand: true,
                  onSelectServer: onSelectServer,
                ),
              ),
              if (showReadOnlyBadge) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  ),
                  child: Text(
                    strings.readOnly,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              if (compactActions)
                Builder(
                  builder: (btnCtx) => IconButton(
                    tooltip: strings.more,
                    visualDensity: density,
                    iconSize: 17,
                    onPressed: () => unawaited(
                      _showPaneOverflowMenu(
                        context,
                        btnCtx,
                        ref,
                        hasOfflineTools: hasOfflineTools,
                      ),
                    ),
                    icon: const Icon(Icons.more_horiz_rounded),
                  ),
                )
              else ...[
                if (isLocal)
                  IconButton(
                    tooltip: showHiddenFiles
                        ? strings.hideDotfiles
                        : strings.showHiddenDotfiles,
                    visualDensity: density,
                    iconSize: 17,
                    onPressed: onToggleHiddenFiles,
                    icon: Icon(
                      showHiddenFiles
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: showHiddenFiles ? scheme.primary : null,
                    ),
                  ),
                IconButton(
                  tooltip: viewMode == DesktopViewMode.grid
                      ? strings.switchToList
                      : strings.switchToGrid,
                  visualDensity: density,
                  iconSize: 17,
                  onPressed: onToggleViewMode,
                  icon: Icon(
                    viewMode == DesktopViewMode.grid
                        ? Icons.view_list_outlined
                        : Icons.grid_view_outlined,
                  ),
                ),
                if (hasOfflineTools)
                  IconButton(
                    tooltip: strings.cloudOfflineDownload,
                    visualDensity: density,
                    iconSize: 17,
                    onPressed: () => unawaited(
                      showOfflineDownloadDialog(
                        context: context,
                        ref: ref,
                        targetPath: state.path,
                        serverId: serverId,
                      ),
                    ),
                    icon: const Icon(Icons.cloud_download_outlined),
                  ),
                if (!isLocal)
                  IconButton(
                    tooltip: secondaryPerms.canWrite
                        ? strings.uploadFile
                        : strings.readOnlyAccount,
                    visualDensity: density,
                    iconSize: 17,
                    onPressed: secondaryPerms.canWrite
                        ? () => unawaited(
                            BrowserEntryActions.promptUpload(
                              context,
                              ref,
                              currentDir: state.path,
                              serverIdOverride: serverId,
                              allowManualPathFallback: true,
                              openTransferDrawer: true,
                            ),
                          )
                        : null,
                    icon: const Icon(Icons.upload_file_outlined),
                  ),
                if (!isLocal && !isTouchPrimary)
                  IconButton(
                    tooltip: secondaryPerms.canWrite
                        ? strings.uploadFolder
                        : strings.readOnlyAccount,
                    visualDensity: density,
                    iconSize: 17,
                    onPressed: secondaryPerms.canWrite
                        ? () => unawaited(
                            BrowserEntryActions.promptUploadFolder(
                              context,
                              ref,
                              currentDir: state.path,
                              paneId: BrowserPaneId.secondary,
                              serverIdOverride: serverId,
                              openTransferDrawer: true,
                            ),
                          )
                        : null,
                    icon: const Icon(Icons.drive_folder_upload_outlined),
                  ),
                IconButton(
                  tooltip: secondaryPerms.canWrite
                      ? strings.newFolder
                      : strings.readOnlyCannotCreateFolder,
                  visualDensity: density,
                  iconSize: 17,
                  onPressed: secondaryPerms.canWrite ? onPromptNewFolder : null,
                  icon: const Icon(Icons.create_new_folder_outlined),
                ),
              ],
              IconButton(
                tooltip: strings.closeSplitPane,
                visualDensity: density,
                iconSize: 16,
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showPaneOverflowMenu(
    BuildContext context,
    BuildContext btnCtx,
    WidgetRef ref, {
    required bool hasOfflineTools,
  }) async {
    final box = btnCtx.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? const Offset(900, 56)
        : box.localToGlobal(Offset(box.size.width, box.size.height));
    final entries = <OrbisMenuEntry>[
      if (isLocal)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'toggle_hidden',
            label: showHiddenFiles
                ? strings.hideDotfiles
                : strings.showHiddenDotfiles,
            icon: showHiddenFiles
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
        ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'toggle_view',
          label: viewMode == DesktopViewMode.grid
              ? strings.switchToList
              : strings.switchToGrid,
          icon: viewMode == DesktopViewMode.grid
              ? Icons.view_list_outlined
              : Icons.grid_view_outlined,
        ),
      ),
      if (hasOfflineTools)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'offline_dl',
            label: strings.cloudOfflineDownload,
            icon: Icons.cloud_download_outlined,
          ),
        ),
      if (!isLocal)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'upload',
            label: strings.uploadFile,
            icon: Icons.upload_file_outlined,
            enabled: secondaryPerms.canWrite,
          ),
        ),
      if (!isLocal && !isTouchPrimary)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'upload_folder',
            label: strings.uploadFolder,
            icon: Icons.drive_folder_upload_outlined,
            enabled: secondaryPerms.canWrite,
          ),
        ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'new_folder',
          label: strings.newFolder,
          icon: Icons.create_new_folder_outlined,
          enabled: secondaryPerms.canWrite,
        ),
      ),
    ];
    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      minWidth: 184,
      maxWidth: 240,
      alignRight: true,
      entries: entries,
    );
    if (!context.mounted || picked == null) return;
    switch (picked) {
      case 'toggle_hidden':
        onToggleHiddenFiles();
      case 'toggle_view':
        onToggleViewMode();
      case 'offline_dl':
        await showOfflineDownloadDialog(
          context: context,
          ref: ref,
          targetPath: state.path,
          serverId: serverId,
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
          paneId: BrowserPaneId.secondary,
          serverIdOverride: serverId,
          openTransferDrawer: true,
        );
      case 'new_folder':
        onPromptNewFolder();
    }
  }
}

/// Row 2 of [DesktopSecondaryPane]: Back / Forward / Up, editable breadcrumb
/// bar with drop targets, filter/search box, and sort popover button.
class DesktopSplitPaneNavBar extends ConsumerWidget {
  /// Creates the split pane navigation bar.
  const DesktopSplitPaneNavBar({
    required this.serverId,
    required this.state,
    required this.strings,
    required this.density,
    required this.effectiveRootPath,
    required this.atEffectiveRoot,
    required this.rootCrumbLabel,
    required this.supportsDeepSearch,
    required this.canGoBack,
    required this.canGoForward,
    required this.narrowSearchExpanded,
    required this.localFilter,
    required this.searchController,
    required this.searchFocus,
    required this.onGoBack,
    required this.onGoForward,
    required this.onGoUp,
    required this.onNavigatePath,
    required this.onRefresh,
    required this.onFilterChanged,
    required this.onSubmitSearch,
    required this.onClearSearch,
    required this.onExpandNarrowSearch,
    required this.onSort,
    required this.onDropIntoSecondary,
    super.key,
  });

  final String serverId;
  final BrowserState state;
  final AppLocalizations strings;
  final VisualDensity density;
  final String effectiveRootPath;
  final bool atEffectiveRoot;
  final String rootCrumbLabel;
  final bool supportsDeepSearch;
  final bool canGoBack;
  final bool canGoForward;
  final bool narrowSearchExpanded;
  final String localFilter;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final VoidCallback onGoBack;
  final VoidCallback onGoForward;
  final VoidCallback onGoUp;
  final ValueChanged<String> onNavigatePath;
  final VoidCallback onRefresh;
  final ValueChanged<String> onFilterChanged;
  final ValueChanged<String> onSubmitSearch;
  final VoidCallback onClearSearch;
  final VoidCallback onExpandNarrowSearch;
  final ValueChanged<SortField> onSort;
  final Future<void> Function(
    DesktopDragPayload payload,
    String dstDir, {
    required bool isMove,
  })
  onDropIntoSecondary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      color: AppTheme.chromeSurface(context),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrowBar = constraints.maxWidth < 410;
          final showNarrowSearchOnly =
              narrowBar &&
              (narrowSearchExpanded ||
                  state.isSearching ||
                  localFilter.isNotEmpty);
          final searchField = TextField(
            controller: searchController,
            focusNode: searchFocus,
            style: theme.textTheme.bodySmall,
            decoration: InputDecoration(
              hintText: supportsDeepSearch
                  ? strings.filterPageEnterToSearch
                  : strings.filterCurrentFolder,
              prefixIcon: Icon(
                state.isSearching ? Icons.travel_explore : Icons.search,
                size: 15,
                color: state.isSearching ? scheme.primary : null,
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 2),
              suffixIcon:
                  (state.isSearching ||
                      localFilter.isNotEmpty ||
                      showNarrowSearchOnly)
                  ? IconButton(
                      tooltip: strings.clearSearch,
                      iconSize: 15,
                      visualDensity: VisualDensity.compact,
                      onPressed: onClearSearch,
                      icon: const Icon(Icons.close),
                    )
                  : null,
            ),
            onChanged: onFilterChanged,
            onSubmitted: (query) {
              if (supportsDeepSearch) onSubmitSearch(query);
            },
          );

          if (showNarrowSearchOnly) {
            return Row(
              children: [
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 32),
                    child: searchField,
                  ),
                ),
                _buildSortButton(context),
              ],
            );
          }

          final pathSegments = state.path
              .split('/')
              .where((s) => s.isNotEmpty)
              .toList(growable: false);
          final canFavoriteCurrentDir =
              !atEffectiveRoot && pathSegments.isNotEmpty;
          final isCurrentDirStarred =
              canFavoriteCurrentDir &&
              ref.watch(libraryProvider).isFavorite(serverId, state.path);

          return Row(
            children: [
              IconButton(
                tooltip: strings.backAltLeft,
                visualDensity: density,
                iconSize: 17,
                onPressed: canGoBack ? onGoBack : null,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              if (!narrowBar)
                IconButton(
                  tooltip: strings.forwardAltRight,
                  visualDensity: density,
                  iconSize: 17,
                  onPressed: canGoForward ? onGoForward : null,
                  icon: const Icon(Icons.arrow_forward_rounded),
                ),
              IconButton(
                tooltip: strings.backToParent,
                visualDensity: density,
                iconSize: 17,
                onPressed: atEffectiveRoot ? null : onGoUp,
                icon: const Icon(Icons.arrow_upward_rounded),
              ),
              Expanded(
                flex: 3,
                child: BreadcrumbBar(
                  path: state.path,
                  rootPath: effectiveRootPath,
                  rootLabel: rootCrumbLabel,
                  compact: true,
                  allowEdit: true,
                  onNavigate: onNavigatePath,
                  onRefresh: onRefresh,
                  isFavorite: isCurrentDirStarred,
                  favoriteTooltip: isCurrentDirStarred
                      ? strings.removeFolderFromFavorites
                      : strings.addCurrentFolderToFavorites,
                  onToggleFavorite: canFavoriteCurrentDir
                      ? () {
                          final folderEntry = FileEntry(
                            name: pathSegments.last,
                            path: state.path,
                            isDir: true,
                            size: 0,
                            modifiedAt:
                                DateTime.now().millisecondsSinceEpoch ~/ 1000,
                            fileType: FileType.directory,
                          );
                          ref
                              .read(libraryProvider.notifier)
                              .toggleFavorite(
                                serverId: serverId,
                                entry: folderEntry,
                              );
                        }
                      : null,
                  crumbBuilder: (crumbCtx, targetPath, crumb) =>
                      DesktopBreadcrumbDropTarget(
                        dstServerId: serverId,
                        targetPath: targetPath,
                        evaluateDrop: (payload, dstDir) =>
                            DesktopPaneActionCoordinator.evaluatePaneDrop(
                              context,
                              ref,
                              paneId: BrowserPaneId.secondary,
                              dstServerId: serverId,
                              dstDir: dstDir,
                              payload: payload,
                            ),
                        onAcceptDrop: (payload, dstDir, isMove) => unawaited(
                          onDropIntoSecondary(payload, dstDir, isMove: isMove),
                        ),
                        child: crumb,
                      ),
                ),
              ),
              if (narrowBar)
                IconButton(
                  tooltip: strings.searchAction,
                  visualDensity: density,
                  iconSize: 17,
                  onPressed: onExpandNarrowSearch,
                  icon: const Icon(Icons.search),
                )
              else ...[
                const SizedBox(width: 6),
                Flexible(
                  flex: 2,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: 196,
                      minWidth: 80,
                      maxHeight: 32,
                    ),
                    child: searchField,
                  ),
                ),
              ],
              _buildSortButton(context),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSortButton(BuildContext context) {
    return Builder(
      builder: (btnCtx) => IconButton(
        tooltip: strings.sortOrderTooltip,
        visualDensity: density,
        iconSize: 17,
        onPressed: () => unawaited(
          DesktopPaneActionCoordinator.showSortFieldMenu(
            context,
            buttonContext: btnCtx,
            strings: strings,
            state: state,
            onSort: onSort,
          ),
        ),
        icon: const Icon(Icons.sort_rounded),
      ),
    );
  }
}

/// Contextual selection action bar for [DesktopSecondaryPane].
class DesktopSplitPaneSelectionBar extends ConsumerWidget {
  /// Creates the secondary split pane selection bar.
  const DesktopSplitPaneSelectionBar({
    required this.strings,
    required this.state,
    required this.serverId,
    required this.isLocal,
    required this.secondaryPerms,
    required this.selected,
    required this.canCopyLeft,
    required this.canMoveLeft,
    required this.onPromptMoveOrCopy,
    required this.onTransferToLeft,
    required this.onClearSelection,
    super.key,
  });

  final AppLocalizations strings;
  final BrowserState state;
  final String serverId;
  final bool isLocal;
  final AccountPermissions secondaryPerms;
  final List<FileEntry> selected;
  final bool canCopyLeft;
  final bool canMoveLeft;
  final Future<void> Function(List<FileEntry> targets, {required bool isCopy})
  onPromptMoveOrCopy;
  final Future<void> Function(List<FileEntry> targets, {required bool isMove})
  onTransferToLeft;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DesktopSelectionBar(
      selected: selected,
      isLocalOverride: isLocal,
      canRename: secondaryPerms.canRename,
      canMove: secondaryPerms.canMove,
      canDelete: secondaryPerms.canDelete,
      onCopy: () => DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: serverId,
        fallbackDir: state.path,
        targets: selected,
        isCut: false,
      ),
      onCopyTo: () => unawaited(onPromptMoveOrCopy(selected, isCopy: true)),
      onCut: () => DesktopPaneActionCoordinator.stageEntriesToClipboard(
        context,
        ref,
        serverId: serverId,
        fallbackDir: state.path,
        targets: selected,
        isCut: true,
      ),
      onMoveTo: () => unawaited(onPromptMoveOrCopy(selected, isCopy: false)),
      onCopyToSplit: canCopyLeft
          ? () => unawaited(onTransferToLeft(selected, isMove: false))
          : null,
      onMoveToSplit: canMoveLeft
          ? () => unawaited(onTransferToLeft(selected, isMove: true))
          : null,
      copyToSplitLabel: strings.copyLeft,
      moveToSplitLabel: strings.moveLeft,
      copyToSplitIcon: Icons.arrow_back_rounded,
      onDownload: () => unawaited(
        BrowserEntryActions.downloadEntries(
          context,
          ref,
          entries: selected,
          paneId: BrowserPaneId.secondary,
          serverIdOverride: serverId,
          fallbackSrcDir: state.path,
          openTransferDrawer: true,
        ),
      ),
      onRename: (entry) => unawaited(
        DesktopPaneActionCoordinator.promptRename(
          context,
          ref,
          paneId: BrowserPaneId.secondary,
          entry: entry,
          serverIdOverride: serverId,
        ),
      ),
      onDelete: () => unawaited(
        DesktopPaneActionCoordinator.confirmAndDelete(
          context,
          ref,
          paneId: BrowserPaneId.secondary,
          entries: selected,
          serverId: serverId,
          onDeleted: onClearSelection,
        ),
      ),
      onClear: onClearSelection,
    );
  }
}

/// Compact bottom status strip for [DesktopSecondaryPane].
class DesktopSplitPaneStatusFooter extends StatelessWidget {
  /// Creates the split pane status footer.
  const DesktopSplitPaneStatusFooter({
    required this.state,
    required this.visibleCount,
    required this.selectedCount,
    required this.selectedBytes,
    required this.strings,
    super.key,
  });

  final BrowserState state;
  final int visibleCount;
  final int selectedCount;
  final int selectedBytes;
  final AppLocalizations strings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final effectiveTotal = state.total > state.entries.length
        ? state.total
        : state.entries.length;
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          Flexible(
            child: Text(
              effectiveTotal > state.entries.length
                  ? strings.loadedOf(state.entries.length, effectiveTotal)
                  : strings.items(visibleCount),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (selectedCount > 0) ...[
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                strings.selectedItemsWithDetail(
                  selectedCount,
                  selectedBytes > 0
                      ? ' (${formatFileSize(selectedBytes)})'
                      : '',
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
