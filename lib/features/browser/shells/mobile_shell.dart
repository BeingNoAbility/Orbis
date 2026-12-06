import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_library_tab.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_servers_view.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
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
  final Set<String> _selectedPaths = <String>{};
  DateTime? _lastBackAttempt;

  @override
  void dispose() {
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
    final activeServer = ref.watch(activeServerProvider);
    final servers = ref.watch(serverListProvider).value ?? const [];
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final runningTransfers = transfers
        .where((t) => t.status == TransferStatus.running)
        .toList(growable: false);
    final clip = ref.watch(remoteClipboardProvider);
    final selected = state.entries
        .where((e) => _selectedPaths.contains(e.path))
        .toList(growable: false);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) => _handleSystemBack(didPop),
      child: Scaffold(
        extendBodyBehindAppBar: false,
        appBar: _buildAppBar(context, strings, state, activeServer, servers),
        floatingActionButton:
            _tabIndex == 0 && activeServer != null && _selectedPaths.isEmpty
            ? Padding(
                padding: EdgeInsets.only(
                  bottom: runningTransfers.isNotEmpty ? 52 : 0,
                ),
                child: DecoratedBox(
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
                  2 => const TransfersPanel(),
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
              if (_selectedPaths.isEmpty &&
                  _tabIndex == 0 &&
                  !_showServersOverview &&
                  clip != null &&
                  clip.serverId == activeServer?.id)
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
      final title = switch (_tabIndex) {
        1 => strings.libraryTitle,
        2 => strings.transfersTitle,
        _ => strings.settingsTitle,
      };
      return AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AppBar(
      titleSpacing: 12,
      title: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () {
          if (servers.isEmpty) {
            ServerFormDialog.show(context);
          } else {
            setState(() => _showServersOverview = !_showServersOverview);
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.22)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                activeServer == null
                    ? Icons.add_circle_outline_rounded
                    : switch (activeServer.serverType) {
                        ServerType.openList => Icons.cloud_outlined,
                        ServerType.webDav => Icons.dns_outlined,
                      },
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  activeServer?.name ??
                      (servers.isEmpty
                          ? strings.addSite
                          : strings.sitesTooltip),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: scheme.primary,
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (activeServer != null) ...[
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
            tooltip: strings.isZh ? '排序方式' : 'Sort',
            onPressed: () => unawaited(
              showMobileSortSheet(
                context: context,
                ref: ref,
                strings: strings,
                state: state,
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
    if (servers.isEmpty) {
      return MobileOnboardingEmptyState(strings: strings);
    }
    if (_showServersOverview) {
      return MobileInlineServersView(
        strings: strings,
        servers: servers,
        activeServer: activeServer,
        onSelectServer: (srv) {
          ref.read(activeServerIdProvider.notifier).select(srv.id);
          unawaited(ref.read(browserProvider.notifier).navigateTo('/'));
          setState(() => _showServersOverview = false);
        },
      );
    }
    if (activeServer == null) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => unawaited(showMobileSitesSheet(context, strings)),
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
    final segments = state.path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 42,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        children: [
          ActionChip(
            visualDensity: VisualDensity.compact,
            avatar: Icon(Icons.home_outlined, size: 15, color: scheme.primary),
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
    );
  }

  Widget _buildErrorBanner(
    BuildContext context,
    AppStrings strings,
    String error,
    BrowserNotifier notifier,
  ) {
    final scheme = Theme.of(context).colorScheme;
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
              error,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
          TextButton(onPressed: notifier.refresh, child: Text(strings.refresh)),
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
              trailing: IconButton(
                icon: const Icon(Icons.more_vert_rounded, size: 20),
                onPressed: () => _openEntrySheet(context, strings, entry),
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
    FileEntry entry,
  ) {
    unawaited(
      showMobileEntryActionSheet(
        context: context,
        ref: ref,
        strings: strings,
        entry: entry,
        onOpen: () => _openEntry(context, entry),
        onMove: () => unawaited(_promptMoveMobile(context, strings, entry)),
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

  Future<void> _promptNewFolder(
    BuildContext context,
    AppStrings strings,
  ) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.newFolder),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: Text(strings.ok),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name != null && name.isNotEmpty) {
      await ref.read(browserProvider.notifier).createFolder(name);
    }
  }

  Future<void> _promptRenameMobile(
    BuildContext context,
    AppStrings strings,
    FileEntry entry,
  ) async {
    final controller = TextEditingController(text: entry.name);
    final nextName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.rename),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: Text(strings.ok),
          ),
        ],
      ),
    );
    controller.dispose();
    if (nextName != null && nextName.isNotEmpty && nextName != entry.name) {
      await ref.read(browserProvider.notifier).rename(entry, nextName);
    }
  }

  Future<void> _promptMoveMobile(
    BuildContext context,
    AppStrings strings,
    FileEntry entry,
  ) async {
    final currentPath = ref.read(browserProvider).path;
    final controller = TextEditingController(text: currentPath);
    final dstDir = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(strings.isZh ? '移动到目标目录' : 'Move to Directory'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: strings.isZh ? '目标路径（如 /Movies）' : 'Target path',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: Text(strings.ok),
          ),
        ],
      ),
    );
    controller.dispose();
    if (dstDir != null && dstDir.isNotEmpty && dstDir != currentPath) {
      await ref
          .read(browserProvider.notifier)
          .moveItems(
            srcDir: currentPath,
            dstDir: dstDir,
            names: <String>[entry.name],
          );
    }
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
