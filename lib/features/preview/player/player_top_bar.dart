import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// Formats a playback rate multiplier concisely (e.g. `1.0`, `1.25`, `1.5`).
String formatPlayerRate(double rate) {
  if (rate == rate.roundToDouble()) return rate.toStringAsFixed(1);
  return rate.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
}

/// Formats a playback timestamp (`HH:MM:SS` or `MM:SS`).
String formatPlayerDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
}

/// Floating frosted top bar for the media player.
class PlayerTopBar extends ConsumerWidget {
  /// Creates the top bar.
  const PlayerTopBar({
    required this.title,
    required this.status,
    required this.playlistLength,
    required this.playlistIndex,
    required this.canOpenExternally,
    required this.onOpenExternally,
    this.engineLabel,
    this.isTv = false,
    this.backFocusNode,
    this.externalFocusNode,
    this.onMoveDown,
    this.onFocusActivity,
    super.key,
  });

  /// Active media display name.
  final String title;

  /// Current playback status.
  final PlaybackStatus status;

  /// Number of sibling episodes in playlist.
  final int playlistLength;

  /// Zero-based active episode index (`-1` if not in playlist).
  final int playlistIndex;

  /// Whether external native playback is currently ready.
  final bool canOpenExternally;

  /// Opens the current item in a native external player.
  final VoidCallback onOpenExternally;

  /// Optional active playback engine badge (`Media3` / `libmpv`) on Android.
  final String? engineLabel;

  /// Disables live GPU BackdropFilter blur over 4K video on Android TV.
  final bool isTv;

  /// Focus node for the back button (Row 0 left).
  final FocusNode? backFocusNode;

  /// Focus node for the external-player button (Row 0 right).
  final FocusNode? externalFocusNode;

  /// Invoked when pressing `ArrowDown` on any top-bar button (jumps to SeekBar).
  final VoidCallback? onMoveDown;

  /// Resets HUD auto-hide timer when top-bar focus changes.
  final VoidCallback? onFocusActivity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final hasActiveSub = status.activeSubtitleTrackId != null;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusLg,
          enableBlur: !isTv,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                TvFocusableSurface(
                  focusNode: backFocusNode,
                  width: 40,
                  height: 40,
                  borderRadius: 10,
                  borderWidth: 2.0,
                  backgroundColor: Colors.transparent,
                  focusedBackgroundColor: AppTheme.focusRing.withValues(
                    alpha: 0.24,
                  ),
                  borderColor: Colors.transparent,
                  focusedBorderColor: AppTheme.focusRing,
                  tooltip: strings.back,
                  clampUp: true,
                  clampLeft: true,
                  clampRight: !canOpenExternally,
                  onMoveRight: canOpenExternally && externalFocusNode != null
                      ? () => externalFocusNode!.requestFocus()
                      : null,
                  onMoveDown: onMoveDown,
                  clampDown: true,
                  onFocusChange: (f) {
                    if (f) onFocusActivity?.call();
                  },
                  onPressed: () => Navigator.of(context).pop(),
                  builder: (_, focused) => Center(
                    child: Icon(
                      Icons.arrow_back_rounded,
                      size: 22,
                      color: focused ? AppTheme.focusRing : Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      Row(
                        children: [
                          if (engineLabel != null) ...[
                            PlayerTopChip(label: engineLabel!, accent: true),
                            const SizedBox(width: 6),
                          ],
                          if (playlistLength > 1 && playlistIndex >= 0)
                            PlayerTopChip(
                              label: '${playlistIndex + 1} / $playlistLength',
                            ),
                          if (hasActiveSub) ...[
                            const SizedBox(width: 6),
                            const PlayerTopChip(label: 'SUB', accent: true),
                          ],
                          if (status.rate != 1.0) ...[
                            const SizedBox(width: 6),
                            PlayerTopChip(
                              label: '${formatPlayerRate(status.rate)}x',
                              accent: true,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                TvFocusableSurface(
                  focusNode: externalFocusNode,
                  enabled: canOpenExternally,
                  width: 40,
                  height: 40,
                  borderRadius: 10,
                  borderWidth: 2.0,
                  backgroundColor: Colors.transparent,
                  focusedBackgroundColor: AppTheme.focusRing.withValues(
                    alpha: 0.24,
                  ),
                  borderColor: Colors.transparent,
                  focusedBorderColor: AppTheme.focusRing,
                  tooltip: strings.openExternalApp,
                  clampUp: true,
                  clampRight: true,
                  clampLeft: backFocusNode == null,
                  onMoveLeft: backFocusNode != null
                      ? () => backFocusNode!.requestFocus()
                      : null,
                  onMoveDown: onMoveDown,
                  clampDown: true,
                  onFocusChange: (f) {
                    if (f) onFocusActivity?.call();
                  },
                  onPressed: canOpenExternally ? onOpenExternally : null,
                  builder: (_, focused) => Center(
                    child: Icon(
                      Icons.open_in_new_rounded,
                      size: 20,
                      color: !canOpenExternally
                          ? Colors.white.withValues(alpha: 0.30)
                          : focused
                          ? AppTheme.focusRing
                          : Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Small metadata badge shown beneath the media title in [PlayerTopBar].
class PlayerTopChip extends StatelessWidget {
  /// Creates a top bar chip.
  const PlayerTopChip({required this.label, this.accent = false, super.key});

  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 2),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: accent
            ? OrbisPalettes.infoLight.withValues(alpha: 0.55)
            : Colors.white.withValues(alpha: 0.12),
        border: accent
            ? Border.all(
                color: CinemaPalette.accent.withValues(alpha: 0.45),
                width: 0.8,
              )
            : null,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent
              ? CinemaPalette.textPrimary
              : CinemaPalette.textSecondary,
          fontSize: 11.0,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
