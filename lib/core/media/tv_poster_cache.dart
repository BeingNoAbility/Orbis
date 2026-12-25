import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/cache_directory_service.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Monotonic counter bumped whenever a TV Continue Watching poster is written
/// or cleared on disk so mounted [TvContinueWatchingCard]s reload immediately.
class TvPosterCacheEpochNotifier extends Notifier<int> {
  @override
  int build() => 0;

  /// Increments the poster cache epoch.
  void bump() => state += 1;
}

/// Global TV poster cache update signal.
final tvPosterCacheEpochProvider =
    NotifierProvider<TvPosterCacheEpochNotifier, int>(
      TvPosterCacheEpochNotifier.new,
    );

/// Bounded on-disk LRU poster cache (`<= 20 MiB`) for Android TV "Continue
/// Watching" cards under `<cacheRoot>/tv_posters/`.
///
/// Snapshots poster bytes at playback-save time (so videos lacking a sibling
/// `poster.jpg` still render artwork without keeping expiring signed URLs in
/// SQLite) and resolves canonical `coverPath` lazily on cache eviction.
class TvPosterCache {
  /// Creates a poster cache rooted under [cacheDirOverride], [customCacheDirReader],
  /// or the unified Orbis cache directory.
  TvPosterCache({
    this.maxBytes = kDefaultMaxBytes,
    this.maxSinglePosterBytes = kDefaultMaxSinglePosterBytes,
    this.cacheDirOverride,
    this.customCacheDirReader,
    this.urlFetcher,
    this.onCacheUpdated,
  });

  /// Default total disk budget (20 MiB).
  static const int kDefaultMaxBytes = 20 * 1024 * 1024;

  /// Maximum accepted byte length for a single poster image (4 MiB).
  static const int kDefaultMaxSinglePosterBytes = 4 * 1024 * 1024;

  static int _tmpCounter = 0;

  /// Total disk ceiling enforced via oldest-mtime LRU eviction.
  final int maxBytes;

  /// Maximum size accepted for a single cached poster.
  final int maxSinglePosterBytes;

  /// Optional override root directory (used in deterministic unit tests).
  final String? cacheDirOverride;

  /// Optional reader returning the user's configured custom cache directory.
  final String? Function()? customCacheDirReader;

  /// Optional custom URL fetcher override (used in deterministic unit tests).
  final Future<Uint8List?> Function(String url, Map<String, String> headers)?
  urlFetcher;

  /// Optional callback invoked after a poster is written to disk.
  final VoidCallback? onCacheUpdated;

  final Map<String, Future<File?>> _inFlight = <String, Future<File?>>{};

  /// Resolves the `tv_posters` directory without creating it synchronously.
  Directory resolveDirectory() {
    final root =
        cacheDirOverride ??
        CacheDirectoryService.effectiveCacheDirPath(
          customCacheDirReader?.call(),
        );
    return Directory(p.join(root, CacheDirectoryService.kTvPostersSubdir));
  }

  /// Deterministic safe cache filename for `(serverId, keyPath)`.
  static String cacheFileName(String serverId, String keyPath) {
    final digest = _fnv1a128Hex('$serverId\u0000$keyPath');
    return 'poster_$digest.img';
  }

  /// Looks up a cached poster on disk and asynchronously touches its
  /// modification timestamp for LRU accounting on hit.
  Future<File?> getCachedFile({
    required String serverId,
    required String keyPath,
  }) async {
    if (serverId.isEmpty || keyPath.isEmpty) return null;
    try {
      final file = File(
        p.join(resolveDirectory().path, cacheFileName(serverId, keyPath)),
      );
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      if (stat.size <= 0) {
        unawaited(file.delete().catchError((Object _) => file));
        return null;
      }
      unawaited(file.setLastModified(DateTime.now()).catchError((Object _) {}));
      return file;
    } on FileSystemException {
      return null;
    }
  }

  /// Writes poster [bytes] atomically under `(serverId, keyPath)` and enforces
  /// the [maxBytes] LRU disk budget.
  Future<File?> putBytes({
    required String serverId,
    required String keyPath,
    required Uint8List bytes,
  }) async {
    if (serverId.isEmpty ||
        keyPath.isEmpty ||
        bytes.isEmpty ||
        bytes.length > maxSinglePosterBytes) {
      return null;
    }
    try {
      final dir = resolveDirectory();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final target = File(p.join(dir.path, cacheFileName(serverId, keyPath)));
      final tmp = File(
        '${target.path}.${DateTime.now().microsecondsSinceEpoch}.${++_tmpCounter}.tmp',
      );
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(target.path);
      await evictIfNeeded();
      onCacheUpdated?.call();
      return target;
    } on FileSystemException catch (error) {
      if (kDebugMode) {
        debugPrint('TvPosterCache.putBytes failed: $error');
      }
      return null;
    }
  }

