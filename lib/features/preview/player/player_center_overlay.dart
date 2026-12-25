import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Center floating translucent transport trio (`[↺ -Ns] [▶/❚❚] [↻ +Ns]`) shown
/// on compact/mobile screens when the HUD is visible so the bottom dock stays
/// clean and single-row without crowding.
class PlayerCenterTransportOverlay extends StatelessWidget {
  /// Creates the center transport overlay.
  const PlayerCenterTransportOverlay({
    required this.playing,
    required this.seekSeconds,
    required this.onTogglePlayPause,
    required this.onSeekBackward,
    required this.onSeekForward,
    this.playlistLength = 0,
    this.hasPrevEpisode = false,
    this.hasNextEpisode = false,
    this.onPrevEpisode,
    this.onNextEpisode,
    super.key,
  });

  final bool playing;
  final int seekSeconds;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onSeekBackward;
  final VoidCallback onSeekForward;
  final int playlistLength;
  final bool hasPrevEpisode;
  final bool hasNextEpisode;
  final VoidCallback? onPrevEpisode;
  final VoidCallback? onNextEpisode;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (playlistLength > 1) ...[
            _CenterCircleButton(
              size: 48,
              semanticLabel: l10n.previousEpisode,
              onTap: hasPrevEpisode ? onPrevEpisode : null,
              child: Icon(
                Icons.skip_previous_rounded,
                size: 24,
                color: hasPrevEpisode ? Colors.white : CinemaPalette.textMuted,
              ),
            ),
            const SizedBox(width: 14),
          ],
          _CenterCircleButton(
            size: 54,
            semanticLabel: l10n.seekBackwardSeconds(seekSeconds),
            onTap: onSeekBackward,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.replay_rounded, size: 22, color: Colors.white),
                Text(
                  '-${seekSeconds}s',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.0,
                    fontWeight: FontWeight.w700,
                    height: 1.0,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 22),
          _CenterCircleButton(
            size: 66,
            primary: true,
            semanticLabel: playing ? l10n.pause : l10n.playAction,
            onTap: onTogglePlayPause,
            child: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 36,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 22),
          _CenterCircleButton(
            size: 54,
            semanticLabel: l10n.seekForwardSeconds(seekSeconds),
            onTap: onSeekForward,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.forward_rounded,
                  size: 22,
                  color: Colors.white,
                ),
                Text(
                  '+${seekSeconds}s',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.0,
                    fontWeight: FontWeight.w700,
                    height: 1.0,
                  ),
                ),
              ],
            ),
          ),
          if (playlistLength > 1) ...[
            const SizedBox(width: 14),
            _CenterCircleButton(
              size: 48,
              semanticLabel: l10n.nextEpisode,
              onTap: hasNextEpisode ? onNextEpisode : null,
              child: Icon(
                Icons.skip_next_rounded,
                size: 24,
                color: hasNextEpisode ? Colors.white : CinemaPalette.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CenterCircleButton extends StatelessWidget {
  const _CenterCircleButton({
    required this.size,
    required this.semanticLabel,
    required this.child,
    this.primary = false,
    this.onTap,
  });

  final double size;
  final String semanticLabel;
  final Widget child;
  final bool primary;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: semanticLabel,
      excludeSemantics: true,
      child: Tooltip(
        message: semanticLabel,
        child: Material(
          color: primary
              ? AppTheme.seed.withValues(alpha: 0.90)
              : CinemaPalette.overlaySurface.withValues(alpha: 0.85),
          shape: CircleBorder(
            side: BorderSide(
              color: primary
                  ? Colors.white.withValues(alpha: 0.45)
                  : Colors.white.withValues(alpha: 0.28),
              width: 1.2,
            ),
          ),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: Center(child: child),
            ),
          ),
        ),
      ),
    );
  }
}
