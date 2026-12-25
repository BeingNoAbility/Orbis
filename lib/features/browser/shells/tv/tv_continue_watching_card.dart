import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/media/tv_poster_cache.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// 10-foot Android TV "Continue Watching" card with bounded cached poster
/// artwork (`TvPosterCache`), dark cinema right-to-left gradient scrim using
/// `TvPalette.*` tokens, and graceful fallback when no artwork is available.
class TvContinueWatchingCard extends ConsumerStatefulWidget {
  /// Creates a TV Continue Watching card.
  const TvContinueWatchingCard({
    required this.item,
    required this.nodes,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onPressed,
    this.focusNode,
    super.key,
  });

  /// Persisted playback progress item.
  final PlaybackProgress item;

  /// Optional D-pad focus node.
  final FocusNode? focusNode;

  /// Sibling shelf focus nodes for horizontal D-pad traversal.
  final List<FocusNode> nodes;

  /// Moves focus up out of the shelf.
  final VoidCallback onMoveUp;

  /// Moves focus down out of the shelf.
  final VoidCallback onMoveDown;

  /// Resumes playback for [item].
  final VoidCallback onPressed;

  @override
  ConsumerState<TvContinueWatchingCard> createState() =>
      _TvContinueWatchingCardState();
}

class _TvContinueWatchingCardState
    extends ConsumerState<TvContinueWatchingCard> {
  File? _posterFile;
  int _resolveGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_resolvePoster());
  }

  @override
  void didUpdateWidget(covariant TvContinueWatchingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.serverId != widget.item.serverId ||
        oldWidget.item.remotePath != widget.item.remotePath ||
        oldWidget.item.coverPath != widget.item.coverPath) {
      _posterFile = null;
      unawaited(_resolvePoster());
    }
  }

  Future<void> _resolvePoster() async {
    final gen = ++_resolveGeneration;
    final cache = ref.read(tvPosterCacheProvider);
    final repo = ref.read(coreRepositoryProvider);
    final file = await cache.resolveForPlayback(
      repository: repo,
      serverId: widget.item.serverId,
      remotePath: widget.item.remotePath,
      coverPath: widget.item.coverPath,
    );
    if (!mounted || gen != _resolveGeneration) return;
    if (file?.path != _posterFile?.path) {
      setState(() => _posterFile = file);
    }
  }

  static String _formatPos(int ms) {
    final d = Duration(milliseconds: ms);
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(tvPosterCacheEpochProvider, (_, _) {
      unawaited(_resolvePoster());
    });
    final title = p.posix.basename(widget.item.remotePath);
    final posMs = widget.item.positionMs.toInt();
    final durMs = widget.item.durationMs.toInt();
    final ratio = durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0) : 0.0;
    final node = widget.focusNode;

    return SizedBox(
      width: 248,
      child: TvFocusableSurface(
        focusNode: node,
        borderRadius: 14,
        borderWidth: 2,
        padding: EdgeInsets.zero,
        backgroundColor: TvPalette.cardElevated,
        focusedBackgroundColor: TvPalette.fieldFocusedSurface,
        borderColor: Colors.white.withValues(alpha: 0.12),
        focusedBorderColor: Colors.white,
        onDirectionalKey: node == null
            ? null
            : (event) => TvLinearFocusHelper.handleRowKey(
                event,
                current: node,
                nodes: widget.nodes,
                onMoveUp: widget.onMoveUp,
                onMoveDown: widget.onMoveDown,
                clampHorizontal: true,
                clampUp: true,
                clampDown: true,
              ),
        onPressed: widget.onPressed,
        builder: (context, focused) =>
            _buildCardBody(title, posMs, durMs, ratio, focused),
      ),
    );
  }

  Widget _buildCardBody(
    String title,
    int posMs,
    int durMs,
    double ratio,
    bool focused,
  ) {
    final poster = _posterFile;
    final baseSurface = focused
        ? TvPalette.fieldFocusedSurface
        : TvPalette.cardElevated;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (poster != null)
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: 132,
              child: Image.file(
                poster,
                fit: BoxFit.cover,
                cacheWidth: 320,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: const <double>[0.0, 0.54, 0.80, 1.0],
                colors: <Color>[
                  baseSurface,
                  baseSurface.withValues(alpha: poster != null ? 0.94 : 0.96),
                  TvPalette.canvas.withValues(
                    alpha: poster != null ? 0.72 : 0.68,
                  ),
                  TvPalette.canvas.withValues(
                    alpha: poster != null ? 0.58 : 0.62,
                  ),
                ],
              ),
            ),
          ),
          if (poster != null)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const <double>[0.24, 1.0],
                  colors: <Color>[
                    TvPalette.canvas.withValues(alpha: 0.0),
                    TvPalette.canvas.withValues(alpha: 0.78),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.play_circle_fill_rounded,
                      size: 16,
                      color: focused ? Colors.white : AppTheme.focusRing,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 4,
                          backgroundColor: Colors.white.withValues(alpha: 0.14),
                          color: AppTheme.focusRing,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      durMs > 0
                          ? '${_formatPos(posMs)} / ${_formatPos(durMs)}'
                          : _formatPos(posMs),
                      style: const TextStyle(
                        color: TvPalette.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
