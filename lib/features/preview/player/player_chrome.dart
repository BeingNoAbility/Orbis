import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/models.dart';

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

/// Floating frosted top bar for [MediaPlayerPage].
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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final hasActiveSub = status.activeSubtitleTrackId != null;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusLg,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: strings.back,
                color: Colors.white,
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 4),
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
                        fontSize: 14,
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
              IconButton(
                tooltip: strings.openExternalApp,
                color: Colors.white,
                onPressed: canOpenExternally ? onOpenExternally : null,
                icon: const Icon(Icons.open_in_new_rounded, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Floating frosted bottom transport dock for [MediaPlayerPage].
class PlayerBottomDock extends ConsumerWidget {
  /// Creates the bottom dock.
  const PlayerBottomDock({
    required this.backend,
    required this.status,
    required this.isAudio,
    required this.isFullscreen,
    required this.playlistLength,
    required this.hasPrevEpisode,
    required this.hasNextEpisode,
    required this.onSeek,
    required this.onTogglePlayPause,
    required this.onPrevEpisode,
    required this.onNextEpisode,
    required this.onOpenPlaylist,
    required this.onOpenSubtitles,
    required this.onOpenAudio,
    required this.onOpenSpeed,
    required this.onCycleFitMode,
    required this.onToggleHwdec,
    required this.onToggleFullscreen,
    this.activeEngineLabel,
    this.switchingEngine = false,
    this.onHotSwitchEngine,
    this.playPauseFocusNode,
    this.onUserActivity,
    super.key,
  });

  final PlayerBackend backend;
  final PlaybackStatus status;
  final bool isAudio;
  final bool isFullscreen;
  final int playlistLength;
  final bool hasPrevEpisode;
  final bool hasNextEpisode;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onPrevEpisode;
  final VoidCallback onNextEpisode;
  final VoidCallback onOpenPlaylist;
  final VoidCallback onOpenSubtitles;
  final VoidCallback onOpenAudio;
  final VoidCallback onOpenSpeed;
  final VoidCallback onCycleFitMode;
  final ValueChanged<bool> onToggleHwdec;
  final VoidCallback onToggleFullscreen;
  final String? activeEngineLabel;
  final bool switchingEngine;
  final VoidCallback? onHotSwitchEngine;
  final FocusNode? playPauseFocusNode;
  final VoidCallback? onUserActivity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final total = status.duration.inMilliseconds;
    final position = status.position.inMilliseconds.clamp(
      0,
      total == 0 ? 1 : total,
    );
    final playing = status.state == PlaybackState.playing;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: AppTheme.cinemaGlass(
        borderRadius: AppTheme.radiusLg,
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  formatPlayerDuration(status.position),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3.5,
                      activeTrackColor: AppTheme.focusRing,
                      inactiveTrackColor: Colors.white.withValues(alpha: 0.2),
                      thumbColor: Colors.white,
                      overlayColor: AppTheme.focusRing.withValues(alpha: 0.22),
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                    ),
                    child: Slider(
                      value: total == 0 ? 0 : position.toDouble(),
                      max: total == 0 ? 1 : total.toDouble(),
                      onChanged: (value) =>
                          onSeek(Duration(milliseconds: value.round())),
                    ),
                  ),
                ),
                Text(
                  formatPlayerDuration(status.duration),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            LayoutBuilder(
              builder: (context, constraints) {
                final controls = <Widget>[
                  if (playlistLength > 1)
                    IconButton(
                      tooltip: strings.isZh ? '上一集' : 'Previous episode',
                      color: hasPrevEpisode ? Colors.white : Colors.white30,
                      onPressed: hasPrevEpisode ? onPrevEpisode : null,
                      icon: const Icon(Icons.skip_previous_rounded),
                    ),
                  _PlayerPlayPauseButton(
                    playing: playing,
                    focusNode: playPauseFocusNode,
                    onTap: onTogglePlayPause,
                    onFocusChange: (focused) {
                      if (focused) onUserActivity?.call();
                    },
                  ),
                  if (playlistLength > 1)
                    IconButton(
                      tooltip: strings.isZh ? '下一集' : 'Next episode',
                      color: hasNextEpisode ? Colors.white : Colors.white30,
                      onPressed: hasNextEpisode ? onNextEpisode : null,
                      icon: const Icon(Icons.skip_next_rounded),
                    ),
                  const SizedBox(width: 8),
                  if (playlistLength > 1) ...[
                    PlayerDockPill(
                      icon: Icons.playlist_play_rounded,
                      label: strings.episodes,
                      onTap: onOpenPlaylist,
                      onFocusActivity: onUserActivity,
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (!isAudio) ...[
                    PlayerDockPill(
                      icon: Icons.subtitles_outlined,
                      label: strings.subtitles,
                      active: status.activeSubtitleTrackId != null,
                      onTap: onOpenSubtitles,
                      onFocusActivity: onUserActivity,
                    ),
                    const SizedBox(width: 8),
                  ],
                  PlayerDockPill(
                    icon: Icons.audiotrack_outlined,
                    label: strings.audioTrack,
                    active: status.audioTracks.length > 1,
                    onTap: onOpenAudio,
                    onFocusActivity: onUserActivity,
                  ),
                  const SizedBox(width: 8),
                  PlayerDockPill(
                    icon: Icons.speed_rounded,
                    label: '${formatPlayerRate(status.rate)}x',
                    active: status.rate != 1.0,
                    onTap: onOpenSpeed,
                    onFocusActivity: onUserActivity,
                  ),
                  if (!isAudio) ...[
                    const SizedBox(width: 8),
                    PlayerDockPill(
                      icon: Icons.aspect_ratio_rounded,
                      label: switch (status.fitMode) {
                        VideoFitMode.contain => strings.fitContain,
                        VideoFitMode.cover => strings.fitCover,
                        VideoFitMode.fill => strings.fitStretch,
                      },
                      onTap: onCycleFitMode,
                      onFocusActivity: onUserActivity,
                    ),
                  ],
                  const SizedBox(width: 8),
                  PlayerDockPill(
                    icon: Icons.memory_rounded,
                    label: status.hardwareDecode ? 'HW' : 'SW',
                    active: status.hardwareDecode,
                    tooltip: strings.isZh
                        ? '切换硬件解码'
                        : 'Toggle hardware decoding',
                    onTap: () {
                      final next = !status.hardwareDecode;
                      unawaited(backend.setHardwareDecode(enabled: next));
                      onToggleHwdec(next);
                    },
                    onFocusActivity: onUserActivity,
                  ),
                  if (activeEngineLabel != null &&
                      onHotSwitchEngine != null) ...[
                    const SizedBox(width: 8),
                    PlayerDockPill(
                      icon: Icons.swap_horiz_rounded,
                      label: switchingEngine ? '…' : activeEngineLabel!,
                      active: activeEngineLabel == 'Media3',
                      tooltip: strings.isZh ? '热切播放引擎（Media3 / libmpv，保留当前进度）' : 'Hot-switch engine (Media3 / libmpv, keeps position)',
                      onTap: switchingEngine ? () {} : onHotSwitchEngine!,
                      onFocusActivity: onUserActivity,
                    ),
                  ],
                  const SizedBox(width: 8),
                  PlayerDockPill(
                    icon: isFullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    label: isFullscreen
                        ? strings.exitFullscreen
                        : strings.fullscreen,
                    active: isFullscreen,
                    onTap: onToggleFullscreen,
                    onFocusActivity: onUserActivity,
                  ),
                ];
                if (constraints.maxWidth < 560) {
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: controls
                        .where((w) => w is! SizedBox)
                        .toList(growable: false),
                  );
                }
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: controls),
                );
              },
            ),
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
            Color(0xFF0B1324),
            Color(0xFF0E1B2A),
            Color(0xFF14182B),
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
                fontSize: 12,
              ),
            ),
          ],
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
            ? AppTheme.accent.withValues(alpha: 0.25)
            : Colors.white.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent ? AppTheme.accent : Colors.white70,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Primary Play/Pause button with TV-friendly D-pad cyan focus ring and zero
