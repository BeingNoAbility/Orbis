import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

export 'package:orbis/core/providers/server_provider.dart' show BrowserPaneId;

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

/// In-app remote clipboard for server-side Copy / Cut / Paste (files & folders)
/// powered by OpenList `/api/fs/copy`, `/api/fs/move` and WebDAV `COPY`/`MOVE`.
class RemoteClipboardState {
  /// Creates a remote clipboard snapshot.
  const RemoteClipboardState({
    required this.serverId,
    required this.srcDir,
    required this.names,
    required this.isCut,
    this.groupedByDir,
  });

  /// Owning server ID.
  final String serverId;

  /// Primary source directory virtual path (for single-directory selections).
  final String srcDir;

  /// Entry names (files or folders) to copy or move.
  final List<String> names;

  /// True for Cut (server-side move), false for Copy (server-side copy).
  final bool isCut;

  /// Optional per-directory grouping for multi-folder selections (e.g. search).
  final Map<String, List<String>>? groupedByDir;

  /// Entries grouped by their actual parent directory (essential when copied
  /// from search results spanning multiple subfolders).
  Map<String, List<String>> get entriesByDir =>
      groupedByDir ?? <String, List<String>>{srcDir: names};
}

/// Manages the shared remote clipboard across Desktop and Mobile shells.
class RemoteClipboardNotifier extends Notifier<RemoteClipboardState?> {
  @override
  RemoteClipboardState? build() => null;

  /// Places [names] from [srcDir] onto the remote clipboard.
  void setItems({
    required String serverId,
    required String srcDir,
    required List<String> names,
    required bool isCut,
  }) {
    if (names.isEmpty) return;
    state = RemoteClipboardState(
      serverId: serverId,
      srcDir: srcDir,
      names: List<String>.unmodifiable(names),
      isCut: isCut,
    );
  }

  /// Places [entries] onto the remote clipboard, preserving each entry's real
  /// parent directory so search-result copies/cuts never target the wrong folder.
  void setEntries({
    required String serverId,
    required String fallbackDir,
    required List<FileEntry> entries,
    required bool isCut,
  }) {
    if (entries.isEmpty) return;
    final grouped = <String, List<String>>{};
    final allNames = <String>[];
    for (final entry in entries) {
      final rawParent = entry.path.isNotEmpty
          ? p.posix.dirname(entry.path)
          : fallbackDir;
      final parentDir = (rawParent.isEmpty || rawParent == '.')
          ? '/'
          : rawParent;
      grouped.putIfAbsent(parentDir, () => <String>[]).add(entry.name);
      allNames.add(entry.name);
    }
    final frozen = <String, List<String>>{
      for (final e in grouped.entries)
        e.key: List<String>.unmodifiable(e.value),
    };
    state = RemoteClipboardState(
      serverId: serverId,
      srcDir: frozen.keys.first,
      names: List<String>.unmodifiable(allNames),
      isCut: isCut,
      groupedByDir: Map<String, List<String>>.unmodifiable(frozen),
    );
  }

  /// Clears the remote clipboard.
  void clear() => state = null;
}

/// Shared remote clipboard provider (Desktop + Mobile).
final remoteClipboardProvider =
    NotifierProvider<RemoteClipboardNotifier, RemoteClipboardState?>(
      RemoteClipboardNotifier.new,
    );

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

  /// Whether more pages can be fetched via [BrowserNotifier.loadMore].
  final bool hasMore;

  /// Whether at least one directory listing has successfully loaded for the
  /// active server in this pane.
  final bool hasLoaded;

  /// Last error, carrying the `[PREFIX]` marker emitted by the core.
  final String? errorMessage;

  /// Target directory path of an in-flight or failed commit-on-success
  /// navigation while [path] remains on the last successfully loaded folder.
  final String? pendingTargetPath;

  /// The list shows search results instead of a directory.
  final bool isSearching;

  /// Keyword of the active search.
  final String searchKeyword;

  /// The core answered `[PASSWORD_REQUIRED]` for [effectiveErrorPath].
  final bool requiresPassword;

  /// The core answered `[TWO_FACTOR_REQUIRED]` for the active OpenList site.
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

/// Drives one independent browser pane (primary or Desktop split secondary):
/// navigation, pagination, SWR live refresh, sorting, search and mutations.
class DirectoryPaneNotifier extends Notifier<BrowserState> {
  /// Creates a directory controller bound to [paneId].
  DirectoryPaneNotifier(this.paneId);

