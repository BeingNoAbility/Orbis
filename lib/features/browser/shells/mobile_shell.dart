import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_library_tab.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_servers_view.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path_provider/path_provider.dart';

/// Native Mobile shell (`< 900dp` on Android / iOS):
/// - `PopScope` edge-swipe back navigation (selection -> search -> parent dir -> Files tab -> double-back exit).
/// - Prominent onboarding card when no site is configured; auto-selects active site on boot.
/// - Clean top bar with clickable Site Switcher Pill + Search + List/Grid toggle + Sort.
/// - 4-tab bottom NavigationBar (`Files`, `Library`, `Transfers`, `Settings`).
class MobileShell extends ConsumerStatefulWidget {
  /// Creates the mobile shell.
  const MobileShell({this.onOpenEntry, super.key});

  /// Optional override callback when opening a file entry (used by adaptive host & tests).
  final void Function(FileEntry entry)? onOpenEntry;

  @override
  ConsumerState<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends ConsumerState<MobileShell> {
  int _tabIndex = 0;
  bool _searching = false;
  bool _gridView = false;
  bool _showServersOverview = false;
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _breadcrumbScrollController = ScrollController();
  String _lastBreadcrumbPath = '/';
  final Set<String> _selectedPaths = <String>{};
  final GlobalKey _fabKey = GlobalKey();
  final GlobalKey _sortBtnKey = GlobalKey();
  late final AppLifecycleListener _lifecycleListener;
  DateTime? _lastBackAttempt;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        if (!mounted) return;
        unawaited(ref.read(allFilesPermissionProvider.notifier).refresh());
      },
    );
  }

  Offset? _anchorOf(
    GlobalKey key, {
    bool bottomRight = false,
    bool topRight = false,
  }) {
    final renderObject = key.currentContext?.findRenderObject();
    if (renderObject is! RenderBox) return null;
    final topLeft = renderObject.localToGlobal(Offset.zero);
    if (topRight) return topLeft + Offset(renderObject.size.width, 0);
    if (bottomRight) {
      return topLeft +
          Offset(renderObject.size.width, renderObject.size.height);
    }
    return topLeft +
        Offset(renderObject.size.width / 2, renderObject.size.height);
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    _breadcrumbScrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _handleSystemBack(bool didPop) {
    if (didPop) return;
    final state = ref.read(browserProvider);
    final notifier = ref.read(browserProvider.notifier);

    if (_selectedPaths.isNotEmpty) {
      setState(_selectedPaths.clear);
      return;
    }
    if (_searching) {
      _searchController.clear();
      notifier.clearSearch();
      setState(() => _searching = false);
      return;
    }
    if (_tabIndex == 0 && !state.isAtRoot) {
      unawaited(notifier.goUp());
      return;
    }
    final servers = ref.read(serverListProvider).value ?? const [];
    if (_tabIndex == 0 &&
        state.isAtRoot &&
        !_showServersOverview &&
        servers.isNotEmpty) {
      setState(() => _showServersOverview = true);
      return;
    }
    if (_tabIndex != 0) {
      setState(() => _tabIndex = 0);
      return;
    }

    final now = DateTime.now();
    if (_lastBackAttempt != null &&
        now.difference(_lastBackAttempt!) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackAttempt = now;
    final strings = ref.read(appStringsProvider);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            strings.isZh ? '再按一次返回退出 Orbis' : 'Press back again to exit Orbis',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final state = ref.watch(browserProvider);
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = activeServerId == kLocalServerId;
    final activeServer = ref.watch(activeServerProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final offlineTools = ref.watch(activeOfflineToolsProvider);
    final servers = ref.watch(serverListProvider).value ?? const [];
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final runningTransfers = transfers
        .where((t) => t.status == TransferStatus.running)
        .toList(growable: false);
    final clip = ref.watch(remoteClipboardProvider);
    final selected = state.entries
        .where((e) => _selectedPaths.contains(e.path))
        .toList(growable: false);
    final hasActiveTarget = isLocal || activeServer != null;
    final showPasteBar =
        _selectedPaths.isEmpty &&
        _tabIndex == 0 &&
        !_showServersOverview &&
        hasActiveTarget &&
        canPasteRemoteClipboard(
          clip: clip,
          activeServerId: activeServerId,
          activePerms: perms,
        );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) => _handleSystemBack(didPop),
      child: Scaffold(
        extendBodyBehindAppBar: false,
        appBar: _buildAppBar(context, strings, state, activeServer, servers),
        floatingActionButton:
            _tabIndex == 0 &&
                hasActiveTarget &&
                !_showServersOverview &&
                _selectedPaths.isEmpty &&
                !showPasteBar
            ? Padding(
                padding: EdgeInsets.only(
                  bottom: runningTransfers.isNotEmpty ? 56 : 0,
                ),
                child: DecoratedBox(
                  key: _fabKey,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: [
                      BoxShadow(
                        color: AppTheme.seed.withValues(alpha: 0.34),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: FloatingActionButton(
                    elevation: 0,
                    highlightElevation: 0,
                    backgroundColor: AppTheme.seed,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    tooltip: strings.isZh ? '新建或上传' : 'Create or Upload',
                    onPressed: () => unawaited(
                      showMobileQuickCreateSheet(
                        context: context,
                        strings: strings,
                        canWrite: perms.canWrite,
                        canOfflineDownload:
                            perms.canOfflineDl && offlineTools.isNotEmpty,
                        anchorPosition: _anchorOf(_fabKey, topRight: true),
                        onUpload: () => unawaited(_promptUploadMobile(context)),
                        onOfflineDownload: () => unawaited(
                          showOfflineDownloadDialog(
                            context: context,
                            ref: ref,
                            targetPath: state.path,
                          ),
                        ),
                        onNewFolder: () =>
                            unawaited(_promptNewFolder(context, strings)),
                      ),
                    ),
                    child: const Icon(Icons.add_rounded, size: 26),
                  ),
                ),
              )
            : null,
        body: AppTheme.micaBackdrop(
          context,
          child: Column(
            children: [
              Expanded(
                child: switch (_tabIndex) {
                  0 => _buildFilesTab(
                    context,
                    strings,
                    state,
                    activeServer,
                    servers,
                  ),
                  1 => MobileLibraryTab(
                    strings: strings,
                    onJumpToFilesTab: () => setState(() => _tabIndex = 0),
                    onOpenEntry: _openEntry,
                  ),
                  2 => const TransfersPanel(showHeader: false),
                  _ => const SettingsPage(embedded: true),
                },
              ),
              if (_selectedPaths.isNotEmpty && _tabIndex == 0)
                MobileSelectionBar(
                  strings: strings,
                  state: state,
                  selected: selected,
                  onDownloadSelected: (files) async {
                    for (final item in files) {
                      await _enqueueDownload(item);
                    }
                  },
                  onClearSelection: () {
                    if (mounted) setState(_selectedPaths.clear);
                  },
                ),
              if (showPasteBar && clip != null)
                MobileRemotePasteBar(strings: strings, clip: clip),
              if (_tabIndex == 0 &&
                  runningTransfers.isNotEmpty &&
                  _selectedPaths.isEmpty)
                MobileMiniTransferPill(
                  tasks: runningTransfers,
                  onTap: () => setState(() => _tabIndex = 2),
                ),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tabIndex,
          height: 64,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (index) => setState(() {
            _tabIndex = index;
            if (index != 0) _selectedPaths.clear();
          }),
          destinations: <NavigationDestination>[
            NavigationDestination(
              icon: const Icon(Icons.folder_outlined),
              selectedIcon: const Icon(Icons.folder_rounded),
              label: strings.files,
            ),
            NavigationDestination(
              icon: const Icon(Icons.star_outline_rounded),
              selectedIcon: const Icon(Icons.star_rounded),
              label: strings.isZh ? '收藏' : 'Library',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: runningTransfers.isNotEmpty,
                label: Text('${runningTransfers.length}'),
                child: const Icon(Icons.swap_vert_rounded),
              ),
              selectedIcon: const Icon(Icons.swap_vert_circle_rounded),
              label: strings.transfers,
            ),
            NavigationDestination(
              icon: const Icon(Icons.settings_outlined),
              selectedIcon: const Icon(Icons.settings_rounded),
              label: strings.settings,
            ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
    ServerConfig? activeServer,
    List<ServerConfig> servers,
  ) {
    if (_tabIndex == 0 && _selectedPaths.isNotEmpty) {
      return AppBar(
        leading: IconButton(
          tooltip: strings.cancel,
          onPressed: () => setState(_selectedPaths.clear),
          icon: const Icon(Icons.close_rounded),
        ),
        title: Text(
          strings.isZh
              ? '已选 ${_selectedPaths.length} 项'
              : '${_selectedPaths.length} selected',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              _selectedPaths.addAll(state.entries.map((e) => e.path));
            }),
            child: Text(strings.selectAll),
          ),
        ],
      );
    }

    if (_tabIndex == 0 && _searching) {
      return AppBar(
        leading: IconButton(
          onPressed: () {
            _searchController.clear();
            ref.read(browserProvider.notifier).clearSearch();
            setState(() => _searching = false);
          },
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: TextField(
          controller: _searchController,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: strings.searchThisFolder,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
          ),
          onSubmitted: (q) => ref.read(browserProvider.notifier).search(q),
        ),
        actions: [
          IconButton(
            onPressed: () {
              _searchController.clear();
              ref.read(browserProvider.notifier).clearSearch();
            },
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      );
    }

    if (_tabIndex != 0) {
      final theme = Theme.of(context);
      final title = switch (_tabIndex) {
        1 => strings.libraryTitle,
        2 => strings.transfersTitle,
        _ => strings.settingsTitle,
      };
      final List<Widget> tabActions;
      if (_tabIndex == 1) {
        final library = ref.watch(libraryProvider);
        tabActions = <Widget>[
          IconButton(
            tooltip: library.historyEnabled
                ? (strings.isZh ? '暂停历史记录' : 'Pause History')
                : (strings.isZh ? '恢复历史记录' : 'Resume History'),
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
              tooltip: strings.isZh ? '清空历史记录' : 'Clear History',
              onPressed: () =>
                  ref.read(libraryProvider.notifier).clearHistory(),
              icon: const Icon(Icons.delete_sweep_outlined, size: 20),
            ),
        ];
      } else if (_tabIndex == 2) {
        final activeTab = ref.watch(transfersPanelTabProvider);
        final isOpenList = activeServer?.serverType == ServerType.openList;
        final perms = ref.watch(activeServerPermissionsProvider);
        final offlineTools = ref.watch(activeOfflineToolsProvider);
        final transfers =
            ref.watch(transferListProvider).value ?? const <TransferTask>[];
        final offlineTasks =
            ref.watch(offlineTasksProvider).value ??
            const <OfflineDownloadTask>[];
        final hasClearableLocal = transfers.any((t) => t.status.isTerminal);
        final hasClearableOffline = offlineTasks.any(
          (t) => !isOfflineTaskActive(t.state),
        );
        tabActions = <Widget>[
          if (activeTab == 1 &&
              isOpenList &&
              offlineTools.isNotEmpty &&
              perms.canOfflineDl)
            IconButton(
              tooltip: strings.isZh ? '添加云端离线下载' : 'Add Cloud Offline Download',
              onPressed: () => showOfflineDownloadDialog(
                context: context,
                ref: ref,
                targetPath: state.path,
              ),
              icon: const Icon(Icons.add_link_rounded, size: 21),
            ),
          IconButton(
            tooltip: strings.isZh ? '清空已完成记录' : 'Clear finished tasks',
            onPressed: activeTab == 0
                ? (hasClearableLocal
                      ? () => ref
                            .read(transferListProvider.notifier)
                            .clearCompleted()
                      : null)
                : (hasClearableOffline
                      ? () =>
                            ref.read(offlineTasksProvider.notifier).clearDone()
                      : null),
            icon: const Icon(Icons.delete_sweep_outlined, size: 20),
          ),
          IconButton(
            tooltip: strings.refresh,
            onPressed: () {
              if (activeTab == 0) {
                ref.read(transferListProvider.notifier).reload();
              } else {
                ref.read(offlineTasksProvider.notifier).reload();
              }
            },
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
        ];
      } else {
        tabActions = const <Widget>[];
      }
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
        actions: tabActions,
      );
    }

    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final roots = ref.watch(localRootsProvider);
    final hasTarget = isLocal || activeServer != null;
    if (_showServersOverview) {
      return AppBar(
        leading: IconButton(
          tooltip: strings.cancel,
          onPressed: () => setState(() => _showServersOverview = false),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: Text(
          strings.isZh ? '站点与本机存储' : 'Sites & Local Storage',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    return AppBar(
      titleSpacing: 12,
      title: OrbisStorageSelector(
        activeServerId: activeServerId,
        isReadOnly: hasTarget && perms.isReadOnly,
        pillStyle: true,
        onSelectServer: (selectedId) {
          ref.read(activeServerIdProvider.notifier).select(selectedId);
          final nextPath = selectedId == kLocalServerId && roots.isNotEmpty
              ? roots.first.path
              : '/';
          unawaited(ref.read(browserProvider.notifier).navigateTo(nextPath));
          if (_showServersOverview) {
            setState(() => _showServersOverview = false);
          }
        },
        onManageSites: () => setState(() => _showServersOverview = true),
        onAddSite: () => unawaited(ServerFormDialog.show(context)),
      ),
      actions: [
        if (hasTarget) ...[
          IconButton(
            tooltip: strings.searchThisFolder,
            onPressed: () => setState(() => _searching = true),
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: _gridView ? strings.switchToList : strings.switchToGrid,
            onPressed: () => setState(() => _gridView = !_gridView),
            icon: Icon(
              _gridView ? Icons.view_list_rounded : Icons.grid_view_rounded,
            ),
          ),
          IconButton(
            key: _sortBtnKey,
            tooltip: strings.isZh ? '排序方式' : 'Sort',
            onPressed: () => unawaited(
              showMobileSortSheet(
                context: context,
                ref: ref,
                strings: strings,
                state: state,
                anchorPosition: _anchorOf(_sortBtnKey, bottomRight: true),
              ),
            ),
            icon: const Icon(Icons.sort_rounded),
          ),
        ],
      ],
    );
  }

  Widget _buildFilesTab(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
    ServerConfig? activeServer,
    List<ServerConfig> servers,
  ) {
    final notifier = ref.read(browserProvider.notifier);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final hasAllFiles = ref.watch(allFilesPermissionProvider).value ?? true;
    final roots = ref.watch(localRootsProvider);

    if (_showServersOverview) {
      return MobileInlineServersView(
        strings: strings,
        servers: servers,
        activeServer: activeServer,
        isLocalActive: isLocal,
        onSelectLocal: () {
          ref.read(activeServerIdProvider.notifier).select(kLocalServerId);
          final target = roots.isNotEmpty ? roots.first.path : '/';
          unawaited(ref.read(browserProvider.notifier).navigateTo(target));
          setState(() => _showServersOverview = false);
        },
        onSelectServer: (srv) {
          ref.read(activeServerIdProvider.notifier).select(srv.id);
          unawaited(ref.read(browserProvider.notifier).navigateTo('/'));
          setState(() => _showServersOverview = false);
        },
      );
    }
    if (isLocal && !hasAllFiles) {
      return _buildAllFilesPermissionCard(context, strings, roots);
    }
    if (!isLocal && servers.isEmpty) {
      return MobileOnboardingEmptyState(strings: strings);
    }
    if (!isLocal && activeServer == null) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => setState(() => _showServersOverview = true),
          icon: const Icon(Icons.cloud_outlined),
          label: Text(strings.sitesTooltip),
        ),
      );
    }

    return Column(
      children: [
        if (!state.isAtRoot) _buildBreadcrumbStrip(context, strings, state),
        if (state.errorMessage != null)
          _buildErrorBanner(context, strings, state.errorMessage!, notifier),
        Expanded(
          child: state.isLoading && state.entries.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: notifier.refresh,
                  child: state.entries.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            const SizedBox(height: 120),
                            Center(
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.folder_open_rounded,
                                    size: 48,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(strings.emptyFolder),
                                ],
                              ),
                            ),
                          ],
                        )
                      : _gridView
                      ? _buildPosterGrid(context, strings, state)
                      : _buildFileList(context, strings, state),
                ),
        ),
      ],
    );
  }

  Widget _buildBreadcrumbStrip(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
  ) {
    final notifier = ref.read(browserProvider.notifier);
    final serverId = ref.watch(activeServerIdProvider);
    final segments = state.path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final scheme = Theme.of(context).colorScheme;
    if (_lastBreadcrumbPath != state.path) {
      _lastBreadcrumbPath = state.path;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_breadcrumbScrollController.hasClients) return;
        final max = _breadcrumbScrollController.position.maxScrollExtent;
        if (max > 0) {
          _breadcrumbScrollController.animateTo(
            max,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          );
        }
      });
    }
    final canFavCurrentDir = serverId != null && segments.isNotEmpty;
    final isCurrentDirFav =
        canFavCurrentDir &&
        ref.watch(libraryProvider).isFavorite(serverId, state.path);

    return SizedBox(
      height: 44,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              controller: _breadcrumbScrollController,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
              children: [
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: Icon(
                    Icons.home_outlined,
                    size: 15,
                    color: scheme.primary,
                  ),
                  label: Text(strings.home),
                  onPressed: () => notifier.navigateTo('/'),
                ),
                for (var i = 0; i < segments.length; i++) ...[
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: Icon(Icons.chevron_right_rounded, size: 16),
                  ),
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      segments[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () {
                      final target = '/${segments.sublist(0, i + 1).join('/')}';
                      notifier.navigateTo(target);
                    },
                  ),
                ],
              ],
            ),
          ),
          if (canFavCurrentDir)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: IconButton(
                tooltip: isCurrentDirFav
                    ? (strings.isZh
                          ? '取消收藏当前目录'
                          : 'Remove folder from Favorites')
                    : (strings.isZh ? '收藏当前目录' : 'Add folder to Favorites'),
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  isCurrentDirFav
                      ? Icons.star_rounded
                      : Icons.star_border_rounded,
                  size: 20,
                  color: isCurrentDirFav
                      ? const Color(0xFFE5A42B)
                      : scheme.onSurfaceVariant,
                ),
                onPressed: () {
                  final entry = FileEntry(
                    name: segments.last,
                    path: state.path,
                    isDir: true,
                    size: 0,
                    modifiedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                    fileType: FileType.directory,
                  );
                  ref
                      .read(libraryProvider.notifier)
                      .toggleFavorite(serverId: serverId, entry: entry);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(
    BuildContext context,
    AppStrings strings,
    String error,
    BrowserNotifier notifier,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final activeServer = ref.watch(activeServerProvider);
    final friendly = formatCoreError(
      error,
      strings,
      serverType: activeServer?.serverType,
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              friendly,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
          TextButton(onPressed: notifier.refresh, child: Text(strings.refresh)),
          IconButton(
            tooltip: strings.cancel,
            visualDensity: VisualDensity.compact,
            onPressed: notifier.dismissError,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: scheme.onErrorContainer,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFileList(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
  ) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 84),
      itemCount: state.entries.length + (state.hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= state.entries.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: state.isLoadingMore
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : TextButton(
                      onPressed: () =>
                          ref.read(browserProvider.notifier).loadMore(),
                      child: Text(strings.isZh ? '加载更多' : 'Load more'),
                    ),
            ),
          );
        }
        final entry = state.entries[index];
        final isSelected = _selectedPaths.contains(entry.path);
        return GestureDetector(
          onLongPress: () => setState(() {
            if (isSelected) {
              _selectedPaths.remove(entry.path);
            } else {
              _selectedPaths.add(entry.path);
            }
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: FileListTile(
              entry: entry,
              strings: strings,
              selected: isSelected,
              onTap: () {
                if (_selectedPaths.isNotEmpty) {
                  setState(() {
                    if (isSelected) {
                      _selectedPaths.remove(entry.path);
                    } else {
                      _selectedPaths.add(entry.path);
                    }
                  });
                } else {
                  _openEntry(context, entry);
                }
              },
              trailing: Builder(
                builder: (btnCtx) => IconButton(
                  icon: const Icon(Icons.more_vert_rounded, size: 20),
                  onPressed: () {
                    Offset? anchor;
                    final box = btnCtx.findRenderObject();
                    if (box is RenderBox) {
                      anchor = box.localToGlobal(
                        Offset(box.size.width, box.size.height),
                      );
                    }
                    _openEntrySheet(
                      context,
                      strings,
                      entry,
                      anchorPosition: anchor,
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPosterGrid(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
  ) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (state.hasMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 600) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: GridView.builder(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 0.84,
        ),
        itemCount: state.entries.length + (state.hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= state.entries.length) {
            return Center(
              child: state.isLoadingMore
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : TextButton(
                      onPressed: () =>
                          ref.read(browserProvider.notifier).loadMore(),
                      child: Text(strings.isZh ? '加载更多' : 'Load more'),
                    ),
            );
          }
          final entry = state.entries[index];
          final isSelected = _selectedPaths.contains(entry.path);
          final scheme = Theme.of(context).colorScheme;
          return Material(
            color: isSelected
                ? scheme.primary.withValues(alpha: 0.14)
                : AppTheme.panelSurface(context),
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              onTap: () {
                if (_selectedPaths.isNotEmpty) {
                  setState(() {
                    if (isSelected) {
                      _selectedPaths.remove(entry.path);
                    } else {
                      _selectedPaths.add(entry.path);
                    }
                  });
                } else {
                  _openEntry(context, entry);
                }
              },
              onLongPress: () => setState(() => _selectedPaths.add(entry.path)),
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  border: Border.all(
                    color: isSelected
                        ? scheme.primary
                        : Theme.of(context).colorScheme.outlineVariant
                              .withValues(alpha: 0.4),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                        child: EntryArtwork(entry: entry),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      entry.isDir ? strings.folder : formatFileSize(entry.size),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _openEntrySheet(
    BuildContext context,
    AppStrings strings,
    FileEntry entry, {
    Offset? anchorPosition,
  }) {
    unawaited(
      showMobileEntryActionSheet(
        context: context,
        ref: ref,
        strings: strings,
        entry: entry,
        anchorPosition: anchorPosition,
        onOpen: () => _openEntry(context, entry),
        onMove: () => unawaited(_promptMoveMobile(context, strings, entry)),
        onCopyTo: () =>
            unawaited(_promptMoveMobile(context, strings, entry, isCopy: true)),
        onShare: entry.isDir
            ? null
            : () {
                final sid = ref.read(activeServerIdProvider);
                if (sid == null) return;
                unawaited(
                  showOrbisShareDialog(
                    context: context,
                    ref: ref,
                    serverId: sid,
                    entry: entry,
                  ),
                );
              },
        onRename: () => unawaited(_promptRenameMobile(context, strings, entry)),
        onOpenExternally: () =>
            unawaited(_openExternallyMobile(context, strings, entry)),
        onDownload: () => unawaited(_enqueueDownload(entry)),
      ),
    );
  }

  void _openEntry(BuildContext context, FileEntry entry) {
    if (entry.isDir) {
      unawaited(ref.read(browserProvider.notifier).navigateTo(entry.path));
      return;
    }
    final serverId = ref.read(activeServerIdProvider);
    if (serverId != null) {
      ref
          .read(libraryProvider.notifier)
          .recordVisit(serverId: serverId, entry: entry);
    }
    if (widget.onOpenEntry != null) {
      widget.onOpenEntry!(entry);
      return;
    }
    final encodedPath = Uri.encodeQueryComponent(entry.path);
    final encodedName = Uri.encodeQueryComponent(entry.name);
    switch (entry.fileType) {
      case FileType.video || FileType.audio:
        unawaited(
          context.push('/preview/media?path=$encodedPath&name=$encodedName'),
        );
      case FileType.image:
        unawaited(
          context.push('/preview/image?path=$encodedPath&name=$encodedName'),
        );
      case FileType.pdf:
        unawaited(
          context.push('/preview/pdf?path=$encodedPath&name=$encodedName'),
        );
      case FileType.epub:
        unawaited(
          context.push('/preview/epub?path=$encodedPath&name=$encodedName'),
        );
      case FileType.text:
        unawaited(
          context.push('/preview/text?path=$encodedPath&name=$encodedName'),
        );
      case FileType.archive:
        unawaited(
          context.push(
            '/preview/archive?path=$encodedPath&name=$encodedName&size=${entry.size}',
          ),
        );
      default:
        unawaited(
          context.push(
            '/preview/info?path=$encodedPath&name=$encodedName&size=${entry.size}&type=${entry.fileType.name}',
          ),
        );
    }
  }

  Future<void> _enqueueDownload(FileEntry entry) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final dir = await getApplicationDocumentsDirectory();
    final localPath = '${dir.path}/${entry.name}';
    await ref
        .read(transferListProvider.notifier)
        .enqueueDownload(
          serverId: serverId,
          remotePath: entry.path,
          localPath: localPath,
        );
  }

  Future<void> _promptUploadMobile(BuildContext context) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final currentDir = ref.read(browserProvider).path;
    final outcome = await NativeFileBridge.pickOpenFilePaths(
      title: strings.isZh ? '选择要上传的文件' : 'Select Files to Upload',
    );
    if (outcome.status == NativePickerStatus.cancelled ||
        outcome.paths.isEmpty) {
      return;
    }
    for (final raw in outcome.paths) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final name = trimmed.split(RegExp(r'[/\\]')).last;
      final remotePath = currentDir == '/' ? '/$name' : '$currentDir/$name';
      await ref
          .read(transferListProvider.notifier)
          .enqueueUpload(
            serverId: serverId,
            localPath: trimmed,
            remotePath: remotePath,
          );
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已将 ${outcome.paths.length} 个文件加入上传队列'
              : 'Queued ${outcome.paths.length} file(s) for upload',
        ),
      ),
    );
  }

  Future<void> _promptNewFolder(
    BuildContext context,
    AppStrings strings,
  ) async {
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.isZh ? '文件夹名称' : 'Folder name',
    );
    if (name != null && name.isNotEmpty) {
      await ref.read(browserProvider.notifier).createFolder(name);
    }
  }

  Future<void> _promptRenameMobile(
    BuildContext context,
    AppStrings strings,
    FileEntry entry,
  ) async {
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.isZh ? '新名称' : 'New name',
      initial: entry.name,
    );
    if (nextName != null && nextName.isNotEmpty && nextName != entry.name) {
      await ref.read(browserProvider.notifier).rename(entry, nextName);
    }
  }

  Widget _buildAllFilesPermissionCard(
    BuildContext context,
    AppStrings strings,
    List<LocalRootEntry> roots,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: AppTheme.frostedPanel(
          context,
          borderRadius: AppTheme.radiusXl,
          elevated: true,
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.folder_special_rounded,
                  size: 48,
                  color: scheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  strings.isZh ? '需要本机全盘文件管理权限' : 'All Files Access Required',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  strings.isZh
                      ? '授权后即可直接浏览本机全部存储目录，并与 OpenList / WebDAV 站点自由双向复制、移动和上传。'
                      : 'Grant full local storage access to browse device folders and copy or move files directly with your cloud sites.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: () async {
                    final granted = await ref
                        .read(allFilesPermissionProvider.notifier)
                        .request();
                    if (granted && mounted) {
                      final target = roots.isNotEmpty ? roots.first.path : '/';
                      unawaited(
                        ref.read(browserProvider.notifier).navigateTo(target),
                      );
                    }
                  },
                  icon: const Icon(Icons.verified_user_outlined, size: 18),
                  label: Text(
                    strings.isZh ? '授予全盘文件管理权限' : 'Grant All Files Access',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _promptMoveMobile(
    BuildContext context,
    AppStrings strings,
    FileEntry entry, {
    bool isCopy = false,
  }) async {
    final srcServerId = ref.read(activeServerIdProvider);
    if (srcServerId == null) return;
    final currentPath = ref.read(browserProvider).path;
    final choice = await showOrbisDestinationPickerDialog(
      context: context,
      ref: ref,
      currentServerId: srcServerId,
      currentPath: currentPath,
      isMove: !isCopy,
    );
    if (choice == null) return;
    if (choice.serverId == srcServerId &&
        choice.dirPath == currentPath &&
        !isCopy) {
      return;
    }
    final queued = await ref
        .read(browserProvider.notifier)
        .transferItemsTo(
          srcServerId: srcServerId,
          srcDir: currentPath,
          dstServerId: choice.serverId,
          dstDir: choice.dirPath,
          names: <String>[entry.name],
          isMove: !isCopy,
        );
    if (!context.mounted || queued < 0) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          queued > 0
              ? (strings.isZh
                    ? '已将 $queued 个任务加入传输队列 -> ${choice.serverName}'
                    : 'Queued $queued transfer(s) -> ${choice.serverName}')
              : (strings.isZh
                    ? '已${isCopy ? '复制' : '移动'}到 ${choice.serverName} · ${choice.dirPath}'
                    : '${isCopy ? 'Copied' : 'Moved'} to ${choice.serverName}'),
        ),
      ),
    );
  }

  Future<void> _openExternallyMobile(
    BuildContext context,
    AppStrings strings,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '正在缓存 ${entry.name}（详见传输列表），完成后自动打开…'
                : 'Caching ${entry.name} (see Transfers)…',
          ),
        ),
      );
    }
    try {
      final localPath = await NativeFileBridge.cacheViaTransferQueue(
        ref: ref,
        serverId: serverId,
        entry: entry,
      );
      await NativeFileBridge.openWithNativeApp(localPath);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }
}
