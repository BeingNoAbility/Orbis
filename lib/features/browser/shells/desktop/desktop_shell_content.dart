part of '../desktop_shell.dart';

/// Main file area host: delegates file listing/grid/drag-drop/keyboard nav to
/// [DesktopFileViewport] while keeping Hub & Library views clean.
extension _DesktopShellContent on _DesktopShellState {
  Widget _content(BuildContext context) {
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
    final strings = ref.watch(appStringsProvider);

    if (_section == DesktopContentSection.hub) {
      return DesktopAllLocationsHubView(
        onOpenSite: (server) => _openLocation(server.id, '/'),
        onOpenLocalRoot: (root) => _openLocation(kLocalServerId, root.path),
      );
    }
    if (_section == DesktopContentSection.favorites ||
        _section == DesktopContentSection.history) {
      return DesktopLibraryView(
        activeTab: _section == DesktopContentSection.favorites ? 0 : 1,
        onChangeTab: (tab) => _openSection(
          tab == 0
              ? DesktopContentSection.favorites
              : DesktopContentSection.history,
        ),
        onOpenFolder: (serverId, path) => _openLocation(serverId, path),
        onOpenFile: (serverId, entry) {
          if (!entry.isDir) {
            ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
          }
          ref.read(activeServerIdProvider.notifier).select(serverId);
          widget.onOpenEntry(entry);
        },
      );
    }

    if (!isLocal &&
        servers.isEmpty &&
        !ref.watch(serverListProvider).isLoading) {
      return _buildNoSitesEmptyState(context, strings);
    }

    final visible = _visibleEntries(state);
    final hiddenOnly =
        isLocal &&
        !_showHiddenFiles &&
        _activeTab.localFilter.isEmpty &&
        !state.isSearching;
    final showLoadMore = _activeTab.localFilter.isEmpty && state.hasMore;
    final isGrid = ref.watch(browserGridViewProvider);
    final currentViewMode = isGrid
        ? DesktopViewMode.grid
        : DesktopViewMode.details;

    return ValueListenableBuilder<({double? size, double? modified})>(
      valueListenable: _dragColWidths,
      builder: (context, dragCols, _) {
        final sizeColW = dragCols.size ?? persistedSizeColW;
        final modColW = dragCols.modified ?? persistedModColW;
        return DesktopFileViewport(
          paneId: BrowserPaneId.primary,
          serverId: activeServerId,
          state: state,
          visibleEntries: visible,
          selectedPaths: _selectedPaths,
          focusedIndex: _activeTab.focusedIndex,
          viewMode: currentViewMode,
          scrollController: _scrollController,
          scrollRestoreGeneration: _tabScrollRestoreGen,
          viewportFocusNode: _primaryViewportFocus,
          autofocusViewport: true,
          gridTileExtent: _gridTileExtent,
          onGridTileExtentChanged: (next) =>
              _updateState(() => _gridTileExtent = next),
          sizeColWidth: sizeColW,
          modifiedColWidth: modColW,
          onResizeSize: (dx) => _resizeDesktopColumns(sizeDelta: dx),
          onResizeModified: (dx) => _resizeDesktopColumns(modifiedDelta: dx),
          onResetColumnWidths: _resetDesktopColumns,
          showLoadMore: showLoadMore,
          showHiddenOnlyHint: hiddenOnly,
          onShowHiddenFiles: () => _updateState(() => _showHiddenFiles = true),
          directoryPermissions: perms,
          onSort: notifier.sortBy,
          onLoadMore: () => unawaited(notifier.loadMore()),
          onItemTap: (index, entry) => _handleRowTap(state, index, entry),
          onItemActivate: _open,
          onItemMiddleClick: (entry) {
            if (!entry.isDir) return;
            final sid = ref.read(activeServerIdProvider);
            if (sid != null) {
              _openFolderInNewTab(serverId: sid, path: entry.path);
            }
          },
          onItemContextMenu: (pos, entry) =>
              unawaited(_showContextMenu(context, pos, entry)),
          onBlankContextMenu: (pos) =>
              unawaited(_showBlankContextMenu(context, pos)),
          onKeyboardMoveFocus: (nextIndex, {required bool extendSelection}) {
            final update = computeDesktopKeyboardNavigation(
              visibleEntries: visible,
              currentSelectedPaths: _selectedPaths,
              currentFocusedIndex: _activeTab.focusedIndex,
              currentAnchorPath: _activeTab.selectionAnchorPath,
              nextIndex: nextIndex,
              extendSelection: extendSelection,
            );
            _updateState(() {
              _selectedPaths
                ..clear()
                ..addAll(update.selectedPaths);
              _activeTab.focusedIndex = update.focusedIndex;
              _activeTab.selectionAnchorPath = update.anchorPath;
            });
          },
          onAcceptDrop: (payload, dstDir, isMove) =>
              _handleDropIntoPrimary(context, payload, dstDir, isMove: isMove),
        );
      },
    );
  }

  Widget _buildNoSitesEmptyState(BuildContext context, dynamic strings) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isZh = strings.isZh as bool;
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
                AppStrings.l10nFor(isZh).noMediaServersConnectedYet,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.l10nFor(isZh).connectAnOpenlistOrWebdav,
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
                    onPressed: () => ServerFormDialog.show(context),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: Text(AppStrings.l10nFor(isZh).addFirstSite),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => context.push('/onboarding'),
                    icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                    label: Text(AppStrings.l10nFor(isZh).openSetupWizard),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<FileEntry> _visibleEntries(BrowserState state) {
    final isLocal = ref.read(isLocalStorageActiveProvider);
    final filter = _activeTab.localFilter;
    Iterable<FileEntry> list = state.entries;
    if (isLocal && !_showHiddenFiles && !state.isSearching) {
      list = list.where((e) => !e.name.startsWith('.'));
    }
    if (filter.isEmpty) {
      return list is List<FileEntry> ? list : list.toList(growable: false);
    }
    final needle = filter.toLowerCase();
    return list
        .where((e) => e.name.toLowerCase().contains(needle))
        .toList(growable: false);
  }
}
