import 'dart:async';

import 'package:orbis/core/l10n/app_strings.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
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
    final strings = ref.watch(appStringsProvider);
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
                          ? Colors.white30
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
    final l10n = AppStrings.l10nFor(
      Localizations.maybeLocaleOf(context)?.languageCode == 'zh',
    );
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
                color: hasPrevEpisode ? Colors.white : Colors.white54,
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
                    fontSize: 10.5,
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
                    fontSize: 10.5,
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
                color: hasNextEpisode ? Colors.white : Colors.white54,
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
              : const Color(0xBB0C1322),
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

/// Floating frosted bottom transport dock for [MediaPlayerPage].
///
/// Adapts across Mobile (`< 640dp`, compact 1-row dock paired with
/// [PlayerCenterTransportOverlay]) and Desktop / TV (`>= 640dp`, balanced
/// 2-cluster 1-row transport + quick pills + `More` overflow sheet) with a
/// unified deterministic D-pad focus graph across SeekBar ↔ Left/Right clusters
/// so focus never escapes into empty space or gets trapped on the slider.
class PlayerBottomDock extends ConsumerStatefulWidget {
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
    required this.onOpenMore,
    required this.onToggleFullscreen,
    this.seekSeconds = 10,
    this.isTv = false,
    this.onSeekBackward,
    this.onSeekForward,
    this.onStepSeek,
    this.activeEngineLabel,
    this.switchingEngine = false,
    this.onHotSwitchEngine,
    this.playPauseFocusNode,
    this.seekBarFocusNode,
    this.onSeekMoveUp,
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
  final VoidCallback onOpenMore;
  final VoidCallback onToggleFullscreen;
  final int seekSeconds;
  final bool isTv;
  final VoidCallback? onSeekBackward;
  final VoidCallback? onSeekForward;
  final ValueChanged<int>? onStepSeek;
  final String? activeEngineLabel;
  final bool switchingEngine;
  final VoidCallback? onHotSwitchEngine;
  final FocusNode? playPauseFocusNode;
  final FocusNode? seekBarFocusNode;
  final VoidCallback? onSeekMoveUp;
  final VoidCallback? onUserActivity;

  @override
  ConsumerState<PlayerBottomDock> createState() => _PlayerBottomDockState();
}

class _PlayerBottomDockState extends ConsumerState<PlayerBottomDock> {
  final FocusNode _internalSeekBarNode = FocusNode(
    debugLabel: 'orbis-player-seekbar-internal',
  );
  final FocusNode _internalPlayPauseNode = FocusNode(
    debugLabel: 'orbis-player-play-internal',
  );
  final Map<String, FocusNode> _dockNodes = <String, FocusNode>{};
  String _lastFocusedDockKey = 'playPause';

  FocusNode get _seekNode => widget.seekBarFocusNode ?? _internalSeekBarNode;
  FocusNode get _playNode =>
      widget.playPauseFocusNode ?? _internalPlayPauseNode;

  FocusNode _nodeForKey(String key) {
    if (key == 'playPause') return _playNode;
    return _dockNodes.putIfAbsent(
      key,
      () => FocusNode(debugLabel: 'orbis-dock-$key'),
    );
  }

  void _focusRememberedDockControl(List<String> activeKeys) {
    final targetKey = activeKeys.contains(_lastFocusedDockKey)
        ? _lastFocusedDockKey
        : (activeKeys.contains('playPause')
              ? 'playPause'
              : (activeKeys.isNotEmpty ? activeKeys.first : null));
    if (targetKey == null) return;
    TvLinearFocusHelper.focusAndReveal(_nodeForKey(targetKey));
  }

