import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

/// Wide-window shell: fixed site sidebar, sortable table, transfer drawer.
class DesktopShell extends ConsumerStatefulWidget {
  /// Creates the shell.
  const DesktopShell({required this.onOpenEntry, super.key});

  /// Opens a file entry (routed to the matching preview page).
  final void Function(FileEntry entry) onOpenEntry;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final drawerOpen = ref.watch(transferDrawerProvider);
    return Scaffold(
      body: Row(
        children: [
          SizedBox(
            width: 236,
            child: _SiteSidebar(onOpenEntry: widget.onOpenEntry),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              children: [
                _toolbar(context),
                const Divider(height: 1),
                Expanded(child: _content(context)),
              ],
            ),
          ),
          if (drawerOpen) ...[
            const VerticalDivider(width: 1),
            SizedBox(
              width: 300,
              child: ColoredBox(
                color: theme.colorScheme.surfaceContainerLowest,
                child: const TransfersPanel(compact: true),
              ),
            ),
          ],
        ],
      ),
      // TODO(STAGE2-ARCHITECT): Add box selection, Ctrl/Shift multi-select, keyboard shortcuts, context menu, and OS drag-and-drop upload.
    );
  }

  Widget _toolbar(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final theme = Theme.of(context);
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      color: theme.colorScheme.surfaceContainerLowest,
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back to parent',
            visualDensity: VisualDensity.compact,
            onPressed: state.isAtRoot ? null : notifier.goUp,
            icon: const Icon(Icons.arrow_upward, size: 18),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: BreadcrumbBar(
              path: state.path,
              onNavigate: notifier.navigateTo,
              onRefresh: notifier.refresh,
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 220,
            height: 34,
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                hintText: 'Search this folder',
                prefixIcon: const Icon(Icons.search, size: 16),
                contentPadding: const EdgeInsets.symmetric(vertical: 4),
                suffixIcon: state.isSearching
                    ? IconButton(
                        iconSize: 16,
                        onPressed: () {
                          _search.clear();
                          notifier.clearSearch();
                        },
                        icon: const Icon(Icons.close),
                      )
                    : null,
              ),
              onSubmitted: notifier.search,
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'New folder',
            visualDensity: VisualDensity.compact,
            onPressed: () => _promptNewFolder(context, ref),
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
          ),
          IconButton(
            tooltip: 'Transfers',
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(transferDrawerProvider.notifier).toggle(),
            icon: Icon(
              drawerOpenIcon(ref.watch(transferDrawerProvider)),
              size: 18,
            ),
          ),
        ],
      ),
    );
  }

  static IconData drawerOpenIcon(bool open) =>
      open ? Icons.download_done : Icons.download_outlined;

  Widget _content(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        _SortHeader(
          field: state.sortField,
          ascending: state.ascending,
          onSort: notifier.sortBy,
        ),
        const Divider(height: 1),
        Expanded(
          child: state.entries.isEmpty
              ? const Center(child: Text('This folder is empty'))
              : ListView.builder(
                  itemCount: state.entries.length,
                  itemBuilder: (context, index) {
                    final entry = state.entries[index];
                    return FileListTile(
                      entry: entry,
                      onTap: () => _open(entry),
                      onAction: (action) =>
                          _handleAction(context, ref, entry, action),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _open(FileEntry entry) {
    if (entry.isDir) {
      ref.read(browserProvider.notifier).enterDirectory(entry);
    } else {
      widget.onOpenEntry(entry);
    }
  }

  Future<void> _handleAction(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
    String action,
  ) async {
    switch (action) {
      case 'preview':
        widget.onOpenEntry(entry);
      case 'download':
        await _enqueueDownload(context, ref, entry);
      case 'rename':
        await _promptRename(context, ref, entry);
      case 'delete':
        await ref.read(browserProvider.notifier).delete(<FileEntry>[entry]);
    }
  }

  Future<void> _enqueueDownload(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final target = '/tmp/orbis/${entry.name}';
    await ref
        .read(transferListProvider.notifier)
        .enqueueDownload(
          serverId: serverId,
          remotePath: entry.path,
          localPath: target,
        );
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Queued download: ${entry.name}')));
  }

  Future<void> _promptNewFolder(BuildContext context, WidgetRef ref) async {
    final name = await _promptText(context, title: 'New folder', label: 'Name');
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).createFolder(name);
  }

  Future<void> _promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final name = await _promptText(
      context,
      title: 'Rename',
      label: 'New name',
      initial: entry.name,
    );
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).rename(entry, name);
  }

  Future<String?> _promptText(
    BuildContext context, {
    required String title,
    required String label,
    String initial = '',
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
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
  }
}

class _SiteSidebar extends ConsumerWidget {
  const _SiteSidebar({required this.onOpenEntry});

  final void Function(FileEntry entry) onOpenEntry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final servers = ref.watch(serverListProvider);
    final activeId = ref.watch(activeServerIdProvider);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 8, 8),
            child: Row(
              children: [
                Icon(Icons.blur_on, color: theme.colorScheme.primary, size: 20),
                const SizedBox(width: 8),
                Text(
                  'Orbis',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: servers.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Padding(
                padding: const EdgeInsets.all(12),
                child: Text(error.toString(), style: theme.textTheme.bodySmall),
              ),
              data: (list) {
                if (list.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('No sites yet'),
                  );
                }
                return ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (context, index) {
                    final server = list[index];
                    final selected = server.id == activeId;
                    return ListTile(
                      dense: true,
                      selected: selected,
                      leading: Icon(
                        server.serverType == ServerType.openList
                            ? Icons.cloud_outlined
                            : Icons.dns_outlined,
                        size: 18,
                      ),
                      title: Text(
                        server.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        server.serverType == ServerType.openList
                            ? 'OpenList'
                            : 'WebDAV',
                        style: theme.textTheme.labelSmall,
                      ),
                      onTap: () {
                        ref
                            .read(activeServerIdProvider.notifier)
                            .select(server.id);
                        ref.read(browserProvider.notifier).navigateTo('/');
                      },
                    );
                  },
                );
              },
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(8),
            child: OutlinedButton.icon(
              onPressed: () => ServerFormDialog.show(context),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add site'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SortHeader extends StatelessWidget {
  const _SortHeader({
    required this.field,
    required this.ascending,
    required this.onSort,
  });

  final SortField field;
  final bool ascending;
  final ValueChanged<SortField> onSort;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget cell(String label, SortField target, {int flex = 1}) {
      final active = field == target;
      return Expanded(
        flex: flex,
        child: InkWell(
          onTap: () => onSort(target),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (active)
                  Icon(
                    ascending ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 12,
                    color: theme.colorScheme.primary,
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      color: theme.colorScheme.surfaceContainerLowest,
      child: Row(
        children: [
          cell('Name', SortField.name, flex: 3),
          cell('Size', SortField.size),
          cell('Modified', SortField.modifiedAt, flex: 2),
        ],
      ),
    );
  }
}
