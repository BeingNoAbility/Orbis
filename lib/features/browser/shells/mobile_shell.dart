import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_library_tab.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_servers_view.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/transfers/offline_download_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;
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
          content: Text(strings.l10n.pressBackAgainToExit),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(browserProvider.select((s) => s.requiresPassword), (
      prev,
      next,
    ) {
      if (next && prev != true) {
        final targetPath = ref.read(browserProvider).path;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(
              BrowserEntryActions.promptFolderPassword(
                context,
                ref,
                path: targetPath,
              ),
            );
          }
        });
      }
    });
    final strings = ref.watch(appStringsProvider);
    final state = ref.watch(browserProvider);
    final activeServerId = ref.watch(activeServerIdProvider);
    final isLocal = activeServerId == kLocalServerId;
    final activeServer = ref.watch(activeServerProvider);
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final offlineTools = ref.watch(activeOfflineToolsProvider);
    final servers = ref.watch(serverListProvider).value ?? const [];
    final runningTransferCount = ref.watch(runningTransferCountProvider);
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
                !showPasteBar &&
                (perms.canWrite ||
                    (perms.canOfflineDl && offlineTools.isNotEmpty))
            ? Padding(
                padding: EdgeInsets.only(
                  bottom: runningTransferCount > 0 ? 56 : 0,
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
                    tooltip: strings.l10n.createOrUpload,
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
                  onDownloadSelected: _downloadEntries,
                  onClearSelection: () {
                    if (mounted) setState(_selectedPaths.clear);
                  },
                ),
              if (showPasteBar && clip != null)
                MobileRemotePasteBar(strings: strings, clip: clip),
              if (_tabIndex == 0 &&
                  runningTransferCount > 0 &&
                  _selectedPaths.isEmpty)
                Consumer(
                  builder: (context, pillRef, _) {
                    final running =
                        (pillRef.watch(transferListProvider).value ??
                                const <TransferTask>[])
                            .where((t) => t.status == TransferStatus.running)
                            .toList(growable: false);
                    if (running.isEmpty) return const SizedBox.shrink();
                    return MobileMiniTransferPill(
                      tasks: running,
                      onTap: () => setState(() => _tabIndex = 2),
                    );
                  },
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
              label: strings.l10n.l10nLibrary,
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: runningTransferCount > 0,
                label: Text('$runningTransferCount'),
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
          strings.l10n.selected(_selectedPaths.length),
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
          tooltip: strings.back,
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
            tooltip: strings.l10n.clearSearch,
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
                ? (strings.l10n.pauseHistory)
                : (strings.l10n.resumeHistory),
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
              tooltip: strings.l10n.clearHistoryTitle,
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
        tabActions = <Widget>[
          if (activeTab == 1 &&
              isOpenList &&
              offlineTools.isNotEmpty &&
              perms.canOfflineDl)
            IconButton(
              tooltip: strings.l10n.addCloudOfflineDownload,
              onPressed: () => showOfflineDownloadDialog(
                context: context,
                ref: ref,
                targetPath: state.path,
              ),
              icon: const Icon(Icons.add_link_rounded, size: 21),
            ),
          IconButton(
            tooltip: strings.l10n.clearFinishedTasks,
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
          strings.l10n.sitesLocalStorage,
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
            tooltip: ref.watch(browserGridViewProvider)
                ? strings.switchToList
                : strings.switchToGrid,
            onPressed: () =>
                ref.read(browserGridViewProvider.notifier).toggle(),
            icon: Icon(
              ref.watch(browserGridViewProvider)
                  ? Icons.view_list_rounded
                  : Icons.grid_view_rounded,
            ),
          ),
          IconButton(
            key: _sortBtnKey,
            tooltip: strings.l10n.sort,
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
          BrowserErrorBanner(
            rawError: state.errorMessage!,
            requiresPassword: state.requiresPassword,
            currentPath: state.path,
            rounded: true,
          ),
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
                      : ref.watch(browserGridViewProvider)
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
                    ? (strings.l10n.removeFolderFromFavorites)
                    : (strings.l10n.addFolderToFavorites),
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  isCurrentDirFav
                      ? Icons.star_rounded
                      : Icons.star_border_rounded,
                  size: 20,
                  color: isCurrentDirFav
                      ? (Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFFFBBF24)
                            : const Color(0xFFB45309))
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

  Widget _buildFileList(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
  ) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (state.hasMore &&
            !state.isLoadingMore &&
            notification.metrics.extentAfter < 500) {
          unawaited(ref.read(browserProvider.notifier).loadMore());
        }
        return false;
      },
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 84),
        prototypeItem: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: FileListTile(
            entry: const FileEntry(
              name: 'Sample',
              path: '/Sample',
              isDir: false,
              size: 1024,
              modifiedAt: 0,
              fileType: FileType.other,
            ),
            strings: strings,
            trailing: const SizedBox(width: 48, height: 48),
          ),
        ),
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
                        child: Text(strings.l10n.loadMore),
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
                    tooltip: strings.l10n.more,
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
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
      ),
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
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Adaptive column count across portrait phones (2), landscape phones (4),
          // and tablets (3-5), with 2:3-friendly poster card aspect ratio (0.72).
          final cols = ((constraints.maxWidth - 24 + 10) / (172 + 10))
              .floor()
              .clamp(2, 5);
          return GridView.builder(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.72,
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
                          child: Text(strings.l10n.loadMore),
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
                  onLongPress: () =>
                      setState(() => _selectedPaths.add(entry.path)),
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
                            borderRadius: BorderRadius.circular(
                              AppTheme.radiusSm,
                            ),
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
                          entry.isDir
                              ? strings.folder
                              : formatFileSize(entry.size),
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
    BrowserEntryActions.openEntry(
      context,
      ref,
      entry,
      onOpenEntry: widget.onOpenEntry,
    );
  }

  Future<String> _resolveMobileDownloadDir() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return Directory.systemTemp.path;
    }
    if (Platform.isAndroid) {
      final hasAllFiles = ref.read(allFilesPermissionProvider).value ?? false;
      if (hasAllFiles) {
        try {
          final publicDir = Directory('/storage/emulated/0/Download/Orbis');
          if (!await publicDir.exists()) {
            await publicDir.create(recursive: true);
          }
          return publicDir.path;
        } catch (_) {
          // Fall back to app external storage if public Download is unavailable.
        }
      }
      try {
        final ext = await getExternalStorageDirectory();
        if (ext != null) {
          final dl = Directory(p.join(ext.path, 'Downloads'));
          if (!await dl.exists()) {
            await dl.create(recursive: true);
          }
          return dl.path;
        }
      } catch (_) {}
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      return docs.path;
    } catch (_) {
      return Directory.systemTemp.path;
    }
  }

  Future<void> _enqueueDownload(FileEntry entry) =>
      _downloadEntries(<FileEntry>[entry]);

  Future<void> _downloadEntries(List<FileEntry> entries) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null || serverId == kLocalServerId || entries.isEmpty) {
      return;
    }
    final strings = ref.read(appStringsProvider);
    final downloadDir = await _resolveMobileDownloadDir();

    final dirs = entries.where((e) => e.isDir).toList(growable: false);
    final files = entries.where((e) => !e.isDir).toList(growable: false);
    var queuedCount = 0;

    for (final file in files) {
      final localPath = p.join(downloadDir, file.name);
      await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: serverId,
            remotePath: file.path,
            localPath: localPath,
          );
      queuedCount += 1;
    }

    if (dirs.isNotEmpty) {
      // Group folders by real POSIX parent directory so search-mode multi-select
      // resolves each folder cleanly and preserves nested directory trees via Rust.
      final grouped = <String, List<String>>{};
      for (final dir in dirs) {
        final parent = p.posix.dirname(dir.path);
        final normParent = (parent.isEmpty || parent == '.') ? '/' : parent;
        grouped.putIfAbsent(normParent, () => <String>[]).add(dir.name);
      }
      for (final entry in grouped.entries) {
        final queued = await ref
            .read(browserProvider.notifier)
            .transferItemsTo(
              srcServerId: serverId,
              srcDir: entry.key,
              dstServerId: kLocalServerId,
              dstDir: downloadDir,
              names: entry.value,
              isMove: false,
            );
        if (queued > 0) {
          queuedCount += queued;
        }
      }
    }

    if (!mounted) return;
    final displayDir = downloadDir.startsWith('/storage/emulated/0/')
        ? downloadDir.substring('/storage/emulated/0/'.length)
        : downloadDir;
    final message = queuedCount > 0
        ? (entries.length == 1 && files.length == 1
              ? strings.l10n.queuedDownload(files.first.name, displayDir)
              : '${strings.l10n.queuedFileSForDownload(queuedCount)} → $displayDir')
        : strings.emptyFolder;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _promptUploadMobile(BuildContext context) =>
      BrowserEntryActions.promptUpload(
        context,
        ref,
        currentDir: ref.read(browserProvider).path,
      );

  Future<void> _promptNewFolder(BuildContext context, AppStrings strings) =>
      BrowserEntryActions.promptNewFolder(context, ref);

  Future<void> _promptRenameMobile(
    BuildContext context,
    AppStrings strings,
    FileEntry entry,
  ) => BrowserEntryActions.promptRename(context, ref, entry);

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
                  strings.l10n.allFilesAccessRequired,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  strings.l10n.grantFullLocalStorageAccess,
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
                  label: Text(strings.l10n.grantAllFilesAccess),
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
  }) => BrowserEntryActions.promptMoveOrCopy(
    context,
    ref,
    targets: <FileEntry>[entry],
    isCopy: isCopy,
  );

  Future<void> _openExternallyMobile(
    BuildContext context,
    AppStrings strings,
    FileEntry entry,
  ) => BrowserEntryActions.openExternally(context, ref, entry);
}
