import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_hub_views.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Main center content host for [DesktopShell]: renders Hub, Favorites/History,
/// No-Sites Empty State, or the shared [DesktopFileViewport].
class DesktopShellContent extends ConsumerWidget {
  /// Creates the primary desktop shell content host.
  const DesktopShellContent({
    required this.section,
    required this.activeTab,
    required this.showHiddenFiles,
    required this.scrollController,
    required this.scrollRestoreGeneration,
    required this.viewportFocusNode,
    required this.gridTileExtent,
    required this.dragColWidths,
    required this.onGridTileExtentChanged,
    required this.onResizeSizeColumn,
    required this.onResizeModifiedColumn,
    required this.onResetColumnWidths,
    required this.onShowHiddenFiles,
    required this.onOpenLocation,
    required this.onOpenSection,
    required this.onOpenEntry,
    required this.onItemTap,
    required this.onItemActivate,
    required this.onOpenFolderInNewTab,
    required this.onItemContextMenu,
    required this.onBlankContextMenu,
    required this.onKeyboardMoveFocus,
    required this.onAcceptDrop,
    super.key,
  });

  final DesktopContentSection section;
  final DesktopBrowserTab activeTab;
  final bool showHiddenFiles;
  final ScrollController scrollController;
  final int scrollRestoreGeneration;
  final FocusNode viewportFocusNode;
  final double gridTileExtent;
  final ValueListenable<({double? size, double? modified})> dragColWidths;
  final ValueChanged<double> onGridTileExtentChanged;
  final ValueChanged<double> onResizeSizeColumn;
  final ValueChanged<double> onResizeModifiedColumn;
  final VoidCallback onResetColumnWidths;
  final VoidCallback onShowHiddenFiles;
  final void Function(String serverId, String path) onOpenLocation;
  final ValueChanged<DesktopContentSection> onOpenSection;
  final ValueChanged<FileEntry> onOpenEntry;
  final void Function(BrowserState state, int index, FileEntry entry) onItemTap;
  final ValueChanged<FileEntry> onItemActivate;
  final void Function(String serverId, String path) onOpenFolderInNewTab;
  final void Function(Offset pos, FileEntry entry) onItemContextMenu;
  final ValueChanged<Offset> onBlankContextMenu;
  final void Function(
    List<FileEntry> visible,
    int nextIndex, {
    required bool extendSelection,
  })
  onKeyboardMoveFocus;
  final Future<void> Function(
    DesktopDragPayload payload,
    String dstDir, {
    required bool isMove,
  })
  onAcceptDrop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final (persistedSizeColW, persistedModColW) = ref.watch(
      appSettingsProvider.select(
        (s) => (s.desktopSizeColWidth, s.desktopModifiedColWidth),
      ),
    );
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final strings = ref.watch(appLocalizationsProvider);

    if (section == DesktopContentSection.hub) {
      return DesktopAllLocationsHubView(
        onOpenSite: (server) => onOpenLocation(server.id, '/'),
        onOpenLocalRoot: (root) => onOpenLocation(kLocalServerId, root.path),
      );
    }
    if (section == DesktopContentSection.favorites ||
        section == DesktopContentSection.history) {
      return DesktopLibraryView(
        activeTab: section == DesktopContentSection.favorites ? 0 : 1,
        onChangeTab: (tab) => onOpenSection(
          tab == 0
              ? DesktopContentSection.favorites
              : DesktopContentSection.history,
        ),
        onOpenFolder: onOpenLocation,
        onOpenFile: (serverId, entry) {
          if (!entry.isDir) {
            ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
          }
          ref.read(activeServerIdProvider.notifier).select(serverId);
          onOpenEntry(entry);
        },
      );
    }

    if (!isLocal &&
        servers.isEmpty &&
        !ref.watch(serverListProvider).isLoading) {
      return _NoSitesEmptyState(l10n: strings);
    }

    final visible = DesktopPaneActionCoordinator.filterVisibleEntries(
      state: state,
      isLocal: isLocal,
      showHiddenFiles: showHiddenFiles,
      localFilter: activeTab.localFilter,
    );
    final hiddenOnly =
        isLocal &&
        !showHiddenFiles &&
        activeTab.localFilter.isEmpty &&
        !state.isSearching;
    final showLoadMore = activeTab.localFilter.isEmpty && state.hasMore;
    final isGrid = ref.watch(browserGridViewProvider);
    final currentViewMode = isGrid
        ? DesktopViewMode.grid
        : DesktopViewMode.details;

    return ValueListenableBuilder<({double? size, double? modified})>(
      valueListenable: dragColWidths,
      builder: (context, dragCols, _) {
        final sizeColW = dragCols.size ?? persistedSizeColW;
        final modColW = dragCols.modified ?? persistedModColW;
        return DesktopFileViewport(
          paneId: BrowserPaneId.primary,
          serverId: activeServerId,
          state: state,
          visibleEntries: visible,
          selectedPaths: activeTab.selectedPaths,
          focusedIndex: activeTab.focusedIndex,
          viewMode: currentViewMode,
          scrollController: scrollController,
          scrollRestoreGeneration: scrollRestoreGeneration,
          viewportFocusNode: viewportFocusNode,
          autofocusViewport: true,
          gridTileExtent: gridTileExtent,
          onGridTileExtentChanged: onGridTileExtentChanged,
          sizeColWidth: sizeColW,
          modifiedColWidth: modColW,
          onResizeSize: onResizeSizeColumn,
          onResizeModified: onResizeModifiedColumn,
          onResetColumnWidths: onResetColumnWidths,
          showLoadMore: showLoadMore,
          showHiddenOnlyHint: hiddenOnly,
          onShowHiddenFiles: onShowHiddenFiles,
          directoryPermissions: perms,
          onSort: notifier.sortBy,
          onLoadMore: () => unawaited(notifier.loadMore()),
          onItemTap: (index, entry) => onItemTap(state, index, entry),
          onItemActivate: onItemActivate,
          onItemMiddleClick: (entry) {
            if (!entry.isDir) return;
            final sid = ref.read(activeServerIdProvider);
            if (sid != null) {
              onOpenFolderInNewTab(sid, entry.path);
            }
          },
          onItemContextMenu: onItemContextMenu,
          onBlankContextMenu: onBlankContextMenu,
          onKeyboardMoveFocus: (nextIndex, {required bool extendSelection}) =>
              onKeyboardMoveFocus(
                visible,
                nextIndex,
                extendSelection: extendSelection,
              ),
          onAcceptDrop: (payload, dstDir, isMove) =>
              onAcceptDrop(payload, dstDir, isMove: isMove),
        );
      },
    );
  }
}

class _NoSitesEmptyState extends StatelessWidget {
  const _NoSitesEmptyState({required this.l10n});

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppTheme.brandLogo(size: 72),
              const SizedBox(height: 16),
              Text(
                l10n.noMediaServersConnectedYet,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.connectAnOpenlistOrWebdav,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => unawaited(ServerFormDialog.show(context)),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: Text(l10n.addFirstSite),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => unawaited(context.push('/onboarding')),
                    icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                    label: Text(l10n.openSetupWizard),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
