import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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
  static FavoriteItem fromJson(Map<String, dynamic> json) => FavoriteItem(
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
  static HistoryItem fromJson(Map<String, dynamic> json) => HistoryItem(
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
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final favs = (map['favorites'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(FavoriteItem.fromJson)
        .toList(growable: false);
    final hist = (map['history'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(HistoryItem.fromJson)
        .toList(growable: false);
    return LibraryState(
      favorites: favs,
      history: hist,
      historyEnabled: map['historyEnabled'] as bool? ?? true,
    );
  }
}

/// Persistence abstraction (atomic disk JSON in production, in-memory in tests).
abstract interface class LibraryStorage {
  /// Loads the persisted state if available.
  Future<LibraryState?> read();

  /// Persists [state].
  Future<void> write(LibraryState state);
}

/// Disk-backed atomic JSON storage under the OS app-support directory.
class FileLibraryStorage implements LibraryStorage {
  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'orbis_library.json'));
  }

  @override
  Future<LibraryState?> read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return null;
      return LibraryState.fromJsonString(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(LibraryState state) async {
    try {
      final file = await _file();
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(state.toJsonString(), flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      // Non-fatal in sandbox/headless environments without path_provider.
    }
  }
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

/// Manages persisted Favorites and privacy-respecting History.
class LibraryNotifier extends Notifier<LibraryState> {
  static const int _maxHistory = 50;

  @override
  LibraryState build() {
    unawaited(_hydrate());
    return const LibraryState();
  }

  Future<void> _hydrate() async {
    final loaded = await ref.read(libraryStorageProvider).read();
    if (loaded != null && ref.mounted) {
      state = loaded;
    }
  }

  void _persist() {
    unawaited(ref.read(libraryStorageProvider).write(state));
  }

  /// Stars or unstars [entry] for [serverId].
  void toggleFavorite({required String serverId, required FileEntry entry}) {
    final exists = state.favorites.any(
      (f) => f.serverId == serverId && f.path == entry.path,
    );
    final next = exists
        ? state.favorites
              .where((f) => !(f.serverId == serverId && f.path == entry.path))
              .toList(growable: false)
        : <FavoriteItem>[
            FavoriteItem(
              serverId: serverId,
              path: entry.path,
              name: entry.name,
              isDir: entry.isDir,
              fileType: entry.fileType,
              pinnedAt: DateTime.now().millisecondsSinceEpoch,
            ),
            ...state.favorites,
          ];
    state = state.copyWith(favorites: next);
    _persist();
  }

  /// Records a file visit when [LibraryState.historyEnabled] is true.
  void recordVisit({required String serverId, required FileEntry entry}) {
    if (!state.historyEnabled || entry.isDir) return;
    final filtered = state.history
        .where((h) => !(h.serverId == serverId && h.path == entry.path))
        .toList(growable: false);
    final next = <HistoryItem>[
      HistoryItem(
        serverId: serverId,
        path: entry.path,
        name: entry.name,
        fileType: entry.fileType,
        visitedAt: DateTime.now().millisecondsSinceEpoch,
        size: entry.size,
      ),
      ...filtered,
    ].take(_maxHistory).toList(growable: false);
    state = state.copyWith(history: next);
    _persist();
  }

  /// Enables or disables history recording.
  void setHistoryEnabled(bool enabled) {
    state = state.copyWith(historyEnabled: enabled);
    _persist();
  }

  /// Wipes all recorded history items immediately.
  void clearHistory() {
    state = state.copyWith(history: const <HistoryItem>[]);
    _persist();
  }
}

/// Global Favorites & History provider.
final libraryProvider = NotifierProvider<LibraryNotifier, LibraryState>(
  LibraryNotifier.new,
);
