import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/atomic_json_store.dart';
import 'package:orbis/src/rust/models.dart';

/// A starred/pinned folder or file saved by the user.
@immutable
class FavoriteItem {
  /// Creates a favorite entry.
  const FavoriteItem({
    required this.serverId,
    required this.path,
    required this.name,
    required this.isDir,
    required this.fileType,
    required this.pinnedAt,
  });

  /// Owning site id.
  final String serverId;

  /// Absolute virtual path on the site.
  final String path;

  /// Display name.
  final String name;

  /// True for directories.
  final bool isDir;

  /// Coarse file type.
  final FileType fileType;

  /// Unix milliseconds when pinned.
  final int pinnedAt;

  /// Converts to a synthetic [FileEntry] for artwork/preview reuse.
  FileEntry toFileEntry() => FileEntry(
    name: name,
    path: path,
    isDir: isDir,
    size: 0,
    modifiedAt: pinnedAt ~/ 1000,
    fileType: fileType,
  );

  /// Serializes to JSON map.
  Map<String, Object?> toJson() => <String, Object?>{
    'serverId': serverId,
    'path': path,
    'name': name,
    'isDir': isDir,
    'fileType': fileType.name,
    'pinnedAt': pinnedAt,
  };

  /// Deserializes from JSON map.
  static FavoriteItem fromJson(Map<String, Object?> json) => FavoriteItem(
    serverId: json['serverId'] as String? ?? '',
    path: json['path'] as String? ?? '/',
    name: json['name'] as String? ?? '',
    isDir: json['isDir'] as bool? ?? false,
    fileType: _parseFileType(json['fileType'] as String?),
    pinnedAt: (json['pinnedAt'] as num?)?.toInt() ?? 0,
  );
}

/// A recently opened file or media item (only recorded when history is enabled).
@immutable
class HistoryItem {
  /// Creates a history entry.
  const HistoryItem({
    required this.serverId,
    required this.path,
    required this.name,
    required this.fileType,
    required this.visitedAt,
    this.size = 0,
  });

  /// Owning site id.
  final String serverId;

  /// Absolute virtual path.
  final String path;

  /// Display name.
  final String name;

  /// Coarse file type.
  final FileType fileType;

  /// Unix milliseconds when last opened.
  final int visitedAt;

  /// File size in bytes when known.
  final int size;

  /// Converts to a synthetic [FileEntry] for opening/artwork.
  FileEntry toFileEntry() => FileEntry(
    name: name,
    path: path,
    isDir: false,
    size: size,
    modifiedAt: visitedAt ~/ 1000,
    fileType: fileType,
  );

  /// Serializes to JSON map.
  Map<String, Object?> toJson() => <String, Object?>{
    'serverId': serverId,
    'path': path,
    'name': name,
    'fileType': fileType.name,
    'visitedAt': visitedAt,
    'size': size,
  };

  /// Deserializes from JSON map.
  static HistoryItem fromJson(Map<String, Object?> json) => HistoryItem(
    serverId: json['serverId'] as String? ?? '',
    path: json['path'] as String? ?? '/',
    name: json['name'] as String? ?? '',
    fileType: _parseFileType(json['fileType'] as String?),
    visitedAt: (json['visitedAt'] as num?)?.toInt() ?? 0,
    size: (json['size'] as num?)?.toInt() ?? 0,
  );
}

FileType _parseFileType(String? raw) {
  for (final value in FileType.values) {
    if (value.name == raw) return value;
  }
  return FileType.other;
}

/// Immutable snapshot of the user's Favorites & History library.
@immutable
class LibraryState {
  /// Creates a library snapshot.
  const LibraryState({
    this.favorites = const <FavoriteItem>[],
    this.history = const <HistoryItem>[],
    this.historyEnabled = true,
  });

  /// Starred folders and files (newest first).
  final List<FavoriteItem> favorites;

  /// Recently opened items (newest first, capped at 50).
  final List<HistoryItem> history;

  /// Privacy toggle: when false, no new history items are recorded.
  final bool historyEnabled;

