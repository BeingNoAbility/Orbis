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

/// Bounded LRU session cache for resolved local folder covers & inline image
/// preview URLs (`serverId:kind:path` -> URL or `null`).
final LinkedHashMap<String, String?> _artworkUrlCache =
    LinkedHashMap<String, String?>();

String? _cacheGet(String key) {
  if (!_artworkUrlCache.containsKey(key)) return null;
  final val = _artworkUrlCache.remove(key);
  _artworkUrlCache[key] = val;
  return val;
}

void _cachePut(String key, String? value) {
  _artworkUrlCache.remove(key);
  _artworkUrlCache[key] = value;
  while (_artworkUrlCache.length > _maxCoverCacheEntries) {
    _artworkUrlCache.remove(_artworkUrlCache.keys.first);
  }
}

/// Number of folder cover / inline preview URL mappings currently cached in RAM.
int get folderCoverCacheCount => _artworkUrlCache.length;

/// Clears the in-memory artwork URL cache (used by tests, site switch, or Cache Manager).
void clearFolderCoverCache() => _artworkUrlCache.clear();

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
    final key = widget.fallbackCoverPath != null && !widget.entry.isDir
        ? '$serverId:img:${widget.fallbackCoverPath}'
        : '$serverId:${widget.entry.isDir ? 'dir' : 'img'}:${widget.entry.path}';
    if (_artworkUrlCache.containsKey(key)) {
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
      if (_artworkUrlCache.containsKey(key)) {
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
      if (_artworkUrlCache.containsKey(key)) {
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
    final inlinePreview = ref.watch(
      appSettingsProvider.select((s) => s.gridInlinePreview),
    );
    final allowDirectThumb = ref.watch(
      activeServerProvider.select((s) => !(s?.allowInsecureTls ?? false)),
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
          fit: BoxFit.cover,
          alignment: const Alignment(0, -0.25),
          cacheWidth: 360,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) {
            // Evict potentially expired/evicted loopback proxy URLs so future
            // mounts re-resolve fresh artwork cleanly.
            final serverId = _effectiveServerId;
            if (serverId != null) {
              final key =
                  '$serverId:${widget.entry.isDir ? 'dir' : 'img'}:${widget.entry.path}';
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
