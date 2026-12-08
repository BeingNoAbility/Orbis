part of '../media_player_page.dart';

/// Top bar, video/audio stage, overlay controls, and error/loading states.
extension _MediaPlayerStage on _MediaPlayerPageState {
  Widget _buildTopBar(PlaybackStatus status, {required bool isTv}) {
    final showEngine = _canHotSwitchEngine && !_loading && _error == null;
    final canExternal = _serverId != null;
    return PlayerTopBar(
      title: _currentName,
      status: status,
      playlistLength: _playlist.length,
      playlistIndex: _playlistIndex,
      canOpenExternally: canExternal,
      isTv: isTv,
      engineLabel: showEngine ? (_activeUseMedia3 ? 'Media3' : 'libmpv') : null,
      backFocusNode: _topBackFocus,
      externalFocusNode: _topExternalFocus,
      onFocusActivity: _scheduleAutoHide,
      onMoveDown: () {
        _scheduleAutoHide();
        if (_seekBarFocus.context != null) {
          _seekBarFocus.requestFocus();
        } else {
          _playPauseFocus.requestFocus();
        }
      },
      onOpenExternally: () => unawaited(_openExternally()),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required bool isTv,
    required int seekStep,
  }) {
    if (_loading) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const Center(
            child: CircularProgressIndicator(color: AppTheme.focusRing),
          ),
          _buildTopBar(const PlaybackStatus(), isTv: isTv),
        ],
      );
    }
    if (_error != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: AppTheme.cinemaGlass(
                enableBlur: !isTv,
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      color: Colors.redAccent,
                      size: 36,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _buildTopBar(const PlaybackStatus(), isTv: isTv),
        ],
      );
    }
    final backend = _backend;
    if (backend == null) {
      return const Center(
        child: Text(
          'No player available',
          style: TextStyle(color: Colors.white70),
        ),
      );
    }

    final hudActive = _controlsVisible && !_sheetOpen;

    return LayoutBuilder(
      builder: (context, stageConstraints) {
        final stageWidth = stageConstraints.maxWidth;
        final stageHeight = stageConstraints.maxHeight;
        final showCenterTransport = !isTv && stageWidth < 640;

        return MouseRegion(
          onHover: (_) => _revealControls(),
          onExit: (_) {
            if (!_isAudio &&
                _controlsVisible &&
                _backend?.status.state == PlaybackState.playing) {
              _autoHideTimer?.cancel();
              _updateState(() => _controlsVisible = false);
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  _updateState(() => _controlsVisible = !_controlsVisible);
                  if (_controlsVisible) _scheduleAutoHide();
                },
                onDoubleTapDown: (details) {
                  _lastDoubleTapDx = details.localPosition.dx;
                },
                onDoubleTap: () {
                  final dx = _lastDoubleTapDx;
                  if (ref.read(appSettingsProvider).playerDoubleTapSidesSeek &&
                      dx != null &&
                      stageWidth > 0) {
                    if (dx < stageWidth / 3) {
                      _seekRelativeDebounced(-seekStep);
                      return;
                    }
                    if (dx > stageWidth * 2 / 3) {
                      _seekRelativeDebounced(seekStep);
                      return;
                    }
                  }
                  _togglePlayPause();
                },
                onHorizontalDragStart: (_) => _dragSeekDeltaSec = 0,
                onHorizontalDragUpdate: (details) {
                  _dragSeekDeltaSec += details.delta.dx * 0.25;
                  final sec = _dragSeekDeltaSec.round();
                  _showHud(
                    sec >= 0 ? '+${sec}s' : '${sec}s',
                    sticky: true,
                    icon: sec >= 0
                        ? Icons.fast_forward_rounded
                        : Icons.fast_rewind_rounded,
                  );
                },
                onHorizontalDragEnd: (_) {
                  final status = backend.status;
                  final deltaMs = (_dragSeekDeltaSec * 1000).round();
                  final totalMs = status.duration.inMilliseconds;
                  final targetMs = (status.position.inMilliseconds + deltaMs)
                      .clamp(0, totalMs > 0 ? totalMs : 3600000);
                  final target = Duration(milliseconds: targetMs);
                  _pendingEngineResumePos = null;
                  _engineResumeSeekIssued = false;
                  _lastKnownGoodPosition = target;
                  unawaited(backend.seek(target));
                  _clearGestureHud();
                },
                onVerticalDragStart: (d) => _onVerticalDragStart(d, stageWidth),
                onVerticalDragUpdate: (d) =>
                    _onVerticalDragUpdate(d, stageHeight, backend),
                onVerticalDragEnd: _onVerticalDragEnd,
                onLongPressStart: (_) {
                  _rateBeforeLongPress = backend.status.rate;
                  final boostRate = ref
                      .read(appSettingsProvider)
                      .playerLongPressRate;
                  unawaited(backend.setRate(boostRate));
                  _showHud(
                    '${formatPlayerRate(boostRate)}x',
                    sticky: true,
                    icon: Icons.speed_rounded,
                  );
                },
                onLongPressEnd: (_) {
                  unawaited(backend.setRate(_rateBeforeLongPress));
                  _clearGestureHud();
                },
                child: ValueListenableBuilder<_PlayerStageSnapshot>(
                  valueListenable: _stageStatusNotifier,
                  builder: (context, stageStatus, _) =>
                      _buildStage(context, backend, stageStatus),
                ),
              ),
              if (showCenterTransport)
                ListenableBuilder(
                  listenable: Listenable.merge(<Listenable>[
                    _gestureHudNotifier,
                    _pendingSeekNotifier,
                  ]),
                  builder: (context, _) {
                    if (_gestureHudNotifier.value != null ||
                        _pendingSeekNotifier.value != null) {
                      return const SizedBox.shrink();
                    }
                    return AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      child: ExcludeSemantics(
                        excluding: !_controlsVisible,
                        child: ExcludeFocus(
                          excluding: !_controlsVisible,
                          child: IgnorePointer(
                            ignoring: !_controlsVisible,
                            child: _VisibilityGatedStatusBuilder(
                              listenable: _statusNotifier,
                              active: hudActive,
                              builder: (context, status) =>
                                  PlayerCenterTransportOverlay(
                                    playing:
                                        status.state == PlaybackState.playing,
                                    seekSeconds: seekStep,
                                    playlistLength: _playlist.length,
                                    hasPrevEpisode: _hasPrevEpisode,
                                    hasNextEpisode: _hasNextEpisode,
                                    onPrevEpisode: () {
                                      _scheduleAutoHide();
                                      unawaited(
                                        _switchToEpisode(_playlistIndex - 1),
                                      );
                                    },
                                    onNextEpisode: () {
                                      _scheduleAutoHide();
                                      unawaited(
                                        _switchToEpisode(_playlistIndex + 1),
                                      );
                                    },
                                    onTogglePlayPause: _togglePlayPause,
                                    onSeekBackward: () {
                                      _scheduleAutoHide();
                                      _seekRelativeDebounced(-seekStep);
                                    },
                                    onSeekForward: () {
                                      _scheduleAutoHide();
                                      _seekRelativeDebounced(seekStep);
                                    },
                                  ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ValueListenableBuilder<_GestureHudState?>(
                valueListenable: _gestureHudNotifier,
                builder: (context, hud, _) {
                  if (hud == null) return const SizedBox.shrink();
                  return IgnorePointer(
                    child: Align(
                      alignment: const Alignment(0, -0.22),
                      child: Semantics(
                        container: true,
                        liveRegion: true,
                        child: PlayerGestureHudPill(
                          label: hud.label,
                          icon: hud.icon,
                          progress: hud.progress,
                        ),
                      ),
                    ),
                  );
                },
              ),
              ValueListenableBuilder<_PendingSeekState?>(
                valueListenable: _pendingSeekNotifier,
                builder: (context, pendingSeek, _) {
                  if (pendingSeek == null) return const SizedBox.shrink();
                  return IgnorePointer(
                    child: Align(
                      alignment: const Alignment(0, 0.56),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Semantics(
                          container: true,
                          liveRegion: true,
                          child: PlayerSeekPreviewBar(
                            deltaSeconds: pendingSeek.deltaSeconds,
                            target: pendingSeek.target,
                            duration: _statusNotifier.value.duration,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              if (_switchingEngine)
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xCC0A111F),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: AppTheme.focusRing,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            ref.watch(appStringsProvider).l10n.switchingEngineResuming,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                child: ExcludeSemantics(
                  excluding: !hudActive,
                  child: ExcludeFocus(
                    excluding: !hudActive,
                    child: IgnorePointer(
                      ignoring: !hudActive,
                      child: _VisibilityGatedStatusBuilder(
                        listenable: _statusNotifier,
                        active: hudActive,
                        builder: (context, status) =>
                            _buildTopBar(status, isTv: isTv),
                      ),
                    ),
                  ),
                ),
              ),
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                child: ExcludeSemantics(
                  excluding: !hudActive,
                  child: ExcludeFocus(
                    excluding: !hudActive,
                    child: IgnorePointer(
                      ignoring: !hudActive,
                      child: Align(
                      alignment: Alignment.bottomCenter,
                      child: _VisibilityGatedStatusBuilder(
                        listenable: _statusNotifier,
                        active: hudActive,
                        builder: (context, status) => PlayerBottomDock(
                          backend: backend,
                          status: status,
                          isAudio: _isAudio,
                          isFullscreen: _isFullscreen,
                          isTv: isTv,
                          seekSeconds: seekStep,
                          playlistLength: _playlist.length,
                          hasPrevEpisode: _hasPrevEpisode,
                          hasNextEpisode: _hasNextEpisode,
                          activeEngineLabel: _canHotSwitchEngine
                              ? (_activeUseMedia3 ? 'Media3' : 'libmpv')
                              : null,
                          switchingEngine: _switchingEngine,
                          onHotSwitchEngine: _canHotSwitchEngine
                              ? () => unawaited(_hotSwitchEngine())
                              : null,
                          playPauseFocusNode: _playPauseFocus,
                          seekBarFocusNode: _seekBarFocus,
                          onSeekMoveUp: () {
                            _scheduleAutoHide();
                            if (_serverId != null &&
                                _topExternalFocus.context != null) {
                              _topExternalFocus.requestFocus();
                            } else if (_topBackFocus.context != null) {
                              _topBackFocus.requestFocus();
                            }
                          },
                          onStepSeek: (deltaSec) {
                            _scheduleAutoHide();
                            _seekRelativeDebounced(deltaSec);
                          },
                          onUserActivity: _scheduleAutoHide,
                          onSeek: (target) {
                            _scheduleAutoHide();
                            _pendingEngineResumePos = null;
                            _engineResumeSeekIssued = false;
                            _lastKnownGoodPosition = target;
                            unawaited(backend.seek(target));
                          },
                          onSeekBackward: () {
                            _scheduleAutoHide();
                            _seekRelativeDebounced(-seekStep);
                          },
                          onSeekForward: () {
                            _scheduleAutoHide();
                            _seekRelativeDebounced(seekStep);
                          },
                          onOpenMore: () => unawaited(
                            _runModalSheet(() {
                              final strings = ref.read(appStringsProvider);
                              final compactDock =
                                  !isTv &&
                                  MediaQuery.sizeOf(context).width < 640;
                              final includeEngineInMore =
                                  _canHotSwitchEngine && compactDock;
                              return showPlayerMoreSheet(
                                context: context,
                                strings: strings,
                                status: backend.status,
                                isAudio: _isAudio,
                                seekSeconds: seekStep,
                                isTv: isTv,
                                onSelectSeekSeconds: (sec) {
                                  ref
                                      .read(appSettingsProvider.notifier)
                                      .setPlayerSeekSeconds(sec);
                                  _showHud(
                                    strings.l10n.seekStepS(sec),
                                  );
                                },
                                onCycleFitMode: _cycleFitMode,
                                onToggleHwdec: (enabled) {
                                  unawaited(
                                    backend.setHardwareDecode(enabled: enabled),
                                  );
                                  _showHud(enabled ? 'HW ON' : 'SW ON');
                                },
                                activeEngineLabel: includeEngineInMore
                                    ? (_activeUseMedia3 ? 'Media3' : 'libmpv')
                                    : null,
                                switchingEngine: _switchingEngine,
                                onHotSwitchEngine: includeEngineInMore
                                    ? () => unawaited(_hotSwitchEngine())
                                    : null,
                              );
                            }),
                          ),
                          onTogglePlayPause: _togglePlayPause,
                          onPrevEpisode: () =>
                              unawaited(_switchToEpisode(_playlistIndex - 1)),
                          onNextEpisode: () =>
                              unawaited(_switchToEpisode(_playlistIndex + 1)),
                          onOpenPlaylist: () => unawaited(
                            _runModalSheet(
                              () => showPlayerPlaylistSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                playlist: _playlist,
                                playlistIndex: _playlistIndex,
                                autoNextEnabled: _autoNextEnabled,
                                isTv: isTv,
                                onAutoNextChanged: (v) =>
                                    _updateState(() => _autoNextEnabled = v),
                                onSelectEpisode: (idx) =>
                                    unawaited(_switchToEpisode(idx)),
                              ),
                            ),
                          ),
                          onOpenSubtitles: () => unawaited(
                            _runModalSheet(
                              () => showPlayerSubtitleSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                backend: backend,
                                status: backend.status,
                                sidecarSubtitles: _sidecarSubtitles,
                                activeSidecarPath: _activeSidecarPath,
                                isTv: isTv,
                                onClearSidecar: () =>
                                    _updateState(() => _activeSidecarPath = null),
                                onPickSidecar: (candidate) => unawaited(
                                  _attachSidecarSubtitle(candidate),
                                ),
                                onShowHud: _showHud,
                              ),
                            ),
                          ),
                          onOpenAudio: () => unawaited(
                            _runModalSheet(
                              () => showPlayerAudioSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                backend: backend,
                                status: backend.status,
                                isTv: isTv,
                                onShowHud: _showHud,
                              ),
                            ),
                          ),
                          onOpenSpeed: () => unawaited(
                            _runModalSheet(
                              () => showPlayerSpeedSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                backend: backend,
                                status: backend.status,
                                isTv: isTv,
                                onShowHud: _showHud,
                              ),
                            ),
                          ),
                          onToggleFullscreen: () =>
                              unawaited(_toggleFullscreen()),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStage(
    BuildContext context,
    PlayerBackend backend,
    _PlayerStageSnapshot stageStatus,
  ) {
    if (stageStatus.isError) {
      final strings = ref.watch(appStringsProvider);
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  color: Colors.white70,
                  size: 40,
                ),
                const SizedBox(height: 12),
                Text(
                  stageStatus.errorMessage ??
                      (strings.l10n.playbackError),
                  style: const TextStyle(color: Colors.white),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: () => unawaited(_prepare()),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(strings.l10n.retry2),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_openExternally()),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: Text(strings.openExternalApp),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_isAudio) {
      return PlayerAudioStage(
        parentDir: _parentDir,
        parentDirName: _MediaPlayerPageState._fileNameOf(_parentDir),
        trackName: _currentName,
      );
    }

    if (backend is MediaKitBackend) {
      return MediaKitVideoSurface(
        backend: backend,
        fitMode: stageStatus.fitMode,
      );
    }

    if (backend is Media3Backend) {
      final (subtitleScale, subtitlePos, subtitleFont) = ref.watch(
        appSettingsProvider.select(
          (s) => (s.subtitleScale, s.subtitlePos, s.subtitleFont),
        ),
      );
      return Media3VideoSurface(
        backend: backend,
        fitMode: stageStatus.fitMode,
        subtitleScale: subtitleScale,
        subtitlePos: subtitlePos,
        subtitleFont: subtitleFont,
      );
    }

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment.center,
          radius: 0.9,
          colors: <Color>[Color(0xFF10192D), Color(0xFF060911)],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.movie_filter_outlined,
              size: 72,
              color: Colors.white.withValues(alpha: 0.24),
            ),
            const SizedBox(height: 10),
            Text(
              _currentName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.72),
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
