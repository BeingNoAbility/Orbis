import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

/// Touch shell: Fluent layered app bar, long-press batch multi-select (M2),
/// floating Mini Transfer Pill (M1), and bottom navigation.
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
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final activeTransfers = transfers
        .where(
          (t) =>
              t.status == TransferStatus.running ||
              t.status == TransferStatus.pending,
        )
        .toList();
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
      appBar: _tab == 2
          ? null
          : AppBar(
              title: Text(
                selecting
                    ? '${_selectedPaths.length} selected'
                    : _tab == 0
                    ? (state.isAtRoot ? 'Files' : state.path)
                    : 'Transfers',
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
                  PopupMenuButton<String>(
                    tooltip: 'Sites',
                    icon: const Icon(Icons.swap_horiz),
                    onSelected: (value) {
                      if (value == '__add__') {
                        ServerFormDialog.show(context);
                        return;
                      }
                      ref.read(activeServerIdProvider.notifier).select(value);
                      ref.read(browserProvider.notifier).navigateTo('/');
                    },
                    itemBuilder: (context) => <PopupMenuEntry<String>>[
                      for (final server in servers)
                        PopupMenuItem<String>(
                          value: server.id,
                          child: Row(
                            children: [
                              if (server.id == activeId)
                                const Icon(Icons.check, size: 16)
                              else
                                const SizedBox(width: 16),
                              const SizedBox(width: 8),
                              Text(server.name),
                            ],
                          ),
                        ),
                      const PopupMenuDivider(),
                      const PopupMenuItem<String>(
                        value: '__add__',
                        child: Text('Add site'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
      body: AppTheme.micaBackdrop(
        context,
        child: Stack(
          children: [
            switch (_tab) {
              0 => Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                child: AppTheme.frostedPanel(
                  context,
                  elevated: true,
                  child: _fileList(context, state),
                ),
              ),
              1 => Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                child: AppTheme.frostedPanel(
                  context,
                  elevated: true,
                  child: const _MobileTransfers(),
                ),
              ),
              _ => const SettingsPage(),
            },
            if (_tab == 0 && activeTransfers.isNotEmpty)
              Positioned(
                left: 18,
                right: 18,
                bottom: 16,
                child: _MiniTransferPill(
                  tasks: activeTransfers,
                  onTap: () => setState(() => _tab = 1),
                ),
              ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder),
            label: 'Files',
          ),
          NavigationDestination(
            icon: Icon(Icons.download_outlined),
            selectedIcon: Icon(Icons.download),
            label: 'Transfers',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }

  Widget _fileList(BuildContext context, BrowserState state) {
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.entries.isEmpty) {
      return const Center(child: Text('This folder is empty'));
    }
    return RefreshIndicator(
      onRefresh: () => ref.read(browserProvider.notifier).refresh(),
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 72),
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
                        child: const Text('Load more'),
                      ),
              ),
            );
          }
          final entry = state.entries[index];
          final selected = _selectedPaths.contains(entry.path);
          return GestureDetector(
            onLongPress: () {
              setState(() {
                if (!_selectedPaths.add(entry.path)) {
                  _selectedPaths.remove(entry.path);
                }
              });
            },
            child: FileListTile(
              entry: entry,
              selected: selected,
              trailing: selected
                  ? Icon(
                      Icons.check_circle,
                      size: 18,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : const Icon(Icons.chevron_right, size: 18),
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
                  ref.read(browserProvider.notifier).enterDirectory(entry);
                } else {
                  _showActions(context, entry);
                }
              },
            ),
          );
        },
      ),
    );
  }

  void _showActions(BuildContext context, FileEntry entry) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(iconForFileType(entry.fileType)),
              title: Text(entry.name),
              subtitle: Text(
                '${formatFileSize(entry.size)}  ·  ${formatModifiedAt(entry.modifiedAt)}',
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: const Text('Preview'),
              onTap: () {
                Navigator.of(context).pop();
                widget.onOpenEntry(entry);
              },
            ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('Download'),
              onTap: () {
                Navigator.of(context).pop();
                _enqueue(context, entry);
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('Rename'),
              onTap: () {
                Navigator.of(context).pop();
                _promptRename(context, entry);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete'),
              onTap: () {
                Navigator.of(context).pop();
                ref.read(browserProvider.notifier).delete(<FileEntry>[entry]);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _enqueue(BuildContext context, FileEntry entry) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    await ref
        .read(transferListProvider.notifier)
        .enqueueDownload(
          serverId: serverId,
          remotePath: entry.path,
          localPath: '/tmp/orbis/${entry.name}',
        );
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Queued download: ${entry.name}')));
  }

  Future<void> _promptRename(BuildContext context, FileEntry entry) async {
    final controller = TextEditingController(text: entry.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'New name'),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    await ref.read(browserProvider.notifier).rename(entry, name);
  }

  Future<void> _promptSearch(BuildContext context) async {
    final controller = TextEditingController();
    final keyword = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Search'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Keyword'),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Search'),
          ),
        ],
      ),
    );
    if (keyword == null || keyword.trim().isEmpty) return;
    await ref.read(browserProvider.notifier).search(keyword);
  }
}

class _MiniTransferPill extends StatelessWidget {
  const _MiniTransferPill({required this.tasks, required this.onTap});

  final List<TransferTask> tasks;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = tasks.first;
    final pct = primary.totalBytes > 0
        ? ((primary.transferredBytes / primary.totalBytes) * 100)
              .clamp(0, 100)
              .toStringAsFixed(0)
        : '0';
    return AppTheme.frostedPanel(
      context,
      borderRadius: 24,
      elevated: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusXl),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusXl),
              border: Border.all(
                color: AppTheme.accent.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  primary.direction == TransferDirection.download
                      ? Icons.downloading
                      : Icons.cloud_upload_outlined,
                  size: 18,
                  color: AppTheme.accent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tasks.length == 1
                        ? primary.fileName
                        : '${primary.fileName} (+${tasks.length - 1} more)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$pct%',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: AppTheme.accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileTransfers extends ConsumerWidget {
  const _MobileTransfers();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return const TransfersPanel();
  }
}

/// Re-exported so the shell can push the settings route from the nav bar.
void openSettings(BuildContext context) => context.go('/settings');
