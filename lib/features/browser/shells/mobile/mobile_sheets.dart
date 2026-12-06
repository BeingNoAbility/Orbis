import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Option A unified anchored frosted-glass sort popover for Mobile shell.
Future<void> showMobileSortSheet({
  required BuildContext context,
  required WidgetRef ref,
  required AppStrings strings,
  required BrowserState state,
  Offset? anchorPosition,
}) async {
  final size = MediaQuery.sizeOf(context);
  final anchor = anchorPosition ?? Offset(size.width - 14, 62);
  final entries = <OrbisMenuEntry>[
    for (final (field, label, icon) in <(SortField, String, IconData)>[
      (SortField.name, strings.sortName, Icons.sort_by_alpha_rounded),
      (SortField.size, strings.sortSize, Icons.data_usage_rounded),
      (SortField.modifiedAt, strings.sortModified, Icons.schedule_rounded),
    ])
      OrbisMenuAction(
        OrbisMenuItem(
          id: field.name,
          label: label,
          icon: icon,
          checked: state.sortField == field,
          trailingHint: state.sortField == field
              ? (state.ascending ? '↑' : '↓')
              : null,
        ),
      ),
  ];

  final picked = await showOrbisFrostedMenu(
    context: context,
    anchorPosition: anchor,
    entries: entries,
    minWidth: 196,
    maxWidth: 236,
    alignRight: true,
  );
  if (picked == null) return;
  for (final field in SortField.values) {
    if (field.name == picked) {
      ref.read(browserProvider.notifier).sortBy(field);
      break;
    }
  }
}

/// Option A unified anchored frosted-glass quick-create popover triggered right
/// above the Mobile `+` FAB (Upload / Offline Download / New Folder / Add Site).
Future<void> showMobileQuickCreateSheet({
  required BuildContext context,
  required AppStrings strings,
  required VoidCallback onNewFolder,
  VoidCallback? onUpload,
  VoidCallback? onOfflineDownload,
  bool canWrite = true,
  bool canOfflineDownload = false,
  Offset? anchorPosition,
}) async {
  final size = MediaQuery.sizeOf(context);
  final anchor = anchorPosition ?? Offset(size.width - 18, size.height - 140);
  final entries = <OrbisMenuEntry>[
    if (onUpload != null && canWrite)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'upload',
          label: strings.uploadFile,
          icon: Icons.upload_file_rounded,
        ),
      ),
    if (onOfflineDownload != null && canOfflineDownload)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'offline_download',
          label: strings.isZh ? '云端离线下载' : 'Cloud Offline Download',
          icon: Icons.cloud_download_outlined,
        ),
      ),
    if (canWrite)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'new_folder',
          label: strings.newFolder,
          icon: Icons.create_new_folder_outlined,
        ),
      ),
    if (canWrite || onUpload != null) const OrbisMenuDivider(),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'add_site',
        label: strings.addSite,
        icon: Icons.add_circle_outline_rounded,
      ),
    ),
  ];

  final picked = await showOrbisFrostedMenu(
    context: context,
    anchorPosition: anchor,
    entries: entries,
    minWidth: 212,
    maxWidth: 256,
    preferAbove: true,
    alignRight: true,
  );
  if (picked == null || !context.mounted) return;
  switch (picked) {
    case 'upload':
      onUpload?.call();
    case 'offline_download':
      onOfflineDownload?.call();
    case 'new_folder':
      onNewFolder();
    case 'add_site':
      unawaited(ServerFormDialog.show(context));
  }
}

