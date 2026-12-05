import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

/// 2B Modern Frosted Mobile Shell:
/// - 4-tab frosted bottom NavigationBar (`Files`, `Library`, `Transfers`, `Settings`)
/// - `Files`: Mica ambient backdrop, interactive breadcrumb strip, List / 2-column
///   local-cover Poster Grid toggle, long-press multi-select (M2), and star-to-favorites.
/// - `Library`: Privacy-respecting Recent History carousel + Favorites 2-column grid.
/// - Floating Mini Transfer Pill (M1) whenever transfers are active.
class MobileShell extends ConsumerStatefulWidget {
  /// Creates the shell.
  const MobileShell({required this.onOpenEntry, super.key});

  /// Opens a file entry (routed to the matching preview page).
  final void Function(FileEntry entry) onOpenEntry;

  @override
  ConsumerState<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends ConsumerState<MobileShell> {
  int _tab = 0;
  bool _gridMode = false;
  final Set<String> _selectedPaths = <String>{};
  String _lastPath = '/';

  void _syncSelection(BrowserState state) {
    if (state.path != _lastPath) {
      _lastPath = state.path;
      _selectedPaths.clear();
      return;
    }
    final valid = state.entries.map((e) => e.path).toSet();
    _selectedPaths.removeWhere((p) => !valid.contains(p));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(browserProvider);
    _syncSelection(state);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeId = ref.watch(activeServerIdProvider);
    final activeServer = servers.where((s) => s.id == activeId).firstOrNull;
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final activeTransfers = transfers
        .where(
          (t) =>
              t.status == TransferStatus.running ||
              t.status == TransferStatus.pending,
        )
        .toList();
    final strings = ref.watch(appStringsProvider);
    final selecting = _tab == 0 && _selectedPaths.isNotEmpty;

    ref.listen<String?>(browserProvider.select((value) => value.errorMessage), (
      previous,
      next,
    ) async {
      if (next == null || next == previous) return;
      if (next.contains('[PASSWORD_REQUIRED]')) {
        final password = await FolderPasswordDialog.show(
          context,
          path: ref.read(browserProvider).path,
        );
        if (password != null) {
          await ref
              .read(browserProvider.notifier)
              .submitFolderPassword(password);
        }
      } else {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(next)));
      }
    });

