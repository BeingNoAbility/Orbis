import 'dart:async';
import 'dart:collection';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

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
class _ArtworkResolveSemaphore {
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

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

final _ArtworkResolveSemaphore _artworkSemaphore = _ArtworkResolveSemaphore();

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

bool _cacheContainsFresh(String key) {
  final entry = _artworkUrlCache[key];
  if (entry == null) return false;
  if (entry.isExpired(DateTime.now())) {
    _artworkUrlCache.remove(key);
    return false;
  }
  return true;
}

String? _cacheGet(String key) {
  final entry = _artworkUrlCache.remove(key);
  if (entry == null) return null;
  if (entry.isExpired(DateTime.now())) return null;
  _artworkUrlCache[key] = entry;
  return entry.url;
}

void _cachePut(String key, String? value) {
  _artworkUrlCache.remove(key);
  _artworkUrlCache[key] = _ArtworkCacheEntry(value, DateTime.now());
  while (_artworkUrlCache.length > _maxCoverCacheEntries) {
    _artworkUrlCache.remove(_artworkUrlCache.keys.first);
  }
}

void _evictImageUrl(String url) {
  if (url.isEmpty) return;
  try {
    unawaited(NetworkImage(url).evict());
    // Also evict any ResizeImage-wrapped decoded entry matching cacheWidth: 360.
    unawaited(ResizeImage(NetworkImage(url), width: 360).evict());
  } catch (_) {
    // Non-fatal in unit tests without full PaintingBinding initialization.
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
  /// notifies mounted [EntryArtwork] widgets to re-resolve fresh artwork.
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

/// Reactive invalidation channel observed by mounted [EntryArtwork] widgets.
final artworkCacheEpochProvider =
    NotifierProvider<ArtworkCacheEpochNotifier, ArtworkCacheInvalidation>(
      ArtworkCacheEpochNotifier.new,
    );

/// Performance-safe cover/poster artwork widget for files and directories.
///
/// - For files with `thumbUrl`, renders a memory-capped (`cacheWidth: 360`)
///   thumbnail with graceful fallback to a tinted gradient + icon.
/// - For images without `thumbUrl` when `gridInlinePreview` is enabled,
///   lazily resolves a zero-cache passthrough loopback URL (bounded to 4
///   concurrent resolves and cached in a 240-entry LRU) and decodes at
///   `cacheWidth: 360`, so browsing galleries never evicts active media streams.
/// - For directories, lazily resolves lightweight local covers (`folder.jpg`,
///   `poster.jpg`, `cover.png`, `backdrop.jpg`, `fanart.jpg`) with zero
///   external scraping.
class EntryArtwork extends ConsumerStatefulWidget {
  /// Creates the artwork widget.
  const EntryArtwork({
    required this.entry,
    this.serverId,
    this.borderRadius = 10,
    this.iconSize = 44,
    this.darkFallback = false,
    this.focused = false,
    this.fallbackCoverPath,
    super.key,
  });

  /// File or directory entry.
  final FileEntry entry;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  /// Corner radius of the clipped artwork.
  final double borderRadius;

  /// Icon size when falling back to vector artwork.
  final double iconSize;

  /// Uses a deeper gradient stop for 10-foot TV dark cinema cards.
  final bool darkFallback;

  /// Highlights the fallback icon/gradient when focused on TV.
  final bool focused;

  /// Optional sibling cover image path (e.g. `poster.jpg` in a single-movie
  /// folder) used when [entry] itself does not carry a thumbnail URL.
  final String? fallbackCoverPath;

  @override
  ConsumerState<EntryArtwork> createState() => _EntryArtworkState();
}

class _EntryArtworkState extends ConsumerState<EntryArtwork> {
  String? _resolvedUrl;
  Timer? _deferTimer;
  bool _didInitialResolve = false;

  int _artworkReloadEpoch = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInitialResolve) {
      _didInitialResolve = true;
      _scheduleResolve();
    }
  }

  @override
  void dispose() {
    _deferTimer?.cancel();
    super.dispose();
  }

  String? get _effectiveServerId =>
      widget.serverId ?? ref.read(activeServerIdProvider);

  String? get _currentCacheKey {
    final serverId = _effectiveServerId;
    if (serverId == null) return null;
    if (widget.fallbackCoverPath != null && !widget.entry.isDir) {
      return '$serverId:img:${widget.fallbackCoverPath}';
    }
    return '$serverId:${widget.entry.isDir ? 'dir' : 'img'}:${widget.entry.path}';
  }

  String get _effectiveTargetPath =>
      (widget.fallbackCoverPath != null && !widget.entry.isDir)
      ? widget.fallbackCoverPath!
      : widget.entry.path;

  @override
  void didUpdateWidget(covariant EntryArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.path != widget.entry.path ||
        oldWidget.entry.thumbUrl != widget.entry.thumbUrl ||
        oldWidget.entry.isDir != widget.entry.isDir ||
        oldWidget.serverId != widget.serverId ||
        oldWidget.fallbackCoverPath != widget.fallbackCoverPath) {
      _deferTimer?.cancel();
      _resolvedUrl = null;
      _scheduleResolve();
    }
  }

