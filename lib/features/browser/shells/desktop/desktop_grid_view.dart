import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Poster/thumbnail grid view inside [DesktopFileViewport] with `Ctrl/Cmd + Wheel`
/// live tile zoom.
class DesktopGridView extends StatelessWidget {
  /// Creates the desktop thumbnail grid view.
  const DesktopGridView({
    required this.entries,
    required this.strings,
    required this.serverId,
    required this.scrollController,
    required this.viewportFocusNode,
    required this.viewportFocused,
    required this.selectedPaths,
    required this.focusedIndex,
    required this.gridTileExtent,
    required this.onGridTileExtentChanged,
    required this.showLoadMore,
    required this.isLoadingMore,
    required this.onLoadMore,
    required this.onItemTap,
    required this.onItemContextMenu,
    required this.wrapItem,
    this.onItemMiddleClick,
    super.key,
  });

  /// Visible directory entries.
  final List<FileEntry> entries;

  /// Localized strings.
  final AppLocalizations strings;

  /// Owning server ID.
  final String? serverId;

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

  /// Current max cross-axis tile extent.
  final double gridTileExtent;

  /// Callback when `Ctrl/Cmd + Wheel` zooms tile size.
  final ValueChanged<double> onGridTileExtentChanged;

  /// Whether pagination footer & auto-fetch are enabled.
  final bool showLoadMore;

  /// Whether a pagination load is currently in flight.
  final bool isLoadingMore;

  /// Loads the next directory page.
  final VoidCallback onLoadMore;

  /// Single/modifier/double click handler.
  final void Function(int index, FileEntry entry) onItemTap;

  /// Opens entry context menu at [globalPosition].
  final void Function(Offset globalPosition, FileEntry entry) onItemContextMenu;

  /// Optional middle-click handler for directory cards.
  final ValueChanged<FileEntry>? onItemMiddleClick;

  /// Wraps each card with tracking, draggable, and subfolder drop-target decorators.
  final Widget Function(BuildContext context, FileEntry entry, Widget child)
  wrapItem;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (showLoadMore &&
            !isLoadingMore &&
            notification.metrics.extentAfter < 600) {
          onLoadMore();
        }
        return false;
      },
      child: Listener(
        onPointerSignal: (signal) {
          if (signal is PointerScrollEvent) {
            final keys = HardwareKeyboard.instance.logicalKeysPressed;
            final ctrlOrMeta =
                keys.contains(LogicalKeyboardKey.controlLeft) ||
                keys.contains(LogicalKeyboardKey.controlRight) ||
                keys.contains(LogicalKeyboardKey.metaLeft) ||
                keys.contains(LogicalKeyboardKey.metaRight);
            if (ctrlOrMeta) {
              onGridTileExtentChanged(
                (gridTileExtent - signal.scrollDelta.dy * 0.25).clamp(
                  128.0,
                  260.0,
                ),
              );
            }
          }
        },
        child: Scrollbar(
          controller: scrollController,
          interactive: true,
          child: GridView.builder(
            controller: scrollController,
            padding: const EdgeInsets.all(14),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: gridTileExtent,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 0.72,
            ),
            itemCount: entries.length + (showLoadMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= entries.length) {
                return Center(
                  child: isLoadingMore
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : OutlinedButton.icon(
                          onPressed: onLoadMore,
                          icon: const Icon(Icons.expand_more_rounded, size: 18),
                          label: Text(strings.loadMore),
                        ),
                );
              }
              final entry = entries[index];
              final isSelected = selectedPaths.contains(entry.path);
              final isFocused = viewportFocused && focusedIndex == index;
              final card = RepaintBoundary(
                child: DesktopMiddleClickDetector(
                  onMiddleClick: entry.isDir && onItemMiddleClick != null
                      ? () => onItemMiddleClick!(entry)
                      : null,
                  child: DesktopGridFileCard(
                    entry: entry,
                    serverId: serverId,
                    selected: isSelected,
                    focused: isFocused,
                    canRequestFocus: false,
                    onTap: () {
                      if (!viewportFocusNode.hasPrimaryFocus) {
                        viewportFocusNode.requestFocus();
                      }
                      onItemTap(index, entry);
                    },
                    onSecondaryTapDown: (details) {
                      if (DesktopDragCancelGuard.isSecondaryTapSuppressed) {
                        return;
                      }
                      if (!viewportFocusNode.hasPrimaryFocus) {
                        viewportFocusNode.requestFocus();
                      }
                      onItemContextMenu(details.globalPosition, entry);
                    },
                  ),
                ),
              );
              return wrapItem(context, entry, card);
            },
          ),
        ),
      ),
    );
  }
}