    return Scaffold(
      extendBodyBehindAppBar: _tab != 3,
      appBar: _tab == 3
          ? null
          : AppBar(
              title: Text(
                selecting
                    ? '${_selectedPaths.length} selected'
                    : switch (_tab) {
                        0 =>
                          state.isAtRoot
                              ? (activeServer?.name ?? 'Files')
                              : state.path.split('/').last,
                        1 => strings.libraryTitle,
                        _ => strings.transfersTitle,
                      },
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              leading: selecting
                  ? IconButton(
                      tooltip: 'Clear selection',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(_selectedPaths.clear),
                    )
                  : (_tab == 0 && !state.isAtRoot
                        ? IconButton(
                            icon: const Icon(Icons.arrow_back),
                            onPressed: ref.read(browserProvider.notifier).goUp,
                          )
                        : null),
              actions: [
                if (selecting) ...[
                  IconButton(
                    tooltip: 'Star selected',
                    icon: const Icon(Icons.star_outline_rounded),
                    onPressed: () {
                      final sid = activeId;
                      if (sid == null) return;
                      for (final e in state.entries.where(
                        (e) => _selectedPaths.contains(e.path),
                      )) {
                        ref
                            .read(libraryProvider.notifier)
                            .toggleFavorite(serverId: sid, entry: e);
                      }
                      setState(_selectedPaths.clear);
                    },
                  ),
                  IconButton(
                    tooltip: 'Delete selected',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      final picked = state.entries
                          .where((e) => _selectedPaths.contains(e.path))
                          .toList();
                      await ref.read(browserProvider.notifier).delete(picked);
                      if (mounted) setState(_selectedPaths.clear);
                    },
                  ),
                ] else if (_tab == 0) ...[
                  IconButton(
                    tooltip: _gridMode ? 'List view' : 'Poster grid',
                    icon: Icon(
                      _gridMode
                          ? Icons.view_list_outlined
                          : Icons.grid_view_outlined,
                    ),
                    onPressed: () => setState(() => _gridMode = !_gridMode),
                  ),
                  IconButton(
                    icon: const Icon(Icons.search),
                    onPressed: () => _promptSearch(context),
                  ),
                  PopupMenuButton<SortField>(
                    tooltip: 'Sort',
                    icon: const Icon(Icons.sort),
                    onSelected: ref.read(browserProvider.notifier).sortBy,
                    itemBuilder: (_) => const <PopupMenuEntry<SortField>>[
                      PopupMenuItem<SortField>(
                        value: SortField.name,
                        child: Text('Name (Natural)'),
                      ),
                      PopupMenuItem<SortField>(
                        value: SortField.size,
                        child: Text('Size'),
                      ),
                      PopupMenuItem<SortField>(
                        value: SortField.modifiedAt,
                        child: Text('Modified'),
                      ),
                    ],
                  ),
                  IconButton(
                    tooltip: strings.sitesTooltip,
                    icon: const Icon(Icons.swap_horiz),
                    onPressed: () =>
                        _showSitesSheet(context, servers, activeId),
                  ),
                ],
              ],
            ),
      body: _tab == 3
          ? const SettingsPage()
          : AppTheme.micaBackdrop(
              context,
              child: SafeArea(
                child: Stack(
                  children: [
                    switch (_tab) {
                      0 => _buildFilesTab(context, state, activeId),
                      1 => _buildLibraryTab(context, activeId),
                      _ => Padding(
                        padding: const EdgeInsets.all(AppTheme.gutter),
                        child: AppTheme.frostedPanel(
                          context,
                          borderRadius: AppTheme.radiusLg,
                          child: const TransfersPanel(),
                        ),
                      ),
                    },
                    if (_tab != 2 && activeTransfers.isNotEmpty)
                      Positioned(
                        left: 14,
                        right: (_tab == 0 && !selecting) ? 84 : 14,
                        bottom: 16,
                        child: _MiniTransferPill(
                          task: activeTransfers.first,
                          activeCount: activeTransfers.length,
                          onTap: () => setState(() => _tab = 2),
                        ),
                      ),
                  ],
                ),
              ),
            ),
      floatingActionButton: _tab == 0 && !selecting
          ? FloatingActionButton(
              onPressed: () => _showCreateMenu(context),
              child: const Icon(Icons.add),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() {
          _tab = index;
          if (index != 0) _selectedPaths.clear();
        }),
        destinations: <NavigationDestination>[
          const NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder_rounded),
            label: 'Files',
          ),
          NavigationDestination(
            icon: const Icon(Icons.bookmarks_outlined),
            selectedIcon: const Icon(Icons.bookmarks_rounded),
            label: strings.libraryTitle,
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: activeTransfers.isNotEmpty,
              label: Text('${activeTransfers.length}'),
              child: const Icon(Icons.swap_vert_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: activeTransfers.isNotEmpty,
              label: Text('${activeTransfers.length}'),
              child: const Icon(Icons.swap_vert_rounded),
            ),
            label: 'Transfers',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: 'Settings',
          ),
        ],
      ),
    );
  }

  Widget _buildFilesTab(
    BuildContext context,
    BrowserState state,
    String? activeId,
  ) {
    final notifier = ref.read(browserProvider.notifier);
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        _MobileBreadcrumbStrip(
          path: state.path,
          onNavigate: notifier.navigateTo,
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTheme.gutter,
              0,
              AppTheme.gutter,
              AppTheme.gutter,
            ),
            child: AppTheme.frostedPanel(
              context,
              borderRadius: AppTheme.radiusLg,
              child: RefreshIndicator(
                onRefresh: notifier.refresh,
                child: state.entries.isEmpty
                    ? ListView(
                        children: const [
                          SizedBox(height: 120),
                          Center(child: Text('This folder is empty')),
                        ],
                      )
                    : _gridMode
                    ? _buildMobileGrid(context, state, activeId)
                    : _buildMobileList(context, state, activeId),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileList(
    BuildContext context,
    BrowserState state,
    String? activeId,
  ) {
    final notifier = ref.read(browserProvider.notifier);
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: state.entries.length,
      itemBuilder: (context, index) {
        final entry = state.entries[index];
        final isSelected = _selectedPaths.contains(entry.path);
        return GestureDetector(
          onLongPress: () => setState(() {
            if (!_selectedPaths.add(entry.path)) {
              _selectedPaths.remove(entry.path);
            }
          }),
          child: FileListTile(
            entry: entry,
            selected: isSelected,
            onTap: () {
              if (_selectedPaths.isNotEmpty) {
                setState(() {
                  if (!_selectedPaths.add(entry.path)) {
                    _selectedPaths.remove(entry.path);
                  }
                });
                return;
              }
              if (entry.isDir) {
                notifier.enterDirectory(entry);
              } else {
                widget.onOpenEntry(entry);
              }
            },
            onAction: (action) =>
                _handleAction(context, entry, action, activeId),
          ),
        );
      },
    );
  }

  Widget _buildMobileGrid(
    BuildContext context,
    BrowserState state,
    String? activeId,
  ) {
    final notifier = ref.read(browserProvider.notifier);
    final library = ref.watch(libraryProvider);
    final theme = Theme.of(context);
    return GridView.builder(
      padding: const EdgeInsets.all(10),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 0.86,
      ),
      itemCount: state.entries.length,
      itemBuilder: (context, index) {
        final entry = state.entries[index];
        final isSelected = _selectedPaths.contains(entry.path);
        final isFav = library.isFavorite(activeId, entry.path);
        return RepaintBoundary(
          child: Material(
            color: isSelected
                ? theme.colorScheme.primary.withValues(alpha: 0.16)
                : AppTheme.panelSurface(context),
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              onTap: () {
                if (entry.isDir) {
                  notifier.enterDirectory(entry);
                } else {
                  widget.onOpenEntry(entry);
                }
              },
              onLongPress: () => setState(() {
                if (!_selectedPaths.add(entry.path)) {
                  _selectedPaths.remove(entry.path);
                }
              }),
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                  border: Border.all(
                    color: isSelected
                        ? theme.colorScheme.primary
                        : AppTheme.hairline(context),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          EntryArtwork(
                            entry: entry,
                            borderRadius: AppTheme.radiusMd,
                            iconSize: 38,
                          ),
                          Positioned(
                            top: 4,
                            right: 4,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusSm,
                              ),
                              onTap: activeId == null
                                  ? null
                                  : () => ref
                                        .read(libraryProvider.notifier)
                                        .toggleFavorite(
                                          serverId: activeId,
                                          entry: entry,
                                        ),
                              child: Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.42),
                                  borderRadius: BorderRadius.circular(
                                    AppTheme.radiusSm,
                                  ),
                                ),
                                child: Icon(
                                  isFav
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  size: 16,
                                  color: isFav
                                      ? Colors.amberAccent
                                      : Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      entry.isDir ? 'Folder' : formatFileSize(entry.size),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLibraryTab(BuildContext context, String? activeId) {
    final library = ref.watch(libraryProvider);
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final favs = library.favoritesFor(activeId);
    final history = library.historyFor(activeId);

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 84),
      children: [
        // Section 1: Recent History (toggleable for privacy)
        Row(
          children: [
            Expanded(
              child: Text(
                strings.recentHistoryTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (library.historyEnabled && history.isNotEmpty)
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () =>
                    ref.read(libraryProvider.notifier).clearHistory(),
                child: Text(strings.clearHistoryTitle),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (!library.historyEnabled)
          AppTheme.frostedPanel(
            context,
            borderRadius: AppTheme.radiusLg,
            child: ListTile(
              leading: const Icon(Icons.visibility_off_outlined),
              title: Text(strings.historyPausedLabel),
            ),
          )
        else if (history.isEmpty)
          AppTheme.frostedPanel(
            context,
            borderRadius: AppTheme.radiusLg,
            child: const ListTile(
              leading: Icon(Icons.history_rounded),
              title: Text('No recent files yet'),
              subtitle: Text('Files and videos you open will appear here.'),
            ),
          )
        else
          SizedBox(
            height: 152,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: history.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = history[index];
                final entry = item.toFileEntry();
                return SizedBox(
                  width: 132,
                  child: AppTheme.frostedPanel(
                    context,
                    borderRadius: AppTheme.radiusLg,
                    child: InkWell(
                      onTap: () => widget.onOpenEntry(entry),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: EntryArtwork(
                                entry: entry,
                                borderRadius: AppTheme.radiusMd,
                                iconSize: 32,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

        const SizedBox(height: 18),

        // Section 2: Favorites
        Text(
          strings.favoritesTitle,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        if (favs.isEmpty)
          AppTheme.frostedPanel(
            context,
            borderRadius: AppTheme.radiusLg,
            child: const ListTile(
              leading: Icon(Icons.star_outline_rounded),
              title: Text('No favorites pinned yet'),
              subtitle: Text(
                'Star folders or files from Files view for 1-tap access.',
              ),
            ),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.05,
            ),
            itemCount: favs.length,
            itemBuilder: (context, index) {
              final fav = favs[index];
              final entry = fav.toFileEntry();
              return AppTheme.frostedPanel(
                context,
                borderRadius: AppTheme.radiusLg,
                child: InkWell(
                  onTap: () {
                    if (fav.isDir) {
                      ref.read(browserProvider.notifier).navigateTo(fav.path);
                      setState(() => _tab = 0);
                    } else {
                      widget.onOpenEntry(entry);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: EntryArtwork(
                            entry: entry,
                            borderRadius: AppTheme.radiusMd,
                            iconSize: 34,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                fav.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            InkWell(
                              onTap: () => ref
                                  .read(libraryProvider.notifier)
                                  .toggleFavorite(
                                    serverId: fav.serverId,
                                    entry: entry,
                                  ),
                              child: const Icon(
                                Icons.star_rounded,
                                size: 18,
                                color: Colors.amber,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Future<void> _handleAction(
    BuildContext context,
    FileEntry entry,
    String action,
    String? activeId,
  ) async {
    switch (action) {
      case 'preview':
        widget.onOpenEntry(entry);
      case 'favorite':
        if (activeId != null) {
          ref
              .read(libraryProvider.notifier)
              .toggleFavorite(serverId: activeId, entry: entry);
        }
      case 'download':
        final serverId = ref.read(activeServerIdProvider);
        if (serverId == null) return;
        await ref
            .read(transferListProvider.notifier)
            .enqueueDownload(
              serverId: serverId,
              remotePath: entry.path,
              localPath: '/tmp/orbis/${entry.name}',
            );
      case 'rename':
        final name = await _promptSingleLine(
          context,
          title: 'Rename',
          initial: entry.name,
        );
        if (name != null && name.isNotEmpty) {
          await ref.read(browserProvider.notifier).rename(entry, name);
        }
      case 'delete':
        await ref.read(browserProvider.notifier).delete(<FileEntry>[entry]);
    }
  }

  Future<void> _showSitesSheet(
    BuildContext context,
    List<ServerConfig> servers,
    String? activeId,
  ) async {
    final strings = ref.read(appStringsProvider);
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
          children: [
            for (final server in servers)
              ListTile(
                leading: Icon(
                  server.id == activeId
                      ? Icons.check_circle_rounded
                      : Icons.dns_outlined,
                ),
                title: Text(server.name),
                subtitle: Text(server.baseUrl),
                onTap: () {
                  ref.read(activeServerIdProvider.notifier).select(server.id);
                  ref.read(browserProvider.notifier).navigateTo('/');
                  Navigator.of(sheetCtx).pop();
                },
                onLongPress: () {
                  Navigator.of(sheetCtx).pop();
                  ServerFormDialog.show(context, existing: server);
                },
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: strings.editSite,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        ServerFormDialog.show(context, existing: server);
                      },
                    ),
                    IconButton(
                      tooltip: strings.deleteSite,
                      icon: const Icon(Icons.delete_outline, size: 18),
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        ref.read(serverListProvider.notifier).remove(server.id);
                      },
                    ),
                  ],
                ),
              ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.add),
              title: Text(strings.addSite),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                ServerFormDialog.show(context);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _promptSearch(BuildContext context) async {
    final keyword = await _promptSingleLine(
      context,
      title: 'Search this folder',
    );
    if (keyword == null) return;
    await ref.read(browserProvider.notifier).search(keyword);
  }

  Future<void> _showCreateMenu(BuildContext context) async {
    final name = await _promptSingleLine(context, title: 'New folder');
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).createFolder(name);
  }

  Future<String?> _promptSingleLine(
    BuildContext context, {
    required String title,
    String initial = '',
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

class _MobileBreadcrumbStrip extends StatelessWidget {
  const _MobileBreadcrumbStrip({required this.path, required this.onNavigate});

  final String path;
  final ValueChanged<String> onNavigate;

  @override
  Widget build(BuildContext context) {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final theme = Theme.of(context);
    return SizedBox(
      height: 38,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        children: [
          _CrumbChip(
            label: 'Root',
            active: segments.isEmpty,
            onTap: () => onNavigate('/'),
          ),
          for (var i = 0; i < segments.length; i++) ...[
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            _CrumbChip(
              label: segments[i],
              active: i == segments.length - 1,
              onTap: () =>
                  onNavigate('/${segments.sublist(0, i + 1).join('/')}'),
            ),
          ],
        ],
      ),
    );
  }
}

class _CrumbChip extends StatelessWidget {
  const _CrumbChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: active
          ? theme.colorScheme.primary.withValues(alpha: 0.16)
          : AppTheme.panelSurface(context),
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Center(
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: active
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurface,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// M1: Floating Mini Transfer Pill shown above MobileShell's NavigationBar
/// whenever at least one transfer is running or queued.
class _MiniTransferPill extends StatelessWidget {
  const _MiniTransferPill({
    required this.task,
    required this.activeCount,
    required this.onTap,
  });

  final TransferTask task;
  final int activeCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pct = task.totalBytes > 0
        ? (task.transferredBytes / task.totalBytes).clamp(0.0, 1.0)
        : 0.0;

    return AppTheme.frostedPanel(
      context,
      elevated: true,
      borderRadius: AppTheme.radiusXl,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  value: pct > 0 ? pct : null,
                  strokeWidth: 2.5,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  task.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${(pct * 100).round()}%${activeCount > 1 ? ' · +${activeCount - 1}' : ''}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
