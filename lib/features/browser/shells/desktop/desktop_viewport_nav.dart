import 'package:flutter/services.dart';

/// Shared cross-axis column count and 1D/2D keyboard navigation index
/// calculations for Desktop details list and thumbnail grid viewports.
abstract final class DesktopViewportNav {
  /// Default grid padding around [DesktopGridView].
  static const double gridPadding = 14.0;

  /// Default horizontal and vertical spacing between grid tiles.
  static const double gridSpacing = 12.0;

  /// Computes the active column count matching
  /// `SliverGridDelegateWithMaxCrossAxisExtent` for [viewportWidth] and
  /// [gridTileExtent].
  static int computeGridCrossAxisCount({
    required double viewportWidth,
    required double gridTileExtent,
    double padding = gridPadding,
    double spacing = gridSpacing,
  }) {
    final usableWidth = viewportWidth - padding * 2;
    if (usableWidth <= 0 || gridTileExtent <= 0) return 1;
    // Matches Flutter's SliverGridDelegateWithMaxCrossAxisExtent formula:
    // (usableWidth / (maxCrossAxisExtent + spacing)).ceil().
    return (usableWidth / (gridTileExtent + spacing)).ceil().clamp(1, 32);
  }

  /// Resolves the next focused entry index for a navigation key in either
  /// 1D details mode (`isGridView == false`) or 2D thumbnail grid mode
  /// (`isGridView == true`).
  ///
  /// Returns `null` when [key] is not handled for the current mode or [count]
  /// is empty.
  static int? resolveNavigationKeyIndex({
    required LogicalKeyboardKey key,
    required int count,
    required int? focusedIndex,
    required bool isGridView,
    int crossAxisCount = 1,
  }) {
    if (count <= 0) return null;
    if (key == LogicalKeyboardKey.home) return 0;
    if (key == LogicalKeyboardKey.end) return count - 1;

    if (!isGridView) {
      if (key == LogicalKeyboardKey.arrowDown) {
        return focusedIndex == null
            ? 0
            : (focusedIndex + 1).clamp(0, count - 1);
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        return focusedIndex == null
            ? count - 1
            : (focusedIndex - 1).clamp(0, count - 1);
      }
      return null;
    }

    final cols = crossAxisCount < 1 ? 1 : crossAxisCount;
    if (key == LogicalKeyboardKey.arrowRight) {
      return focusedIndex == null ? 0 : (focusedIndex + 1).clamp(0, count - 1);
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      return focusedIndex == null
          ? count - 1
          : (focusedIndex - 1).clamp(0, count - 1);
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (focusedIndex == null) return 0;
      final current = focusedIndex.clamp(0, count - 1);
      final currentRow = current ~/ cols;
      final lastRow = (count - 1) ~/ cols;
      if (currentRow >= lastRow) return current;
      return (current + cols).clamp(0, count - 1);
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (focusedIndex == null) return count - 1;
      final current = focusedIndex.clamp(0, count - 1);
      final currentRow = current ~/ cols;
      if (currentRow <= 0) return current;
      return (current - cols).clamp(0, count - 1);
    }
    return null;
  }
}
