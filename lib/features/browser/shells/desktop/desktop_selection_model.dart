import 'package:orbis/src/rust/models.dart';

/// Shared double-click activation threshold across Primary & Secondary Desktop panes.
const int kDesktopDoubleClickMs = 380;

/// Unified selection mutation result for Desktop list/grid clicks & keyboard nav.
class DesktopSelectionUpdate {
  /// Creates a selection update snapshot.
  const DesktopSelectionUpdate({
    required this.selectedPaths,
    required this.focusedIndex,
    required this.anchorPath,
    this.shouldActivate = false,
  });

  /// Next selected entry paths.
  final Set<String> selectedPaths;

  /// Next active virtual keyboard cursor index (`null` when cleared).
  final int? focusedIndex;

  /// Next Shift-range anchor entry path (`null` when cleared).
  final String? anchorPath;

  /// True when the interaction should activate (open/preview) the target entry.
  final bool shouldActivate;
}

/// Computes unified Primary + Secondary selection state for keyboard arrow /
/// Home / End navigation inside a Composite Listbox viewport.
DesktopSelectionUpdate computeDesktopKeyboardNavigation({
  required List<FileEntry> visibleEntries,
  required Set<String> currentSelectedPaths,
  required int? currentFocusedIndex,
  required String? currentAnchorPath,
  required int nextIndex,
  required bool extendSelection,
}) {
  if (visibleEntries.isEmpty) {
    return const DesktopSelectionUpdate(
      selectedPaths: <String>{},
      focusedIndex: null,
      anchorPath: null,
    );
  }
  final clamped = nextIndex.clamp(0, visibleEntries.length - 1);
  if (extendSelection) {
    var anchorIdx = currentAnchorPath != null
        ? visibleEntries.indexWhere((e) => e.path == currentAnchorPath)
        : -1;
    if (anchorIdx < 0) {
      anchorIdx = (currentFocusedIndex ?? clamped).clamp(
        0,
        visibleEntries.length - 1,
      );
    }
    final start = anchorIdx < clamped ? anchorIdx : clamped;
    final end = anchorIdx > clamped ? anchorIdx : clamped;
    final nextSelected = <String>{
      for (var i = start; i <= end; i++) visibleEntries[i].path,
    };
    return DesktopSelectionUpdate(
      selectedPaths: nextSelected,
      focusedIndex: clamped,
      anchorPath: visibleEntries[anchorIdx].path,
    );
  }
  final target = visibleEntries[clamped];
  return DesktopSelectionUpdate(
    selectedPaths: <String>{target.path},
    focusedIndex: clamped,
    anchorPath: target.path,
  );
}
