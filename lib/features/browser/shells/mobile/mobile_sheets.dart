import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Sort-field picker bottom sheet for Mobile shell.
Future<void> showMobileSortSheet({
  required BuildContext context,
  required WidgetRef ref,
  required AppStrings strings,
  required BrowserState state,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (field, label) in <(SortField, String)>[
            (SortField.name, strings.sortName),
            (SortField.size, strings.sortSize),
            (SortField.modifiedAt, strings.sortModified),
          ])
            ListTile(
              title: Text(label),
              trailing: state.sortField == field
                  ? Icon(
                      state.ascending
                          ? Icons.arrow_upward_rounded
                          : Icons.arrow_downward_rounded,
                      color: Theme.of(ctx).colorScheme.primary,
                    )
                  : null,
              onTap: () {
                ref.read(browserProvider.notifier).sortBy(field);
                Navigator.of(ctx).pop();
              },
            ),
        ],
      ),
    ),
  );
}

/// Quick-create bottom sheet (New Folder / Add Site) triggered by the Mobile FAB.
Future<void> showMobileQuickCreateSheet({
  required BuildContext context,
  required AppStrings strings,
  required VoidCallback onNewFolder,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.create_new_folder_outlined),
            title: Text(strings.newFolder),
            onTap: () {
              Navigator.of(ctx).pop();
              onNewFolder();
            },
          ),
          ListTile(
            leading: const Icon(Icons.add_circle_outline_rounded),
            title: Text(strings.addSite),
            onTap: () {
              Navigator.of(ctx).pop();
              unawaited(ServerFormDialog.show(context));
            },
          ),
        ],
      ),
    ),
  );
}

/// Per-entry action sheet (Open, Copy, Cut, Move, Rename, Favorite, External, Download, Delete).
Future<void> showMobileEntryActionSheet({
  required BuildContext context,
  required WidgetRef ref,
  required AppStrings strings,
  required FileEntry entry,
  required VoidCallback onOpen,
  required VoidCallback onMove,
  required VoidCallback onRename,
  required VoidCallback onOpenExternally,
  required VoidCallback onDownload,
}) {
  final serverId = ref.read(activeServerIdProvider);
  final isFav = ref.read(libraryProvider).isFavorite(serverId, entry.path);
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: FileTypeBadge(fileType: entry.fileType, size: 32),
            title: Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              entry.isDir ? strings.folder : formatFileSize(entry.size),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: Icon(
              entry.isDir
                  ? Icons.folder_open_rounded
                  : Icons.play_circle_outline_rounded,
            ),
            title: Text(entry.isDir ? strings.open : strings.preview),
            onTap: () {
              Navigator.of(ctx).pop();
              onOpen();
            },
          ),
          if (serverId != null) ...[
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: Text(strings.isZh ? '复制' : 'Copy'),
              onTap: () {
                Navigator.of(ctx).pop();
                ref
                    .read(remoteClipboardProvider.notifier)
                    .setItems(
                      serverId: serverId,
                      srcDir: ref.read(browserProvider).path,
                      names: <String>[entry.name],
                      isCut: false,
                    );
              },
            ),
            ListTile(
              leading: const Icon(Icons.content_cut_rounded),
              title: Text(strings.isZh ? '剪切' : 'Cut'),
              onTap: () {
                Navigator.of(ctx).pop();
                ref
                    .read(remoteClipboardProvider.notifier)
                    .setItems(
                      serverId: serverId,
                      srcDir: ref.read(browserProvider).path,
                      names: <String>[entry.name],
                      isCut: true,
                    );
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outlined),
              title: Text(strings.isZh ? '移动到…' : 'Move to…'),
              onTap: () {
                Navigator.of(ctx).pop();
                onMove();
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: Text(strings.rename),
              onTap: () {
                Navigator.of(ctx).pop();
                onRename();
              },
            ),
            ListTile(
              leading: Icon(
                isFav ? Icons.star_rounded : Icons.star_outline_rounded,
              ),
              title: Text(
                isFav ? strings.unpinFromSidebar : strings.pinToQuickAccess,
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                ref
                    .read(libraryProvider.notifier)
                    .toggleFavorite(serverId: serverId, entry: entry);
              },
            ),
          ],
          if (!entry.isDir) ...[
            ListTile(
              leading: const Icon(Icons.open_in_new_rounded),
              title: Text(strings.openExternalApp),
              onTap: () {
                Navigator.of(ctx).pop();
                onOpenExternally();
              },
            ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: Text(strings.download),
              onTap: () {
                Navigator.of(ctx).pop();
                onDownload();
              },
            ),
          ],
          ListTile(
            leading: Icon(
              Icons.delete_outline,
              color: Theme.of(ctx).colorScheme.error,
            ),
            title: Text(
              strings.delete,
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
            onTap: () async {
              Navigator.of(ctx).pop();
              await ref.read(browserProvider.notifier).delete(<FileEntry>[
                entry,
              ]);
            },
          ),
        ],
      ),
    ),
  );
}

