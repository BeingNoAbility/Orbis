import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const int _maxCoverCacheEntries = 240;
const int _maxConcurrentArtworkResolves = 4;
const Duration _negativeArtworkCacheTtl = Duration(seconds: 60);
const Duration _positiveArtworkCacheTtl = Duration(minutes: 10);

class _ArtworkCacheEntry {
  const _ArtworkCacheEntry(this.url, this.cachedAt);

  final String? url;
  final DateTime cachedAt;

  bool isExpired(DateTime now) {
    final ttl = url == null
        ? _negativeArtworkCacheTtl
        : _positiveArtworkCacheTtl;
    return now.difference(cachedAt) >= ttl;
  }
}

/// Lightweight async semaphore bounding concurrent artwork/cover IPC calls
/// so scrolling a 500-item media directory never floods the proxy or NAS.
class ArtworkResolveSemaphore {
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  /// Runs [action] once a concurrency slot is available.
  Future<T> run<T>(Future<T> Function() action) async {
    if (_active >= _maxConcurrentArtworkResolves) {
      final waiter = Completer<void>();
      _waiters.addLast(waiter);
      await waiter.future;
    }
    _active += 1;
    try {
      return await action();
    } finally {
      _active -= 1;
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      }
    }
  }
}

/// Shared concurrency limiter for cover/inline artwork resolution.
final ArtworkResolveSemaphore artworkResolveSemaphore =
    ArtworkResolveSemaphore();

/// Bounded TTL + LRU session cache for resolved local folder covers & inline
/// image preview URLs (`serverId:kind:path` -> URL or `null`).
final LinkedHashMap<String, _ArtworkCacheEntry> _artworkUrlCache =
    LinkedHashMap<String, _ArtworkCacheEntry>();

String _normalizeArtworkPath(String raw) {
  final trimmed = raw.trim().replaceAll('\\', '/');
  if (trimmed.isEmpty || trimmed == '/') return '/';
  final withSlash = trimmed.startsWith('/') ? trimmed : '/$trimmed';
  return withSlash.length > 1 && withSlash.endsWith('/')
      ? withSlash.substring(0, withSlash.length - 1)
      : withSlash;
}

bool _artworkPathMatchesPrefix(String entryPath, String prefix) {
  final normPath = _normalizeArtworkPath(entryPath);
  final normPrefix = _normalizeArtworkPath(prefix);
  if (normPrefix == '/') return true;
  return normPath == normPrefix || normPath.startsWith('$normPrefix/');
}

/// True when [key] exists in the artwork cache and has not expired.
bool artworkCacheContainsFresh(String key) {
  final entry = _artworkUrlCache[key];
  if (entry == null) return false;
  if (entry.isExpired(DateTime.now())) {
    _artworkUrlCache.remove(key);
    return false;
  }
  return true;
}

/// Reads and promotes [key] in the LRU cache, returning `null` if absent or expired.
String? artworkCacheGet(String key) {
  final entry = _artworkUrlCache.remove(key);
  if (entry == null) return null;
  if (entry.isExpired(DateTime.now())) return null;
  _artworkUrlCache[key] = entry;
  return entry.url;
}

/// Inserts or updates [key] in the bounded LRU artwork cache.
void artworkCachePut(String key, String? value) {
  _artworkUrlCache.remove(key);
  _artworkUrlCache[key] = _ArtworkCacheEntry(value, DateTime.now());
  while (_artworkUrlCache.length > _maxCoverCacheEntries) {
    _artworkUrlCache.remove(_artworkUrlCache.keys.first);
  }
}

/// Removes a single [key] from the artwork cache (e.g. after image decode failure).
void artworkCacheRemove(String key) {
  _artworkUrlCache.remove(key);
}

