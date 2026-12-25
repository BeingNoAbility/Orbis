import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Tabular Details list view inside [DesktopFileViewport].
class DesktopDetailsTable extends StatelessWidget {
  /// Creates the desktop details table.
  const DesktopDetailsTable({
    required this.entries,
    required this.strings,
    required this.scrollController,
    required this.viewportFocusNode,
    required this.viewportFocused,
    required this.selectedPaths,
    required this.focusedIndex,
    required this.sizeColWidth,
    required this.modifiedColWidth,
    required this.touchFriendly,
    required this.showLoadMore,
    required this.isLoadingMore,
    required this.onLoadMore,
    required this.onItemTap,
    required this.onItemActivate,
    required this.onItemContextMenu,
    required this.wrapItem,
    this.onItemMiddleClick,
    super.key,
  });

  /// Visible directory entries.
  final List<FileEntry> entries;

  /// Localized strings.
  final AppLocalizations strings;

  /// Viewport scroll controller.
  final ScrollController scrollController;

  /// Composite Listbox focus node.
  final FocusNode viewportFocusNode;

  /// Whether the viewport currently has keyboard focus.
  final bool viewportFocused;

  /// Active selected paths.
  final Set<String> selectedPaths;

  /// Virtual keyboard focus cursor index.
  final int? focusedIndex;

  /// Pixel width of the Size column.
  final double sizeColWidth;

  /// Pixel width of the Modified column.
  final double modifiedColWidth;

  /// True on touch-primary wide devices (taller row height).
  final bool touchFriendly;

  /// Whether pagination footer & auto-fetch are enabled.
  final bool showLoadMore;

  /// Whether a pagination load is currently in flight.
  final bool isLoadingMore;

  /// Loads the next directory page.
  final VoidCallback onLoadMore;

  /// Single/modifier/double click handler.
  final void Function(int index, FileEntry entry) onItemTap;

  /// Activates/opens [entry].
  final ValueChanged<FileEntry> onItemActivate;

  /// Opens entry context menu at [globalPosition].
  final void Function(Offset globalPosition, FileEntry entry) onItemContextMenu;

  /// Optional middle-click handler for directory rows.
  final ValueChanged<FileEntry>? onItemMiddleClick;

  /// Wraps each row with tracking, draggable, and subfolder drop-target decorators.
  final Widget Function(BuildContext context, FileEntry entry, Widget child)
  wrapItem;

  @override
  Widget build(BuildContext context) {
    final rowExtent = (touchFriendly ? 50.0 : AppTheme.desktopRowHeight) + 4.0;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (showLoadMore &&
            !isLoadingMore &&
            notification.metrics.extentAfter < 500) {
          onLoadMore();
        }
        return false;
      },
      child: Scrollbar(
        controller: scrollController,
        interactive: true,
        child: ListView.builder(
          controller: scrollController,
          padding: const EdgeInsets.symmetric(vertical: 6),
          itemExtent: rowExtent,
          itemCount: entries.length + (showLoadMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= entries.length) {
              return DesktopLoadMoreRow(
                isLoading: isLoadingMore,
                onLoadMore: onLoadMore,
              );
            }
            final entry = entries[index];
            final isSelected = selectedPaths.contains(entry.path);
            final isFocused = viewportFocused && focusedIndex == index;
            final tile = DesktopMiddleClickDetector(
              onMiddleClick: entry.isDir && onItemMiddleClick != null
                  ? () => onItemMiddleClick!(entry)
                  : null,
              child: GestureDetector(
                onSecondaryTapDown: (details) {
                  if (DesktopDragCancelGuard.isSecondaryTapSuppressed) return;
                  if (!viewportFocusNode.hasPrimaryFocus) {
                    viewportFocusNode.requestFocus();
                  }
                  onItemContextMenu(details.globalPosition, entry);
                },
                child: FileListTile(
                  entry: entry,
                  strings: strings,
                  tabular: true,
                  touchFriendly: touchFriendly,
                  sizeColumnWidth: sizeColWidth,
                  modifiedColumnWidth: modifiedColWidth,
                  selected: isSelected,
                  focused: isFocused,
                  canRequestFocus: false,
                  onTap: () {
                    if (!viewportFocusNode.hasPrimaryFocus) {
                      viewportFocusNode.requestFocus();
                    }
                    onItemTap(index, entry);
                  },
                  onActivate: () => onItemActivate(entry),
                  onMorePressed: (pos) => onItemContextMenu(pos, entry),
                ),
              ),
            );
            return wrapItem(context, entry, tile);
          },
        ),
      ),
    );
  }
}
