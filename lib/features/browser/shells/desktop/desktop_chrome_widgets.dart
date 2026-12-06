import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Multi-tab strip across the top of the Desktop file pane.
class DesktopTabStrip extends ConsumerWidget {
  /// Creates the tab strip.
  const DesktopTabStrip({
    required this.tabs,
    required this.activeTabIndex,
    required this.onSwitchTab,
    required this.onCloseTab,
    required this.onNewTab,
    this.splitViewOpen = false,
    this.onToggleSplitView,
    super.key,
  });

  /// Open browser tabs.
  final List<DesktopBrowserTab> tabs;

  /// Currently selected tab index.
  final int activeTabIndex;

  /// Called when switching to a tab.
  final ValueChanged<int> onSwitchTab;

  /// Called when closing a tab.
  final ValueChanged<int> onCloseTab;

  /// Called when opening a new tab.
  final VoidCallback onNewTab;

  /// Whether optional side-by-side Split View is active.
  final bool splitViewOpen;

  /// Toggles Desktop Split View.
  final VoidCallback? onToggleSplitView;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    return Container(
      height: 36,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: tabs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 4),
              itemBuilder: (context, index) {
                final tab = tabs[index];
                final active = index == activeTabIndex;
                return Material(
                  color: active
                      ? AppTheme.panelSurface(context)
                      : Colors.transparent,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(8),
                  ),
                  child: InkWell(
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(8),
                    ),
                    onTap: () => onSwitchTab(index),
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 112,
                        maxWidth: 196,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: active
                          ? BoxDecoration(
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(8),
                              ),
                              border: Border.all(
                                color: scheme.primary.withValues(alpha: 0.34),
                              ),
                            )
                          : null,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.folder_outlined,
                            size: 14,
                            color: active
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              tab.path == '/'
                                  ? (strings.isZh ? '根目录' : 'Home')
                                  : tab.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: active
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                          if (tabs.length > 1) ...[
                            const SizedBox(width: 4),
                            InkWell(
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusSm,
                              ),
                              onTap: () => onCloseTab(index),
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  Icons.close,
                                  size: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (onToggleSplitView != null)
            IconButton(
              tooltip: strings.isZh
                  ? (splitViewOpen ? '关闭双栏分屏' : '开启双栏分屏（跨盘搬运）')
                  : (splitViewOpen ? 'Close Split View' : 'Toggle Split View'),
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              onPressed: onToggleSplitView,
              icon: Icon(
                Icons.vertical_split_outlined,
                color: splitViewOpen ? scheme.primary : null,
              ),
            ),
          IconButton(
            tooltip: '${strings.newTabTooltip} (Ctrl+T)',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            onPressed: onNewTab,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
    );
  }
}

/// Column header row for Name / Size / Modified sorting in Desktop Details mode.
class DesktopSortHeader extends ConsumerWidget {
  /// Creates the sort header.
  const DesktopSortHeader({
    required this.field,
    required this.ascending,
    required this.onSort,
    super.key,
  });

  /// Active sort column.
  final SortField field;

  /// Active sort direction.
  final bool ascending;

  /// Callback when a column header is clicked.
  final ValueChanged<SortField> onSort;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final strings = ref.watch(appStringsProvider);
    Widget cell(
      String label,
      SortField target, {
      int flex = 1,
      double horizontalPadding = 0,
    }) {
      final active = field == target;
      return Expanded(
        flex: flex,
        child: InkWell(
          onTap: () => onSort(target),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: horizontalPadding,
              vertical: 8,
            ),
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
                if (active) ...[
                  const SizedBox(width: 4),
                  Icon(
                    ascending ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 12,
                    color: theme.colorScheme.primary,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    // Matches FileListTile(tabular: true): outer 8 + inner 10 = 18px inset,
    // Name(flex:3), Size(flex:1, hPad:8), Modified(flex:2) + 40px trailing slot.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          cell(strings.colName, SortField.name, flex: 3),
          cell(strings.colSize, SortField.size, flex: 1, horizontalPadding: 8),
          cell(strings.colModified, SortField.modifiedAt, flex: 2),
          const SizedBox(width: 40),
        ],
      ),
    );
  }
}