  @override
  void dispose() {
    _internalSeekBarNode.dispose();
    _internalPlayPauseNode.dispose();
    for (final node in _dockNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final total = widget.status.duration.inMilliseconds;
    final position = widget.status.position.inMilliseconds.clamp(
      0,
      total == 0 ? 1 : total,
    );
    final playing = widget.status.state == PlaybackState.playing;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: AppTheme.cinemaGlass(
        borderRadius: AppTheme.radiusLg,
        enableBlur: !widget.isTv,
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isCompact = constraints.maxWidth < 640;

            // Compute active ordered dock keys upfront so SeekBar ArrowDown
            // and unified Left/Right row traversal share one deterministic list.
            final activeDockKeys = <String>[
              if (!isCompact) ...[
                if (widget.playlistLength > 1 && widget.hasPrevEpisode) 'prev',
                if (widget.onSeekBackward != null) 'seekBack',
                'playPause',
                if (widget.onSeekForward != null) 'seekForward',
                if (widget.playlistLength > 1 && widget.hasNextEpisode) 'next',
              ],
              if (widget.playlistLength > 1) 'episodes',
              if (!widget.isAudio) 'subtitles',
              'audio',
              'speed',
              if (!isCompact &&
                  widget.activeEngineLabel != null &&
                  widget.onHotSwitchEngine != null)
                'engine',
              'more',
              if (!widget.isTv) 'fullscreen',
            ];
            final activeDockNodes = activeDockKeys
                .map(_nodeForKey)
                .toList(growable: false);

            KeyEventResult dockKeyHandler(String key, KeyEvent event) {
              return TvLinearFocusHelper.handleRowKey(
                event,
                current: _nodeForKey(key),
                nodes: activeDockNodes,
                onMoveUp: () {
                  widget.onUserActivity?.call();
                  _seekNode.requestFocus();
                },
                clampHorizontal: true,
                clampUp: true,
                clampDown: true,
              );
            }

            void onDockFocused(String key) {
              _lastFocusedDockKey = key;
              widget.onUserActivity?.call();
            }

            Widget dockRow;
            if (isCompact) {
              // Mobile single-row clean dock: transport lives in
              // PlayerCenterTransportOverlay while secondary tools live in
              // the More sheet — zero wrapping or crowding.
              final platform = Theme.of(context).platform;
              final touchTarget =
                  !widget.isTv &&
                  (platform == TargetPlatform.android ||
                      platform == TargetPlatform.iOS);
              final compactPills = <Widget>[
                if (widget.playlistLength > 1)
                  PlayerDockPill(
                    focusNode: _nodeForKey('episodes'),
                    icon: Icons.playlist_play_rounded,
                    label: strings.episodes,
                    compact: true,
                    touchTarget: touchTarget,
                    onTap: widget.onOpenPlaylist,
                    onFocusActivity: () => onDockFocused('episodes'),
                    onDirectionalKey: (e) => dockKeyHandler('episodes', e),
                  ),
                if (!widget.isAudio)
                  PlayerDockPill(
                    focusNode: _nodeForKey('subtitles'),
                    icon: Icons.subtitles_outlined,
                    label: strings.subtitles,
                    compact: true,
                    touchTarget: touchTarget,
                    active: widget.status.activeSubtitleTrackId != null,
                    onTap: widget.onOpenSubtitles,
                    onFocusActivity: () => onDockFocused('subtitles'),
                    onDirectionalKey: (e) => dockKeyHandler('subtitles', e),
                  ),
                PlayerDockPill(
                  focusNode: _nodeForKey('audio'),
                  icon: Icons.audiotrack_outlined,
                  label: strings.audioTrack,
                  compact: true,
                  touchTarget: touchTarget,
                  active: widget.status.audioTracks.length > 1,
                  onTap: widget.onOpenAudio,
                  onFocusActivity: () => onDockFocused('audio'),
                  onDirectionalKey: (e) => dockKeyHandler('audio', e),
                ),
                PlayerDockPill(
                  focusNode: _nodeForKey('speed'),
                  icon: Icons.speed_rounded,
                  label: '${formatPlayerRate(widget.status.rate)}x',
                  compact: true,
                  touchTarget: touchTarget,
                  active: widget.status.rate != 1.0,
                  onTap: widget.onOpenSpeed,
                  onFocusActivity: () => onDockFocused('speed'),
                  onDirectionalKey: (e) => dockKeyHandler('speed', e),
                ),
                PlayerDockPill(
                  focusNode: _nodeForKey('more'),
                  icon: Icons.tune_rounded,
                  label: strings.l10n.more,
                  compact: true,
                  touchTarget: touchTarget,
                  onTap: widget.onOpenMore,
                  onFocusActivity: () => onDockFocused('more'),
                  onDirectionalKey: (e) => dockKeyHandler('more', e),
                ),
              ];
              dockRow = Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (var i = 0; i < compactPills.length; i++) ...[
                            if (i > 0) const SizedBox(width: 4),
                            compactPills[i],
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (!widget.isTv) ...[
                    const SizedBox(width: 4),
                    PlayerDockPill(
                      focusNode: _nodeForKey('fullscreen'),
                      icon: widget.isFullscreen
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                      label: '',
                      compact: true,
                      touchTarget: touchTarget,
                      active: widget.isFullscreen,
                      tooltip: widget.isFullscreen
                          ? strings.exitFullscreen
                          : strings.fullscreen,
                      onTap: widget.onToggleFullscreen,
                      onFocusActivity: () => onDockFocused('fullscreen'),
                      onDirectionalKey: (e) => dockKeyHandler('fullscreen', e),
                    ),
                  ],
                ],
              );
            } else {
              // Wide Desktop / TV balanced 2-cluster 1-row dock:
              // Left: [Prev] [-Ns] [Play/Pause] [+Ns] [Next]
              // Right: [Episodes] [Subtitles] [Audio] [Speed] [Engine] [More] [Fullscreen]
              // Unified deterministic horizontal traversal spans BOTH clusters!
              final tightWide = constraints.maxWidth < 940;
              final platform = Theme.of(context).platform;
              final wideMobileTouch =
                  !widget.isTv &&
                  tightWide &&
                  (platform == TargetPlatform.android ||
                      platform == TargetPlatform.iOS);
              final pillGap = tightWide ? 4.0 : 7.0;
              final leftCluster = <Widget>[
                if (widget.playlistLength > 1) ...[
                  TvFocusableSurface(
                    focusNode: widget.hasPrevEpisode
                        ? _nodeForKey('prev')
                        : null,
                    enabled: widget.hasPrevEpisode,
                    width: tightWide ? 32 : 38,
                    height: tightWide ? 32 : 38,
                    borderRadius: AppTheme.radiusMd,
                    borderWidth: 1.8,
                    backgroundColor: Colors.transparent,
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.24,
                    ),
                    borderColor: Colors.transparent,
                    focusedBorderColor: AppTheme.focusRing,
                    tooltip: strings.l10n.previousEpisode,
                    onFocusChange: (f) {
                      if (f) onDockFocused('prev');
                    },
                    onDirectionalKey: (e) => dockKeyHandler('prev', e),
                    onPressed: widget.hasPrevEpisode
                        ? widget.onPrevEpisode
                        : null,
                    builder: (_, focused) => Center(
                      child: Icon(
                        Icons.skip_previous_rounded,
                        size: tightWide ? 20 : 24,
                        color: !widget.hasPrevEpisode
                            ? Colors.white30
                            : focused
                            ? AppTheme.focusRing
                            : Colors.white,
                      ),
                    ),
                  ),
                  SizedBox(width: pillGap),
                ],
                if (widget.onSeekBackward != null) ...[
                  PlayerDockPill(
                    focusNode: _nodeForKey('seekBack'),
                    icon: Icons.replay_rounded,
                    label: '-${widget.seekSeconds}s',
                    compact: tightWide,
                    tooltip: strings.l10n.seekBackS(widget.seekSeconds),
                    onTap: widget.onSeekBackward!,
                    onFocusActivity: () => onDockFocused('seekBack'),
                    onDirectionalKey: (e) => dockKeyHandler('seekBack', e),
                  ),
                  SizedBox(width: pillGap),
                ],
                _PlayerPlayPauseButton(
                  playing: playing,
                  label: playing ? strings.l10n.pause : strings.l10n.playAction,
                  compact: tightWide,
                  touchTarget: wideMobileTouch,
                  focusNode: _playNode,
                  onTap: widget.onTogglePlayPause,
                  onFocusChange: (focused) {
                    if (focused) onDockFocused('playPause');
                  },
                  onDirectionalKey: (e) => dockKeyHandler('playPause', e),
                ),
                if (widget.onSeekForward != null) ...[
                  SizedBox(width: pillGap),
                  PlayerDockPill(
                    focusNode: _nodeForKey('seekForward'),
                    icon: Icons.forward_rounded,
                    label: '+${widget.seekSeconds}s',
                    compact: tightWide,
                    tooltip: strings.l10n.seekForwardS(widget.seekSeconds),
                    onTap: widget.onSeekForward!,
                    onFocusActivity: () => onDockFocused('seekForward'),
                    onDirectionalKey: (e) => dockKeyHandler('seekForward', e),
                  ),
                ],
                if (widget.playlistLength > 1) ...[
                  SizedBox(width: pillGap),
                  TvFocusableSurface(
                    focusNode: widget.hasNextEpisode
                        ? _nodeForKey('next')
                        : null,
                    enabled: widget.hasNextEpisode,
                    width: tightWide ? 32 : 38,
                    height: tightWide ? 32 : 38,
                    borderRadius: AppTheme.radiusMd,
                    borderWidth: 1.8,
                    backgroundColor: Colors.transparent,
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.24,
                    ),
                    borderColor: Colors.transparent,
                    focusedBorderColor: AppTheme.focusRing,
                    tooltip: strings.l10n.nextEpisode,
                    onFocusChange: (f) {
                      if (f) onDockFocused('next');
                    },
                    onDirectionalKey: (e) => dockKeyHandler('next', e),
                    onPressed: widget.hasNextEpisode
                        ? widget.onNextEpisode
                        : null,
                    builder: (_, focused) => Center(
                      child: Icon(
                        Icons.skip_next_rounded,
                        size: tightWide ? 20 : 24,
                        color: !widget.hasNextEpisode
                            ? Colors.white30
                            : focused
                            ? AppTheme.focusRing
                            : Colors.white,
                      ),
                    ),
                  ),
                ],
                if (!widget.isTv && !tightWide) ...[
                  SizedBox(width: pillGap + 2),
                  _DesktopVolumeControl(
                    volume: widget.status.volume,
                    isZh: strings.isZh,
                    onChanged: (next) {
                      widget.onUserActivity?.call();
                      unawaited(widget.backend.setVolume(next));
                    },
                  ),
                ],
              ];

              final rightCluster = <Widget>[
                if (widget.playlistLength > 1)
                  PlayerDockPill(
                    focusNode: _nodeForKey('episodes'),
                    icon: Icons.playlist_play_rounded,
                    label: strings.episodes,
                    compact: tightWide,
                    onTap: widget.onOpenPlaylist,
                    onFocusActivity: () => onDockFocused('episodes'),
                    onDirectionalKey: (e) => dockKeyHandler('episodes', e),
                  ),
                if (!widget.isAudio)
                  PlayerDockPill(
                    focusNode: _nodeForKey('subtitles'),
                    icon: Icons.subtitles_outlined,
                    label: strings.subtitles,
                    compact: tightWide,
                    active: widget.status.activeSubtitleTrackId != null,
                    onTap: widget.onOpenSubtitles,
                    onFocusActivity: () => onDockFocused('subtitles'),
                    onDirectionalKey: (e) => dockKeyHandler('subtitles', e),
                  ),
                PlayerDockPill(
                  focusNode: _nodeForKey('audio'),
                  icon: Icons.audiotrack_outlined,
                  label: strings.audioTrack,
                  compact: tightWide,
                  active: widget.status.audioTracks.length > 1,
                  onTap: widget.onOpenAudio,
                  onFocusActivity: () => onDockFocused('audio'),
                  onDirectionalKey: (e) => dockKeyHandler('audio', e),
                ),
                PlayerDockPill(
                  focusNode: _nodeForKey('speed'),
                  icon: Icons.speed_rounded,
                  label: '${formatPlayerRate(widget.status.rate)}x',
                  compact: tightWide,
                  active: widget.status.rate != 1.0,
                  onTap: widget.onOpenSpeed,
                  onFocusActivity: () => onDockFocused('speed'),
                  onDirectionalKey: (e) => dockKeyHandler('speed', e),
                ),
                if (widget.activeEngineLabel != null &&
                    widget.onHotSwitchEngine != null)
                  PlayerDockPill(
                    focusNode: _nodeForKey('engine'),
                    icon: Icons.swap_horiz_rounded,
                    label: widget.switchingEngine
                        ? '…'
                        : widget.activeEngineLabel!,
                    compact: tightWide,
                    active: widget.activeEngineLabel == 'Media3',
                    tooltip: strings.l10n.hotSwitchEngineMedia3Libmpv,
                    onTap: widget.switchingEngine
                        ? () {}
                        : widget.onHotSwitchEngine!,
                    onFocusActivity: () => onDockFocused('engine'),
                    onDirectionalKey: (e) => dockKeyHandler('engine', e),
                  ),
                PlayerDockPill(
                  focusNode: _nodeForKey('more'),
                  icon: Icons.tune_rounded,
                  label: tightWide ? '' : (strings.l10n.more),
                  compact: tightWide,
                  tooltip: strings.l10n.aspectRatioHwDecodeSeek,
                  onTap: widget.onOpenMore,
                  onFocusActivity: () => onDockFocused('more'),
                  onDirectionalKey: (e) => dockKeyHandler('more', e),
                ),
                if (!widget.isTv)
                  PlayerDockPill(
                    focusNode: _nodeForKey('fullscreen'),
                    icon: widget.isFullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    label: widget.isFullscreen
                        ? strings.exitFullscreen
                        : strings.fullscreen,
                    compact: tightWide,
                    active: widget.isFullscreen,
                    tooltip: widget.isFullscreen
                        ? strings.exitFullscreen
                        : strings.fullscreen,
                    onTap: widget.onToggleFullscreen,
                    onFocusActivity: () => onDockFocused('fullscreen'),
                    onDirectionalKey: (e) => dockKeyHandler('fullscreen', e),
                  ),
              ];

              dockRow = Row(
                children: [
                  Row(mainAxisSize: MainAxisSize.min, children: leftCluster),
                  SizedBox(width: tightWide ? 6 : 12),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < rightCluster.length; i++) ...[
                              if (i > 0) SizedBox(width: pillGap),
                              rightCluster[i],
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(
                      formatPlayerDuration(widget.status.position),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12.5,
                        fontFeatures: <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TvSeekBar(
                        focusNode: _seekNode,
                        value: total == 0 ? 0 : position.toDouble(),
                        max: total == 0 ? 1 : total.toDouble(),
                        seekSeconds: widget.seekSeconds,
                        onStepSeek: widget.onStepSeek,
                        onTogglePlayPause: widget.onTogglePlayPause,
                        onFocusActivity: widget.onUserActivity,
                        onMoveUp: widget.onSeekMoveUp,
                        onMoveDown: () =>
                            _focusRememberedDockControl(activeDockKeys),
                        onChanged: (value) => widget.onSeek(
                          Duration(milliseconds: value.round()),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatPlayerDuration(widget.status.duration),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12.5,
                        fontFeatures: <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                dockRow,
              ],
            );
          },
        ),
      ),
    );
  }
}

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
                fontSize: 12.5,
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
            ? const Color(0xFF0369A1).withValues(alpha: 0.55)
            : Colors.white.withValues(alpha: 0.12),
        border: accent
            ? Border.all(
                color: const Color(0xFF38BDF8).withValues(alpha: 0.45),
                width: 0.8,
              )
            : null,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent ? const Color(0xFFE0F2FE) : Colors.white70,
          fontSize: 10.5,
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
    required this.label,
    required this.onTap,
    this.compact = false,
    this.touchTarget = false,
    this.focusNode,
    this.onFocusChange,
    this.onDirectionalKey,
  });

  final bool playing;
  final String label;
  final VoidCallback onTap;
  final bool compact;
  final bool touchTarget;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;

  @override
  State<_PlayerPlayPauseButton> createState() => _PlayerPlayPauseButtonState();
}

