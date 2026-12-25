import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Top AppBar for [MobileShell], switching cleanly between selection mode,
/// inline search mode, secondary tabs (`Library`/`Transfers`/`Settings`),
/// Files Home, and active directory browsing.
class MobileShellAppBar extends ConsumerWidget implements PreferredSizeWidget {
  /// Creates the mobile shell AppBar.
  const MobileShellAppBar({
    required this.strings,
    required this.state,
    required this.activeServer,
    required this.tabIndex,
    required this.isCloudOfflinePage,
    required this.effectiveInHome,
    required this.searching,
    required this.selectedCount,
    required this.searchController,
    required this.sortBtnKey,
    required this.onClearSelection,
    required this.onSelectAll,
    required this.onStartSearch,
    required this.onExitSearch,
    required this.onSelectServer,
    required this.onAddSite,
    required this.resolveSortAnchor,
    super.key,
  });

  final AppLocalizations strings;
  final BrowserState state;
  final ServerConfig? activeServer;
  final int tabIndex;
  final bool isCloudOfflinePage;
  final bool effectiveInHome;
  final bool searching;
  final int selectedCount;
  final TextEditingController searchController;
  final GlobalKey sortBtnKey;
  final VoidCallback onClearSelection;
  final VoidCallback onSelectAll;
  final VoidCallback onStartSearch;
  final VoidCallback onExitSearch;
  final ValueChanged<String> onSelectServer;
  final VoidCallback onAddSite;
  final Offset? Function() resolveSortAnchor;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (tabIndex == 0 && selectedCount > 0) {
      return _buildSelectionBar();
    }
    if (tabIndex == 0 && searching) {
      return _buildSearchBar(ref);
    }
    if (tabIndex != 0) {
      return _buildSecondaryTabBar(context, ref);
    }
    if (effectiveInHome) {
      return _buildFilesHomeBar(context);
    }
    return _buildBrowsingBar(context, ref);
  }

  AppBar _buildSelectionBar() {
    return AppBar(
      leading: IconButton(
        tooltip: strings.cancel,
        onPressed: onClearSelection,
        icon: const Icon(Icons.close_rounded),
      ),
      title: Text(
        strings.selected(selectedCount),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        TextButton(onPressed: onSelectAll, child: Text(strings.selectAll)),
      ],
    );
  }

  AppBar _buildSearchBar(WidgetRef ref) {
    return AppBar(
      leading: IconButton(
        tooltip: strings.back,
        onPressed: onExitSearch,
        icon: const Icon(Icons.arrow_back_rounded),
      ),
      title: TextField(
        controller: searchController,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: strings.searchThisFolder,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
        ),
        onSubmitted: (q) =>
            unawaited(ref.read(browserProvider.notifier).search(q)),
      ),
      actions: [
        IconButton(
          tooltip: strings.clearSearch,
          onPressed: () {
            searchController.clear();
            unawaited(ref.read(browserProvider.notifier).clearSearch());
          },
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }

  AppBar _buildSecondaryTabBar(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final title = switch (tabIndex) {
      1 => strings.libraryLabel,
      2 => strings.transfersTitle,
      _ => strings.settings,
    };
    final actions = switch (tabIndex) {
      1 => _buildLibraryActions(ref),
      2 => _buildTransfersActions(context, ref),
      _ => const <Widget>[],
    };
    return AppBar(
      titleSpacing: 16,
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w800,
        ),
      ),
      actions: actions,
    );
  }

  List<Widget> _buildLibraryActions(WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    return <Widget>[
      IconButton(
        tooltip: library.historyEnabled
            ? strings.pauseHistory
            : strings.resumeHistory,
        onPressed: () => ref
            .read(libraryProvider.notifier)
            .setHistoryEnabled(!library.historyEnabled),
        icon: Icon(
          library.historyEnabled
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined,
          size: 20,
        ),
      ),
      if (library.history.isNotEmpty)
        IconButton(
          tooltip: strings.clearHistoryTitle,
          onPressed: () => ref.read(libraryProvider.notifier).clearHistory(),
          icon: const Icon(Icons.delete_sweep_outlined, size: 20),
        ),
    ];
  }

  List<Widget> _buildTransfersActions(BuildContext context, WidgetRef ref) {
    final offlineServer = ref.watch(effectiveOfflineServerProvider);
    final perms = ref.watch(effectiveOfflinePermissionsProvider);
    final offlineTools = ref.watch(effectiveOfflineToolsProvider);
    final hasClearableLocal = ref.watch(
      transferListProvider.select(
        (v) => v.value?.any((t) => t.status.isTerminal) ?? false,
      ),
    );
    final hasClearableOffline = ref.watch(
      offlineTasksProvider.select(
        (v) => v.value?.any((t) => !isOfflineTaskActive(t.state)) ?? false,
      ),
    );
    final targetPath =
        offlineServer != null && activeServer?.id == offlineServer.id
        ? state.path
        : '/';
    return <Widget>[
      if (isCloudOfflinePage &&
          offlineServer != null &&
          offlineTools.isNotEmpty &&
          perms.canOfflineDl)
        IconButton(
          tooltip: strings.addCloudOfflineDownload,
          onPressed: () => unawaited(
            showOfflineDownloadDialog(
              context: context,
              ref: ref,
              targetPath: targetPath,
              serverId: offlineServer.id,
            ),
          ),
          icon: const Icon(Icons.add_link_rounded, size: 21),
        ),
      IconButton(
        tooltip: strings.clearFinishedTasks,
        onPressed: !isCloudOfflinePage
            ? (hasClearableLocal
                  ? () => unawaited(
                      ref.read(transferListProvider.notifier).clearCompleted(),
                    )
                  : null)
            : (hasClearableOffline
                  ? () => unawaited(
                      ref.read(offlineTasksProvider.notifier).clearDone(),
                    )
                  : null),
        icon: const Icon(Icons.delete_sweep_outlined, size: 20),
      ),
      IconButton(
        tooltip: strings.refresh,
        onPressed: () {
          if (!isCloudOfflinePage) {
            unawaited(ref.read(transferListProvider.notifier).reload());
          } else {
            unawaited(ref.read(offlineTasksProvider.notifier).reload());
          }
        },
        icon: const Icon(Icons.refresh_rounded, size: 20),
      ),
    ];
  }

  AppBar _buildFilesHomeBar(BuildContext context) {
    final theme = Theme.of(context);
    return AppBar(
      titleSpacing: 16,
      title: Text(
        strings.files,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w800,
        ),
      ),
      actions: [
        IconButton(
          tooltip: strings.addSite,
          onPressed: onAddSite,
          icon: const Icon(Icons.add_rounded, size: 24),
        ),
      ],
    );
  }

  AppBar _buildBrowsingBar(BuildContext context, WidgetRef ref) {
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final roots = ref.watch(localRootsProvider);
    final isAndroid = ref.watch(isAndroidHostProvider);
    final isGrid = ref.watch(browserGridViewProvider);
    final hasTarget = isLocal || activeServer != null;

    return AppBar(
      titleSpacing: 12,
      title: OrbisStorageSelector(
        activeServerId: activeServerId,
        isReadOnly: hasTarget && perms.isReadOnly,
        pillStyle: true,
        onSelectServer: (selectedId) {
          onSelectServer(selectedId);
          final nextPath = defaultRootPathForServer(
            serverId: selectedId,
            localRoots: roots,
            isAndroid: isAndroid,
          );
          unawaited(
            ref
                .read(browserProvider.notifier)
                .openLocation(
                  selectedId,
                  nextPath,
                  replaceCurrentListing: true,
                ),
          );
        },
        onAddSite: onAddSite,
      ),
      actions: [
        if (hasTarget) ...[
          IconButton(
            tooltip: strings.searchThisFolder,
            onPressed: onStartSearch,
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: isGrid ? strings.switchToList : strings.switchToGrid,
            onPressed: () =>
                ref.read(browserGridViewProvider.notifier).toggle(),
            icon: Icon(
              isGrid ? Icons.view_list_rounded : Icons.grid_view_rounded,
            ),
          ),
          IconButton(
            key: sortBtnKey,
            tooltip: strings.sort,
            onPressed: () => unawaited(
              showMobileSortSheet(
                context: context,
                ref: ref,
                strings: strings,
                state: state,
                anchorPosition: resolveSortAnchor(),
              ),
            ),
            icon: const Icon(Icons.sort_rounded),
          ),
        ],
      ],
    );
  }
}

