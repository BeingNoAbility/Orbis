import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/library_lists.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Focused item spotlight banner displayed above the 10-foot TV poster grid.
class TvHeroBanner extends StatelessWidget {
  /// Creates the TV hero banner.
  const TvHeroBanner({
    required this.entry,
    required this.l10n,
    this.fallbackCoverPath,
    super.key,
  });

  final FileEntry entry;
  final AppLocalizations l10n;
  final String? fallbackCoverPath;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typeBadge = entry.isDir
        ? l10n.folderBadge
        : entry.fileType.name.toUpperCase();
    final actionText = entry.isDir ? l10n.openCardHint : l10n.playView;

    return Container(
      constraints: const BoxConstraints(minHeight: 108),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: <Color>[
            TvPalette.cardFocused.withValues(alpha: 0.92),
            TvPalette.surface.withValues(alpha: 0.88),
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
                          color: TvPalette.textSecondary,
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
                            ? l10n.enterFolderToBrowse
                            : '${formatFileSize(entry.size)}  ·  ${formatModifiedAt(entry.modifiedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: TvPalette.textMuted,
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
                  color: TvPalette.canvas,
                ),
                const SizedBox(width: 6),
                Text(
                  actionText,
                  style: const TextStyle(
                    color: TvPalette.canvas,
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

/// D-pad focusable pill button used in the 10-foot TV header and empty/error states.
class TvHeaderPill extends StatelessWidget {
  /// Creates a TV header pill.
  const TvHeaderPill({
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
    super.key,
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
    final duplicateTooltipLabel =
        tooltip != null &&
        tooltip!.isNotEmpty &&
        label.isNotEmpty &&
        tooltip!.trim() == label.trim();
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
            color: focused ? AppTheme.focusRing : TvPalette.textSecondary,
          ),
          if (label.isNotEmpty) ...[
            const SizedBox(width: 7),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxLabelWidth),
              child: ExcludeSemantics(
                excluding: duplicateTooltipLabel,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: focused ? Colors.white : TvPalette.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 10-foot TV poster card for files and directories.
class TvCard extends StatelessWidget {
  /// Creates a TV poster card.
  const TvCard({
    required this.entry,
    required this.l10n,
    required this.onSelect,
    required this.onFocused,
    this.onLongPress,
    this.isFavorite = false,
    this.focusNode,
    this.fallbackCoverPath,
    this.onDirectionalKey,
    super.key,
  });

  final FileEntry entry;
  final AppLocalizations l10n;
  final VoidCallback onSelect;
  final VoidCallback onFocused;
  final VoidCallback? onLongPress;
  final bool isFavorite;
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
      backgroundColor: CinemaPalette.overlaySurface.withValues(alpha: 0.9),
      focusedBackgroundColor: TvPalette.cardFocused,
      borderColor: Colors.white.withValues(alpha: 0.09),
      focusedBorderColor: AppTheme.focusRing,
      onFocusChange: (focused) {
        if (focused) onFocused();
      },
      onDirectionalKey: onDirectionalKey,
      onPressed: onSelect,
      onLongPress: onLongPress,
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
                if (isFavorite)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: TvPalette.canvasDeep.withValues(alpha: 0.82),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: OrbisPalettes.warningDark.withValues(
                            alpha: 0.6,
                          ),
                        ),
                      ),
                      child: const Icon(
                        Icons.star_rounded,
                        size: 14,
                        color: OrbisPalettes.warningDark,
                      ),
                    ),
                  ),
                if (!entry.isDir)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: TvExtensionBadge(name: entry.name),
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
                  ? l10n.folder
                  : '${formatFileSize(entry.size)}  ·  '
                        '${formatModifiedAt(entry.modifiedAt)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: focused ? TvPalette.textSecondary : TvPalette.textMuted,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Natural Pinyin/Romaji `ALL`, `#`, `A`..`Z` quick-filter chip strip.
class TvAlphabetStrip extends StatelessWidget {
  /// Creates the alphabet quick-filter strip.
  const TvAlphabetStrip({
    required this.selectedBucket,
    required this.populatedBuckets,
    required this.hasMore,
    required this.l10n,
    required this.nodes,
    required this.onSelect,
    required this.onMoveUp,
    required this.onMoveDown,
    super.key,
  });

  final String selectedBucket;
  final Set<String> populatedBuckets;
  final bool hasMore;
  final AppLocalizations l10n;
  final List<FocusNode> nodes;
  final ValueChanged<String> onSelect;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;

  String _labelFor(String bucket) {
    if (bucket == 'ALL') return l10n.all;
    return bucket;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: FocusTraversalGroup(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              for (var index = 0; index < kTvJumpBuckets.length; index++) ...[
                if (index > 0) const SizedBox(width: 6),
                _buildBucketChip(index),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBucketChip(int index) {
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
                ? TvPalette.canvas
                : focused
                ? Colors.white
                : isEmptyBucket
                ? TvPalette.textMuted.withValues(alpha: 0.48)
                : TvPalette.textSecondary,
            fontSize: 13,
            // Constant font weight prevents horizontal reflow across A-Z chips on focus.
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// Unified compact horizontal Home shelf displayed on TV root combining
/// "Continue Watching" and "Favorites" into a single height-safe row so 540dp
/// TVs preserve full poster grid space.
class TvHomeShelf extends StatelessWidget {
  /// Creates the TV home shelf.
  const TvHomeShelf({
    required this.continueItems,
    required this.favoriteItems,
    required this.servers,
    required this.nodes,
    required this.l10n,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onSelectContinue,
    required this.onSelectFavorite,
    super.key,
  });

  final List<PlaybackProgress> continueItems;
  final List<FavoriteItem> favoriteItems;
  final List<ServerConfig> servers;
  final List<FocusNode> nodes;
  final AppLocalizations l10n;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final ValueChanged<PlaybackProgress> onSelectContinue;
  final ValueChanged<FavoriteItem> onSelectFavorite;

  String _formatPos(int ms) {
    final d = Duration(milliseconds: ms);
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final hasContinue = continueItems.isNotEmpty;
    final hasFavs = favoriteItems.isNotEmpty;
    final headerTitle = hasContinue && hasFavs
        ? l10n.tvContinueAndFavorites
        : hasContinue
        ? l10n.continueWatching
        : l10n.favoritesTitle;
    final headerIcon = hasContinue ? Icons.history_rounded : Icons.star_rounded;
    final headerIconColor = hasContinue
        ? AppTheme.focusRing
        : OrbisPalettes.warningDark;
    final totalCount = continueItems.length + favoriteItems.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(headerIcon, size: 16, color: headerIconColor),
            const SizedBox(width: 6),
            Text(
              headerTitle,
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
          height:
              (68 * MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0))
                  .clamp(68.0, 124.0),
          child: FocusTraversalGroup(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 16),
              itemCount: totalCount,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final node = index < nodes.length ? nodes[index] : null;
                if (index < continueItems.length) {
                  return _buildContinueCard(continueItems[index], node);
                }
                final fav = favoriteItems[index - continueItems.length];
                return _buildFavoriteCard(fav, node);
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildContinueCard(PlaybackProgress item, FocusNode? node) {
    final title = p.posix.basename(item.remotePath);
    final posMs = item.positionMs.toInt();
    final durMs = item.durationMs.toInt();
    final ratio = durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0) : 0.0;
    return SizedBox(
      width: 248,
      child: TvFocusableSurface(
        focusNode: node,
        borderRadius: 14,
        borderWidth: 2,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        backgroundColor: TvPalette.cardElevated,
        focusedBackgroundColor: TvPalette.fieldFocusedSurface,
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
        onPressed: () => onSelectContinue(item),
        builder: (context, focused) => Column(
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
    );
  }

  Widget _buildFavoriteCard(FavoriteItem fav, FocusNode? node) {
    final siteName = resolveLibrarySiteLabel(
      servers,
      fav.serverId,
      l10n: l10n,
      compactLocal: true,
    );
    return SizedBox(
      width: 232,
      child: TvFocusableSurface(
        focusNode: node,
        borderRadius: 14,
        borderWidth: 2,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        backgroundColor: TvPalette.cardElevated,
        focusedBackgroundColor: TvPalette.fieldFocusedSurface,
        borderColor: OrbisPalettes.warningDark.withValues(alpha: 0.24),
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
        onPressed: () => onSelectFavorite(fav),
        builder: (context, focused) => Row(
          children: [
            SizedBox(
              width: 34,
              height: 46,
              child: EntryArtwork(
                entry: fav.toFileEntry(),
                serverId: fav.serverId,
                borderRadius: 8,
                iconSize: 20,
                darkFallback: true,
                focused: focused,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.star_rounded,
                        size: 14,
                        color: OrbisPalettes.warningDark,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          fav.name,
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
                  const SizedBox(height: 3),
                  Text(
                    servers.length > 1 ? siteName : fav.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: TvPalette.textMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact uppercase extension badge overlaid on TV file cards so long
/// identical filenames (e.g. `.mkv` vs `.ass`) are unmistakable from 10 feet.
class TvExtensionBadge extends StatelessWidget {
  /// Creates an extension badge.
  const TvExtensionBadge({required this.name, super.key});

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
        color: TvPalette.canvas.withValues(alpha: 0.8),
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
