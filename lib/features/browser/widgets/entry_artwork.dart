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

/// Clears the in-memory artwork URL cache (used by tests or site switch).
void clearFolderCoverCache() => _artworkUrlCache.clear();

/// Performance-safe cover/poster artwork widget for files and directories.
///
/// - For files with `thumbUrl`, renders a memory-capped (`cacheWidth: 360`)
///   thumbnail with graceful fallback to a tinted gradient + icon.
/// - For images without `thumbUrl` when `gridInlinePreview` is enabled,
///   lazily resolves the local loopback proxy URL (cached in a 240-entry LRU)
///   and decodes at `cacheWidth: 360`.
/// - For directories, lazily resolves lightweight local covers (`folder.jpg`,
///   `poster.jpg`, `cover.png`, `backdrop.jpg`, `fanart.jpg`) with zero
///   external scraping.
class EntryArtwork extends ConsumerStatefulWidget {
  /// Creates the artwork widget.
  const EntryArtwork({
    required this.entry,
    this.borderRadius = 10,
    this.iconSize = 44,
    this.darkFallback = false,
    this.focused = false,
    super.key,
  });

  /// File or directory entry.
  final FileEntry entry;

  /// Corner radius of the clipped artwork.
  final double borderRadius;

  /// Icon size when falling back to vector artwork.
  final double iconSize;

  /// Uses a deeper gradient stop for 10-foot TV dark cinema cards.
  final bool darkFallback;

  /// Highlights the fallback icon/gradient when focused on TV.
  final bool focused;

  @override
  ConsumerState<EntryArtwork> createState() => _EntryArtworkState();
}

class _EntryArtworkState extends ConsumerState<EntryArtwork> {
  String? _resolvedUrl;

  @override
  void initState() {
    super.initState();
    _resolveIfNeeded();
  }

  @override
  void didUpdateWidget(covariant EntryArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.path != widget.entry.path ||
        oldWidget.entry.thumbUrl != widget.entry.thumbUrl ||
        oldWidget.entry.isDir != widget.entry.isDir) {
      _resolvedUrl = null;
      _resolveIfNeeded();
    }
  }

  void _resolveIfNeeded() {
    final thumb = widget.entry.thumbUrl;
    if (thumb != null && thumb.isNotEmpty) {
      _resolvedUrl = thumb;
      return;
    }
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;

    if (widget.entry.isDir) {
      final key = '$serverId:dir:${widget.entry.path}';
      if (_artworkUrlCache.containsKey(key)) {
        _resolvedUrl = _cacheGet(key);
        return;
      }
      unawaited(
        ref
            .read(coreRepositoryProvider)
            .resolveFolderCover(serverId: serverId, dirPath: widget.entry.path)
            .then((url) {
              _cachePut(key, url);
              if (mounted && url != null && url.isNotEmpty) {
                setState(() => _resolvedUrl = url);
              }
            })
            .catchError((_) {
              _cachePut(key, null);
            }),
      );
      return;
    }

    // Inline image preview in Thumbnail Grid (guarded by user's gridInlinePreview toggle).
    final inlinePreview = ref.read(appSettingsProvider).gridInlinePreview;
    if (inlinePreview && widget.entry.fileType == FileType.image) {
      final key = '$serverId:img:${widget.entry.path}';
      if (_artworkUrlCache.containsKey(key)) {
        _resolvedUrl = _cacheGet(key);
        return;
      }
      unawaited(
        ref
            .read(coreRepositoryProvider)
            .resolvePlaybackUrl(serverId: serverId, path: widget.entry.path)
            .then((url) {
              _cachePut(key, url);
              if (mounted && url.isNotEmpty) {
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
    final inlinePreview = ref.watch(appSettingsProvider).gridInlinePreview;
    final url =
        widget.entry.thumbUrl ??
        ((widget.entry.isDir || inlinePreview) ? _resolvedUrl : null);

    if (url != null && url.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Image.network(
          url,
          fit: BoxFit.cover,
          cacheWidth: 360,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) => _buildFallback(context),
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