void _evictImageUrl(String url) {
  if (url.isEmpty) return;
  try {
    unawaited(NetworkImage(url).evict());
    unawaited(ResizeImage(NetworkImage(url), width: 360).evict());
  } on StateError {
    // PaintingBinding is uninitialized in pure Dart unit tests.
  } on AssertionError {
    // PaintingBinding is uninitialized in pure Dart unit tests.
  }
}

/// Number of folder cover / inline preview URL mappings currently cached in RAM.
int get folderCoverCacheCount => _artworkUrlCache.length;

/// Clears the in-memory artwork URL cache (used by tests, site switch, or Cache Manager).
void clearFolderCoverCache() {
  for (final entry in _artworkUrlCache.values) {
    final u = entry.url;
    if (u != null && u.isNotEmpty) _evictImageUrl(u);
  }
  _artworkUrlCache.clear();
}

/// Signal payload emitted when artwork URL / bitmap caches are invalidated
/// (manual directory refresh, file mutations, or Cache Manager clear).
@immutable
class ArtworkCacheInvalidation {
  /// Creates an invalidation signal.
  const ArtworkCacheInvalidation({
    this.epoch = 0,
    this.serverId,
    this.dirPrefix,
  });

  /// Monotonically increasing invalidation counter.
  final int epoch;

  /// Optional affected server ID (`null` means all servers).
  final String? serverId;

  /// Optional affected directory prefix (`null` means whole server / global).
  final String? dirPrefix;

  /// Returns true when an artwork item at `(targetServerId, targetPath)` is affected.
  bool affects({required String? targetServerId, required String targetPath}) {
    if (epoch <= 0) return false;
    if (serverId != null && serverId != targetServerId) return false;
    if (dirPrefix == null) return true;
    return _artworkPathMatchesPrefix(targetPath, dirPrefix!);
  }
}

/// Riverpod notifier coordinating targeted artwork & bitmap cache invalidation
/// across Desktop, Mobile, TV, and Split Pane without flickering unrelated views.
class ArtworkCacheEpochNotifier extends Notifier<ArtworkCacheInvalidation> {
  @override
  ArtworkCacheInvalidation build() => const ArtworkCacheInvalidation();

  /// Evicts cached cover/image URLs matching `(serverId, dirPrefix)` (or all
  /// entries when omitted), evicts corresponding Flutter decoded bitmaps, and
  /// notifies mounted artwork widgets to re-resolve fresh artwork.
  void invalidate({
    String? serverId,
    String? dirPrefix,
    Iterable<String> directUrls = const <String>[],
  }) {
    final normPrefix = dirPrefix != null
        ? _normalizeArtworkPath(dirPrefix)
        : null;
    if (serverId == null && normPrefix == null) {
      clearFolderCoverCache();
    } else {
      final toRemove = <String>[];
      _artworkUrlCache.forEach((key, entry) {
        final firstColon = key.indexOf(':');
        if (firstColon <= 0) return;
        final keyServer = key.substring(0, firstColon);
        if (serverId != null && keyServer != serverId) return;
        final secondColon = key.indexOf(':', firstColon + 1);
        if (secondColon <= firstColon) return;
        final keyPath = key.substring(secondColon + 1);
        if (normPrefix == null ||
            _artworkPathMatchesPrefix(keyPath, normPrefix)) {
          toRemove.add(key);
          final u = entry.url;
          if (u != null && u.isNotEmpty) _evictImageUrl(u);
        }
      });
      for (final k in toRemove) {
        _artworkUrlCache.remove(k);
      }
    }
    for (final url in directUrls) {
      _evictImageUrl(url);
    }
    state = ArtworkCacheInvalidation(
      epoch: state.epoch + 1,
      serverId: serverId,
      dirPrefix: normPrefix,
    );
  }
}

/// Reactive invalidation channel observed by mounted artwork widgets.
final artworkCacheEpochProvider =
    NotifierProvider<ArtworkCacheEpochNotifier, ArtworkCacheInvalidation>(
      ArtworkCacheEpochNotifier.new,
    );