  Future<File?> _coalesce(String key, Future<File?> Function() work) {
    final existing = _inFlight[key];
    if (existing != null) return existing;
    final future = work();
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    });
  }

  /// Downloads [url] with a strict byte ceiling and stores it under
  /// `(serverId, keyPath)`, coalescing concurrent fetches for the same key.
  Future<File?> snapshotFromUrl({
    required String serverId,
    required String keyPath,
    required String url,
    Map<String, String> headers = const <String, String>{},
    String? allowInsecureTlsHost,
  }) {
    if (url.trim().isEmpty) return Future<File?>.value(null);
    final key = cacheFileName(serverId, keyPath);
    return _coalesce(key, () async {
      final cached = await getCachedFile(serverId: serverId, keyPath: keyPath);
      if (cached != null) return cached;
      final bytes = urlFetcher != null
          ? await urlFetcher!(url, headers)
          : await _defaultFetchUrl(
              url,
              headers,
              allowInsecureTlsHost: allowInsecureTlsHost,
            );
      if (bytes == null || bytes.isEmpty) return null;
      return putBytes(serverId: serverId, keyPath: keyPath, bytes: bytes);
    });
  }

  /// Resolves a local [File] for a Continue Watching item:
  /// 1. Checks LRU disk cache by `(serverId, remotePath)` then `(serverId, coverPath)`.
  /// 2. On cache miss with canonical [coverPath], reads local disk directly for
  ///    [kLocalServerId] or resolves a live stream URL via [repository] and caches.
  Future<File?> resolveForPlayback({
    required CoreRepository repository,
    required String serverId,
    required String remotePath,
    String? coverPath,
  }) async {
    final byMedia = await getCachedFile(
      serverId: serverId,
      keyPath: remotePath,
    );
    if (byMedia != null) return byMedia;

    final cleanCover = sanitizeCoverPath(coverPath);
    if (cleanCover == null) return null;

    final byCover = await getCachedFile(
      serverId: serverId,
      keyPath: cleanCover,
    );
    if (byCover != null) return byCover;

    final key = cacheFileName(serverId, cleanCover);
    return _coalesce(key, () async {
      final recheck = await getCachedFile(
        serverId: serverId,
        keyPath: cleanCover,
      );
      if (recheck != null) return recheck;
      if (serverId == kLocalServerId) {
        final osPath = _virtualLocalPathToOs(cleanCover);
        if (osPath.isEmpty) return null;
        final localFile = File(osPath);
        if (!await localFile.exists()) return null;
        final stat = await localFile.stat();
        if (stat.size <= 0 || stat.size > maxSinglePosterBytes) return null;
        final bytes = await localFile.readAsBytes();
        return putBytes(serverId: serverId, keyPath: cleanCover, bytes: bytes);
      }

      try {
        final url = await repository.resolvePassthroughUrl(
          serverId: serverId,
          path: cleanCover,
        );
        final bytes = urlFetcher != null
            ? await urlFetcher!(url, const <String, String>{})
            : await _defaultFetchUrl(url, const <String, String>{});
        if (bytes == null || bytes.isEmpty) return null;
        return await putBytes(
          serverId: serverId,
          keyPath: cleanCover,
          bytes: bytes,
        );
      } catch (error) {
        if (kDebugMode) {
          debugPrint('TvPosterCache.resolveForPlayback($cleanCover): $error');
        }
        return null;
      }
    });
  }

  /// Evicts oldest-modified cached posters until total disk usage is within
  /// [maxBytes].
  Future<void> evictIfNeeded() async {
    final dir = resolveDirectory();
    if (!await dir.exists()) return;
    final entries = <({File file, int size, DateTime modified})>[];
    var totalBytes = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      if (entity.path.endsWith('.tmp')) continue;
      try {
        final stat = await entity.stat();
        totalBytes += stat.size;
        entries.add((file: entity, size: stat.size, modified: stat.modified));
      } on FileSystemException {
        continue;
      }
    }
    if (totalBytes <= maxBytes) return;
    entries.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in entries) {
      if (totalBytes <= maxBytes) break;
      try {
        await entry.file.delete();
        totalBytes -= entry.size;
      } on FileSystemException {
        continue;
      }
    }
  }

  static const Set<String> _imageExts = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
  };

  static const List<String> _folderCoverStems = <String>[
    'poster',
    'cover',
    'folder',
    'fanart',
    'backdrop',
    'thumb',
  ];

  /// Picks a canonical sibling or folder cover virtual path (never a URL) from
  /// [directoryEntries] for [mediaPath], preferring an exact stem match over
  /// standard folder cover filenames (`poster.jpg`, `cover.jpg`, `folder.jpg`).
  static String? pickCanonicalCoverPath({
    required List<FileEntry> directoryEntries,
    required String mediaPath,
  }) {
    if (directoryEntries.isEmpty || mediaPath.trim().isEmpty) return null;
    final mediaStem = p.posix.basenameWithoutExtension(mediaPath).toLowerCase();
    String? folderCover;
    int? bestFolderPriority;

    for (final entry in directoryEntries) {
      if (entry.isDir) continue;
      final ext = p.posix.extension(entry.name).toLowerCase();
      if (!_imageExts.contains(ext)) continue;
      final stem = p.posix.basenameWithoutExtension(entry.name).toLowerCase();
      final cleanPath = sanitizeCoverPath(entry.path);
      if (cleanPath == null) continue;
      if (mediaStem.isNotEmpty &&
          (stem == mediaStem ||
              stem == '$mediaStem-poster' ||
              stem == '$mediaStem-thumb')) {
        return cleanPath;
      }
      final priority = _folderCoverStems.indexOf(stem);
      if (priority >= 0 &&
          (bestFolderPriority == null || priority < bestFolderPriority)) {
        bestFolderPriority = priority;
        folderCover = cleanPath;
      }
    }
    return folderCover;
  }

  /// Snapshots artwork bytes into the bounded LRU cache when playback saves:
  /// - If the playing media entry exposes a live `thumbUrl` (e.g. OpenList
  ///   presigned thumbnail without a sibling `poster.jpg`), snapshots its bytes
  ///   under `(serverId, mediaPath)` without ever persisting the URL to SQLite.
  /// - Otherwise, pre-populates the cache for canonical [coverPath].
  Future<void> snapshotForMedia({
    required CoreRepository repository,
    required String serverId,
    required String mediaPath,
    required List<FileEntry> directoryEntries,
    String? coverPath,
    String? allowInsecureTlsHost,
  }) async {
    final existing = await getCachedFile(
      serverId: serverId,
      keyPath: mediaPath,
    );
    if (existing != null) return;

    final mediaEntry = directoryEntries
        .where((e) => !e.isDir && e.path == mediaPath)
        .firstOrNull;
    final rawThumb = mediaEntry?.thumbUrl?.trim();
    if (rawThumb != null &&
        (rawThumb.startsWith('http://') || rawThumb.startsWith('https://'))) {
      final saved = await snapshotFromUrl(
        serverId: serverId,
        keyPath: mediaPath,
        url: rawThumb,
        allowInsecureTlsHost: allowInsecureTlsHost,
      );
      if (saved != null) return;
    }

    final cleanCover = sanitizeCoverPath(coverPath);
    if (cleanCover == null) return;
    await resolveForPlayback(
      repository: repository,
      serverId: serverId,
      remotePath: mediaPath,
      coverPath: cleanCover,
    );
  }

  /// Returns a normalized canonical virtual cover path or `null` if [raw] is
  /// empty, contains NUL bytes, or looks like an ephemeral HTTP/HTTPS URL.
  static String? sanitizeCoverPath(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.contains('\u0000')) return null;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('file://') ||
        lower.startsWith('local://') ||
        lower.startsWith('content://') ||
        lower.startsWith('data:') ||
        lower.startsWith('blob:') ||
        trimmed.contains('://')) {
      return null;
    }
    final normalized = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    if (normalized == '/') return null;
    return normalized;
  }

  Future<Uint8List?> _defaultFetchUrl(
    String rawUrl,
    Map<String, String> headers, {
    String? allowInsecureTlsHost,
  }) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    final allowedHost = allowInsecureTlsHost?.trim().toLowerCase();
    if (allowedHost != null && allowedHost.isNotEmpty) {
      // Strictly scope self-signed TLS acceptance to the configured NAS host.
      client.badCertificateCallback = (cert, host, port) =>
          host.toLowerCase() == allowedHost;
    }
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 8));
      headers.forEach(req.headers.set);
      final resp = await req.close().timeout(const Duration(seconds: 8));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final declaredLen = resp.contentLength;
      if (declaredLen > maxSinglePosterBytes) return null;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(seconds: 8))) {
        if (builder.length + chunk.length > maxSinglePosterBytes) {
          return null;
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('TvPosterCache._defaultFetchUrl failed: $error');
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String _virtualLocalPathToOs(String virtualPath) {
    if (!kIsWeb && Platform.isWindows) {
      if (virtualPath.startsWith('/__unc__/')) {
        final tail = virtualPath.substring('/__unc__/'.length);
        return '\\\\${tail.replaceAll('/', r'\')}';
      }
      if (virtualPath.length >= 3 &&
          virtualPath.startsWith('/') &&
          virtualPath[2] == ':') {
        final drive = virtualPath.substring(1, 3);
        final rest = virtualPath.substring(3).replaceAll('/', r'\');
        return rest.isEmpty ? '$drive\\' : '$drive$rest';
      }
      return virtualPath.replaceAll('/', r'\');
    }
    return virtualPath;
  }

  static String _fnv1a128Hex(String input) {
    final bytes = utf8.encode(input);
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final b in bytes) {
      h1 ^= b;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= (b ^ 0x5A);
      h2 = (h2 * 0x01000193) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }
}

/// Shared [TvPosterCache] provider honoring the user's custom cache directory
/// and bumping [tvPosterCacheEpochProvider] whenever poster art is updated.
final tvPosterCacheProvider = Provider<TvPosterCache>(
  (ref) => TvPosterCache(
    customCacheDirReader: () =>
        ref.mounted ? ref.read(appSettingsProvider).tempCacheDir : null,
    onCacheUpdated: () {
      if (ref.mounted) {
        ref.read(tvPosterCacheEpochProvider.notifier).bump();
      }
    },
  ),
);