  /// Owning pane identifier (`primary` or `secondary`).
  final BrowserPaneId paneId;

  static const int _pageSize = 200;
  int _loadGeneration = 0;
  bool _suppressNextServerReload = false;
  String? _loadedServerId;

  bool get _isPrimary => paneId == BrowserPaneId.primary;

  /// Suppresses the automatic root reload for the next `paneServerIdProvider`
  /// change when a caller (e.g. desktop tab switch or atomic location jump)
  /// is restoring a cached snapshot or explicitly loading a target path.
  void suppressNextServerAutoLoad() {
    _suppressNextServerReload = true;
  }

  @override
  BrowserState build() {
    // Auto-load the root directory whenever this pane's site hydrates (`null -> id`)
    // or switches (`siteA -> siteB`, e.g. after adding/deleting a site) so stale
    // entries from the previous site never linger beneath a new site's breadcrumb.
    ref.listen<String?>(paneServerIdProvider(paneId), (previous, next) {
      if (previous == next) return;
      if (_suppressNextServerReload) {
        _suppressNextServerReload = false;
        return;
      }
      if (next == null) {
        _loadGeneration++;
        _loadedServerId = null;
        state = BrowserState(
          sortField: state.sortField,
          ascending: state.ascending,
        );
        return;
      }
      _loadedServerId = null;
      // Clear stale previous-site entries immediately if switching from another site.
      final defaultPath = defaultRootPathForServer(
        serverId: next,
        localRoots: ref.read(localRootsProvider),
        isAndroid: ref.read(isAndroidHostProvider),
      );
      if (previous != null) {
        state = state.copyWith(
          path: defaultPath,
          entries: const <FileEntry>[],
          hasLoaded: false,
          isLoading: true,
          isLoadingMore: false,
          isSearching: false,
          searchKeyword: '',
          clearPendingTarget: true,
          clearError: true,
          requiresPassword: false,
          requires2fa: false,
        );
      } else if (state.hasLoaded ||
          state.isSearching ||
          state.searchKeyword.isNotEmpty ||
          state.pendingTargetPath != null ||
          state.errorMessage != null ||
          state.requiresPassword ||
          state.requires2fa) {
        state = state.copyWith(
          hasLoaded: false,
          isSearching: false,
          searchKeyword: '',
          clearPendingTarget: true,
          clearError: true,
          requiresPassword: false,
          requires2fa: false,
        );
      }
      final genAtSwitch = ++_loadGeneration;
      Future<void>.microtask(() {
        // Only auto-load root if the caller did not already initiate an explicit
        // target-path navigation (e.g. local root `/home/demo` or typed history Back)
        // synchronously right after switching this pane's server ID.
        if (ref.mounted &&
            _loadGeneration == genAtSwitch &&
            ref.read(paneServerIdProvider(paneId)) == next) {
          load(path: defaultPath, replaceCurrentListing: true);
        }
      });
    });
    ref.listen<AsyncValue<DirUpdatedEvent>>(dirUpdatesStreamProvider, (
      previous,
      next,
    ) {
      final event = next.value;
      if (event == null) return;
      if (_isPrimary && event.total < 0) {
        // Mutation-driven directory update (upload, cross-site transfer, move/copy):
        // invalidate affected folder covers/thumbnails (including child folders)
        // and refresh storage capacity for the mutated server once (primary-owned).
        ref
            .read(artworkCacheEpochProvider.notifier)
            .invalidate(serverId: event.serverId, dirPrefix: event.path);
        ref.read(storageSpaceEpochProvider.notifier).bump(event.serverId);
      }
      if (!state.isLoading &&
          !state.isSearching &&
          state.hasLoaded &&
          event.serverId == _serverId &&
          normalizeBoundaryPath(event.path) ==
              normalizeBoundaryPath(state.path)) {
        _silentReloadFromCache();
      }
    });
    if (_isPrimary) {
      final savedSettings = ref.read(appSettingsProvider);
      final initialSortField = SortField.values.firstWhere(
        (f) => f.name == savedSettings.browserSortField,
        orElse: () => SortField.name,
      );
      // Kick off the initial load without blocking the synchronous build,
      // unless an explicit load()/search() was already initiated before this microtask.
      Future<void>.microtask(() {
        if (ref.mounted && _loadGeneration == 0) {
          load();
        }
      });
      return BrowserState(
        sortField: initialSortField,
        ascending: savedSettings.browserSortAscending,
      );
    }
    return const BrowserState();
  }

