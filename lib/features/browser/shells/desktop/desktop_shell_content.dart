part of '../desktop_shell.dart';

/// Main file area host: details list, adaptive thumbnail grid, and empty states.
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
    final isLocal = ref.watch(isLocalStorageActiveProvider);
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
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    return ValueListenableBuilder<({double? size, double? modified})>(
      valueListenable: _dragColWidths,
      builder: (context, dragCols, _) {
        final sizeColW = dragCols.size ?? persistedSizeColW;
        final modColW = dragCols.modified ?? persistedModColW;
        return LayoutBuilder(
          builder: (context, constraints) {
            // Keep Name column comfortably readable even inside narrow Split View.
            final maxExtra = (constraints.maxWidth - 220).clamp(160.0, 520.0);
            var effSizeW = sizeColW;
            var effModW = modColW;
            if (effSizeW + effModW > maxExtra) {
              final ratio = maxExtra / (effSizeW + effModW);
              effSizeW = (effSizeW * ratio).clamp(64.0, 220.0);
              effModW = (effModW * ratio).clamp(96.0, 280.0);
            }
            final isGrid = ref.watch(browserGridViewProvider);
            final currentViewMode = isGrid
                ? DesktopViewMode.grid
                : DesktopViewMode.details;
            return Column(
              children: [
                if (currentViewMode == DesktopViewMode.details) ...[
                  DesktopSortHeader(
                    field: state.sortField,
                    ascending: state.ascending,
                    sizeWidth: effSizeW,
                    modifiedWidth: effModW,
                    onSort: notifier.sortBy,
                    onResizeSize: (dx) => _resizeDesktopColumns(sizeDelta: dx),
                    onResizeModified: (dx) =>
                        _resizeDesktopColumns(modifiedDelta: dx),
                    onResetColumnWidths: _resetDesktopColumns,
                  ),
                  const Divider(height: 1),
                ],
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onSecondaryTapDown: (details) =>
                        _showBlankContextMenu(context, details.globalPosition),
                    child: Builder(
                      builder: (context) {
                        final visible = _visibleEntries(state);
                        if (state.entries.isEmpty) {
                          return Center(child: Text(strings.emptyFolder));
                        }
                        if (visible.isEmpty) {
                          final hiddenOnly =
                              isLocal &&
                              !_showHiddenFiles &&
                              _activeTab.localFilter.isEmpty &&
                              !state.isSearching;
                          return Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  hiddenOnly
                                      ? strings.l10n.showHiddenDotfiles
                                      : strings.emptyFolder,
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurfaceVariant,
                                      ),
                                ),
                                if (hiddenOnly) ...[
                                  const SizedBox(height: 10),
                                  OutlinedButton.icon(
                                    onPressed: () => _updateState(
                                      () => _showHiddenFiles = true,
                                    ),
                                    icon: const Icon(
                                      Icons.visibility_outlined,
                                      size: 16,
                                    ),
                                    label: Text(
                                      '${strings.l10n.showHiddenDotfiles} (${state.entries.length})',
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        }
                        return currentViewMode == DesktopViewMode.details
                            ? _buildDetailsList(
                                context,
                                state,
                                sizeColWidth: effSizeW,
                                modifiedColWidth: effModW,
                              )
                            : _buildThumbnailGrid(context, state);
                      },
                    ),
                  ),
                ),
              ],
            );
          },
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

  Widget _buildDetailsList(
    BuildContext context,
    BrowserState state, {
    required double sizeColWidth,
    required double modifiedColWidth,
  }) {
    final entries = _visibleEntries(state);
    final strings = ref.watch(appStringsProvider);
    final showLoadMore = _activeTab.localFilter.isEmpty && state.hasMore;
    final isTouchTablet = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    ).isTouchPrimary;
    final rowExtent = (isTouchTablet ? 50.0 : AppTheme.desktopRowHeight) + 4.0;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (showLoadMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 500) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: Scrollbar(
        controller: _scrollController,
        interactive: true,
        child: ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(vertical: 6),
          itemExtent: rowExtent,
          itemCount: entries.length + (showLoadMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= entries.length) {
              return DesktopLoadMoreRow(
                isLoading: state.isLoadingMore,
                onLoadMore: () => ref.read(browserProvider.notifier).loadMore(),
              );
            }
            final entry = entries[index];
            final isSelected = _selectedPaths.contains(entry.path);
            return CallbackShortcuts(
              bindings: <ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.enter): () =>
                    _open(entry),
                const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
                    _open(entry),
              },
              child: GestureDetector(
                onSecondaryTapDown: (details) =>
                    _showContextMenu(context, details.globalPosition, entry),
                child: FileListTile(
                  entry: entry,
                  strings: strings,
                  tabular: true,
                  touchFriendly: isTouchTablet,
                  sizeColumnWidth: sizeColWidth,
                  modifiedColumnWidth: modifiedColWidth,
                  selected: isSelected,
                  onTap: () => _handleRowTap(state, index, entry),
                  onMorePressed: (pos) => _showContextMenu(context, pos, entry),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildThumbnailGrid(BuildContext context, BrowserState state) {
    final entries = _visibleEntries(state);
    final showLoadMore = _activeTab.localFilter.isEmpty && state.hasMore;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (showLoadMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 600) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: Listener(
        onPointerSignal: (signal) {
          if (signal is PointerScrollEvent) {
            final keys = HardwareKeyboard.instance.logicalKeysPressed;
            final ctrlOrMeta =
                keys.contains(LogicalKeyboardKey.controlLeft) ||
                keys.contains(LogicalKeyboardKey.controlRight) ||
                keys.contains(LogicalKeyboardKey.metaLeft) ||
                keys.contains(LogicalKeyboardKey.metaRight);
            if (ctrlOrMeta) {
              _updateState(() {
                _gridTileExtent =
                    (_gridTileExtent - signal.scrollDelta.dy * 0.25).clamp(
                      136,
                      260,
                    );
              });
            }
          }
        },
        child: Scrollbar(
          controller: _scrollController,
          interactive: true,
          child: GridView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.all(14),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: _gridTileExtent,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              // 0.72 matches 2:3 vertical movie/anime posters + 2-line caption without decapitating artwork.
              childAspectRatio: 0.72,
            ),
            itemCount: entries.length + (showLoadMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= entries.length) {
                return Center(
                  child: state.isLoadingMore
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : OutlinedButton.icon(
                          onPressed: () =>
                              ref.read(browserProvider.notifier).loadMore(),
                          icon: const Icon(Icons.expand_more_rounded, size: 18),
                          label: Text(
                            ref.watch(appStringsProvider).l10n.loadMore,
                          ),
                        ),
                );
              }
              final entry = entries[index];
              final isSelected = _selectedPaths.contains(entry.path);
              return RepaintBoundary(
                child: CallbackShortcuts(
                  bindings: <ShortcutActivator, VoidCallback>{
                    const SingleActivator(LogicalKeyboardKey.enter): () =>
                        _open(entry),
                    const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
                        _open(entry),
                  },
                  child: DesktopGridFileCard(
                    entry: entry,
                    selected: isSelected,
                    onTap: () => _handleRowTap(state, index, entry),
                    onSecondaryTapDown: (details) => _showContextMenu(
                      context,
                      details.globalPosition,
                      entry,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

}