/// Sliding sub-tab segmented header overlay rendered above the `Library`
/// (Favorites / History) and `Transfers` (Local / Cloud Offline) pages inside
/// the unified mobile shell pager.
class MobileSubTabHeaderOverlay extends StatelessWidget {
  /// Creates the sub-tab header overlay.
  const MobileSubTabHeaderOverlay({
    required this.strings,
    required this.pageController,
    required this.currentContinuousPage,
    required this.height,
    required this.onSelectLibrarySegment,
    required this.onSelectTransfersSegment,
    super.key,
  });

  final AppLocalizations strings;
  final PageController pageController;
  final double Function() currentContinuousPage;
  final ValueChanged<int> onSelectLibrarySegment;
  final ValueChanged<int> onSelectTransfersSegment;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: height,
      child: Semantics(
        sortKey: const OrdinalSortKey(0.0),
        child: AnimatedBuilder(
          animation: pageController,
          builder: (context, _) {
            final page = currentContinuousPage();
            final showLibrary = page > 0.001 && page < 2.999;
            final showTransfers = page > 2.001 && page < 4.999;
            if (!showLibrary && !showTransfers) {
              return const SizedBox.shrink();
            }
            return LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                return ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (showLibrary)
                        Transform.translate(
                          key: const ValueKey<String>('mobile-subtab-library'),
                          offset: Offset(
                            page < 1.0
                                ? (1.0 - page) * w
                                : page <= 2.0
                                ? 0.0
                                : (2.0 - page) * w,
                            0,
                          ),
                          child: _buildLibrarySubTabHeader(
                            selectedSegment: page >= 1.5 ? 1 : 0,
                          ),
                        ),
                      if (showTransfers)
                        Transform.translate(
                          key: const ValueKey<String>(
                            'mobile-subtab-transfers',
                          ),
                          offset: Offset(
                            page < 3.0
                                ? (3.0 - page) * w
                                : page <= 4.0
                                ? 0.0
                                : (4.0 - page) * w,
                            0,
                          ),
                          child: _buildTransfersSubTabHeader(
                            selectedSegment: page >= 3.5 ? 1 : 0,
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildLibrarySubTabHeader({required int selectedSegment}) {
    return Column(
      mainAxisSize: MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Consumer(
                builder: (context, subRef, _) {
                  final favCount = subRef.watch(
                    libraryProvider.select((l) => l.favorites.length),
                  );
                  final historyCount = subRef.watch(
                    libraryProvider.select((l) => l.history.length),
                  );
                  return OrbisSegmentedPill<int>(
                    selected: selectedSegment,
                    options: <OrbisSegmentOption<int>>[
                      OrbisSegmentOption<int>(
                        value: 0,
                        icon: Icons.star_rounded,
                        label: favCount == 0
                            ? strings.favoritesTitle
                            : '${strings.favoritesTitle} ($favCount)',
                      ),
                      OrbisSegmentOption<int>(
                        value: 1,
                        icon: Icons.history_rounded,
                        label: historyCount == 0
                            ? strings.recentHistoryTitle
                            : '${strings.recentHistoryTitle} ($historyCount)',
                      ),
                    ],
                    onChanged: onSelectLibrarySegment,
                  );
                },
              ),
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }

  Widget _buildTransfersSubTabHeader({required int selectedSegment}) {
    return Column(
      mainAxisSize: MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.center,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Consumer(
                builder: (context, subRef, _) {
                  final localCount = subRef.watch(
                    transferListProvider.select((v) => v.value?.length ?? 0),
                  );
                  final offlineCount = subRef.watch(
                    offlineTasksProvider.select((v) => v.value?.length ?? 0),
                  );
                  return OrbisSegmentedPill<int>(
                    selected: selectedSegment,
                    options: <OrbisSegmentOption<int>>[
                      OrbisSegmentOption<int>(
                        value: 0,
                        icon: Icons.swap_vert_rounded,
                        label: localCount > 0
                            ? '${strings.localTransfersTab} ($localCount)'
                            : strings.localTransfersTab,
                      ),
                      OrbisSegmentOption<int>(
                        value: 1,
                        icon: Icons.cloud_download_outlined,
                        label: offlineCount > 0
                            ? '${strings.offline} ($offlineCount)'
                            : strings.cloudOffline,
                      ),
                    ],
                    onChanged: onSelectTransfersSegment,
                  );
                },
              ),
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}