/// Thumbnail grid card for a single file or folder in Desktop Grid mode.
class DesktopGridFileCard extends StatelessWidget {
  /// Creates the grid card.
  const DesktopGridFileCard({
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTapDown,
    super.key,
  });

  /// File or directory entry.
  final FileEntry entry;

  /// Whether selected.
  final bool selected;

  /// Tap callback.
  final VoidCallback onTap;

  /// Right-click callback.
  final GestureTapDownCallback onSecondaryTapDown;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return GestureDetector(
      onSecondaryTapDown: onSecondaryTapDown,
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.16)
            : AppTheme.panelSurface(context),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(
                color: selected ? scheme.primary : AppTheme.hairline(context),
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: EntryArtwork(
                      entry: entry,
                      borderRadius: 9,
                      iconSize: 42,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.isDir ? 'Folder' : formatFileSize(entry.size),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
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

/// Incremental pagination footer row.
class DesktopLoadMoreRow extends ConsumerWidget {
  /// Creates the load-more footer.
  const DesktopLoadMoreRow({
    required this.isLoading,
    required this.onLoadMore,
    super.key,
  });

  /// Whether a page fetch is currently in flight.
  final bool isLoading;

  /// Triggered when user clicks Load More.
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: isLoading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : TextButton(
                onPressed: onLoadMore,
                child: Text(
                  ref.watch(appStringsProvider).isZh ? '加载更多' : 'Load more',
                ),
              ),
      ),
    );
  }
}

/// Contextual selection action strip shown above the status bar.
class DesktopSelectionBar extends ConsumerWidget {
  /// Creates the selection strip.
  const DesktopSelectionBar({
    required this.selected,
    required this.onRename,
    required this.onDelete,
    required this.onClear,
    this.onCopy,
    this.onCut,
    this.onMoveTo,
    this.onCopyToSplit,
    this.onDownload,
    this.canRename = true,
    this.canMove = true,
    this.canDelete = true,
    super.key,
  });

  /// Currently selected entries.
  final List<FileEntry> selected;

  /// Renames the single selected entry.
  final ValueChanged<FileEntry> onRename;

  /// Deletes all selected entries.
  final VoidCallback onDelete;

  /// Clears selection.
  final VoidCallback onClear;

  /// Copies selected entries to the unified clipboard.
  final VoidCallback? onCopy;

  /// Cuts selected entries to the unified clipboard.
  final VoidCallback? onCut;

  /// Moves selected entries to another directory/site.
  final VoidCallback? onMoveTo;

  /// Copies selected entries directly to the opposite Split View pane.
  final VoidCallback? onCopyToSplit;

  /// Downloads selected files.
  final VoidCallback? onDownload;

  /// Whether rename is allowed on the active site.
  final bool canRename;

  /// Whether cut/move is allowed on the active site.
  final bool canMove;

  /// Whether delete is allowed on the active site.
  final bool canDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final hasFiles = selected.any((e) => !e.isDir);

    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: scheme.primary.withValues(alpha: 0.12),
      child: Row(
        children: [
          Text(
            strings.isZh
                ? '已选 ${selected.length} 项'
                : '${selected.length} selected',
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (onCopy != null)
                    TextButton.icon(
                      onPressed: onCopy,
                      icon: const Icon(Icons.copy_rounded, size: 15),
                      label: Text(strings.isZh ? '复制' : 'Copy'),
                    ),
                  if (onCut != null && canMove)
                    TextButton.icon(
                      onPressed: onCut,
                      icon: const Icon(Icons.content_cut_rounded, size: 15),
                      label: Text(strings.isZh ? '剪切' : 'Cut'),
                    ),
                  if (onCopyToSplit != null)
                    TextButton.icon(
                      onPressed: onCopyToSplit,
                      icon: const Icon(Icons.arrow_forward_rounded, size: 15),
                      label: Text(strings.isZh ? '复制到右栏' : 'Copy Right'),
                    ),
                  if (onMoveTo != null && canMove)
                    TextButton.icon(
                      onPressed: onMoveTo,
                      icon: const Icon(
                        Icons.drive_file_move_outlined,
                        size: 15,
                      ),
                      label: Text(strings.isZh ? '移动到…' : 'Move to…'),
                    ),
                  if (onDownload != null && hasFiles)
                    TextButton.icon(
                      onPressed: onDownload,
                      icon: const Icon(Icons.download_outlined, size: 15),
                      label: Text(strings.download),
                    ),
                  if (selected.length == 1 && canRename)
                    TextButton.icon(
                      onPressed: () => onRename(selected.first),
                      icon: const Icon(
                        Icons.drive_file_rename_outline,
                        size: 15,
                      ),
                      label: Text(strings.isZh ? '重命名 (F2)' : 'Rename (F2)'),
                    ),
                  if (canDelete)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.error,
                      ),
                      onPressed: onDelete,
                      icon: const Icon(Icons.delete_outline, size: 15),
                      label: Text(strings.delete),
                    ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: strings.isZh ? '取消选择 (Esc)' : 'Clear selection (Esc)',
            visualDensity: VisualDensity.compact,
            onPressed: onClear,
            icon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }
}

/// Bottom status bar displaying item count, selection bytes, SWR cache badge,
/// active transfer counter, and global speed limit menu.
class DesktopStatusBar extends ConsumerWidget {
  /// Creates the status bar.
  const DesktopStatusBar({
    required this.state,
    required this.selected,
    required this.speedLimitBps,
    required this.onSelectSpeedLimit,
    super.key,
  });

