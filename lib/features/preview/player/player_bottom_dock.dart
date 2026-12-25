import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/player/player_chrome_widgets.dart';
import 'package:orbis/features/preview/player/player_top_bar.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Floating frosted bottom transport dock for the media player.
///
/// Adapts across Mobile (`< 640dp`, compact 1-row dock paired with
/// `PlayerCenterTransportOverlay`) and Desktop / TV (`>= 640dp`, balanced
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

  List<String> _computeActiveDockKeys({required bool isCompact}) {
    return <String>[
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
  }

  KeyEventResult _handleDockKey(
    String key,
    KeyEvent event,
    List<FocusNode> activeDockNodes,
  ) {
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

  void _onDockFocused(String key) {
    _lastFocusedDockKey = key;
    widget.onUserActivity?.call();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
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
            final activeDockKeys = _computeActiveDockKeys(isCompact: isCompact);
            final activeDockNodes = activeDockKeys
                .map(_nodeForKey)
                .toList(growable: false);
            final dockRow = isCompact
                ? _buildCompactDockRow(context, strings, activeDockNodes)
                : _buildWideDockRow(
                    context,
                    strings: strings,
                    playing: playing,
                    maxWidth: constraints.maxWidth,
                    activeDockNodes: activeDockNodes,
                  );

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildSeekRow(
                  total: total,
                  position: position,
                  activeDockKeys: activeDockKeys,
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

  Widget _buildSeekRow({
    required int total,
    required int position,
    required List<String> activeDockKeys,
  }) {
    return Row(
      children: [
        Text(
          formatPlayerDuration(widget.status.position),
          style: const TextStyle(
            color: CinemaPalette.textSecondary,
            fontSize: 12.5,
            fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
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
            onMoveDown: () => _focusRememberedDockControl(activeDockKeys),
            onChanged: (value) =>
                widget.onSeek(Duration(milliseconds: value.round())),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          formatPlayerDuration(widget.status.duration),
          style: const TextStyle(
            color: CinemaPalette.textSecondary,
            fontSize: 12.5,
            fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _buildCompactDockRow(
    BuildContext context,
    AppLocalizations strings,
    List<FocusNode> activeDockNodes,
  ) {
    final platform = Theme.of(context).platform;
    final touchTarget =
        !widget.isTv &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
    final compactPills = <Widget>[
      if (widget.playlistLength > 1)
        PlayerDockPill(
          focusNode: _nodeForKey('episodes'),
          icon: Icons.playlist_play_rounded,
          label: strings.episodes,
          compact: true,
          touchTarget: touchTarget,
          onTap: widget.onOpenPlaylist,
          onFocusActivity: () => _onDockFocused('episodes'),
          onDirectionalKey: (e) =>
              _handleDockKey('episodes', e, activeDockNodes),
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
          onFocusActivity: () => _onDockFocused('subtitles'),
          onDirectionalKey: (e) =>
              _handleDockKey('subtitles', e, activeDockNodes),
        ),
      PlayerDockPill(
        focusNode: _nodeForKey('audio'),
        icon: Icons.audiotrack_outlined,
        label: strings.audioTrack,
        compact: true,
        touchTarget: touchTarget,
        active: widget.status.audioTracks.length > 1,
        onTap: widget.onOpenAudio,
        onFocusActivity: () => _onDockFocused('audio'),
        onDirectionalKey: (e) => _handleDockKey('audio', e, activeDockNodes),
      ),
      PlayerDockPill(
        focusNode: _nodeForKey('speed'),
        icon: Icons.speed_rounded,
        label: '${formatPlayerRate(widget.status.rate)}x',
        compact: true,
        touchTarget: touchTarget,
        active: widget.status.rate != 1.0,
        onTap: widget.onOpenSpeed,
        onFocusActivity: () => _onDockFocused('speed'),
        onDirectionalKey: (e) => _handleDockKey('speed', e, activeDockNodes),
      ),
      PlayerDockPill(
        focusNode: _nodeForKey('more'),
        icon: Icons.tune_rounded,
        label: strings.more,
        compact: true,
        touchTarget: touchTarget,
        onTap: widget.onOpenMore,
        onFocusActivity: () => _onDockFocused('more'),
        onDirectionalKey: (e) => _handleDockKey('more', e, activeDockNodes),
      ),
    ];
    return Row(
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
            onFocusActivity: () => _onDockFocused('fullscreen'),
            onDirectionalKey: (e) =>
                _handleDockKey('fullscreen', e, activeDockNodes),
          ),
        ],
      ],
    );
  }

  Widget _buildWideDockRow(
    BuildContext context, {
    required AppLocalizations strings,
    required bool playing,
    required double maxWidth,
    required List<FocusNode> activeDockNodes,
  }) {
    final tightWide = maxWidth < 940;
    final platform = Theme.of(context).platform;
    final wideMobileTouch =
        !widget.isTv &&
        tightWide &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
    final pillGap = tightWide ? 4.0 : 7.0;
    final leftCluster = _buildWideLeftCluster(
      strings: strings,
      playing: playing,
      tightWide: tightWide,
      wideMobileTouch: wideMobileTouch,
      pillGap: pillGap,
      activeDockNodes: activeDockNodes,
    );
    final rightCluster = _buildWideRightCluster(
      strings: strings,
      tightWide: tightWide,
      activeDockNodes: activeDockNodes,
    );

    return Row(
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

  List<Widget> _buildWideLeftCluster({
    required AppLocalizations strings,
    required bool playing,
    required bool tightWide,
    required bool wideMobileTouch,
    required double pillGap,
    required List<FocusNode> activeDockNodes,
  }) {
    return <Widget>[
      if (widget.playlistLength > 1) ...[
        TvFocusableSurface(
          focusNode: widget.hasPrevEpisode ? _nodeForKey('prev') : null,
          enabled: widget.hasPrevEpisode,
          width: tightWide ? 32 : 38,
          height: tightWide ? 32 : 38,
          borderRadius: AppTheme.radiusMd,
          borderWidth: 1.8,
          backgroundColor: Colors.transparent,
          focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.24),
          borderColor: Colors.transparent,
          focusedBorderColor: AppTheme.focusRing,
          tooltip: strings.previousEpisode,
          onFocusChange: (f) {
            if (f) _onDockFocused('prev');
          },
          onDirectionalKey: (e) => _handleDockKey('prev', e, activeDockNodes),
          onPressed: widget.hasPrevEpisode ? widget.onPrevEpisode : null,
          builder: (_, focused) => Center(
            child: Icon(
              Icons.skip_previous_rounded,
              size: tightWide ? 20 : 24,
              color: !widget.hasPrevEpisode
                  ? Colors.white.withValues(alpha: 0.30)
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
          tooltip: strings.seekBackS(widget.seekSeconds),
          onTap: widget.onSeekBackward!,
          onFocusActivity: () => _onDockFocused('seekBack'),
          onDirectionalKey: (e) =>
              _handleDockKey('seekBack', e, activeDockNodes),
        ),
        SizedBox(width: pillGap),
      ],
      _PlayerPlayPauseButton(
        playing: playing,
        label: playing ? strings.pause : strings.playAction,
        compact: tightWide,
        touchTarget: wideMobileTouch,
        focusNode: _playNode,
        onTap: widget.onTogglePlayPause,
        onFocusChange: (focused) {
          if (focused) _onDockFocused('playPause');
        },
        onDirectionalKey: (e) =>
            _handleDockKey('playPause', e, activeDockNodes),
      ),
      if (widget.onSeekForward != null) ...[
        SizedBox(width: pillGap),
        PlayerDockPill(
          focusNode: _nodeForKey('seekForward'),
          icon: Icons.forward_rounded,
          label: '+${widget.seekSeconds}s',
          compact: tightWide,
          tooltip: strings.seekForwardS(widget.seekSeconds),
          onTap: widget.onSeekForward!,
          onFocusActivity: () => _onDockFocused('seekForward'),
          onDirectionalKey: (e) =>
              _handleDockKey('seekForward', e, activeDockNodes),
        ),
      ],
      if (widget.playlistLength > 1) ...[
        SizedBox(width: pillGap),
        TvFocusableSurface(
          focusNode: widget.hasNextEpisode ? _nodeForKey('next') : null,
          enabled: widget.hasNextEpisode,
          width: tightWide ? 32 : 38,
          height: tightWide ? 32 : 38,
          borderRadius: AppTheme.radiusMd,
          borderWidth: 1.8,
          backgroundColor: Colors.transparent,
          focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.24),
          borderColor: Colors.transparent,
          focusedBorderColor: AppTheme.focusRing,
          tooltip: strings.nextEpisode,
          onFocusChange: (f) {
            if (f) _onDockFocused('next');
          },
          onDirectionalKey: (e) => _handleDockKey('next', e, activeDockNodes),
          onPressed: widget.hasNextEpisode ? widget.onNextEpisode : null,
          builder: (_, focused) => Center(
            child: Icon(
              Icons.skip_next_rounded,
              size: tightWide ? 20 : 24,
              color: !widget.hasNextEpisode
                  ? Colors.white.withValues(alpha: 0.30)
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
          l10n: strings,
          onChanged: (next) {
            widget.onUserActivity?.call();
            unawaited(widget.backend.setVolume(next));
          },
        ),
      ],
    ];
  }

  List<Widget> _buildWideRightCluster({
    required AppLocalizations strings,
    required bool tightWide,
    required List<FocusNode> activeDockNodes,
  }) {
    return <Widget>[
      if (widget.playlistLength > 1)
        PlayerDockPill(
          focusNode: _nodeForKey('episodes'),
          icon: Icons.playlist_play_rounded,
          label: strings.episodes,
          compact: tightWide,
          onTap: widget.onOpenPlaylist,
          onFocusActivity: () => _onDockFocused('episodes'),
          onDirectionalKey: (e) =>
              _handleDockKey('episodes', e, activeDockNodes),
        ),
      if (!widget.isAudio)
        PlayerDockPill(
          focusNode: _nodeForKey('subtitles'),
          icon: Icons.subtitles_outlined,
          label: strings.subtitles,
          compact: tightWide,
          active: widget.status.activeSubtitleTrackId != null,
          onTap: widget.onOpenSubtitles,
          onFocusActivity: () => _onDockFocused('subtitles'),
          onDirectionalKey: (e) =>
              _handleDockKey('subtitles', e, activeDockNodes),
        ),
      PlayerDockPill(
        focusNode: _nodeForKey('audio'),
        icon: Icons.audiotrack_outlined,
        label: strings.audioTrack,
        compact: tightWide,
        active: widget.status.audioTracks.length > 1,
        onTap: widget.onOpenAudio,
        onFocusActivity: () => _onDockFocused('audio'),
        onDirectionalKey: (e) => _handleDockKey('audio', e, activeDockNodes),
      ),
      PlayerDockPill(
        focusNode: _nodeForKey('speed'),
        icon: Icons.speed_rounded,
        label: '${formatPlayerRate(widget.status.rate)}x',
        compact: tightWide,
        active: widget.status.rate != 1.0,
        onTap: widget.onOpenSpeed,
        onFocusActivity: () => _onDockFocused('speed'),
        onDirectionalKey: (e) => _handleDockKey('speed', e, activeDockNodes),
      ),
      if (widget.activeEngineLabel != null && widget.onHotSwitchEngine != null)
        PlayerDockPill(
          focusNode: _nodeForKey('engine'),
          icon: Icons.swap_horiz_rounded,
          label: widget.switchingEngine ? '…' : widget.activeEngineLabel!,
          compact: tightWide,
          active: widget.activeEngineLabel == 'Media3',
          tooltip: strings.hotSwitchEngineMedia3Libmpv,
          onTap: widget.switchingEngine ? () {} : widget.onHotSwitchEngine!,
          onFocusActivity: () => _onDockFocused('engine'),
          onDirectionalKey: (e) => _handleDockKey('engine', e, activeDockNodes),
        ),
      PlayerDockPill(
        focusNode: _nodeForKey('more'),
        icon: Icons.tune_rounded,
        label: tightWide ? '' : strings.more,
        compact: tightWide,
        tooltip: strings.aspectRatioHwDecodeSeek,
        onTap: widget.onOpenMore,
        onFocusActivity: () => _onDockFocused('more'),
        onDirectionalKey: (e) => _handleDockKey('more', e, activeDockNodes),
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
          onFocusActivity: () => _onDockFocused('fullscreen'),
          onDirectionalKey: (e) =>
              _handleDockKey('fullscreen', e, activeDockNodes),
        ),
    ];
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
      color: _focused
          ? OrbisPalettes.brandAccent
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

/// Compact desktop volume mute button + inline horizontal slider for [PlayerBottomDock].
class _DesktopVolumeControl extends StatefulWidget {
  const _DesktopVolumeControl({
    required this.volume,
    required this.l10n,
    required this.onChanged,
  });

  final double volume;
  final AppLocalizations l10n;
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
          tooltip: muted ? widget.l10n.unmuteM : widget.l10n.muteM,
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
              label: widget.l10n.volume,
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
