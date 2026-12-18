import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';

/// Desktop file browser layout mode.
enum DesktopViewMode { details, grid }

/// Active center-pane view inside the Desktop Explorer shell.
enum DesktopContentSection { files, hub, favorites, history }

/// Immutable navigation history entry combining view section, site ID, and path.
///
/// Storing all three dimensions together guarantees that Back / Forward (mouse
/// side buttons & `Alt+Left/Right`) smoothly traverses between All Locations,
/// Favorites, Recent History, Local Drives, and multiple Cloud Sites without
/// ever sending Site A's or Local Storage's path to Site B.
class DesktopNavEntry {
  /// Creates a typed navigation entry.
  const DesktopNavEntry({
    required this.section,
    this.serverId,
    this.path = '/',
  });

  /// Active content section (`files`, `hub`, `favorites`, `history`).
  final DesktopContentSection section;

  /// Active site ID (meaningful when [section] is [DesktopContentSection.files]).
  final String? serverId;

  /// Virtual path (meaningful when [section] is [DesktopContentSection.files]).
  final String path;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! DesktopNavEntry) return false;
    if (section != other.section) return false;
    if (section != DesktopContentSection.files) return true;
    return serverId == other.serverId && path == other.path;
  }

  @override
  int get hashCode => section == DesktopContentSection.files
      ? Object.hash(section, serverId, path)
      : section.hashCode;
}

/// Isolated state snapshot owned by one Desktop Explorer tab.
///
/// Preserves active section, path, server ID, loaded directory snapshot
/// (including pagination and sort order), selection, typed navigation history,
/// local filter, and scroll offset across tab switches without re-fetching.
class DesktopBrowserTab {
  /// Creates a tab bound to [path], optional [serverId], and [section].
  DesktopBrowserTab({
    required this.id,
    required this.path,
    this.serverId,
    this.section = DesktopContentSection.files,
  });

  /// Stable unique tab identifier.
  final int id;

  /// Active center-pane content section owned by this tab.
  DesktopContentSection section;

  /// Active site ID for this tab.
  String? serverId;

  /// Active virtual directory path for this tab.
  String path;

  /// Cached [BrowserState] captured when leaving this tab.
  BrowserState? snapshot;

  /// Per-tab selected entry paths.
  final Set<String> selectedPaths = <String>{};

  /// Per-tab Shift-click / Shift-arrow selection anchor entry path.
  String? selectionAnchorPath;

  /// Per-tab active virtual keyboard cursor index in visible entries.
  int? focusedIndex;

  /// Per-tab typed navigation back history stack.
  final List<DesktopNavEntry> navBackStack = <DesktopNavEntry>[];

  /// Per-tab typed navigation forward history stack.
  final List<DesktopNavEntry> navForwardStack = <DesktopNavEntry>[];

  /// Last recorded typed navigation entry inside this tab.
  DesktopNavEntry? trackedNavEntry;

  /// Per-tab instant local filter string.
  String localFilter = '';

  /// Per-tab search input text.
  String searchText = '';

  /// Saved scroll offset of the active list/grid view.
  double scrollOffset = 0;

  /// Icon matching the tab's active section.
  IconData get icon => switch (section) {
    DesktopContentSection.hub => Icons.apps_rounded,
    DesktopContentSection.favorites => Icons.star_rounded,
    DesktopContentSection.history => Icons.history_rounded,
    DesktopContentSection.files => Icons.folder_outlined,
  };

  /// Localized display label for the tab strip.
  String displayLabel({required bool isZh, String? serverName}) =>
      switch (section) {
        DesktopContentSection.hub => AppStrings.l10nFor(isZh).allLocations,
        DesktopContentSection.favorites => AppStrings.l10nFor(isZh).favorites3,
        DesktopContentSection.history => AppStrings.l10nFor(isZh).recentHistory,
        DesktopContentSection.files =>
          path == '/' || path.isEmpty
              ? ((serverName != null && serverName.trim().isNotEmpty)
                    ? serverName.trim()
                    : AppStrings.l10nFor(isZh).home)
              : label,
      };

  /// Concise display label derived from [path].
  String get label {
    if (path == '/' || path.isEmpty) return 'Home';
    final segs = path.split('/').where((s) => s.isNotEmpty).toList();
    return segs.isEmpty ? 'Home' : segs.last;
  }
}