  /// Current directory state.
  final BrowserState state;

  /// Currently selected entries.
  final List<FileEntry> selected;

  /// Active global speed limit in bytes/sec (`0` = unlimited).
  final int speedLimitBps;

  /// Called when user selects a preset (`>= 0`) or custom speed (`-1`).
  final ValueChanged<int> onSelectSpeedLimit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final runningCount = transfers
        .where((t) => t.status == TransferStatus.running)
        .length;
    final totalBytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );
    final strings = ref.watch(appStringsProvider);
    final speedLabel = speedLimitBps <= 0
        ? (strings.isZh ? '限速：不限速' : 'Speed: Unlimited')
        : (strings.isZh
              ? '限速：${formatFileSize(speedLimitBps)}/s'
              : 'Cap: ${formatFileSize(speedLimitBps)}/s');

    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          Text(
            strings.isZh
                ? (state.total > state.entries.length
                      ? '已加载 ${state.entries.length} / 共 ${state.total} 项'
                      : '共 ${state.entries.length} 项')
                : (state.total > state.entries.length
                      ? '${state.entries.length} loaded of ${state.total}'
                      : '${state.entries.length} items'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (selected.isNotEmpty) ...[
            const SizedBox(width: 12),
            Text(
              strings.isZh
                  ? '已选 ${selected.length} 项${totalBytes > 0 ? ' (${formatFileSize(totalBytes)})' : ''}'
                  : '${selected.length} selected${totalBytes > 0 ? ' (${formatFileSize(totalBytes)})' : ''}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (state.fromCache) ...[
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              ),
              child: Text(
                strings.isZh ? '本地缓存' : 'SWR cache',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
          const Spacer(),
          if (runningCount > 0) ...[
            const Icon(Icons.sync, size: 13, color: AppTheme.accent),
            const SizedBox(width: 4),
            Text(
              strings.isZh ? '$runningCount 个传输中' : '$runningCount active',
              style: theme.textTheme.labelSmall?.copyWith(
                color: AppTheme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 12),
          ],
          PopupMenuButton<int>(
            tooltip: 'Global transfer speed limit',
            onSelected: onSelectSpeedLimit,
            itemBuilder: (_) => <PopupMenuEntry<int>>[
              const PopupMenuItem<int>(value: 0, child: Text('Unlimited')),
              const PopupMenuItem<int>(
                value: 1024 * 1024,
                child: Text('1 MB/s'),
              ),
              const PopupMenuItem<int>(
                value: 5 * 1024 * 1024,
                child: Text('5 MB/s'),
              ),
              const PopupMenuItem<int>(
                value: 10 * 1024 * 1024,
                child: Text('10 MB/s'),
              ),
              const PopupMenuItem<int>(
                value: 50 * 1024 * 1024,
                child: Text('50 MB/s'),
              ),
              const PopupMenuDivider(),
              PopupMenuItem<int>(
                value: -1,
                child: Text(strings.isZh ? '自定义限速…' : 'Custom speed…'),
              ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.speed_outlined,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    speedLabel,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