class _PlayerPlayPauseButtonState extends State<_PlayerPlayPauseButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final visualButton = Material(
      // Visually separate resting brand fill from high-contrast D-pad focus
      // (white border + bright highlight) so TV users always know where focus is.
      color: _focused
          ? const Color(0xFF1D9BF0)
          : AppTheme.seed.withValues(alpha: 0.72),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        side: BorderSide(
          color: _focused ? Colors.white : Colors.white.withValues(alpha: 0.18),
          width: 2.0,
        ),
      ),
      elevation: _focused ? 4 : 0,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: widget.compact ? 9 : 14,
          vertical: widget.compact ? 5 : 7,
        ),
        child: Icon(
          widget.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          color: Colors.white,
          size: widget.compact ? 21 : 24,
        ),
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
                child: Center(widthFactor: 1.0, child: visualButton),
              ),
            ),
          )
        : Material(
            type: MaterialType.transparency,
            child: InkWell(
              canRequestFocus: false,
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              onTap: widget.onTap,
              child: visualButton,
            ),
          );

    return Semantics(
      button: true,
      label: widget.label,
      excludeSemantics: true,
      child: Tooltip(
        message: widget.label,
        child: Focus(
          focusNode: widget.focusNode,
          onFocusChange: (focused) {
            if (mounted) setState(() => _focused = focused);
            widget.onFocusChange?.call(focused);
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
        // Distinct focus vs active styling: active pills use a soft brand tint,
        // while D-pad focused pills show an unmistakable bright white border & lift.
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
                : Colors.white70,
          ),
          if (widget.label.isNotEmpty) ...[
            SizedBox(width: widget.compact ? 2.5 : 5),
            Text(
              widget.label,
              style: TextStyle(
                color: highlighted ? Colors.white : Colors.white70,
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

/// Compact desktop volume mute button + inline horizontal slider for [PlayerBottomDock].
class _DesktopVolumeControl extends StatefulWidget {
  const _DesktopVolumeControl({
    required this.volume,
    required this.isZh,
    required this.onChanged,
  });

  final double volume;
  final bool isZh;
  final ValueChanged<double> onChanged;

  @override
  State<_DesktopVolumeControl> createState() => _DesktopVolumeControlState();
}

class _DesktopVolumeControlState extends State<_DesktopVolumeControl> {
  double _lastNonZero = 100.0;

  @override
  Widget build(BuildContext context) {
    final vol = widget.volume.clamp(0.0, 100.0);
    if (vol > 1.0) {
      _lastNonZero = vol;
    }
    final muted = vol < 0.5;
    final icon = muted
        ? Icons.volume_off_rounded
        : (vol < 50 ? Icons.volume_down_rounded : Icons.volume_up_rounded);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: muted
              ? (AppStrings.l10nFor(widget.isZh).unmuteM)
              : (AppStrings.l10nFor(widget.isZh).muteM),
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          onPressed: () => widget.onChanged(muted ? _lastNonZero : 0.0),
          icon: Icon(icon, size: 18, color: Colors.white),
        ),
        SizedBox(
          width: 78,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
              activeTrackColor: AppTheme.focusRing,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
              thumbColor: Colors.white,
            ),
            child: Semantics(
              label: AppStrings.l10nFor(widget.isZh).volume,
              value: '${vol.round()}%',
              child: Slider(
                value: vol,
                min: 0,
                max: 100,
                onChanged: widget.onChanged,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