  bool get _allowDirectThumbUrl {
    final targetId = _effectiveServerId;
    if (targetId == null || targetId == kLocalServerId) return true;
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    for (final s in servers) {
      if (s.id == targetId) return !s.allowInsecureTls;
    }
    final active = ref.read(activeServerProvider);
    // Self-signed HTTPS sites must route thumbnails via the Rust loopback proxy
    // so `allowInsecureTls` is respected instead of failing Dart's HttpClient TLS check.
    return active == null || !active.allowInsecureTls;
  }

  void _scheduleResolve() {
    final thumb = widget.entry.thumbUrl;
    if (thumb != null && thumb.isNotEmpty && _allowDirectThumbUrl) {
      _resolvedUrl = thumb;
      return;
    }
    final serverId = _effectiveServerId;
    if (serverId == null) return;
    final key = _currentCacheKey;
    if (key == null) return;
    if (_cacheContainsFresh(key)) {
      _resolvedUrl = _cacheGet(key);
      return;
    }
    // Only defer uncached cover/image resolves while actively fast-scrolling;
    // static mounts resolve immediately with zero added latency.
    _deferTimer?.cancel();
    if (mounted && Scrollable.recommendDeferredLoadingForContext(context)) {
      _deferTimer = Timer(const Duration(milliseconds: 120), () {
        if (!mounted) return;
        if (Scrollable.recommendDeferredLoadingForContext(context)) {
          _deferTimer = Timer(const Duration(milliseconds: 140), () {
            if (mounted) _resolveIfNeeded();
          });
          return;
        }
        _resolveIfNeeded();
      });
      return;
    }
    _resolveIfNeeded();
  }

