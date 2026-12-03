import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';

/// How the file list is ordered.
enum SortField { name, size, modifiedAt }

/// Everything the browser shell renders.
class BrowserState {
  /// Creates an immutable browser snapshot.
  const BrowserState({
    this.path = '/',
    this.entries = const <FileEntry>[],
    this.sortField = SortField.name,
    this.ascending = true,
    this.isLoading = false,
    this.errorMessage,
    this.isSearching = false,
    this.searchKeyword = '',
    this.requiresPassword = false,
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

  /// A load is in flight.
  final bool isLoading;

  /// Last error, carrying the `[PREFIX]` marker emitted by the core.
  final String? errorMessage;

  /// The list shows search results instead of a directory.
  final bool isSearching;

  /// Keyword of the active search.
  final String searchKeyword;

  /// The core answered `[PASSWORD_REQUIRED]` for [path].
  final bool requiresPassword;

  /// The listing was served from the SQLite cache.
  final bool fromCache;

  /// Whether the current directory is the virtual root.
  bool get isAtRoot => path == '/';

  /// Copy with selected overrides.
  BrowserState copyWith({
    String? path,
    List<FileEntry>? entries,
    SortField? sortField,
    bool? ascending,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
    bool? isSearching,
    String? searchKeyword,
    bool? requiresPassword,
    bool? fromCache,
  }) {
    return BrowserState(
      path: path ?? this.path,
      entries: entries ?? this.entries,
      sortField: sortField ?? this.sortField,
      ascending: ascending ?? this.ascending,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      isSearching: isSearching ?? this.isSearching,
      searchKeyword: searchKeyword ?? this.searchKeyword,
      requiresPassword: requiresPassword ?? this.requiresPassword,
      fromCache: fromCache ?? this.fromCache,
    );
  }
}

/// Drives the browser: navigation, sorting, search and mutations.
class BrowserNotifier extends Notifier<BrowserState> {
  @override
  BrowserState build() {
    // Kick off the initial load without blocking the synchronous build.
    Future<void>.microtask(load);
    return const BrowserState();
  }

  String? get _serverId => ref.read(activeServerIdProvider);

  /// Loads [path] (defaults to the current one).
  Future<void> load({
    String? path,
    bool refresh = false,
    String? password,
  }) async {
    final target = path ?? state.path;
    final serverId = _serverId;
    if (serverId == null) {
      state = state.copyWith(
        entries: const <FileEntry>[],
        isLoading: false,
        errorMessage: 'No server selected',
      );
      return;
    }
    state = state.copyWith(
      path: target,
      isLoading: true,
      clearError: true,
      isSearching: false,
      searchKeyword: '',
      requiresPassword: false,
    );
    final repository = ref.read(coreRepositoryProvider);
    try {
      final page = await repository.listDirectory(
        serverId: serverId,
        path: target,
        page: 1,
        perPage: 500,
        refresh: refresh,
        password: password,
      );
      if (!ref.mounted) return;
      state = state.copyWith(
        path: page.path,
        entries: _sorted(page.entries),
        isLoading: false,
        fromCache: page.fromCache,
        requiresPassword: false,
        clearError: true,
      );
    } catch (error) {
      if (!ref.mounted) return;
      final message = error.toString();
      state = state.copyWith(
        isLoading: false,
        errorMessage: message,
        requiresPassword: message.contains('[PASSWORD_REQUIRED]'),
      );
    }
  }

  /// Enters a sub-directory.
  Future<void> enterDirectory(FileEntry entry) {
    if (!entry.isDir) return Future<void>.value();
    return load(path: entry.path);
  }

  /// Navigates to an absolute path.
  Future<void> navigateTo(String path) => load(path: path);

  /// Goes one level up (no-op at the root).
  Future<void> goUp() {
    if (state.isAtRoot) return Future<void>.value();
    final segments = state.path.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return load(path: '/');
    segments.removeLast();
    final parent = segments.isEmpty ? '/' : '/${segments.join('/')}';
    return load(path: parent);
  }

  /// Re-reads the current directory, bypassing the cache.
  Future<void> refresh() => load(path: state.path, refresh: true);

  /// Sorts by [field], flipping the direction when it is already active.
  void sortBy(SortField field) {
    final ascending = state.sortField == field ? !state.ascending : true;
    state = state.copyWith(
      sortField: field,
      ascending: ascending,
      entries: _sorted(state.entries, field: field, ascending: ascending),
    );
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
    state = state.copyWith(isLoading: true, clearError: true);
    final repository = ref.read(coreRepositoryProvider);
    try {
      final page = await repository.searchFiles(
        serverId: serverId,
        parent: state.path,
        keyword: trimmed,
        page: 1,
        perPage: 200,
      );
      if (!ref.mounted) return;
      state = state.copyWith(
        entries: _sorted(page.entries),
        isLoading: false,
        isSearching: true,
        searchKeyword: trimmed,
        clearError: true,
      );
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(isLoading: false, errorMessage: error.toString());
    }
  }

  /// Leaves search mode and restores the directory listing.
  Future<void> clearSearch() => load(path: state.path);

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
      await refresh();
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(errorMessage: error.toString());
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
      await refresh();
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(errorMessage: error.toString());
      return false;
    }
  }

  /// Deletes entries from the current directory.
  Future<bool> delete(List<FileEntry> entries) async {
    final serverId = _serverId;
    if (serverId == null || entries.isEmpty) return false;
    final repository = ref.read(coreRepositoryProvider);
    try {
      await repository.deleteItems(
        serverId: serverId,
        dirPath: state.path,
        names: entries.map((entry) => entry.name).toList(growable: false),
      );
      await refresh();
      return true;
    } catch (error) {
      if (!ref.mounted) return false;
      state = state.copyWith(errorMessage: error.toString());
      return false;
    }
  }

  /// Submits the password of a protected directory.
  Future<void> submitFolderPassword(String password) {
    return load(path: state.path, refresh: true, password: password);
  }

  /// Clears the last error.
  void dismissError() {
    if (state.errorMessage == null) return;
    state = state.copyWith(clearError: true);
  }

  List<FileEntry> _sorted(
    List<FileEntry> entries, {
    SortField? field,
    bool? ascending,
  }) {
    final sortField = field ?? state.sortField;
    final asc = ascending ?? state.ascending;
    final sorted = [...entries];
    sorted.sort((a, b) {
      // Directories always float to the top, in both directions.
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      final comparison = switch (sortField) {
        SortField.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        SortField.size => a.size.compareTo(b.size),
        SortField.modifiedAt => a.modifiedAt.compareTo(b.modifiedAt),
      };
      return asc ? comparison : -comparison;
    });
    return List<FileEntry>.unmodifiable(sorted);
  }

  static String _join(String parent, String child) {
    if (parent == '/') return '/$child';
    return '$parent/$child';
  }
}

/// The browser state.
final browserProvider = NotifierProvider<BrowserNotifier, BrowserState>(
  BrowserNotifier.new,
);
