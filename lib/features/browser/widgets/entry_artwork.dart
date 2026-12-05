import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Session-scoped in-memory cache of resolved local folder covers
/// (`serverId:dirPath` -> cover URL or `null` when none exists).
/// Prevents redundant network/SQLite lookups while scrolling.
final Map<String, String?> _folderCoverCache = <String, String?>{};

/// Clears the in-memory folder cover cache (used by tests or site switch).
void clearFolderCoverCache() => _folderCoverCache.clear();

/// Performance-safe cover/poster artwork widget for files and directories.
///
/// - For files with `thumbUrl`, renders a memory-capped (`cacheWidth: 360`)
///   thumbnail with graceful fallback to a tinted gradient + icon.
/// - For directories, lazily resolves lightweight local covers (`folder.jpg`,
///   `poster.jpg`, `cover.png`, `backdrop.jpg`, `fanart.jpg`) with zero
///   external scraping and caches the result in memory.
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
    _initCover();
  }

  @override
  void didUpdateWidget(covariant EntryArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.path != widget.entry.path ||
        oldWidget.entry.thumbUrl != widget.entry.thumbUrl) {
      _resolvedUrl = null;
      _initCover();
    }
  }

  void _initCover() {
    final direct = widget.entry.thumbUrl;
    if (direct != null && direct.isNotEmpty) {
      _resolvedUrl = direct;
      return;
    }
    if (!widget.entry.isDir) return;
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final key = '$serverId:${widget.entry.path}';
    if (_folderCoverCache.containsKey(key)) {
      _resolvedUrl = _folderCoverCache[key];
      return;
    }
    unawaited(_resolveFolderCover(serverId, widget.entry.path, key));
  }

  Future<void> _resolveFolderCover(
    String serverId,
    String dirPath,
    String key,
  ) async {
    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolveFolderCover(serverId: serverId, dirPath: dirPath);
      _folderCoverCache[key] = url;
      if (!mounted || widget.entry.path != dirPath) return;
      if (url != null && url.isNotEmpty) {
        setState(() => _resolvedUrl = url);
      }
    } catch (_) {
      _folderCoverCache[key] = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = colorForFileType(widget.entry.fileType, scheme);
    final url = _resolvedUrl;

    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: widget.darkFallback
              ? <Color>[
                  tint.withValues(alpha: widget.focused ? 0.34 : 0.20),
                  const Color(0xFF0E1420),
                ]
              : <Color>[
                  tint.withValues(alpha: 0.20),
                  tint.withValues(alpha: 0.06),
                ],
        ),
      ),
      child: Center(
        child: Icon(
          iconForFileType(widget.entry.fileType),
          size: widget.iconSize,
          color: widget.focused ? const Color(0xFF60A5FA) : tint,
        ),
      ),
    );

    if (url == null || url.isEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: fallback,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          fallback,
          Image.network(
            url,
            fit: BoxFit.cover,
            cacheWidth: 360,
            filterQuality: FilterQuality.low,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}