  void _resolveIfNeeded() {
    final thumb = widget.entry.thumbUrl;
    if (thumb != null && thumb.isNotEmpty && _allowDirectThumbUrl) {
      _resolvedUrl = thumb;
      return;
    }
    final serverId = _effectiveServerId;
    if (serverId == null) return;
    final expectedPath = widget.entry.path;
    final expectedIsDir = widget.entry.isDir;

    if (expectedIsDir) {
      final key = '$serverId:dir:$expectedPath';
      if (_cacheContainsFresh(key)) {
        _resolvedUrl = _cacheGet(key);
        return;
      }
      final repo = ref.read(coreRepositoryProvider);
      unawaited(
        _artworkSemaphore
            .run(() async {
              if (!mounted || widget.entry.path != expectedPath) return null;
              return repo.resolveFolderCover(
                serverId: serverId,
                dirPath: expectedPath,
              );
            })
            .then((url) {
              if (url != null) {
                _cachePut(key, url);
              } else if (mounted && widget.entry.path == expectedPath) {
                _cachePut(key, null);
              }
              if (mounted &&
                  widget.entry.path == expectedPath &&
                  widget.entry.isDir == expectedIsDir &&
                  _effectiveServerId == serverId &&
                  url != null &&
                  url.isNotEmpty) {
                setState(() => _resolvedUrl = url);
              }
            })
            .catchError((_) {
              _cachePut(key, null);
            }),
      );
      return;
    }

    // Sibling poster inheritance (e.g. TV single-movie folder showing poster.jpg
    // on the video card) or inline image preview in Thumbnail Grid.
    final fallbackCover = widget.fallbackCoverPath;
    final inlinePreview = ref.read(appSettingsProvider).gridInlinePreview;
    final resolvePath =
        fallbackCover ??
        ((inlinePreview && widget.entry.fileType == FileType.image)
            ? expectedPath
            : null);
    if (resolvePath != null) {
      final key = '$serverId:img:$resolvePath';
      if (_cacheContainsFresh(key)) {
        _resolvedUrl = _cacheGet(key);
        return;
      }
      final repo = ref.read(coreRepositoryProvider);
      unawaited(
        _artworkSemaphore
            .run(() async {
              if (!mounted || widget.entry.path != expectedPath) return null;
              return repo.resolvePassthroughUrl(
                serverId: serverId,
                path: resolvePath,
              );
            })
            .then((url) {
              if (url == null) return;
              _cachePut(key, url);
              if (mounted &&
                  widget.entry.path == expectedPath &&
                  !widget.entry.isDir &&
                  _effectiveServerId == serverId &&
                  url.isNotEmpty) {
                setState(() => _resolvedUrl = url);
              }
            })
            .catchError((_) {
              _cachePut(key, null);
            }),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(appSettingsProvider.select((s) => s.gridInlinePreview), (
      prev,
      next,
    ) {
      if (prev == false && next == true && _resolvedUrl == null) {
        _scheduleResolve();
      }
    });
    ref.listen<ArtworkCacheInvalidation>(artworkCacheEpochProvider, (
      prev,
      next,
    ) {
      if (next.epoch == prev?.epoch) return;
      if (!next.affects(
        targetServerId: _effectiveServerId,
        targetPath: _effectiveTargetPath,
      )) {
        return;
      }
      _deferTimer?.cancel();
      _artworkReloadEpoch += 1;
      if (mounted && _resolvedUrl != null) {
        setState(() => _resolvedUrl = null);
      } else {
        _resolvedUrl = null;
      }
      _scheduleResolve();
    });
    final inlinePreview = ref.watch(
      appSettingsProvider.select((s) => s.gridInlinePreview),
    );
    final effectiveSid = _effectiveServerId;
    final allowDirectThumb = ref.watch(
      serverListProvider.select((asyncServers) {
        final list = asyncServers.value;
        if (list != null && effectiveSid != null) {
          for (final s in list) {
            if (s.id == effectiveSid) return !s.allowInsecureTls;
          }
        }
        return true;
      }),
    );
    final url =
        (allowDirectThumb ? widget.entry.thumbUrl : null) ??
        ((widget.entry.isDir ||
                inlinePreview ||
                widget.fallbackCoverPath != null)
            ? _resolvedUrl
            : null);

    if (url != null && url.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Image.network(
          url,
          key: ValueKey<String>('$url#$_artworkReloadEpoch'),
          fit: BoxFit.cover,
          alignment: const Alignment(0, -0.25),
          cacheWidth: 360,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) {
            // Evict potentially expired/evicted loopback proxy URLs so future
            // mounts re-resolve fresh artwork cleanly.
            final key = _currentCacheKey;
            if (key != null) {
              _artworkUrlCache.remove(key);
            }
            return _buildFallback(context);
          },
        ),
      );
    }
    return _buildFallback(context);
  }

  Widget _buildFallback(BuildContext context) {
    final isDark =
        widget.darkFallback || Theme.of(context).brightness == Brightness.dark;
    final tint = colorForFileType(
      widget.entry.fileType,
      Theme.of(context).colorScheme,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: widget.darkFallback
                ? <Color>[
                    tint.withValues(alpha: widget.focused ? 0.42 : 0.28),
                    const Color(0xFF0E1525),
                  ]
                : <Color>[
                    tint.withValues(alpha: isDark ? 0.24 : 0.16),
                    tint.withValues(alpha: isDark ? 0.08 : 0.05),
                  ],
          ),
          borderRadius: BorderRadius.circular(widget.borderRadius),
        ),
        child: Center(
          child: Icon(
            iconForFileType(widget.entry.fileType),
            size: widget.iconSize,
            color: widget.darkFallback && widget.focused
                ? const Color(0xFF60A5FA)
                : tint,
          ),
        ),
      ),
    );
  }
}