/// double-focus traps (`InkWell(canRequestFocus: false)`).
class _PlayerPlayPauseButton extends StatefulWidget {
  const _PlayerPlayPauseButton({
    required this.playing,
    required this.onTap,
    this.focusNode,
    this.onFocusChange,
  });

  final bool playing;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;

  @override
  State<_PlayerPlayPauseButton> createState() => _PlayerPlayPauseButtonState();
}

class _PlayerPlayPauseButtonState extends State<_PlayerPlayPauseButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (focused) {
        if (mounted) setState(() => _focused = focused);
        widget.onFocusChange?.call(focused);
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onTap();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        color: _focused ? AppTheme.seed : AppTheme.seed.withValues(alpha: 0.86),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          side: BorderSide(
            color: _focused
                ? AppTheme.focusRing
                : Colors.white.withValues(alpha: 0.24),
            width: _focused ? 2.2 : 1,
          ),
        ),
        child: InkWell(
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Icon(
              widget.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: Colors.white,
              size: 24,
            ),
          ),
        ),
      ),
    );
  }
}

/// Interactive pill button inside [PlayerBottomDock] with explicit TV D-pad
/// focus ring and zero double-focus traps (`InkWell(canRequestFocus: false)`).
class PlayerDockPill extends StatefulWidget {
  /// Creates a dock pill button.
  const PlayerDockPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.tooltip,
    this.onFocusActivity,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final String? tooltip;
  final VoidCallback? onFocusActivity;

  @override
  State<PlayerDockPill> createState() => _PlayerDockPillState();
}

class _PlayerDockPillState extends State<PlayerDockPill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final highlighted = _focused || widget.active;
    final pill = Focus(
      onFocusChange: (focused) {
        if (mounted) setState(() => _focused = focused);
        if (focused) widget.onFocusActivity?.call();
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onTap();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        color: _focused
            ? AppTheme.focusRing.withValues(alpha: 0.30)
            : widget.active
            ? AppTheme.focusRing.withValues(alpha: 0.22)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: InkWell(
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(
                color: _focused
                    ? AppTheme.focusRing
                    : widget.active
                    ? AppTheme.focusRing.withValues(alpha: 0.55)
                    : Colors.white.withValues(alpha: 0.12),
                width: _focused ? 2.0 : 1.0,
              ),
              boxShadow: _focused
                  ? <BoxShadow>[
                      BoxShadow(
                        color: AppTheme.focusRing.withValues(alpha: 0.35),
                        blurRadius: 10,
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  widget.icon,
                  size: 16,
                  color: highlighted ? AppTheme.focusRing : Colors.white70,
                ),
                const SizedBox(width: 5),
                Text(
                  widget.label,
                  style: TextStyle(
                    color: highlighted ? Colors.white : Colors.white70,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return widget.tooltip != null
        ? Tooltip(message: widget.tooltip!, child: pill)
        : pill;
  }
}

/// Floating debounced seek preview overlay shown when stepping ±10s via remote
/// or keyboard arrows before the batched seek commits.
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