  /// Returns favorites scoped to [serverId].
  List<FavoriteItem> favoritesFor(String? serverId) {
    if (serverId == null) return favorites;
    return favorites
        .where((f) => f.serverId == serverId)
        .toList(growable: false);
  }

  /// Returns history scoped to [serverId].
  List<HistoryItem> historyFor(String? serverId) {
    if (serverId == null) return history;
    return history.where((h) => h.serverId == serverId).toList(growable: false);
  }

  /// Checks whether `(serverId, path)` is starred.
  bool isFavorite(String? serverId, String path) {
    if (serverId == null) return false;
    return favorites.any((f) => f.serverId == serverId && f.path == path);
  }

  /// Copy with overrides.
  LibraryState copyWith({
    List<FavoriteItem>? favorites,
    List<HistoryItem>? history,
    bool? historyEnabled,
  }) => LibraryState(
    favorites: favorites ?? this.favorites,
    history: history ?? this.history,
    historyEnabled: historyEnabled ?? this.historyEnabled,
  );

  /// Serializes to JSON string.
  String toJsonString() => jsonEncode(<String, Object?>{
    'historyEnabled': historyEnabled,
    'favorites': favorites.map((e) => e.toJson()).toList(growable: false),
    'history': history.map((e) => e.toJson()).toList(growable: false),
  });

  /// Deserializes from JSON string.
  static LibraryState fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<Object?, Object?>) {
      return const LibraryState();
    }
    final map = <String, Object?>{
      for (final entry in decoded.entries)
        if (entry.key is String) entry.key! as String: entry.value,
    };
    final favs = _decodeMapList(map['favorites'])
        .map(FavoriteItem.fromJson)
        .toList(growable: false);
    final hist = _decodeMapList(map['history'])
        .map(HistoryItem.fromJson)
        .toList(growable: false);
    return LibraryState(
      favorites: favs,
      history: hist,
      historyEnabled: map['historyEnabled'] as bool? ?? true,
    );
  }

  static Iterable<Map<String, Object?>> _decodeMapList(Object? raw) sync* {
    if (raw is! List<Object?>) return;
    for (final item in raw) {
      if (item is Map<Object?, Object?>) {
        yield <String, Object?>{
          for (final e in item.entries)
            if (e.key is String) e.key! as String: e.value,
        };
      }
    }
  }
}

/// Persistence abstraction (atomic disk JSON in production, in-memory in tests).
abstract interface class LibraryStorage {
  /// Loads the persisted state if available.
  Future<LibraryState?> read();

  /// Persists [state].
  Future<void> write(LibraryState state);
}

/// Disk-backed atomic JSON storage under the OS app-support directory with
/// single-slot coalesced serialized writes and unique temp files.
class FileLibraryStorage implements LibraryStorage {
  /// Optionally reuses a pre-resolved [supportDirectory] to avoid redundant
  /// platform-channel lookups at startup.
  FileLibraryStorage({this.supportDirectory})
    : _store = AtomicJsonStore<LibraryState>(
        fileName: 'orbis_library.json',
        encode: (state) => state.toJsonString(),
        decode: LibraryState.fromJsonString,
        supportDirectory: supportDirectory,
      );

  /// Optional pre-resolved application support directory.
  final Directory? supportDirectory;

  final AtomicJsonStore<LibraryState> _store;

  @override
  Future<LibraryState?> read() => _store.read();

  @override
  Future<void> write(LibraryState state) => _store.write(state);
}

/// In-memory storage for deterministic headless widget tests.
class MemoryLibraryStorage implements LibraryStorage {
  LibraryState? _stored;

  @override
  Future<LibraryState?> read() async => _stored;

  @override
  Future<void> write(LibraryState state) async {
    _stored = state;
  }
}

/// Storage backend provider (override with [MemoryLibraryStorage] in tests if needed).
final libraryStorageProvider = Provider<LibraryStorage>(
  (ref) => FileLibraryStorage(),
);

/// Optional pre-loaded library state injected by `main()` before `runApp()` so
/// early mobile file opens or favorites can never overwrite persisted data.
final initialLibraryStateProvider = Provider<LibraryState?>((ref) => null);

