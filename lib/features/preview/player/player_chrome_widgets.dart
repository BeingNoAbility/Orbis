import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/preview/player/player_top_bar.dart';
import 'package:orbis/src/rust/models.dart';

/// Sleek cinema-glass HUD pill for Brightness, Volume, Speed, or Status feedback.
class PlayerGestureHudPill extends StatelessWidget {
  /// Creates a gesture HUD pill.
  const PlayerGestureHudPill({
    required this.label,
    this.icon,
    this.progress,
    super.key,
  });

  final String label;
  final IconData? icon;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    return AppTheme.cinemaGlass(
      borderRadius: AppTheme.radiusXl,
      enableBlur: false,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 120, maxWidth: 240),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 18, color: AppTheme.focusRing),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
            if (progress != null) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: 156,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: progress!.clamp(0.0, 1.0),
                    minHeight: 4.5,
                    backgroundColor: Colors.white.withValues(alpha: 0.2),
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AppTheme.focusRing,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Ambient dark-gradient audio playback stage with local folder cover art.
class PlayerAudioStage extends StatelessWidget {
  /// Creates the audio stage.
  const PlayerAudioStage({
    required this.parentDir,
    required this.parentDirName,
    required this.trackName,
    super.key,
  });

  final String parentDir;
  final String parentDirName;
  final String trackName;

  @override
  Widget build(BuildContext context) {
    final folderEntry = FileEntry(
      name: parentDirName,
      path: parentDir,
      isDir: true,
      size: 0,
      modifiedAt: 0,
      fileType: FileType.directory,
    );
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            CinemaPalette.backdrop,
            CinemaPalette.overlaySurface,
            CinemaPalette.overlayCard,
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 210,
              height: 210,
              child: EntryArtwork(
                entry: folderEntry,
                borderRadius: AppTheme.radiusXl,
                darkFallback: true,
              ),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                trackName,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              parentDir,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.55),
                fontSize: 12.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Interactive pill button inside the bottom dock with explicit TV D-pad
/// focus ring and zero double-focus traps (`InkWell(canRequestFocus: false)`).
class PlayerDockPill extends StatefulWidget {
  /// Creates a dock pill button.
  const PlayerDockPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.focusNode,
    this.active = false,
    this.compact = false,
    this.touchTarget = false,
    this.tooltip,
    this.onFocusActivity,
    this.onDirectionalKey,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final bool active;
  final bool compact;

  /// When `true` (Android/iOS mobile touch), guarantees an outer `48×48` dp
  /// interactive and semantic tap box around the compact visual pill.
  final bool touchTarget;
  final String? tooltip;
  final VoidCallback? onFocusActivity;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;

  @override
  State<PlayerDockPill> createState() => _PlayerDockPillState();
}

class _PlayerDockPillState extends State<PlayerDockPill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final highlighted = _focused || widget.active;
    final iconOnly = widget.label.isEmpty;
    final visualPill = AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 110),
      padding: EdgeInsets.symmetric(
        horizontal: widget.compact ? 6 : 10,
        vertical: widget.compact ? 5 : 7,
      ),
      decoration: BoxDecoration(
        color: _focused
            ? Colors.white.withValues(alpha: 0.22)
            : widget.active
            ? AppTheme.seed.withValues(alpha: 0.26)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(
          color: _focused
              ? Colors.white
              : widget.active
              ? AppTheme.focusRing.withValues(alpha: 0.50)
              : Colors.white.withValues(alpha: 0.14),
          width: 2.0,
        ),
        boxShadow: _focused
            ? <BoxShadow>[
                BoxShadow(
                  color: AppTheme.focusRing.withValues(alpha: 0.55),
                  blurRadius: 12,
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            widget.icon,
            size: widget.compact ? 14 : 16,
            color: _focused
                ? Colors.white
                : highlighted
                ? AppTheme.focusRing
                : CinemaPalette.textSecondary,
          ),
          if (widget.label.isNotEmpty) ...[
            SizedBox(width: widget.compact ? 2.5 : 5),
            Text(
              widget.label,
              style: TextStyle(
                color: highlighted ? Colors.white : CinemaPalette.textSecondary,
                fontSize: widget.compact ? 11.0 : 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );

    final interactive = widget.touchTarget
        ? Material(
            type: MaterialType.transparency,
            child: InkWell(
              canRequestFocus: false,
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              onTap: widget.onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: Center(widthFactor: 1.0, child: visualPill),
              ),
            ),
          )
        : Material(
            type: MaterialType.transparency,
            child: InkWell(
              canRequestFocus: false,
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              onTap: widget.onTap,
              child: visualPill,
            ),
          );

    final pill = Semantics(
      button: true,
      selected: widget.active,
      label: iconOnly ? (widget.tooltip ?? '') : null,
      excludeSemantics: iconOnly,
      child: Focus(
        focusNode: widget.focusNode,
        onFocusChange: (focused) {
          if (mounted) setState(() => _focused = focused);
          if (focused) widget.onFocusActivity?.call();
        },
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent && isTvSelectKey(event.logicalKey)) {
            widget.onTap();
            return KeyEventResult.handled;
          }
          final dir = widget.onDirectionalKey?.call(event);
          if (dir != null && dir != KeyEventResult.ignored) {
            return dir;
          }
          return KeyEventResult.ignored;
        },
        child: interactive,
      ),
    );
    return widget.tooltip != null
        ? Tooltip(message: widget.tooltip!, child: pill)
        : pill;
  }
}

/// Floating debounced seek preview overlay shown when stepping via remote,
/// keyboard arrows, double-tap sides, or seek buttons before the batched seek commits.
class PlayerSeekPreviewBar extends StatelessWidget {
  /// Creates the seek preview overlay card.
  const PlayerSeekPreviewBar({
    required this.deltaSeconds,
    required this.target,
    required this.duration,
    super.key,
  });

  /// Accumulated relative offset in seconds (e.g. `+30`, `-20`).
  final int deltaSeconds;

  /// Proposed target playback timestamp.
  final Duration target;

  /// Total media duration.
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final totalMs = duration.inMilliseconds;
    final progress = totalMs > 0
        ? (target.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final sign = deltaSeconds >= 0 ? '+' : '';
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: AppTheme.cinemaGlass(
        borderRadius: AppTheme.radiusLg,
        enableBlur: false,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  deltaSeconds >= 0
                      ? Icons.fast_forward_rounded
                      : Icons.fast_rewind_rounded,
                  color: AppTheme.focusRing,
                  size: 22,
                ),
                const SizedBox(width: 8),
                Text(
                  '$sign${deltaSeconds}s',
                  style: const TextStyle(
                    color: AppTheme.focusRing,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                Text(
                  '${formatPlayerDuration(target)} / ${formatPlayerDuration(duration)}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: Colors.white.withValues(alpha: 0.18),
                valueColor: const AlwaysStoppedAnimation<Color>(
                  AppTheme.focusRing,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
