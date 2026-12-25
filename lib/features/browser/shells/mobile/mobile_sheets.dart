import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/controllers/file_undo_controller.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Option A unified anchored frosted-glass sort popover for Mobile shell.
Future<void> showMobileSortSheet({
  required BuildContext context,
  required WidgetRef ref,
  required AppLocalizations strings,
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
  required AppLocalizations strings,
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
          label: strings.cloudOfflineDownload,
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
  required AppLocalizations strings,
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

  final isLocal = serverId == kLocalServerId;
  final primaryTiles = _buildEntryPrimaryTiles(
    strings: strings,
    entry: entry,
    serverId: serverId,
    isLocal: isLocal,
    hasShare: onShare != null,
  );
  final secondaryItems = _buildEntrySecondaryItems(
    strings: strings,
    serverId: serverId,
    perms: perms,
    hasCopyTo: onCopyTo != null,
  );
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

  await _dispatchMobileEntryAction(
    context: context,
    ref: ref,
    strings: strings,
    picked: picked,
    entry: entry,
    serverId: serverId,
    isLocal: isLocal,
    onOpen: onOpen,
    onMove: onMove,
    onRename: onRename,
    onOpenExternally: onOpenExternally,
    onDownload: onDownload,
    onCopyTo: onCopyTo,
    onShare: onShare,
  );
}

List<OrbisQuickTile> _buildEntryPrimaryTiles({
  required AppLocalizations strings,
  required FileEntry entry,
  required String? serverId,
  required bool isLocal,
  required bool hasShare,
}) {
  return <OrbisQuickTile>[
    OrbisQuickTile(
      id: 'open',
      icon: entry.isDir
          ? Icons.folder_open_rounded
          : Icons.play_circle_outline_rounded,
      label: entry.isDir ? strings.open : strings.preview,
    ),
    if (serverId != null && !isLocal)
      OrbisQuickTile(
        id: 'download',
        icon: Icons.download_outlined,
        label: strings.download,
      ),
    if (!entry.isDir) ...[
      if (hasShare)
        OrbisQuickTile(
          id: 'share',
          icon: Icons.share_outlined,
          label: strings.share,
        ),
      OrbisQuickTile(
        id: 'external',
        icon: Icons.open_in_new_rounded,
        label: strings.l10nExternal,
      ),
    ],
  ];
}

List<OrbisMenuItem> _buildEntrySecondaryItems({
  required AppLocalizations strings,
  required String? serverId,
  required AccountPermissions perms,
  required bool hasCopyTo,
}) {
  if (serverId == null) return const <OrbisMenuItem>[];
  return <OrbisMenuItem>[
    OrbisMenuItem(id: 'copy', label: strings.copy, icon: Icons.copy_rounded),
    if (perms.canMove)
      OrbisMenuItem(
        id: 'cut',
        label: strings.cut,
        icon: Icons.content_cut_rounded,
      ),
    if (hasCopyTo)
      OrbisMenuItem(
        id: 'copy_to',
        label: strings.copyTo,
        icon: Icons.file_copy_outlined,
      ),
    if (perms.canMove)
      OrbisMenuItem(
        id: 'move',
        label: strings.moveTo,
        icon: Icons.drive_file_move_outlined,
      ),
    if (perms.canRename)
      OrbisMenuItem(
        id: 'rename',
        label: strings.rename,
        icon: Icons.drive_file_rename_outline,
      ),
  ];
}

Future<void> _dispatchMobileEntryAction({
  required BuildContext context,
  required WidgetRef ref,
  required AppLocalizations strings,
  required String picked,
  required FileEntry entry,
  required String? serverId,
  required bool isLocal,
  required VoidCallback onOpen,
  required VoidCallback onMove,
  required VoidCallback onRename,
  required VoidCallback onOpenExternally,
  required VoidCallback onDownload,
  VoidCallback? onCopyTo,
  VoidCallback? onShare,
}) async {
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
            .setEntries(
              serverId: serverId,
              fallbackDir: ref.read(browserProvider).path,
              entries: <FileEntry>[entry],
              isCut: false,
            );
      }
    case 'cut':
      if (serverId != null) {
        ref
            .read(remoteClipboardProvider.notifier)
            .setEntries(
              serverId: serverId,
              fallbackDir: ref.read(browserProvider).path,
              entries: <FileEntry>[entry],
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
      final undoNotifier = ref.read(fileUndoProvider.notifier);
      final browserNotifier = ref.read(browserProvider.notifier);
      final messenger = ScaffoldMessenger.maybeOf(context);
      final confirmed = await confirmDeleteEntries(
        context: context,
        strings: strings,
        entries: <FileEntry>[entry],
        isLocal: isLocal,
      );
      if (confirmed) {
        final ok = await browserNotifier.delete(<FileEntry>[entry]);
        if (ok) {
          if (serverId != null) {
            undoNotifier.invalidateDeletedPaths(serverId, <String>[entry.path]);
          }
          if (messenger != null && messenger.mounted) {
            messenger.hideCurrentSnackBar();
          }
        }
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

  final AppLocalizations strings;
  final BrowserState state;
  final List<FileEntry> selected;
  final Future<void> Function(List<FileEntry> files) onDownloadSelected;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = ref.watch(activeDirectoryPermissionsProvider);
    final isLocal = ref.watch(isLocalStorageActiveProvider);
    final canDownload = !isLocal && selected.isNotEmpty;

    return Container(
      color: AppTheme.chromeSurface(context),
      child: SafeArea(
        top: false,
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              IconButton(
                tooltip: strings.copy,
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: () => _copyOrCutSelected(ref, isCut: false),
                icon: const Icon(Icons.copy_rounded, size: 20),
              ),
              if (perms.canMove)
                IconButton(
                  tooltip: strings.cut,
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: () => _copyOrCutSelected(ref, isCut: true),
                  icon: const Icon(Icons.content_cut_rounded, size: 20),
                ),
              const SizedBox(width: 4),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    minimumSize: const Size(0, 48),
                  ),
                  onPressed: !canDownload
                      ? null
                      : () => unawaited(_downloadAndClear()),
                  icon: const Icon(Icons.download_outlined, size: 17),
                  label: Text(
                    strings.download,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (perms.canDelete) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: () =>
                        unawaited(_deleteSelected(context, ref, isLocal)),
                    icon: const Icon(Icons.delete_outline, size: 17),
                    label: Text(
                      strings.delete,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _copyOrCutSelected(WidgetRef ref, {required bool isCut}) {
    final sid = ref.read(activeServerIdProvider);
    if (sid == null || selected.isEmpty) return;
    ref
        .read(remoteClipboardProvider.notifier)
        .setEntries(
          serverId: sid,
          fallbackDir: state.path,
          entries: selected,
          isCut: isCut,
        );
    onClearSelection();
  }

  Future<void> _downloadAndClear() async {
    await onDownloadSelected(selected);
    onClearSelection();
  }

  Future<void> _deleteSelected(
    BuildContext context,
    WidgetRef ref,
    bool isLocal,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final browserNotifier = ref.read(browserProvider.notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final deletedPaths = selected.map((e) => e.path).toList(growable: false);
    final confirmed = await confirmDeleteEntries(
      context: context,
      strings: strings,
      entries: selected,
      isLocal: isLocal,
    );
    if (!confirmed) return;
    final ok = await browserNotifier.delete(selected);
    if (ok) {
      if (serverId != null) {
        undoNotifier.invalidateDeletedPaths(serverId, deletedPaths);
      }
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
      }
    }
    onClearSelection();
  }
}

/// Sticky remote copy/cut paste banner docked above the Mobile navigation bar.
class MobileRemotePasteBar extends ConsumerStatefulWidget {
  /// Creates the remote paste banner.
  const MobileRemotePasteBar({
    required this.strings,
    required this.clip,
    this.onPaste,
    this.isPasting = false,
    super.key,
  });

  final AppLocalizations strings;
  final RemoteClipboardState clip;
  final Future<void> Function()? onPaste;
  final bool isPasting;

  @override
  ConsumerState<MobileRemotePasteBar> createState() =>
      _MobileRemotePasteBarState();
}

class _MobileRemotePasteBarState extends ConsumerState<MobileRemotePasteBar> {
  bool _fallbackPasting = false;

  Future<void> _handlePastePressed() async {
    if (widget.isPasting || _fallbackPasting) return;
    if (widget.onPaste != null) {
      await widget.onPaste!();
      return;
    }
    setState(() => _fallbackPasting = true);
    final undoNotifier = ref.read(fileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = messenger != null
        ? ProviderScope.containerOf(messenger.context, listen: false)
        : null;
    try {
      await BrowserEntryActions.pasteClipboardWithConflictResolution(
        context,
        ref,
        openTransferDrawer: false,
        suppressSuccessToast: true,
        onTransferSucceeded:
            ({
              required srcServerId,
              required dstServerId,
              required dstDir,
              required isMove,
              required outcome,
            }) async {
              final undoAction = await recordUndoableFileTransferWith(
                undoNotifier: undoNotifier,
                repo: repo,
                srcServerId: srcServerId,
                dstServerId: dstServerId,
                dstDir: dstDir,
                isMove: isMove,
                outcome: outcome,
              );
              if (outcome.hasError ||
                  messenger == null ||
                  !messenger.mounted ||
                  container == null) {
                return;
              }
              final liveStrings = container.read(appLocalizationsProvider);
              final crossSite = srcServerId != dstServerId;
              final message = crossSite || outcome.queuedTasks > 0
                  ? liveStrings.queuedItemSForTransfer(outcome.executedCount)
                  : isMove
                  ? liveStrings.movedItemSHere(outcome.executedCount)
                  : liveStrings.copiedItemSHere(outcome.executedCount);
              if (undoAction != null) {
                showUndoableActionSnackBarWithMessenger(
                  messenger: messenger,
                  container: container,
                  message: message,
                  action: undoAction,
                  duration: kMobileUndoSnackBarDuration,
                  allowRedoOnUndo: true,
                );
              } else {
                messenger
                  ..hideCurrentSnackBar()
                  ..showSnackBar(SnackBar(content: Text(message)));
              }
            },
      );
    } finally {
      if (mounted) {
        setState(() => _fallbackPasting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = widget.isPasting || _fallbackPasting;
    return Container(
      color: scheme.primaryContainer.withValues(alpha: 0.92),
      child: SafeArea(
        top: false,
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              Icon(
                widget.clip.isCut
                    ? Icons.content_cut_rounded
                    : Icons.copy_rounded,
                size: 18,
                color: scheme.onPrimaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.clip.isCut
                      ? (widget.strings.cutItemS(widget.clip.names.length))
                      : (widget.strings.copiedItemS(widget.clip.names.length)),
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: scheme.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => ref.read(remoteClipboardProvider.notifier).clear(),
                child: Text(widget.strings.cancel),
              ),
              const SizedBox(width: 4),
              FilledButton.icon(
                onPressed: busy ? null : () => unawaited(_handlePastePressed()),
                icon: const Icon(Icons.content_paste_rounded, size: 16),
                label: Text(widget.strings.paste),
              ),
            ],
          ),
        ),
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
    final strings = ref.watch(appLocalizationsProvider);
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
                    strings.activeTransfersDetail(tasks.length, first.fileName),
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
