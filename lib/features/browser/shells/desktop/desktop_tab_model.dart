import 'package:orbis/core/providers/browser_provider.dart';

/// Desktop file browser layout mode.
enum DesktopViewMode { details, grid }

/// Active center-pane view inside the Desktop Explorer shell.
enum DesktopContentSection { files, hub, favorites, history }

/// Isolated state snapshot owned by one Desktop Explorer tab.
///
/// Preserves path, server ID, loaded directory snapshot (including pagination
/// and sort order), selection, navigation history, local filter, and scroll
/// offset across tab switches without re-fetching from the server.
class DesktopBrowserTab {
  /// Creates a tab bound to [path] and optional [serverId].
  DesktopBrowserTab({required this.id, required this.path, this.serverId});

  /// Stable unique tab identifier.
  final int id;

  /// Active site ID for this tab.
  String? serverId;

  /// Active virtual directory path for this tab.
  String path;

  /// Cached [BrowserState] captured when leaving this tab.
  BrowserState? snapshot;

  /// Per-tab selected entry paths.
  final Set<String> selectedPaths = <String>{};

  /// Per-tab Shift-click selection anchor index.
  int? lastAnchorIndex;

  /// Per-tab navigation back history stack.
  final List<String> navBackStack = <String>[];

  /// Per-tab navigation forward history stack.
  final List<String> navForwardStack = <String>[];

  /// Last recorded path for back/forward history tracking inside this tab.
  String trackedNavPath = '/';

  /// Per-tab instant local filter string.
  String localFilter = '';

  /// Per-tab search input text.
  String searchText = '';

  /// Saved scroll offset of the active list/grid view.
  double scrollOffset = 0;

  /// Concise display label derived from [path].
  String get label {
    if (path == '/' || path.isEmpty) return 'Home';
    final segs = path.split('/').where((s) => s.isNotEmpty).toList();
    return segs.isEmpty ? 'Home' : segs.last;
  }
}