/// Multi-select action bar docked above the bottom NavigationBar on Mobile.
class MobileSelectionBar extends ConsumerWidget {
  /// Creates the selection bar.
  const MobileSelectionBar({
    required this.strings,
    required this.state,
    required this.selected,
    required this.onDownloadSelected,
    required this.onClearSelection,
    super.key,
  });

  final AppStrings strings;
  final BrowserState state;
  final List<FileEntry> selected;
  final Future<void> Function(List<FileEntry> files) onDownloadSelected;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        color: AppTheme.chromeSurface(context),
        child: Row(
          children: [
            IconButton(
              tooltip: strings.isZh ? '复制' : 'Copy',
              onPressed: () {
                final sid = ref.read(activeServerIdProvider);
                if (sid != null && selected.isNotEmpty) {
                  ref
                      .read(remoteClipboardProvider.notifier)
                      .setItems(
                        serverId: sid,
                        srcDir: state.path,
                        names: selected.map((e) => e.name).toList(),
                        isCut: false,
                      );
                  onClearSelection();
                }
              },
              icon: const Icon(Icons.copy_rounded, size: 20),
            ),
            IconButton(
              tooltip: strings.isZh ? '剪切' : 'Cut',
              onPressed: () {
                final sid = ref.read(activeServerIdProvider);
                if (sid != null && selected.isNotEmpty) {
                  ref
                      .read(remoteClipboardProvider.notifier)
                      .setItems(
                        serverId: sid,
                        srcDir: state.path,
                        names: selected.map((e) => e.name).toList(),
                        isCut: true,
                      );
                  onClearSelection();
                }
              },
              icon: const Icon(Icons.content_cut_rounded, size: 20),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  await onDownloadSelected(
                    selected.where((e) => !e.isDir).toList(growable: false),
                  );
                  onClearSelection();
                },
                icon: const Icon(Icons.download_outlined, size: 18),
                label: Text(strings.download),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: () async {
                  await ref.read(browserProvider.notifier).delete(selected);
                  onClearSelection();
                },
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text(strings.delete),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sticky remote copy/cut paste banner docked above the Mobile navigation bar.
class MobileRemotePasteBar extends ConsumerWidget {
  /// Creates the remote paste banner.
  const MobileRemotePasteBar({
    required this.strings,
    required this.clip,
    super.key,
  });

  final AppStrings strings;
  final RemoteClipboardState clip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: scheme.primaryContainer.withValues(alpha: 0.92),
      child: Row(
        children: [
          Icon(
            clip.isCut ? Icons.content_cut_rounded : Icons.copy_rounded,
            size: 18,
            color: scheme.onPrimaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              strings.isZh
                  ? '已${clip.isCut ? '剪切' : '复制'} ${clip.names.length} 项'
                  : '${clip.isCut ? 'Cut' : 'Copied'} ${clip.names.length} item(s)',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: scheme.onPrimaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: () => ref.read(remoteClipboardProvider.notifier).clear(),
            child: Text(strings.cancel),
          ),
          const SizedBox(width: 4),
          FilledButton.icon(
            onPressed: () async {
              final ok = await ref
                  .read(browserProvider.notifier)
                  .pasteFromClipboard();
              if (ok && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      strings.isZh
                          ? '已${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项到此目录'
                          : '${clip.isCut ? 'Moved' : 'Copied'} ${clip.names.length} item(s) here',
                    ),
                  ),
                );
              }
            },
            icon: const Icon(Icons.content_paste_rounded, size: 16),
            label: Text(strings.isZh ? '粘贴' : 'Paste'),
          ),
        ],
      ),
    );
  }
}

/// Compact floating transfer progress pill shown while active transfers run.
class MobileMiniTransferPill extends ConsumerWidget {
  /// Creates the mini transfer pill.
  const MobileMiniTransferPill({
    required this.tasks,
    required this.onTap,
    super.key,
  });

  final List<TransferTask> tasks;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final scheme = Theme.of(context).colorScheme;
    final first = tasks.first;
    final progress = first.totalBytes > 0
        ? (first.transferredBytes / first.totalBytes).clamp(0.0, 1.0)
        : 0.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Material(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.downloading_rounded,
                  size: 18,
                  color: scheme.onPrimaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    strings.isZh
                        ? '正在传输 ${tasks.length} 项 · ${first.fileName}'
                        : '${tasks.length} active · ${first.fileName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${(progress * 100).round()}%',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onPrimaryContainer,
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