  String? get _serverId => ref.read(paneServerIdProvider(paneId));

  /// Atomically switches this pane's active server (when needed) and loads [path]
  /// without triggering an intermediate root-directory fetch.
  Future<bool> openLocation(
    String serverId,
    String path, {
    bool refresh = false,
    bool replaceCurrentListing = false,
  }) async {
    final serverChanged = _serverId != serverId;
    if (serverChanged) {
      suppressNextServerAutoLoad();
      if (_isPrimary) {
        ref.read(activeServerIdProvider.notifier).select(serverId);
      } else {
        ref.read(secondaryPaneServerIdProvider.notifier).select(serverId);
      }
    }
    return load(
      path: path,
      refresh: refresh,
      replaceCurrentListing: replaceCurrentListing || serverChanged,
    );
  }

  Future<void> _silentReloadFromCache() async {
    final serverId = _serverId;
    if (serverId == null) return;
    final targetPath = state.path;
    final gen = _loadGeneration;
    final repository = ref.read(coreRepositoryProvider);
    try {
      final page = await repository.listDirectory(
        serverId: serverId,
        path: targetPath,
        page: 1,
        perPage: _pageSize,
        refresh: false,
      );
      if (!ref.mounted ||
          gen != _loadGeneration ||
          _serverId != serverId ||
          state.path != targetPath ||
          state.isSearching) {
        return;
      }
      final sorted = await _sortedAsync(page.entries);
      if (!ref.mounted ||
          gen != _loadGeneration ||
          _serverId != serverId ||
          state.path != targetPath ||
          state.isSearching) {
        return;
      }
      state = state.copyWith(
        entries: sorted,
        page: page.page,
        total: page.total,
        hasMore: page.hasMore,
        fromCache: page.fromCache,
      );
    } catch (_) {
      // Background SWR reload errors are non-fatal; keep existing listing.
    }
  }

