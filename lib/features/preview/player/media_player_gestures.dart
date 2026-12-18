part of '../media_player_page.dart';

/// Gesture HUD, swipe controls, playback rate/subtitle cycling, and debounced seeking.
extension _MediaPlayerGestures on _MediaPlayerPageState {
  void _showHud(
    String message, {
    bool sticky = false,
    IconData? icon,
    double? progress,
  }) {
    _hudTimer?.cancel();
    if (!mounted) return;
    _gestureHudNotifier.value = _GestureHudState(
      label: message,
      icon: icon,
      progress: progress,
    );
    if (!sticky) {
      _hudTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) {
          _gestureHudNotifier.value = null;
        }
      });
    }
  }

  void _clearGestureHud() {
    _hudTimer?.cancel();
    if (!mounted) return;
    _gestureHudNotifier.value = null;
  }

  void _toggleMute() {
    final backend = _backend;
    if (backend == null) return;
    final current = backend.status.volume;
    final zh = ref.read(appStringsProvider).isZh;
    if (current > 0.5) {
      _volumeBeforeMute = current;
      unawaited(backend.setVolume(0));
      _showHud(
        AppStrings.l10nFor(zh).muted,
        icon: Icons.volume_off_rounded,
        progress: 0,
      );
    } else {
      final restored = _volumeBeforeMute > 1 ? _volumeBeforeMute : 100.0;
      unawaited(backend.setVolume(restored));
      _showHud(
        '${AppStrings.l10nFor(zh).volume} ${restored.round()}%',
        icon: Icons.volume_up_rounded,
        progress: (restored / 100.0).clamp(0.0, 1.0),
      );
    }
  }

  void _stepSpeed(int direction) {
    final backend = _backend;
    if (backend == null) return;
    final current = backend.status.rate;
    var bestIdx = 0;
    var bestDiff = 999.0;
    for (var i = 0; i < kPlayerSpeedPresets.length; i++) {
      final diff = (kPlayerSpeedPresets[i] - current).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIdx = i;
      }
    }
    final nextIdx = (bestIdx + direction).clamp(
      0,
      kPlayerSpeedPresets.length - 1,
    );
    final nextRate = kPlayerSpeedPresets[nextIdx];
    unawaited(backend.setRate(nextRate));
    _showHud('${formatPlayerRate(nextRate)}x', icon: Icons.speed_rounded);
  }

  void _resetSpeed() {
    final backend = _backend;
    if (backend == null) return;
    unawaited(backend.setRate(1.0));
    _showHud('1.0x', icon: Icons.speed_rounded);
  }

  void _cycleSubtitleTrack() {
    final backend = _backend;
    if (backend == null || _isAudio) return;
    final status = backend.status;
    final strings = ref.read(appStringsProvider);
    final sidecarNames = _sidecarSubtitles
        .map((c) => c.entry.name.trim().toLowerCase())
        .toSet();
    final embedded = status.subtitleTracks
        .where((t) {
          if (t.isExternal) return false;
          final label = (t.title ?? '').trim().toLowerCase();
          if (label.isNotEmpty && sidecarNames.contains(label)) return false;
          return true;
        })
        .toList(growable: false);
    final totalChoices = embedded.length + _sidecarSubtitles.length;
    if (totalChoices == 0) {
      _showHud(
        strings.l10n.noSubtitleTracks,
        icon: Icons.subtitles_off_outlined,
      );
      return;
    }

    var currentIndex = -1; // -1 = off
    if (_activeSidecarPath != null) {
      final sidecarIdx = _sidecarSubtitles.indexWhere(
        (c) => c.entry.path == _activeSidecarPath,
      );
      if (sidecarIdx >= 0) {
        currentIndex = embedded.length + sidecarIdx;
      }
    } else if (status.activeSubtitleTrackId != null) {
      final embIdx = embedded.indexWhere(
        (t) => t.id == status.activeSubtitleTrackId,
      );
      if (embIdx >= 0) currentIndex = embIdx;
    }

    final nextIndex = currentIndex + 1;
    if (nextIndex >= totalChoices) {
      unawaited(backend.setSubtitleTrack(null));
      _updateState(() => _activeSidecarPath = null);
      _showHud(strings.subtitlesOff, icon: Icons.subtitles_off_outlined);
      return;
    }
    if (nextIndex < embedded.length) {
      final track = embedded[nextIndex];
      unawaited(backend.setSubtitleTrack(track.id));
      _updateState(() => _activeSidecarPath = null);
      _showHud(
        '${strings.subtitles}: ${friendlyTrackLabel(track, isZh: strings.isZh)}',
        icon: Icons.subtitles_outlined,
      );
    } else {
      final candidate = _sidecarSubtitles[nextIndex - embedded.length];
      unawaited(_attachSidecarSubtitle(candidate));
    }
  }

  void _onVerticalDragStart(DragStartDetails details, double stageWidth) {
    final settings = ref.read(appSettingsProvider);
    final isLeftHalf = details.localPosition.dx < stageWidth / 2;
    final action = isLeftHalf
        ? settings.playerLeftSwipeAction
        : settings.playerRightSwipeAction;
    if (action == PlayerVerticalSwipeAction.off) {
      _activeVerticalAction = null;
      return;
    }
    _activeVerticalAction = action;
    final seq = ++_verticalDragSeq;
    _verticalDragMoved = false;
    if (action == PlayerVerticalSwipeAction.brightness) {
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.getScreenBrightness().then((v) {
            if (mounted &&
                seq == _verticalDragSeq &&
                !_verticalDragMoved &&
                _activeVerticalAction == PlayerVerticalSwipeAction.brightness &&
                v != null &&
                v >= 0 &&
                v <= 1) {
              _currentBrightness = v;
            }
          }),
        );
      }
    } else if (action == PlayerVerticalSwipeAction.volume) {
      final backendVol = ((_backend?.status.volume ?? 60.0) / 100.0).clamp(
        0.0,
        1.0,
      );
      _currentVolume = backendVol;
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.getMediaVolume().then((v) {
            if (mounted &&
                seq == _verticalDragSeq &&
                !_verticalDragMoved &&
                _activeVerticalAction == PlayerVerticalSwipeAction.volume &&
                v != null &&
                v >= 0 &&
                v <= 1) {
              _currentVolume = v;
            }
          }),
        );
      }
    }
  }

  void _onVerticalDragUpdate(
    DragUpdateDetails details,
    double stageHeight,
    PlayerBackend backend,
  ) {
    final action = _activeVerticalAction;
    if (action == null || action == PlayerVerticalSwipeAction.off) return;
    _verticalDragMoved = true;
    final denom = (stageHeight * 0.65).clamp(160.0, 720.0);
    final delta = -details.delta.dy / denom;
    final zh = ref.read(appStringsProvider).isZh;

    if (action == PlayerVerticalSwipeAction.brightness) {
      _currentBrightness = (_currentBrightness + delta).clamp(0.02, 1.0);
      _modifiedWindowBrightness = true;
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.setScreenBrightness(_currentBrightness),
        );
      }
      _showHud(
        '${AppStrings.l10nFor(zh).brightness} ${(_currentBrightness * 100).round()}%',
        sticky: true,
        icon: Icons.brightness_6_rounded,
        progress: _currentBrightness,
      );
    } else if (action == PlayerVerticalSwipeAction.volume) {
      _currentVolume = (_currentVolume + delta).clamp(0.0, 1.0);
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(AndroidPlatformBridge.setMediaVolume(_currentVolume));
      } else {
        unawaited(backend.setVolume(_currentVolume * 100.0));
      }
      _showHud(
        '${AppStrings.l10nFor(zh).volume} ${(_currentVolume * 100).round()}%',
        sticky: true,
        icon: _currentVolume <= 0.01
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        progress: _currentVolume,
      );
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_activeVerticalAction == null) return;
    _activeVerticalAction = null;
    _verticalDragMoved = false;
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _clearGestureHud();
    });
  }

  void _endLongPressBoost(PlayerBackend backend) {
    if (!_longPressActive) return;
    _longPressActive = false;
    unawaited(backend.setRate(_rateBeforeLongPress));
    _clearGestureHud();
  }

  void _togglePlayPause() {
    final backend = _backend;
    if (backend == null) return;
    final zh = ref.read(appStringsProvider).isZh;
    if (backend.status.state == PlaybackState.playing) {
      unawaited(backend.pause());
      _showHud(AppStrings.l10nFor(zh).paused);
    } else {
      if (backend.status.state == PlaybackState.completed) {
        _awaitingExternalSeek = false;
        unawaited(backend.seek(Duration.zero).then((_) => backend.play()));
      } else {
        unawaited(backend.play());
      }
      _showHud(AppStrings.l10nFor(zh).playing);
      _scheduleAutoHide();
    }
  }

  void _seekRelativeDebounced(int deltaSeconds) {
    final backend = _backend;
    if (backend == null) return;
    final status = backend.status;
    final totalMs = status.duration.inMilliseconds;
    final maxMs = totalMs > 0 ? totalMs : 3600000;
    final currentPending = _pendingSeekNotifier.value;
    final baseMs = (currentPending?.target ?? status.position).inMilliseconds;
    final targetMs = (baseMs + deltaSeconds * 1000).clamp(0, maxMs);
    final target = Duration(milliseconds: targetMs);

    _seekCommitTimer?.cancel();
    _pendingSeekNotifier.value = _PendingSeekState(
      target: target,
      deltaSeconds: (currentPending?.deltaSeconds ?? 0) + deltaSeconds,
    );

    _seekCommitTimer = Timer(const Duration(milliseconds: 450), () {
      final commitTarget = _pendingSeekNotifier.value?.target;
      final activeBackend = _backend;
      if (commitTarget != null && activeBackend != null) {
        _awaitingExternalSeek = false;
        _pendingEngineResumePos = null;
        _engineResumeSeekIssued = false;
        _lastKnownGoodPosition = commitTarget;
        unawaited(activeBackend.seek(commitTarget));
      }
      if (mounted) {
        _pendingSeekNotifier.value = null;
      }
    });
  }

  void _adjustVolume(double delta) {
    final backend = _backend;
    if (backend == null) return;
    final next = (backend.status.volume + delta).clamp(0.0, 100.0);
    unawaited(backend.setVolume(next));
    final zh = ref.read(appStringsProvider).isZh;
    _showHud(
      '${AppStrings.l10nFor(zh).volume} ${next.round()}%',
      icon: next <= 0.5 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
      progress: (next / 100.0).clamp(0.0, 1.0),
    );
  }

  void _cycleFitMode() {
    final backend = _backend;
    if (backend == null) return;
    final next = switch (backend.status.fitMode) {
      VideoFitMode.contain => VideoFitMode.cover,
      VideoFitMode.cover => VideoFitMode.fill,
      VideoFitMode.fill => VideoFitMode.contain,
    };
    unawaited(backend.setFitMode(next));
    final strings = ref.read(appStringsProvider);
    final label = switch (next) {
      VideoFitMode.contain => strings.fitContain,
      VideoFitMode.cover => strings.fitCover,
      VideoFitMode.fill => strings.fitStretch,
    };
    _showHud(label);
  }

  Future<void> _openExternally() async {
    final serverId = _serverId;
    if (serverId == null || !mounted) return;
    final backend = _backend;
    final status = backend?.status;
    final resumePos = (status != null && status.position > Duration.zero)
        ? status.position
        : _lastKnownGoodPosition;
    final knownDur = (status != null && status.duration > Duration.zero)
        ? status.duration
        : null;
    if (backend != null &&
        status != null &&
        status.state == PlaybackState.playing) {
      _persistProgress(status, force: true);
      unawaited(backend.pause());
    }
    final result = await SmartExternalOpener.open(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: FileEntry(
        name: _currentName,
        path: _currentPath,
        isDir: false,
        size: 0,
        modifiedAt: 0,
        fileType: _isAudio ? FileType.audio : FileType.video,
      ),
      initialPosition: resumePos > Duration.zero ? resumePos : null,
      knownDuration: knownDur,
      onStatusMessage: _showHud,
    );
    if (!mounted) return;
    final syncEnabled = ref
        .read(appSettingsProvider)
        .externalPlayerSyncProgress;
    final syncedPosMs = result.positionMs;
    if (syncEnabled && syncedPosMs != null && syncedPosMs > 0) {
      final syncedPos = Duration(milliseconds: syncedPosMs);
      final syncedDurMs = (result.durationMs != null && result.durationMs! > 0)
          ? result.durationMs!
          : (_lastKnownDurationMs > 0
                ? _lastKnownDurationMs
                : (knownDur?.inMilliseconds ?? 0));
      _lastSavedPositionMs = syncedPosMs;
      _lastKnownGoodPosition = syncedPos;
      _externalSyncedPositionMs = syncedPosMs;
      _externalSyncedDurationMs = syncedDurMs;
      if (syncedDurMs > 0) {
        _lastKnownDurationMs = syncedDurMs;
      }
      _awaitingExternalSeek = true;
      final activeBackend = _backend;
      if (activeBackend != null &&
          activeBackend.status.state != PlaybackState.error &&
          activeBackend.status.state != PlaybackState.idle) {
        unawaited(activeBackend.seek(syncedPos));
      }
    }
  }
}