/// Option A unified anchored frosted-glass entry popover for Mobile (`⋮` & long-press).
///
/// Features a 4-icon quick strip (Open/Download/Share/External), grouped
/// secondary actions, header favorite toggle, and a physically isolated red
/// Delete capsule protected by [confirmDeleteEntries].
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
  VoidCallback? onCopyTo,
  VoidCallback? onShare,
  Offset? anchorPosition,
}) async {
  final serverId = ref.read(activeServerIdProvider);
  final perms = ref.read(activeDirectoryPermissionsProvider);
  final isFav = ref.read(libraryProvider).isFavorite(serverId, entry.path);
  final size = MediaQuery.sizeOf(context);
  final anchor = anchorPosition ?? Offset(size.width - 18, size.height * 0.45);

  final primaryTiles = <OrbisQuickTile>[
    OrbisQuickTile(
      id: 'open',
      icon: entry.isDir
          ? Icons.folder_open_rounded
          : Icons.play_circle_outline_rounded,
      label: entry.isDir ? strings.open : strings.preview,
    ),
    if (!entry.isDir) ...[
      OrbisQuickTile(
        id: 'download',
        icon: Icons.download_outlined,
        label: strings.download,
      ),
      if (onShare != null)
        OrbisQuickTile(
          id: 'share',
          icon: Icons.share_outlined,
          label: strings.isZh ? '分享' : 'Share',
        ),
      OrbisQuickTile(
        id: 'external',
        icon: Icons.open_in_new_rounded,
        label: strings.isZh ? '外部打开' : 'External',
      ),
    ],
  ];

  final secondaryItems = <OrbisMenuItem>[
    if (serverId != null) ...[
      OrbisMenuItem(
        id: 'copy',
        label: strings.isZh ? '复制' : 'Copy',
        icon: Icons.copy_rounded,
      ),
      if (perms.canMove)
        OrbisMenuItem(
          id: 'cut',
          label: strings.isZh ? '剪切' : 'Cut',
          icon: Icons.content_cut_rounded,
        ),
      if (onCopyTo != null)
        OrbisMenuItem(
          id: 'copy_to',
          label: strings.isZh ? '复制到…' : 'Copy to…',
          icon: Icons.file_copy_outlined,
        ),
      if (perms.canMove)
        OrbisMenuItem(
          id: 'move',
          label: strings.isZh ? '移动到…' : 'Move to…',
          icon: Icons.drive_file_move_outlined,
        ),
      if (perms.canRename)
        OrbisMenuItem(
          id: 'rename',
          label: strings.rename,
          icon: Icons.drive_file_rename_outline,
        ),
    ],
  ];

  final dangerItem = perms.canDelete
      ? OrbisMenuItem(
          id: 'delete',
          label: strings.delete,
          icon: Icons.delete_outline_rounded,
          destructive: true,
        )
      : null;

  final picked = await showOrbisEntryPopover(
    context: context,
    anchorPosition: anchor,
    entry: entry,
    strings: strings,
    primaryTiles: primaryTiles,
    secondaryItems: secondaryItems,
    dangerItem: dangerItem,
    showFavoriteToggle: serverId != null,
    isFavorite: isFav,
    onToggleFavorite: serverId == null
        ? null
        : () => ref
              .read(libraryProvider.notifier)
              .toggleFavorite(serverId: serverId, entry: entry),
  );
  if (picked == null || !context.mounted) return;

  switch (picked) {
    case 'open':
      onOpen();
    case 'download':
      onDownload();
    case 'share':
      onShare?.call();
    case 'external':
      onOpenExternally();
    case 'copy':
      if (serverId != null) {
        ref
            .read(remoteClipboardProvider.notifier)
            .setItems(
              serverId: serverId,
              srcDir: ref.read(browserProvider).path,
              names: <String>[entry.name],
              isCut: false,
            );
      }
    case 'cut':
      if (serverId != null) {
        ref
            .read(remoteClipboardProvider.notifier)
            .setItems(
              serverId: serverId,
              srcDir: ref.read(browserProvider).path,
              names: <String>[entry.name],
              isCut: true,
            );
      }
    case 'copy_to':
      onCopyTo?.call();
    case 'move':
      onMove();
    case 'rename':
      onRename();
    case 'delete':
      final confirmed = await confirmDeleteEntries(
        context: context,
        strings: strings,
        entries: <FileEntry>[entry],
      );
      if (confirmed) {
        await ref.read(browserProvider.notifier).delete(<FileEntry>[entry]);
      }
  }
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
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final files = selected.where((e) => !e.isDir).toList(growable: false);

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
            if (perms.canMove)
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
                onPressed: files.isEmpty
                    ? null
                    : () async {
                        await onDownloadSelected(files);
                        onClearSelection();
                      },
                icon: const Icon(Icons.download_outlined, size: 18),
                label: Text(strings.download),
              ),
            ),
            if (perms.canDelete) ...[
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: () async {
                    final confirmed = await confirmDeleteEntries(
                      context: context,
                      strings: strings,
                      entries: selected,
                    );
                    if (!confirmed) return;
                    await ref.read(browserProvider.notifier).delete(selected);
                    onClearSelection();
                  },
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text(strings.delete),
                ),
              ),
            ],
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
    this.onPaste,
    super.key,
  });

  final AppStrings strings;
  final RemoteClipboardState clip;
  final Future<void> Function()? onPaste;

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
              if (onPaste != null) {
                await onPaste!();
                return;
              }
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