  /// Loads [path] (defaults to the current one).
  ///
  /// Uses commit-on-success semantics when navigating from an already-loaded
  /// directory on the same server: [BrowserState.path], [BrowserState.entries],
  /// and search state remain intact until `listDirectory` succeeds, while
  /// [BrowserState.pendingTargetPath] tracks the in-flight or failed target.
  Future<bool> load({
    String? path,
    bool refresh = false,
    String? password,
    bool replaceCurrentListing = false,
  }) async {
    final gen = ++_loadGeneration;
    final target = path ?? state.path;
    final serverId = _serverId;
    if (serverId == null) {
      _loadedServerId = null;
      state = state.copyWith(
        entries: const <FileEntry>[],
        hasLoaded: false,
        isLoading: false,
        isLoadingMore: false,
        page: 1,
        total: 0,
        hasMore: false,
        isSearching: false,
        searchKeyword: '',
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
        clearError: true,
      );
      return false;
    }
    final sameDir =
        normalizeBoundaryPath(target) == normalizeBoundaryPath(state.path);
    final effectiveReplace =
        replaceCurrentListing ||
        !state.hasLoaded ||
        (_loadedServerId != null && _loadedServerId != serverId);
    final isBranchA = !effectiveReplace && !sameDir;

    final priorDirectThumbs = (refresh && !effectiveReplace)
        ? <String>[
            for (final e in state.entries)
              if (e.thumbUrl != null && e.thumbUrl!.isNotEmpty) e.thumbUrl!,
          ]
        : const <String>[];

    if (effectiveReplace) {
      _loadedServerId = null;
      state = state.copyWith(
        path: target,
        entries: const <FileEntry>[],
        hasLoaded: false,
        isLoading: true,
        isLoadingMore: false,
        page: 1,
        total: 0,
        hasMore: false,
        isSearching: false,
        searchKeyword: '',
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
        clearError: true,
      );
    } else if (isBranchA) {
      state = state.copyWith(
        isLoading: true,
        isLoadingMore: false,
        clearError: true,
        requiresPassword: false,
        requires2fa: false,
        pendingTargetPath: target,
      );
    } else {
      state = state.copyWith(
        isLoading: true,
        isLoadingMore: false,
        clearError: true,
        requiresPassword: false,
        requires2fa: false,
        clearPendingTarget: true,
      );
    }

    final repository = ref.read(coreRepositoryProvider);
    try {
      final page = await repository.listDirectory(
        serverId: serverId,
        path: target,
        page: 1,
        perPage: _pageSize,
        refresh: refresh,
        password: password,
      );
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return false;
      }
      final sorted = await _sortedAsync(page.entries);
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return false;
      }
      _loadedServerId = serverId;
      state = state.copyWith(
        path: page.path,
        entries: sorted,
        page: page.page,
        total: page.total,
        hasMore: page.hasMore,
        hasLoaded: true,
        isLoading: false,
        isLoadingMore: false,
        isSearching: false,
        searchKeyword: '',
        fromCache: page.fromCache,
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
        clearError: true,
      );
      if (refresh) {
        ref
            .read(artworkCacheEpochProvider.notifier)
            .invalidate(
              serverId: serverId,
              dirPrefix: page.path,
              directUrls: <String>[
                ...priorDirectThumbs,
                for (final e in sorted)
                  if (e.thumbUrl != null && e.thumbUrl!.isNotEmpty) e.thumbUrl!,
              ],
            );
        ref.read(storageSpaceEpochProvider.notifier).bump(serverId);
        if (serverId == kLocalServerId) {
          ref.invalidate(localRootsProvider);
        }
      }
      if (_isPrimary) {
        ref.read(appSettingsProvider.notifier).setLastVisitedPath(page.path);
      }
      return true;
    } catch (error) {
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return false;
      }
      final message = error.toString();
      final isPwd = message.contains('[PASSWORD_REQUIRED]');
      final is2fa = message.contains('[TWO_FACTOR_REQUIRED]');
      if (isBranchA) {
        state = state.copyWith(
          isLoading: false,
          isLoadingMore: false,
          errorMessage: message,
          requiresPassword: isPwd,
          requires2fa: is2fa,
          pendingTargetPath: target,
        );
      } else {
        state = state.copyWith(
          isLoading: false,
          isLoadingMore: false,
          errorMessage: message,
          requiresPassword: isPwd,
          requires2fa: is2fa,
          clearPendingTarget: true,
        );
      }
      return false;
    }
  }

  /// Fetches and appends the next page when [BrowserState.hasMore] is true.
  Future<void> loadMore() async {
    if (state.isLoading || state.isLoadingMore || !state.hasMore) return;
    final serverId = _serverId;
    if (serverId == null) return;
    final gen = _loadGeneration;
    final nextPage = state.page + 1;
    final targetPath = state.path;
    state = state.copyWith(isLoadingMore: true);
    final repository = ref.read(coreRepositoryProvider);
    try {
      final page = state.isSearching
          ? await repository.searchFiles(
              serverId: serverId,
              parent: targetPath,
              keyword: state.searchKeyword,
              page: nextPage,
              perPage: _pageSize,
            )
          : await repository.listDirectory(
              serverId: serverId,
              path: targetPath,
              page: nextPage,
              perPage: _pageSize,
              refresh: false,
            );
      if (!ref.mounted ||
          gen != _loadGeneration ||
          _serverId != serverId ||
          state.path != targetPath) {
        return;
      }
      final existingPaths = <String>{for (final e in state.entries) e.path};
      final merged = <FileEntry>[
        ...state.entries,
        for (final e in page.entries)
          if (existingPaths.add(e.path)) e,
      ];
      final sorted = await _sortedAsync(merged);
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return;
      }
      state = state.copyWith(
        entries: sorted,
        page: page.page,
        total: page.total,
        hasMore: page.hasMore && page.entries.isNotEmpty,
        isLoadingMore: false,
      );
    } catch (error) {
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return;
      }
      state = state.copyWith(
        isLoadingMore: false,
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
    }
  }

  /// Hydrates the complete directory listing for client-side A–Z natural bucket
  /// filtering on large paginated folders (so Chinese/Japanese titles sitting on
  /// later server pages are included immediately).
  Future<void> loadAllForFilter() async {
    if (state.isLoading ||
        state.isLoadingMore ||
        !state.hasMore ||
        state.isSearching) {
      return;
    }
    final serverId = _serverId;
    if (serverId == null) return;
    final gen = _loadGeneration;
    final targetPath = state.path;
    state = state.copyWith(isLoadingMore: true);
    final repository = ref.read(coreRepositoryProvider);
    try {
      final full = await repository.listDirectory(
        serverId: serverId,
        path: targetPath,
        page: 1,
        perPage: 0,
        refresh: false,
      );
      if (!ref.mounted ||
          gen != _loadGeneration ||
          _serverId != serverId ||
          state.path != targetPath) {
        return;
      }
      final existingPaths = <String>{for (final e in full.entries) e.path};
      final merged = <FileEntry>[
        ...full.entries,
        for (final e in state.entries)
          if (existingPaths.add(e.path)) e,
      ];
      final effectiveTotal = full.total > merged.length
          ? full.total
          : merged.length;
      final sorted = await _sortedAsync(merged);
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return;
      }
      state = state.copyWith(
        entries: sorted,
        page: full.page,
        total: effectiveTotal,
        hasMore: full.hasMore && merged.length < effectiveTotal,
        isLoadingMore: false,
      );
      // Graceful fallback if a remote provider still paginated `perPage: 0`.
      var safety = 0;
      while (ref.mounted &&
          gen == _loadGeneration &&
          _serverId == serverId &&
          state.path == targetPath &&
          state.hasMore &&
          safety < 50) {
        safety += 1;
        final beforeLen = state.entries.length;
        await loadMore();
        if (!ref.mounted ||
            state.errorMessage != null ||
            state.entries.length <= beforeLen) {
          break;
        }
      }
    } catch (_) {
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return;
      }
      state = state.copyWith(isLoadingMore: false);
    }
  }

  /// Enters a sub-directory.
  Future<bool> enterDirectory(FileEntry entry) {
    if (!entry.isDir) return Future<bool>.value(false);
    return load(path: entry.path);
  }

  /// Navigates to an absolute path.
  Future<bool> navigateTo(String path, {bool replaceCurrentListing = false}) =>
      load(path: path, replaceCurrentListing: replaceCurrentListing);

  /// Restores a previously captured tab [snapshot] immediately without
  /// triggering a redundant network fetch, invalidating any in-flight load
  /// from the previous tab.
  void restoreSnapshot(BrowserState snapshot) {
    _loadGeneration += 1;
    _loadedServerId = _serverId;
    state = snapshot.copyWith(
      hasLoaded: snapshot.hasLoaded || snapshot.entries.isNotEmpty,
      isLoading: false,
      isLoadingMore: false,
      clearError: true,
      clearPendingTarget: true,
      requiresPassword: false,
      requires2fa: false,
    );
  }

  /// Goes one level up (respecting Android local storage volume boundaries).
  Future<bool> goUp() {
    final parent = resolveSafeParentPath(
      serverId: _serverId,
      currentPath: state.path,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
    );
    if (parent == null) return Future<bool>.value(false);
    return load(path: parent);
  }

  /// Re-reads the current directory, bypassing the cache.
  Future<bool> refresh() => load(path: state.path, refresh: true);

  /// Sorts by [field], flipping the direction when it is already active.
  void sortBy(SortField field) {
    final ascending = state.sortField == field ? !state.ascending : true;
    final gen = _loadGeneration;
    state = state.copyWith(sortField: field, ascending: ascending);
    if (_isPrimary) {
      ref
          .read(appSettingsProvider.notifier)
          .setBrowserSort(field: field.name, ascending: ascending);
    }
    final entriesSnapshot = state.entries;
    _sortedAsync(entriesSnapshot, field: field, ascending: ascending)
        .then((sorted) {
          if (!ref.mounted ||
              gen != _loadGeneration ||
              state.sortField != field ||
              state.ascending != ascending) {
            return;
          }
          state = state.copyWith(entries: sorted);
        })
        .catchError((Object _) {
          // Non-fatal: keep existing entry order if async sort throws.
        });
  }

  /// Runs a server-side search under the current directory.
  Future<void> search(String keyword) async {
    final trimmed = keyword.trim();
    final serverId = _serverId;
    if (serverId == null) return;
    if (trimmed.isEmpty) {
      await load(path: state.path);
      return;
    }
    final gen = ++_loadGeneration;
    state = state.copyWith(
      isLoading: true,
      clearError: true,
      clearPendingTarget: true,
      requiresPassword: false,
      requires2fa: false,
    );
    final repository = ref.read(coreRepositoryProvider);
    try {
      final page = await repository.searchFiles(
        serverId: serverId,
        parent: state.path,
        keyword: trimmed,
        page: 1,
        perPage: _pageSize,
      );
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return;
      }
      final sorted = await _sortedAsync(page.entries);
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return;
      }
      state = state.copyWith(
        entries: sorted,
        page: page.page,
        total: page.total,
        hasMore: page.hasMore,
        isLoading: false,
        isSearching: true,
        searchKeyword: trimmed,
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
        clearError: true,
      );
    } catch (error) {
      if (!ref.mounted || gen != _loadGeneration || _serverId != serverId) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
    }
  }

  /// Leaves search mode and restores the directory listing.
  Future<bool> clearSearch() => load(path: state.path);

  /// Creates a folder inside the current directory.
  Future<bool> createFolder(String name) async {
    final serverId = _serverId;
    final trimmed = name.trim();
    if (serverId == null || trimmed.isEmpty) return false;
    final repository = ref.read(coreRepositoryProvider);
    try {
      await repository.createFolder(
        serverId: serverId,
        path: _join(state.path, trimmed),
      );
      if (!ref.mounted) return true;
      await refresh();
      await _refreshOppositePaneIfAffected(
        serverId: serverId,
        affectedDirs: <String>[state.path],
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
      return false;
    }
  }

  /// Renames an entry.
  Future<bool> rename(FileEntry entry, String newName) async {
    final serverId = _serverId;
    final trimmed = newName.trim();
    if (serverId == null || trimmed.isEmpty) return false;
    final repository = ref.read(coreRepositoryProvider);
    try {
      await repository.renameItem(
        serverId: serverId,
        path: entry.path,
        newName: trimmed,
      );
      if (!ref.mounted) return true;
      final parentDir = entry.path.isNotEmpty
          ? p.posix.dirname(entry.path)
          : state.path;
      await refresh();
      await _refreshOppositePaneIfAffected(
        serverId: serverId,
        affectedDirs: <String>[
          state.path,
          (parentDir.isEmpty || parentDir == '.') ? '/' : parentDir,
        ],
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
      return false;
    }
  }

  /// Copies [names] from [srcDir] into [dstDir] via server-side API and reloads.
  Future<bool> copyItems({
    required String srcDir,
    required String dstDir,
    required List<String> names,
  }) async {
    final serverId = _serverId;
    if (serverId == null || names.isEmpty) return false;
    try {
      await ref
          .read(coreRepositoryProvider)
          .copyItems(
            serverId: serverId,
            srcDir: srcDir,
            dstDir: dstDir,
            names: names,
          );
      if (!ref.mounted) return true;
      await refresh();
      await _refreshOppositePaneIfAffected(
        serverId: serverId,
        affectedDirs: <String>[dstDir],
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
      return false;
    }
  }

  /// Moves [names] from [srcDir] into [dstDir] via server-side API and reloads.
  Future<bool> moveItems({
    required String srcDir,
    required String dstDir,
    required List<String> names,
  }) async {
    final serverId = _serverId;
    if (serverId == null || names.isEmpty) return false;
    try {
      await ref
          .read(coreRepositoryProvider)
          .moveItems(
            serverId: serverId,
            srcDir: srcDir,
            dstDir: dstDir,
            names: names,
          );
      if (!ref.mounted) return true;
      await refresh();
      await _refreshOppositePaneIfAffected(
        serverId: serverId,
        affectedDirs: <String>[srcDir, dstDir],
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
      return false;
    }
  }

  /// Unified 4-way transfer with explicit per-item conflict resolutions
  /// (`srcName`, `dstName`, `overwrite`).
  ///
  /// Returns the number of background transfer tasks queued (`0` for instant
  /// same-site copy/move), or `-1` on error.
  Future<int> transferResolvedItemsTo({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  }) async {
    if (items.isEmpty) return 0;
    try {
      final tasks = await ref
          .read(coreRepositoryProvider)
          .transferItemsResolved(
            srcServerId: srcServerId,
            srcDir: srcDir,
            dstServerId: dstServerId,
            dstDir: dstDir,
            items: items,
            isMove: isMove,
          );
      if (!ref.mounted) return tasks.length;
      if (tasks.isNotEmpty) {
        await ref.read(transferListProvider.notifier).reload();
      } else {
        ref
            .read(artworkCacheEpochProvider.notifier)
            .invalidate(serverId: dstServerId, dirPrefix: dstDir);
        ref.read(storageSpaceEpochProvider.notifier).bump(dstServerId);
        if (isMove) {
          ref
              .read(artworkCacheEpochProvider.notifier)
              .invalidate(serverId: srcServerId, dirPrefix: srcDir);
          if (srcServerId != dstServerId) {
            ref.read(storageSpaceEpochProvider.notifier).bump(srcServerId);
          }
        }
        if (srcServerId == _serverId || dstServerId == _serverId) {
          await refresh();
        }
        // Keep the opposite split pane synchronized after instant transfers
        // without relying on imperative refresh ticks.
        await _refreshOppositePaneIfAffected(
          serverId: dstServerId,
          affectedDirs: <String>[dstDir],
        );
        if (isMove) {
          await _refreshOppositePaneIfAffected(
            serverId: srcServerId,
            affectedDirs: <String>[srcDir],
          );
        }
      }
      return tasks.length;
    } catch (error) {
      if (!ref.mounted) return -1;
      state = state.copyWith(
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
      return -1;
    }
  }

  /// Unified 4-way transfer (Same-site / Local <-> Remote / Cross-site Relay).
  ///
  /// Returns the number of background transfer tasks queued (`0` for instant
  /// same-site copy/move), or `-1` on error.
  Future<int> transferItemsTo({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
    required bool isMove,
  }) async {
    if (names.isEmpty) return 0;
    try {
      final tasks = await ref
          .read(coreRepositoryProvider)
          .transferItems(
            srcServerId: srcServerId,
            srcDir: srcDir,
            dstServerId: dstServerId,
            dstDir: dstDir,
            names: names,
            isMove: isMove,
          );
      if (!ref.mounted) return tasks.length;
      if (tasks.isNotEmpty) {
        await ref.read(transferListProvider.notifier).reload();
      } else {
        await refresh();
        await _refreshOppositePaneIfAffected(
          serverId: dstServerId,
          affectedDirs: <String>[dstDir],
        );
        if (isMove) {
          await _refreshOppositePaneIfAffected(
            serverId: srcServerId,
            affectedDirs: <String>[srcDir],
          );
        }
      }
      return tasks.length;
    } catch (error) {
      if (!ref.mounted) return -1;
      state = state.copyWith(
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
      return -1;
    }
  }

  /// Pastes items from [remoteClipboardProvider] into the current directory,
  /// transparently supporting Same-Site, Local <-> Remote, and Cross-Site Relay.
  Future<bool> pasteFromClipboard() async {
    final clip = ref.read(remoteClipboardProvider);
    final dstServerId = _serverId;
    if (clip == null || dstServerId == null) {
      return false;
    }
    final dstDir = state.path;
    final groups = clip.entriesByDir;
    var totalQueued = 0;
    for (final group in groups.entries) {
      if (clip.serverId == dstServerId && clip.isCut && group.key == dstDir) {
        continue;
      }
      final queued = await transferItemsTo(
        srcServerId: clip.serverId,
        srcDir: group.key,
        dstServerId: dstServerId,
        dstDir: dstDir,
        names: group.value,
        isMove: clip.isCut,
      );
      if (queued < 0) return false;
      totalQueued += queued;
    }
    if (clip.isCut && ref.mounted) {
      ref.read(remoteClipboardProvider.notifier).clear();
    }
    if (totalQueued > 0 && ref.mounted) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    return true;
  }

  /// Deletes entries using each entry's actual parent directory so search-mode
  /// results from nested folders never target the wrong file in `state.path`.
  Future<bool> delete(List<FileEntry> entries) async {
    final serverId = _serverId;
    if (serverId == null || entries.isEmpty) return false;
    final repository = ref.read(coreRepositoryProvider);
    final grouped = <String, List<String>>{};
    for (final entry in entries) {
      final rawParent = entry.path.isNotEmpty
          ? p.posix.dirname(entry.path)
          : state.path;
      final parentDir = (rawParent.isEmpty || rawParent == '.')
          ? '/'
          : rawParent;
      grouped.putIfAbsent(parentDir, () => <String>[]).add(entry.name);
    }
    try {
      for (final group in grouped.entries) {
        await repository.deleteItems(
          serverId: serverId,
          dirPath: group.key,
          names: group.value,
        );
      }
      if (!ref.mounted) return true;
      await refresh();
      await _refreshOppositePaneIfAffected(
        serverId: serverId,
        affectedDirs: grouped.keys,
      );
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(
        errorMessage: error.toString(),
        clearPendingTarget: true,
        requiresPassword: false,
        requires2fa: false,
      );
      return false;
    }
  }

  /// Synchronizes the opposite split pane whenever a mutation in this pane
  /// touches the directory currently displayed there.
  Future<void> _refreshOppositePaneIfAffected({
    required String serverId,
    required Iterable<String> affectedDirs,
  }) async {
    if (!ref.mounted) return;
    final otherPane = _isPrimary
        ? BrowserPaneId.secondary
        : BrowserPaneId.primary;
    final otherServerId = ref.read(paneServerIdProvider(otherPane));
    if (otherServerId == null || otherServerId != serverId) return;
    final otherState = ref.read(directoryPaneProvider(otherPane));
    if (otherState.isSearching) return;
    final otherNorm = normalizeBoundaryPath(otherState.path);
    final matches = affectedDirs.any(
      (dir) => normalizeBoundaryPath(dir) == otherNorm,
    );
    if (matches) {
      await ref.read(directoryPaneProvider(otherPane).notifier).refresh();
    }
  }

  /// Submits the password of a protected directory.
  Future<bool> submitFolderPassword(String password) {
    return load(
      path: state.effectiveErrorPath,
      refresh: true,
      password: password,
    );
  }

  /// Retries the last failed commit-on-success navigation target when present;
  /// otherwise refreshes the current directory.
  Future<bool> retryLastFailedTarget() {
    final pending = state.pendingTargetPath;
    if (pending != null && pending.isNotEmpty) {
      return load(path: pending, refresh: true);
    }
    return refresh();
  }

  /// Clears the last error and any pending navigation / auth flags.
  void dismissError() {
    if (state.errorMessage == null &&
        !state.requiresPassword &&
        !state.requires2fa &&
        state.pendingTargetPath == null) {
      return;
    }
    state = state.copyWith(
      clearError: true,
      clearPendingTarget: true,
      requiresPassword: false,
      requires2fa: false,
    );
  }

  Future<List<FileEntry>> _sortedAsync(
    List<FileEntry> entries, {
    SortField? field,
    bool? ascending,
  }) async {
    if (entries.length <= 1) return entries;
    final sortField = field ?? state.sortField;
    final asc = ascending ?? state.ascending;
    final sortKey = switch (sortField) {
      SortField.name => 'name',
      SortField.size => 'size',
      SortField.modifiedAt => 'modified_at',
    };
    final locale = ref.read(sortLocaleProvider);
    return ref
        .read(coreRepositoryProvider)
        .sortFileEntriesAsync(
          entries: entries,
          sortBy: sortKey,
          ascending: asc,
          locale: locale,
        );
  }

  static String _join(String parent, String child) {
    if (parent == '/') return '/$child';
    return '$parent/$child';
  }
}

/// Backward-compatible alias for [DirectoryPaneNotifier].
typedef BrowserNotifier = DirectoryPaneNotifier;

/// Independent directory state family keyed by [BrowserPaneId].
final directoryPaneProvider =
    NotifierProvider.family<DirectoryPaneNotifier, BrowserState, BrowserPaneId>(
      DirectoryPaneNotifier.new,
    );

/// Primary browser state (100% source-compatible alias to `directoryPaneProvider(primary)`).
final browserProvider = directoryPaneProvider(BrowserPaneId.primary);

/// Synchronous effective permissions for the currently viewed directory of [paneId].
final paneDirectoryPermissionsProvider =
    Provider.family<AccountPermissions, BrowserPaneId>((ref, paneId) {
      final serverId = ref.watch(paneServerIdProvider(paneId));
      if (serverId == null) return defaultAccountPermissions;
      if (serverId == kLocalServerId) {
        final currentPath = ref.watch(
          directoryPaneProvider(paneId).select((s) => s.path),
        );
        return ref
                .watch(
                  pathPermissionsProvider((
                    serverId: kLocalServerId,
                    path: currentPath,
                  )),
                )
                .value ??
            loadingReadOnlyPermissions;
      }
      return ref.watch(serverPermissionsProvider(serverId)).value ??
          loadingReadOnlyPermissions;
    });

/// Synchronous effective permissions for the currently viewed directory.
///
/// Mirrors [activeServerPermissionsProvider] for remote sites and reflects real
/// host filesystem writability when browsing local storage (`kLocalServerId`).
final activeDirectoryPermissionsProvider = Provider<AccountPermissions>(
  (ref) => ref.watch(paneDirectoryPermissionsProvider(BrowserPaneId.primary)),
);

/// True if pasting [clip] into [activeServerId] is allowed under [activePerms].
bool canPasteRemoteClipboard({
  required RemoteClipboardState? clip,
  required String? activeServerId,
  required AccountPermissions activePerms,
}) {
  if (clip == null || activeServerId == null) return false;
  return canAcceptTransferInto(
    srcServerId: clip.serverId,
    dstServerId: activeServerId,
    isMove: clip.isCut,
    dstPerms: activePerms,
  );
}
