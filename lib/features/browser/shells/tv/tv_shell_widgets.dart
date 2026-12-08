part of '../tv_shell.dart';

class _TvHeroBanner extends StatelessWidget {
  const _TvHeroBanner({
    required this.entry,
    required this.isZh,
    this.fallbackCoverPath,
  });

  final FileEntry entry;
  final bool isZh;
  final String? fallbackCoverPath;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typeBadge = entry.isDir
        ? (AppStrings.l10nFor(isZh).folder2)
        : entry.fileType.name.toUpperCase();
    final actionText = entry.isDir
        ? (AppStrings.l10nFor(isZh).open2)
        : (AppStrings.l10nFor(isZh).playView);

    return Container(
      height: 108,
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: <Color>[
            const Color(0xFF17253F).withValues(alpha: 0.92),
            const Color(0xFF101829).withValues(alpha: 0.88),
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: AppTheme.focusRing.withValues(alpha: 0.28),
          width: 1.5,
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 54,
            height: 76,
            child: EntryArtwork(
              entry: entry,
              fallbackCoverPath: fallbackCoverPath,
              borderRadius: 10,
              iconSize: 30,
              darkFallback: true,
              focused: true,
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  entry.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 22,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        typeBadge,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        entry.isDir
                            ? (AppStrings.l10nFor(isZh).enterFolderToBrowse)
                            : '${formatFileSize(entry.size)}  ·  ${formatModifiedAt(entry.modifiedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.white60,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.focusRing,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  entry.isDir
                      ? Icons.folder_open_rounded
                      : Icons.play_arrow_rounded,
                  size: 18,
                  color: const Color(0xFF07111F),
                ),
                const SizedBox(width: 6),
                Text(
                  actionText,
                  style: const TextStyle(
                    color: Color(0xFF07111F),
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TvHeaderPill extends StatelessWidget {
  const _TvHeaderPill({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.focusNode,
    this.onDirectionalKey,
    this.tooltip,
    this.highlighted = false,
    this.compact = false,
    this.autofocus = false,
    this.maxLabelWidth = 120,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final FocusNode? focusNode;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;
  final String? tooltip;
  final bool highlighted;
  final bool compact;
  final bool autofocus;
  final double maxLabelWidth;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      autofocus: autofocus,
      tooltip: tooltip,
      height: 40,
      borderRadius: 999,
      borderWidth: 2,
      padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 14),
      backgroundColor: highlighted
          ? AppTheme.seed.withValues(alpha: 0.24)
          : Colors.white.withValues(alpha: 0.06),
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
      borderColor: highlighted
          ? AppTheme.focusRing.withValues(alpha: 0.42)
          : Colors.white.withValues(alpha: 0.14),
      focusedBorderColor: Colors.white,
      onDirectionalKey: onDirectionalKey,
      onPressed: onPressed,
      builder: (context, focused) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 18,
            color: focused ? AppTheme.focusRing : Colors.white70,
          ),
          if (label.isNotEmpty) ...[
            const SizedBox(width: 7),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxLabelWidth),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: focused ? Colors.white : Colors.white70,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TvCard extends StatelessWidget {
  const _TvCard({
    required this.entry,
    required this.isZh,
    required this.onSelect,
    required this.onFocused,
    this.focusNode,
    this.fallbackCoverPath,
    this.onDirectionalKey,
  });

  final FileEntry entry;
  final bool isZh;
  final VoidCallback onSelect;
  final VoidCallback onFocused;
  final FocusNode? focusNode;
  final String? fallbackCoverPath;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TvFocusableSurface(
      focusNode: focusNode,
      borderRadius: 18,
      borderWidth: 2.2,
      padding: const EdgeInsets.all(10),
      backgroundColor: const Color(0xFF111827).withValues(alpha: 0.9),
      focusedBackgroundColor: const Color(0xFF1A2842),
      borderColor: Colors.white.withValues(alpha: 0.09),
      focusedBorderColor: AppTheme.focusRing,
      onFocusChange: (focused) {
        if (focused) onFocused();
      },
      onDirectionalKey: onDirectionalKey,
      onPressed: onSelect,
      builder: (context, focused) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                EntryArtwork(
                  entry: entry,
                  fallbackCoverPath: fallbackCoverPath,
                  borderRadius: 12,
                  iconSize: 48,
                  darkFallback: true,
                  focused: focused,
                ),
                if (!entry.isDir)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: _TvExtensionBadge(name: entry.name),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 15,
              ),
            ),
          ),
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              entry.isDir
                  ? (AppStrings.l10nFor(isZh).folder)
                  : '${formatFileSize(entry.size)}  ·  '
                        '${formatModifiedAt(entry.modifiedAt)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: focused ? Colors.white70 : Colors.white54,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}


class _TvAlphabetStrip extends StatelessWidget {
  const _TvAlphabetStrip({
    required this.selectedBucket,
    required this.populatedBuckets,
    required this.hasMore,
    required this.isZh,
    required this.nodes,
    required this.onSelect,
    required this.onMoveUp,
    required this.onMoveDown,
  });

  final String selectedBucket;
  final Set<String> populatedBuckets;
  final bool hasMore;
  final bool isZh;
  final List<FocusNode> nodes;
  final ValueChanged<String> onSelect;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;

  String _labelFor(String bucket) {
    if (bucket == 'ALL') return AppStrings.l10nFor(isZh).all;
    return bucket;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: FocusTraversalGroup(
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: kTvJumpBuckets.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, index) {
            final bucket = kTvJumpBuckets[index];
            final selected = selectedBucket == bucket;
            final isEmptyBucket =
                bucket != 'ALL' &&
                !selected &&
                !hasMore &&
                populatedBuckets.isNotEmpty &&
                !populatedBuckets.contains(bucket);
            return TvFocusableSurface(
              focusNode: nodes[index],
              enabled: !isEmptyBucket,
              height: 36,
              borderRadius: 10,
              borderWidth: 2,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              backgroundColor: selected
                  ? AppTheme.focusRing
                  : isEmptyBucket
                  ? Colors.white.withValues(alpha: 0.025)
                  : Colors.white.withValues(alpha: 0.06),
              focusedBackgroundColor: selected
                  ? AppTheme.focusRing
                  : AppTheme.focusRing.withValues(alpha: 0.24),
              borderColor: selected
                  ? AppTheme.focusRing
                  : isEmptyBucket
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.white.withValues(alpha: 0.12),
              focusedBorderColor: Colors.white,
              onPressed: isEmptyBucket ? null : () => onSelect(bucket),
              onDirectionalKey: (event) => TvLinearFocusHelper.handleRowKey(
                event,
                current: nodes[index],
                nodes: nodes,
                onMoveUp: onMoveUp,
                onMoveDown: onMoveDown,
                clampHorizontal: true,
                clampUp: true,
                clampDown: true,
              ),
              builder: (context, focused) => Center(
                child: Text(
                  _labelFor(bucket),
                  style: TextStyle(
                    color: selected
                        ? const Color(0xFF07111F)
                        : focused
                        ? Colors.white
                        : isEmptyBucket
                        ? Colors.white30
                        : Colors.white70,
                    fontSize: 13,
                    // Constant font weight prevents horizontal reflow across A-Z chips on focus.
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Horizontal "Continue Watching" shelf displayed on TV Home root when the
/// active site has saved playback progress records.
class _TvContinueWatchingShelf extends StatelessWidget {
  const _TvContinueWatchingShelf({
    required this.items,
    required this.nodes,
    required this.isZh,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onSelect,
  });

  final List<PlaybackProgress> items;
  final List<FocusNode> nodes;
  final bool isZh;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final ValueChanged<PlaybackProgress> onSelect;

  String _formatPos(int ms) {
    final d = Duration(milliseconds: ms);
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.history_rounded,
              size: 16,
              color: AppTheme.focusRing,
            ),
            const SizedBox(width: 6),
            Text(
              AppStrings.l10nFor(isZh).continueWatching,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: (68 * MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0)).clamp(68.0, 124.0),
          child: FocusTraversalGroup(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 16),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final item = items[index];
                final title = p.posix.basename(item.remotePath);
                final posMs = item.positionMs.toInt();
                final durMs = item.durationMs.toInt();
                final ratio = durMs > 0
                    ? (posMs / durMs).clamp(0.0, 1.0)
                    : 0.0;
                final node = index < nodes.length ? nodes[index] : null;
                return SizedBox(
                  width: 248,
                  child: TvFocusableSurface(
                    focusNode: node,
                    borderRadius: 14,
                    borderWidth: 2,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    backgroundColor: const Color(0xFF131D30),
                    focusedBackgroundColor: const Color(0xFF1C2D4A),
                    borderColor: Colors.white.withValues(alpha: 0.12),
                    focusedBorderColor: Colors.white,
                    onDirectionalKey: node == null
                        ? null
                        : (event) => TvLinearFocusHelper.handleRowKey(
                            event,
                            current: node,
                            nodes: nodes,
                            onMoveUp: onMoveUp,
                            onMoveDown: onMoveDown,
                            clampHorizontal: true,
                            clampUp: true,
                            clampDown: true,
                          ),
                    onPressed: () => onSelect(item),
                    builder: (context, focused) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.play_circle_fill_rounded,
                              size: 16,
                              color: focused
                                  ? Colors.white
                                  : AppTheme.focusRing,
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
                                  backgroundColor: Colors.white.withValues(
                                    alpha: 0.14,
                                  ),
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
                                color: Colors.white70,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// Compact uppercase extension badge overlaid on TV file cards so long
/// identical filenames (e.g. `.mkv` vs `.ass`) are unmistakable from 10 feet.
class _TvExtensionBadge extends StatelessWidget {
  const _TvExtensionBadge({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot >= name.length - 1) return const SizedBox.shrink();
    final ext = name.substring(dot + 1).toUpperCase();
    if (ext.length > 5) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xCC070C16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
      ),
      child: Text(
        ext,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}
