import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

/// How the file list is ordered.
enum SortField { name, size, modifiedAt }

/// Shared list/grid view mode preserved across Mobile <-> Desktop layout
/// breakpoint transitions (e.g. tablet rotation across 1080dp).
class BrowserGridViewNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  /// Sets whether thumbnail/poster grid view is active.
  void setGrid(bool isGrid) => state = isGrid;

  /// Toggles between list/details and thumbnail/poster grid view.
  void toggle() => state = !state;
}

/// Shared list/grid view preference across adaptive shells.
final browserGridViewProvider = NotifierProvider<BrowserGridViewNotifier, bool>(
  BrowserGridViewNotifier.new,
);

/// Optional user override for locale-aware natural sorting (e.g. `zh-u-co-pinyin`,
/// `zh-u-co-stroke`, `ja-JP`, `en-US`). `null` automatically follows system locale.
class SortLocaleNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Updates the active collation locale (`null` = follow system).
  void setLocale(String? localeTag) => state = localeTag;
}

/// Active collation locale override.
final sortLocaleProvider = NotifierProvider<SortLocaleNotifier, String?>(
  SortLocaleNotifier.new,
);

/// SWR background directory refresh events streamed from Rust.
final dirUpdatesStreamProvider = StreamProvider<DirUpdatedEvent>((ref) {
  return ref.watch(coreRepositoryProvider).subscribeDirUpdates();
});

/// Everything the browser shell renders.
class BrowserState {
  /// Creates an immutable browser snapshot.
  const BrowserState({
    this.path = '/',
    this.entries = const <FileEntry>[],
    this.sortField = SortField.name,
    this.ascending = true,
    this.isLoading = false,
    this.isLoadingMore = false,
    this.page = 1,
    this.total = 0,
    this.hasMore = false,
    this.hasLoaded = false,
    this.error,
    this.errorMessage,
    this.pendingTargetPath,
    this.isSearching = false,
    this.searchKeyword = '',
    this.requiresPassword = false,
    this.requires2fa = false,
    this.fromCache = false,
  });

  /// Current virtual directory.
  final String path;

  /// Entries of [path] (already sorted).
  final List<FileEntry> entries;

  /// Active sort column.
  final SortField sortField;

  /// Sort direction.
  final bool ascending;

  /// A full directory load is in flight.
  final bool isLoading;

  /// An incremental next-page load is in flight.
  final bool isLoadingMore;

  /// Last fetched 1-based page number.
  final int page;

  /// Total items reported by the server.
  final int total;

  /// Whether more pages can be fetched via `DirectoryPaneNotifier.loadMore`.
  final bool hasMore;

  /// Whether at least one directory listing has successfully loaded for the
  /// active server in this pane.
  final bool hasLoaded;

  /// Structured core FFI error from the last failed operation, when available.
  final CoreFfiError? error;

  /// Last error detail reported by the core.
  final String? errorMessage;

  /// Target directory path of an in-flight or failed commit-on-success
  /// navigation while [path] remains on the last successfully loaded folder.
  final String? pendingTargetPath;

  /// The list shows search results instead of a directory.
  final bool isSearching;

  /// Keyword of the active search.
  final String searchKeyword;

  /// The core answered `CoreErrorCode.passwordRequired` for [effectiveErrorPath].
  final bool requiresPassword;

  /// The core answered `CoreErrorCode.twoFactorRequired` for the active OpenList site.
  final bool requires2fa;

  /// The listing was served from the SQLite cache.
  final bool fromCache;

  /// Whether the current directory is the virtual root.
  bool get isAtRoot => path == '/';

  /// Effective path associated with the active error / unlock / retry prompt.
  String get effectiveErrorPath => pendingTargetPath ?? path;

  /// Copy with selected overrides.
  BrowserState copyWith({
    String? path,
    List<FileEntry>? entries,
    SortField? sortField,
    bool? ascending,
    bool? isLoading,
    bool? isLoadingMore,
    int? page,
    int? total,
    bool? hasMore,
    bool? hasLoaded,
    CoreFfiError? error,
    String? errorMessage,
    bool clearError = false,
    String? pendingTargetPath,
    bool clearPendingTarget = false,
    bool? isSearching,
    String? searchKeyword,
    bool? requiresPassword,
    bool? requires2fa,
    bool? fromCache,
  }) {
    return BrowserState(
      path: path ?? this.path,
      entries: entries ?? this.entries,
      sortField: sortField ?? this.sortField,
      ascending: ascending ?? this.ascending,
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      page: page ?? this.page,
      total: total ?? this.total,
      hasMore: hasMore ?? this.hasMore,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      error: clearError ? null : (error ?? this.error),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      pendingTargetPath: clearPendingTarget
          ? null
          : (pendingTargetPath ?? this.pendingTargetPath),
      isSearching: isSearching ?? this.isSearching,
      searchKeyword: searchKeyword ?? this.searchKeyword,
      requiresPassword: requiresPassword ?? this.requiresPassword,
      requires2fa: requires2fa ?? this.requires2fa,
      fromCache: fromCache ?? this.fromCache,
    );
  }
}
