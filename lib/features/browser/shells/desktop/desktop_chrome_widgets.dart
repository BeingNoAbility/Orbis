import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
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
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final serverNameById = <String, String>{
      kLocalServerId: strings.l10n.localStorage,
      for (final s in servers) s.id: s.name,
    };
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
                return DesktopMiddleClickDetector(
                  onMiddleClick: tabs.length > 1
                      ? () => onCloseTab(index)
                      : null,
                  child: Semantics(
                    selected: active,
                    child: Material(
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
                                    color: scheme.primary.withValues(
                                      alpha: 0.34,
                                    ),
                                  ),
                                )
                              : null,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                tab.icon,
                                size: 14,
                                color: active
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  tab.displayLabel(
                                    isZh: strings.isZh,
                                    serverName: tab.serverId == null
                                        ? null
                                        : serverNameById[tab.serverId!],
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: active
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (tabs.length > 1) ...[
                                const SizedBox(width: 4),
                                Semantics(
                                  button: true,
                                  label: strings.l10n.closeTab,
                                  excludeSemantics: true,
                                  child: Tooltip(
                                    message: strings.l10n.closeTab,
                                    child: InkWell(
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
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (onToggleSplitView != null)
            IconButton(
              tooltip: splitViewOpen
                  ? (strings.l10n.closeSplitView)
                  : (strings.l10n.toggleSplitView),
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

/// Column header row for Name / Size / Modified sorting in Desktop Details mode
/// with draggable column resize splitters and double-click width reset.
class DesktopSortHeader extends ConsumerWidget {
  /// Creates the sort header.
  const DesktopSortHeader({
    required this.field,
    required this.ascending,
    required this.onSort,
    this.sizeWidth = 108,
    this.modifiedWidth = 172,
    this.onResizeSize,
    this.onResizeModified,
    this.onResetColumnWidths,
    super.key,
  });

  /// Active sort column.
  final SortField field;

  /// Active sort direction.
  final bool ascending;

  /// Callback when a column header is clicked.
  final ValueChanged<SortField> onSort;

  /// Pixel width of the Size column (matches [FileListTile.sizeColumnWidth]).
  final double sizeWidth;

  /// Pixel width of the Modified column (matches [FileListTile.modifiedColumnWidth]).
  final double modifiedWidth;

  /// Invoked during horizontal drag of the Name | Size splitter with the delta px.
  final ValueChanged<double>? onResizeSize;

  /// Invoked during horizontal drag of the Size | Modified splitter with the delta px.
  final ValueChanged<double>? onResizeModified;

  /// Invoked on double-clicking either splitter to restore default column widths.
  final VoidCallback? onResetColumnWidths;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final strings = ref.watch(appStringsProvider);

    Widget headerCell(
      String label,
      SortField target, {
      double horizontalPadding = 0,
    }) {
      final active = field == target;
      final sortSemanticLabel = active
          ? '$label, ${ascending ? strings.l10n.sortAscending : strings.l10n.sortDescending}'
          : label;
      return Semantics(
        button: true,
        selected: active,
        label: sortSemanticLabel,
        excludeSemantics: true,
        child: InkWell(
          onTap: () => onSort(target),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: horizontalPadding,
              vertical: 8,
            ),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      color: active
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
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

    // Matches FileListTile(tabular: true) exact pixel geometry:
    // outer 8 + inner 10 = 18px inset, Expanded(Name), sizeWidth, modifiedWidth, 40px menu.
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          Expanded(child: headerCell(strings.colName, SortField.name)),
          _ColumnResizeHandle(
            tooltip: strings.l10n.dragToResizeNameSize,
            onDragDelta: onResizeSize,
            onReset: onResetColumnWidths,
          ),
          SizedBox(
            width: (sizeWidth - 8).clamp(56.0, 260.0),
            child: headerCell(
              strings.colSize,
              SortField.size,
              horizontalPadding: 4,
            ),
          ),
          _ColumnResizeHandle(
            tooltip: strings.l10n.dragToResizeSizeModified,
            onDragDelta: onResizeModified,
            onReset: onResetColumnWidths,
          ),
          SizedBox(
            width: (modifiedWidth - 8).clamp(96.0, 320.0),
            child: headerCell(
              strings.colModified,
              SortField.modifiedAt,
              horizontalPadding: 4,
            ),
          ),
          const SizedBox(width: 40),
        ],
      ),
    );
  }
}

class _ColumnResizeHandle extends StatefulWidget {
  const _ColumnResizeHandle({
    required this.tooltip,
    this.onDragDelta,
    this.onReset,
  });

  final String tooltip;
  final ValueChanged<double>? onDragDelta;
  final VoidCallback? onReset;

  @override
  State<_ColumnResizeHandle> createState() => _ColumnResizeHandleState();
}

class _ColumnResizeHandleState extends State<_ColumnResizeHandle> {
  bool _hovering = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = _hovering || _dragging;
    final handle = MouseRegion(
      cursor: widget.onDragDelta != null
          ? SystemMouseCursors.resizeColumn
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: widget.onDragDelta != null
            ? (_) => setState(() => _dragging = true)
            : null,
        onHorizontalDragEnd: widget.onDragDelta != null
            ? (_) => setState(() => _dragging = false)
            : null,
        onHorizontalDragCancel: widget.onDragDelta != null
            ? () => setState(() => _dragging = false)
            : null,
        onHorizontalDragUpdate: widget.onDragDelta != null
            ? (details) => widget.onDragDelta!(details.delta.dx)
            : null,
        onDoubleTap: widget.onReset,
        child: SizedBox(
          width: 8,
          height: 36,
          child: Center(
            child: AnimatedContainer(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 120),
              width: active ? 2.5 : 1,
              height: active ? 20 : 14,
              decoration: BoxDecoration(
                color: active
                    ? scheme.primary
                    : (Theme.of(context).brightness == Brightness.dark
                          ? Colors.white.withValues(alpha: 0.24)
                          : const Color(0xFF0F172A).withValues(alpha: 0.22)),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.onDragDelta == null) return handle;
    return Tooltip(
      waitDuration: const Duration(milliseconds: 500),
      message: widget.tooltip,
      child: handle,
    );
  }
}

/// Detects clean desktop mouse middle-button clicks (`kMiddleMouseButton` down
/// followed by same-pointer up within an 8px movement slop).
class DesktopMiddleClickDetector extends StatefulWidget {
  /// Creates a middle-click detector wrapping [child].
  const DesktopMiddleClickDetector({
    required this.child,
    this.onMiddleClick,
    super.key,
  });

  /// Invoked when a clean middle-button click completes (`null` disables detection).
  final VoidCallback? onMiddleClick;

  /// Child widget.
  final Widget child;

  @override
  State<DesktopMiddleClickDetector> createState() =>
      _DesktopMiddleClickDetectorState();
}

class _DesktopMiddleClickDetectorState
    extends State<DesktopMiddleClickDetector> {
  static const double _maxSlop = 8.0;
  int? _activePointer;
  Offset? _downPosition;

  @override
  Widget build(BuildContext context) {
    if (widget.onMiddleClick == null) return widget.child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (event.buttons == kMiddleMouseButton) {
          _activePointer = event.pointer;
          _downPosition = event.position;
        }
      },
      onPointerUp: (event) {
        if (_activePointer != event.pointer) return;
        final start = _downPosition;
        _activePointer = null;
        _downPosition = null;
        if (start != null && (event.position - start).distance < _maxSlop) {
          widget.onMiddleClick?.call();
        }
      },
      onPointerCancel: (event) {
        if (_activePointer == event.pointer) {
          _activePointer = null;
          _downPosition = null;
        }
      },
      child: widget.child,
    );
  }
}

/// Draggable vertical splitter between Primary and Secondary Desktop Split View
/// panes, matching [_ColumnResizeHandle]'s visual language with double-click reset.
class DesktopSplitResizeHandle extends StatefulWidget {
  /// Creates a split-pane resize handle.
  const DesktopSplitResizeHandle({
    required this.tooltip,
    required this.onDragDelta,
    required this.onReset,
    this.width = AppTheme.gutter,
    super.key,
  });

  /// Hover tooltip explaining drag resize & double-click reset.
  final String tooltip;

  /// Invoked on horizontal drag with incremental pixel delta `dx`.
  final ValueChanged<double> onDragDelta;

  /// Invoked on double-click to reset split ratio to 50/50.
  final VoidCallback onReset;

  /// Hit-target width in logical pixels (defaults to [AppTheme.gutter]).
  final double width;

  @override
  State<DesktopSplitResizeHandle> createState() =>
      _DesktopSplitResizeHandleState();
}

class _DesktopSplitResizeHandleState extends State<DesktopSplitResizeHandle> {
  bool _hovering = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = _hovering || _dragging;
    return Tooltip(
      waitDuration: const Duration(milliseconds: 500),
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => setState(() => _dragging = true),
          onHorizontalDragEnd: (_) => setState(() => _dragging = false),
          onHorizontalDragCancel: () => setState(() => _dragging = false),
          onHorizontalDragUpdate: (details) =>
              widget.onDragDelta(details.delta.dx),
          onDoubleTap: widget.onReset,
          child: SizedBox(
            width: widget.width,
            child: Center(
              child: AnimatedContainer(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 120),
                width: active ? 3.5 : 2.0,
                height: active ? 56 : 36,
                decoration: BoxDecoration(
                  color: active
                      ? scheme.primary
                      : (Theme.of(context).brightness == Brightness.dark
                            ? Colors.white.withValues(alpha: 0.22)
                            : const Color(0xFF0F172A).withValues(alpha: 0.18)),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Thumbnail grid card for a single file or folder in Desktop Grid mode.
class DesktopGridFileCard extends ConsumerWidget {
  /// Creates the grid card.
  const DesktopGridFileCard({
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTapDown,
    this.serverId,
    this.focused = false,
    this.canRequestFocus = true,
    super.key,
  });

  /// File or directory entry.
  final FileEntry entry;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  /// Whether selected.
  final bool selected;

  /// Whether this card holds the virtual keyboard focus cursor.
  final bool focused;

  /// When false, excludes this card from Tab traversal (Composite Listbox mode).
  final bool canRequestFocus;

  /// Tap callback.
  final VoidCallback onTap;

  /// Right-click callback.
  final GestureTapDownCallback onSecondaryTapDown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final card = Semantics(
      selected: selected,
      focused: focused ? true : null,
      child: GestureDetector(
        onSecondaryTapDown: onSecondaryTapDown,
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.16)
              : focused
              ? theme.focusColor
              : AppTheme.panelSurface(context),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: InkWell(
            onTap: onTap,
            canRequestFocus: canRequestFocus,
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(
                  color: focused
                      ? AppTheme.focusBorder(context)
                      : selected
                      ? scheme.primary
                      : AppTheme.hairline(context),
                  width: focused
                      ? 2
                      : selected
                      ? 1.5
                      : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          EntryArtwork(
                            entry: entry,
                            serverId: serverId,
                            borderRadius: 9,
                            iconSize: 42,
                          ),
                          if (selected)
                            Positioned(
                              top: 4,
                              right: 4,
                              child: Container(
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  color: scheme.primary,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: scheme.onPrimary,
                                    width: 1.5,
                                  ),
                                ),
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 14,
                                  color: scheme.onPrimary,
                                ),
                              ),
                            ),
                        ],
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
                          entry.isDir
                              ? ref.watch(appStringsProvider).folder
                              : formatFileSize(entry.size),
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
      ),
    );
    return canRequestFocus ? card : ExcludeFocus(child: card);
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
                child: Text(ref.watch(appStringsProvider).l10n.loadMore),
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
    this.onCopyTo,
    this.onCut,
    this.onMoveTo,
    this.onCopyToSplit,
    this.onMoveToSplit,
    this.copyToSplitLabel,
    this.moveToSplitLabel,
    this.copyToSplitIcon = Icons.arrow_forward_rounded,
    this.onDownload,
    this.isLocalOverride,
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

  /// Copies selected entries directly via the Destination Picker dialog.
  final VoidCallback? onCopyTo;

  /// Cuts selected entries to the unified clipboard.
  final VoidCallback? onCut;

  /// Moves selected entries to another directory/site.
  final VoidCallback? onMoveTo;

  /// Copies selected entries directly to the opposite Split View pane.
  final VoidCallback? onCopyToSplit;

  /// Moves selected entries directly to the opposite Split View pane.
  final VoidCallback? onMoveToSplit;

  /// Optional label override for [onCopyToSplit] (defaults to `Copy →`).
  final String? copyToSplitLabel;

  /// Optional label override for [onMoveToSplit] (defaults to `Move →`).
  final String? moveToSplitLabel;

  /// Directional icon for [onCopyToSplit].
  final IconData copyToSplitIcon;

  /// Downloads selected files.
  final VoidCallback? onDownload;

  /// Optional override indicating whether the owning pane is browsing local storage.
  final bool? isLocalOverride;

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
    final bool isLocal =
        isLocalOverride ?? ref.watch(isLocalStorageActiveProvider);
    final canDownload = !isLocal && selected.isNotEmpty;

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: scheme.primary.withValues(alpha: 0.12),
      child: Row(
        children: [
          Text(
            strings.l10n.selected(selected.length),
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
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
                      label: Text(strings.l10n.copy2),
                    ),
                  if (onCopyTo != null)
                    TextButton.icon(
                      onPressed: onCopyTo,
                      icon: const Icon(Icons.file_copy_outlined, size: 15),
                      label: Text(strings.l10n.copyTo),
                    ),
                  if (onCut != null && canMove)
                    TextButton.icon(
                      onPressed: onCut,
                      icon: const Icon(Icons.content_cut_rounded, size: 15),
                      label: Text(strings.l10n.cut),
                    ),
                  if (onCopyToSplit != null)
                    TextButton.icon(
                      onPressed: onCopyToSplit,
                      icon: Icon(copyToSplitIcon, size: 15),
                      label: Text(copyToSplitLabel ?? strings.l10n.copyRight),
                    ),
                  if (onMoveToSplit != null && canMove)
                    TextButton.icon(
                      onPressed: onMoveToSplit,
                      icon: const Icon(Icons.drive_file_move_rounded, size: 15),
                      label: Text(moveToSplitLabel ?? strings.l10n.moveRight),
                    ),
                  if (onMoveTo != null && canMove)
                    TextButton.icon(
                      onPressed: onMoveTo,
                      icon: const Icon(
                        Icons.drive_file_move_outlined,
                        size: 15,
                      ),
                      label: Text(strings.l10n.moveTo),
                    ),
                  if (onDownload != null && canDownload)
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
                      label: Text(strings.l10n.renameF2),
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
            tooltip: strings.l10n.clearSelectionEsc,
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
/// clickable active transfer counter, and frosted global speed limit menu.
class DesktopStatusBar extends ConsumerWidget {
  /// Creates the status bar.
  const DesktopStatusBar({
    required this.state,
    required this.selected,
    required this.speedLimitBps,
    required this.onSelectSpeedLimit,
    this.onOpenTransfers,
    this.customSummary,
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

  /// Called when user clicks the active transfers status pill.
  final VoidCallback? onOpenTransfers;

  /// Optional override summary shown in non-file views (Hub / Favorites / History).
  final String? customSummary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final runningCount = ref.watch(runningTransferCountProvider);
    final totalBytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );
    final strings = ref.watch(appStringsProvider);
    final speedLabel = speedLimitBps <= 0
        ? (strings.l10n.speedUnlimited)
        : (strings.l10n.capS(formatFileSize(speedLimitBps)));

    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      color: AppTheme.chromeSurface(context),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showCacheBadge = state.fromCache && constraints.maxWidth >= 380;
          final compactSpeed = constraints.maxWidth < 260;
          return Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    if (customSummary != null)
                      Flexible(
                        child: Text(
                          customSummary!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else ...[
                      Flexible(
                        child: Text(
                          state.total > state.entries.length
                              ? (strings.l10n.loadedOf(
                                  state.entries.length,
                                  state.total,
                                ))
                              : (strings.l10n.items(state.entries.length)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (selected.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            strings.l10n.selected2(
                              selected.length,
                              totalBytes > 0
                                  ? ' (${formatFileSize(totalBytes)})'
                                  : '',
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      if (showCacheBadge) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusSm,
                              ),
                            ),
                            child: Text(
                              strings.l10n.swrCache,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (runningCount > 0) ...[
                InkWell(
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  onTap: onOpenTransfers,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.swap_vert_rounded,
                          size: 14,
                          color: scheme.secondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          strings.l10n.active(runningCount),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.secondary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Builder(
                builder: (btnCtx) => Tooltip(
                  message: speedLabel,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    onTap: () async {
                      final box = btnCtx.findRenderObject() as RenderBox?;
                      final anchor = box != null
                          ? box.localToGlobal(Offset(box.size.width, 0))
                          : const Offset(300, 300);
                      final picked = await showOrbisFrostedMenu(
                        context: context,
                        anchorPosition: anchor,
                        alignRight: true,
                        minWidth: 176,
                        maxWidth: 220,
                        entries: <OrbisMenuEntry>[
                          OrbisMenuHeader(strings.l10n.transferSpeedCap),
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: '0',
                              label: strings.l10n.unlimited,
                              checked: speedLimitBps <= 0,
                            ),
                          ),
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: '${1024 * 1024}',
                              label: '1 MB/s',
                              checked: speedLimitBps == 1024 * 1024,
                            ),
                          ),
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: '${5 * 1024 * 1024}',
                              label: '5 MB/s',
                              checked: speedLimitBps == 5 * 1024 * 1024,
                            ),
                          ),
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: '${10 * 1024 * 1024}',
                              label: '10 MB/s',
                              checked: speedLimitBps == 10 * 1024 * 1024,
                            ),
                          ),
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: '${50 * 1024 * 1024}',
                              label: '50 MB/s',
                              checked: speedLimitBps == 50 * 1024 * 1024,
                            ),
                          ),
                          const OrbisMenuDivider(),
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: '-1',
                              label: strings.l10n.customSpeed,
                              icon: Icons.tune_rounded,
                            ),
                          ),
                        ],
                      );
                      if (picked == null) return;
                      final parsed = int.tryParse(picked);
                      if (parsed != null) onSelectSpeedLimit(parsed);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.speed_outlined,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          if (!compactSpeed) ...[
                            const SizedBox(width: 4),
                            Text(
                              speedLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