/// Manages persisted Favorites and privacy-respecting History.
class LibraryNotifier extends Notifier<LibraryState> {
  static const int _maxHistory = 50;

  bool _hydrated = false;
  int _hydrationGen = 0;
  final List<LibraryState Function(LibraryState)> _pendingMutations =
      <LibraryState Function(LibraryState)>[];

  @override
  LibraryState build() {
    final gen = ++_hydrationGen;
    _pendingMutations.clear();
    final preloaded = ref.watch(initialLibraryStateProvider);
    if (preloaded != null) {
      _hydrated = true;
      return preloaded;
    }
    _hydrated = false;
    final storage = ref.read(libraryStorageProvider);
    unawaited(_hydrate(gen, storage));
    return const LibraryState();
  }

  Future<void> _hydrate(int gen, LibraryStorage storage) async {
    final LibraryState? loaded;
    try {
      loaded = await storage.read();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('LibraryNotifier._hydrate read failed: $error');
      }
      // Preserve disk file on unexpected storage read failure instead of
      // allowing default state to overwrite persisted favorites/history.
      return;
    }
    if (gen != _hydrationGen || !ref.mounted) return;
    _hydrated = true;
    final queued = List<LibraryState Function(LibraryState)>.of(
      _pendingMutations,
    );
    _pendingMutations.clear();
    if (loaded != null) {
      var merged = loaded;
      for (final op in queued) {
        merged = op(merged);
      }
      state = merged;
      if (queued.isNotEmpty) {
        _persist();
      }
    } else if (queued.isNotEmpty) {
      // No pre-existing disk file; persist the optimistic mutations accumulated before hydration.
      _persist();
    }
  }

  void _applyMutation(LibraryState Function(LibraryState current) mutate) {
    final next = mutate(state);
    state = next;
    if (_hydrated) {
      _persist();
    } else {
      // Hold disk writes until `_hydrate()` finishes so an early cold-start
      // action can never wipe persisted favorites/history or bypass `historyEnabled: false`.
      _pendingMutations.add(mutate);
    }
  }

  void _persist() {
    if (!_hydrated) return;
    unawaited(ref.read(libraryStorageProvider).write(state));
  }

  /// Stars or unstars [entry] for [serverId].
  void toggleFavorite({required String serverId, required FileEntry entry}) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _applyMutation((cur) {
      final exists = cur.favorites.any(
        (f) => f.serverId == serverId && f.path == entry.path,
      );
      final next = exists
          ? cur.favorites
                .where((f) => !(f.serverId == serverId && f.path == entry.path))
                .toList(growable: false)
          : <FavoriteItem>[
              FavoriteItem(
                serverId: serverId,
                path: entry.path,
                name: entry.name,
                isDir: entry.isDir,
                fileType: entry.fileType,
                pinnedAt: nowMs,
              ),
              ...cur.favorites,
            ];
      return cur.copyWith(favorites: next);
    });
  }

  /// Records a file visit when [LibraryState.historyEnabled] is true.
  void recordVisit({required String serverId, required FileEntry entry}) {
    if (entry.isDir) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _applyMutation((cur) {
      if (!cur.historyEnabled) return cur;
      final filtered = cur.history
          .where((h) => !(h.serverId == serverId && h.path == entry.path))
          .toList(growable: false);
      final next = <HistoryItem>[
        HistoryItem(
          serverId: serverId,
          path: entry.path,
          name: entry.name,
          fileType: entry.fileType,
          visitedAt: nowMs,
          size: entry.size,
        ),
        ...filtered,
      ].take(_maxHistory).toList(growable: false);
      return cur.copyWith(history: next);
    });
  }

  /// Enables or disables history recording.
  void setHistoryEnabled(bool enabled) {
    _applyMutation((cur) => cur.copyWith(historyEnabled: enabled));
  }

  /// Wipes all recorded history items immediately.
  void clearHistory() {
    _applyMutation((cur) => cur.copyWith(history: const <HistoryItem>[]));
  }
}

/// Global Favorites & History provider.
final libraryProvider = NotifierProvider<LibraryNotifier, LibraryState>(
  LibraryNotifier.new,
);
