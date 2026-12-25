import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/features/preview/player/media_player_controller.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/models.dart';

/// Handles touch/pointer gestures, keyboard shortcuts, volume/brightness drags,
/// speed/subtitle/fit-mode cycling, and debounced seeking for the media player.
class MediaPlayerGestureController {
  /// Creates a gesture & shortcut controller for [controller].
  MediaPlayerGestureController({required this.controller, required this.ref});

  final MediaPlayerController controller;
  final WidgetRef ref;

  double _dragSeekDeltaSec = 0;
  double _rateBeforeLongPress = 1.0;
  double _volumeBeforeMute = 100.0;
  double? _lastDoubleTapDx;
  PlayerVerticalSwipeAction? _activeVerticalAction;
  double _currentBrightness = 0.5;
  double _currentVolume = 0.6;
  int _verticalDragSeq = 0;
  bool _verticalDragMoved = false;
  bool _longPressActive = false;

  /// Builds keyboard shortcut bindings for the active player overlay state.
  Map<ShortcutActivator, VoidCallback> buildShortcutBindings(
    BuildContext context, {
    required Map<String, String> shortcuts,
    required int seekStep,
    required bool isTv,
    required bool tvHudVisible,
    required bool tvOverlayFocused,
    required bool hasAnomalyBanner,
  }) {
    if (controller.sheetOpen) return const <ShortcutActivator, VoidCallback>{};
    SingleActivator bind(String id, LogicalKeyboardKey fallback) =>
        ShortcutMatcher.parseActivator(shortcuts[id]) ??
        SingleActivator(fallback);

    return <ShortcutActivator, VoidCallback>{
      bind('playPause', LogicalKeyboardKey.space): togglePlayPause,
      const SingleActivator(LogicalKeyboardKey.mediaPlayPause): togglePlayPause,
      bind('fullscreen', LogicalKeyboardKey.keyF): () =>
          unawaited(controller.toggleFullscreen()),
      bind('mute', LogicalKeyboardKey.keyM): toggleMute,
      bind('prevEpisode', LogicalKeyboardKey.keyP): () {
        if (controller.hasPrevEpisode) {
          unawaited(controller.switchToEpisode(controller.playlistIndex - 1));
        }
      },
      bind('nextEpisode', LogicalKeyboardKey.keyN): () {
        if (controller.hasNextEpisode) {
          unawaited(controller.switchToEpisode(controller.playlistIndex + 1));
        }
      },
      bind('speedDown', LogicalKeyboardKey.bracketLeft): () => stepSpeed(-1),
      bind('speedUp', LogicalKeyboardKey.bracketRight): () => stepSpeed(1),
      bind('speedReset', LogicalKeyboardKey.backslash): resetSpeed,
      bind('cycleSubtitle', LogicalKeyboardKey.keyS): cycleSubtitleTrack,
      bind('cycleFitMode', LogicalKeyboardKey.keyA): cycleFitMode,
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (controller.isFullscreen) {
          unawaited(controller.toggleFullscreen());
        } else if (hasAnomalyBanner) {
          controller.dismissAnomalyBanner();
        } else if (tvHudVisible) {
          controller.autoHideTimer?.cancel();
          controller.setControlsVisible(visible: false);
          controller.focusNodes.keyboardFocus.requestFocus();
        } else {
          Navigator.of(context).maybePop();
        }
      },
      if (!tvOverlayFocused) ...<ShortcutActivator, VoidCallback>{
        bind('seekBack', LogicalKeyboardKey.arrowLeft): () =>
            seekRelativeDebounced(-seekStep),
        bind('seekForward', LogicalKeyboardKey.arrowRight): () =>
            seekRelativeDebounced(seekStep),
        if (isTv) ...<ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
              controller.revealControls(focusDock: true),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
              controller.revealControls(focusDock: true),
          const SingleActivator(LogicalKeyboardKey.select): () {
            togglePlayPause();
            controller.revealControls(focusDock: true);
          },
          const SingleActivator(LogicalKeyboardKey.enter): () {
            togglePlayPause();
            controller.revealControls(focusDock: true);
          },
        } else ...<ShortcutActivator, VoidCallback>{
          bind('volumeUp', LogicalKeyboardKey.arrowUp): () => adjustVolume(5),
          bind('volumeDown', LogicalKeyboardKey.arrowDown): () =>
              adjustVolume(-5),
        },
      },
    };
  }

  /// Toggles mute while remembering the previous audible volume.
  void toggleMute() {
    final backend = controller.backend;
    if (backend == null) return;
    final current = backend.status.volume;
    final l10n = ref.read(appLocalizationsProvider);
    if (current > 0.5) {
      _volumeBeforeMute = current;
      unawaited(backend.setVolume(0));
      controller.showHud(
        l10n.muted,
        icon: Icons.volume_off_rounded,
        progress: 0,
      );
    } else {
      final restored = _volumeBeforeMute > 1 ? _volumeBeforeMute : 100.0;
      unawaited(backend.setVolume(restored));
      controller.showHud(
        '${l10n.volume} ${restored.round()}%',
        icon: Icons.volume_up_rounded,
        progress: (restored / 100.0).clamp(0.0, 1.0),
      );
    }
  }

  /// Steps playback rate to the previous or next preset.
  void stepSpeed(int direction) {
    final backend = controller.backend;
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
    controller.showHud(
      '${formatPlayerRate(nextRate)}x',
      icon: Icons.speed_rounded,
    );
  }

  /// Resets playback speed to 1.0x.
  void resetSpeed() {
    final backend = controller.backend;
    if (backend == null) return;
    unawaited(backend.setRate(1.0));
    controller.showHud('1.0x', icon: Icons.speed_rounded);
  }

  /// Cycles through embedded and sidecar subtitle tracks and off.
  void cycleSubtitleTrack() {
    final backend = controller.backend;
    if (backend == null || controller.isAudio) return;
    final status = backend.status;
    final strings = ref.read(appLocalizationsProvider);
    final sidecarNames = controller.sidecarSubtitles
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
    final totalChoices = embedded.length + controller.sidecarSubtitles.length;
    if (totalChoices == 0) {
      controller.showHud(
        strings.noSubtitleTracks,
        icon: Icons.subtitles_off_outlined,
      );
      return;
    }

    var currentIndex = -1;
    if (controller.activeSidecarPath != null) {
      final sidecarIdx = controller.sidecarSubtitles.indexWhere(
        (c) => c.entry.path == controller.activeSidecarPath,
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
      controller.clearActiveSidecar();
      controller.showHud(
        strings.subtitlesOff,
        icon: Icons.subtitles_off_outlined,
      );
      return;
    }
    if (nextIndex < embedded.length) {
      final track = embedded[nextIndex];
      unawaited(backend.setSubtitleTrack(track.id));
      controller.clearActiveSidecar();
      controller.showHud(
        '${strings.subtitles}: ${friendlyTrackLabel(track, strings)}',
        icon: Icons.subtitles_outlined,
      );
    } else {
      final candidate =
          controller.sidecarSubtitles[nextIndex - embedded.length];
      unawaited(controller.attachSidecarSubtitle(candidate));
    }
  }

  /// Records the x-coordinate of a double-tap for left/right side seeking.
  void onDoubleTapDown(TapDownDetails details) {
    _lastDoubleTapDx = details.localPosition.dx;
  }

  /// Handles double-tap play/pause or left/right third relative seek.
  void onDoubleTap({required double stageWidth, required int seekStep}) {
    final dx = _lastDoubleTapDx;
    if (ref.read(appSettingsProvider).playerDoubleTapSidesSeek &&
        dx != null &&
        stageWidth > 0) {
      if (dx < stageWidth / 3) {
        seekRelativeDebounced(-seekStep);
        return;
      }
      if (dx > stageWidth * 2 / 3) {
        seekRelativeDebounced(seekStep);
        return;
      }
    }
    togglePlayPause();
  }

  /// Begins horizontal scrub seek gesture.
  void onHorizontalDragStart(DragStartDetails _) {
    _dragSeekDeltaSec = 0;
  }

  /// Updates horizontal scrub seek HUD preview.
  void onHorizontalDragUpdate(DragUpdateDetails details) {
    _dragSeekDeltaSec += details.delta.dx * 0.25;
    final sec = _dragSeekDeltaSec.round();
    controller.showHud(
      sec >= 0 ? '+${sec}s' : '${sec}s',
      sticky: true,
      icon: sec >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
    );
  }

  /// Commits horizontal scrub seek gesture.
  void onHorizontalDragEnd(DragEndDetails _, PlayerBackend backend) {
    final status = backend.status;
    final deltaMs = (_dragSeekDeltaSec * 1000).round();
    final totalMs = status.duration.inMilliseconds;
    final targetMs = (status.position.inMilliseconds + deltaMs).clamp(
      0,
      totalMs > 0 ? totalMs : 3600000,
    );
    controller.seekToTarget(Duration(milliseconds: targetMs));
    controller.clearGestureHud();
  }

  /// Begins vertical swipe for brightness or media volume.
  void onVerticalDragStart(DragStartDetails details, double stageWidth) {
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
            if (controller.isMounted() &&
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
      final backendVol = ((controller.backend?.status.volume ?? 60.0) / 100.0)
          .clamp(0.0, 1.0);
      _currentVolume = backendVol;
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.getMediaVolume().then((v) {
            if (controller.isMounted() &&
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

  /// Updates brightness or volume during a vertical swipe gesture.
  void onVerticalDragUpdate(
    DragUpdateDetails details,
    double stageHeight,
    PlayerBackend backend,
  ) {
    final action = _activeVerticalAction;
    if (action == null || action == PlayerVerticalSwipeAction.off) return;
    _verticalDragMoved = true;
    final denom = (stageHeight * 0.65).clamp(160.0, 720.0);
    final delta = -details.delta.dy / denom;
    final l10n = ref.read(appLocalizationsProvider);

    if (action == PlayerVerticalSwipeAction.brightness) {
      _currentBrightness = (_currentBrightness + delta).clamp(0.02, 1.0);
      controller.modifiedWindowBrightness = true;
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.setScreenBrightness(_currentBrightness),
        );
      }
      controller.showHud(
        '${l10n.brightness} ${(_currentBrightness * 100).round()}%',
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
      controller.showHud(
        '${l10n.volume} ${(_currentVolume * 100).round()}%',
        sticky: true,
        icon: _currentVolume <= 0.01
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        progress: _currentVolume,
      );
    }
  }

  /// Ends the active vertical brightness/volume drag gesture.
  void onVerticalDragEnd(DragEndDetails _) {
    if (_activeVerticalAction == null) return;
    _activeVerticalAction = null;
    _verticalDragMoved = false;
    controller.hudTimer?.cancel();
    controller.hudTimer = Timer(const Duration(milliseconds: 700), () {
      if (controller.isMounted()) controller.clearGestureHud();
    });
  }

  /// Activates long-press temporary speed boost.
  void onLongPressStart(PlayerBackend backend) {
    final boostRate = ref.read(appSettingsProvider).playerLongPressRate;
    if (boostRate <= 0.0) return;
    _rateBeforeLongPress = backend.status.rate;
    _longPressActive = true;
    unawaited(backend.setRate(boostRate));
    controller.showHud(
      '${formatPlayerRate(boostRate)}x',
      sticky: true,
      icon: Icons.speed_rounded,
    );
  }

  /// Restores normal playback speed after long-press ends or cancels.
  void endLongPressBoost(PlayerBackend backend) {
    if (!_longPressActive) return;
    _longPressActive = false;
    unawaited(backend.setRate(_rateBeforeLongPress));
    controller.clearGestureHud();
  }

  /// Cleans up active gestures when a pointer sequence is cancelled.
  void onPointerCancel(PlayerBackend backend) {
    endLongPressBoost(backend);
    if (_activeVerticalAction != null) {
      onVerticalDragEnd(DragEndDetails());
    }
  }

  /// Toggles play/pause or replays from zero after completion.
  void togglePlayPause() {
    final backend = controller.backend;
    if (backend == null) return;
    final l10n = ref.read(appLocalizationsProvider);
    if (backend.status.state == PlaybackState.playing) {
      unawaited(backend.pause());
      controller.showHud(l10n.paused);
    } else {
      if (backend.status.state == PlaybackState.completed) {
        controller.awaitingExternalSeek = false;
        unawaited(backend.seek(Duration.zero).then((_) => backend.play()));
      } else {
        unawaited(backend.play());
      }
      controller.showHud(l10n.playing);
      controller.scheduleAutoHide();
    }
  }

  /// Accumulates relative seek steps and commits after 450 ms of inactivity.
  void seekRelativeDebounced(int deltaSeconds) {
    final backend = controller.backend;
    if (backend == null) return;
    final status = backend.status;
    final totalMs = status.duration.inMilliseconds;
    final maxMs = totalMs > 0 ? totalMs : 3600000;
    final currentPending = controller.pendingSeekNotifier.value;
    final baseMs = (currentPending?.target ?? status.position).inMilliseconds;
    final targetMs = (baseMs + deltaSeconds * 1000).clamp(0, maxMs);
    final target = Duration(milliseconds: targetMs);

    controller.seekCommitTimer?.cancel();
    controller.pendingSeekNotifier.value = PendingSeekState(
      target: target,
      deltaSeconds: (currentPending?.deltaSeconds ?? 0) + deltaSeconds,
    );

    controller.seekCommitTimer = Timer(const Duration(milliseconds: 450), () {
      final commitTarget = controller.pendingSeekNotifier.value?.target;
      if (commitTarget != null) {
        controller.seekToTarget(commitTarget);
      }
      if (controller.isMounted()) {
        controller.pendingSeekNotifier.value = null;
      }
    });
  }

  /// Adjusts playback volume by [delta] percentage points.
  void adjustVolume(double delta) {
    final backend = controller.backend;
    if (backend == null) return;
    final next = (backend.status.volume + delta).clamp(0.0, 100.0);
    unawaited(backend.setVolume(next));
    final l10n = ref.read(appLocalizationsProvider);
    controller.showHud(
      '${l10n.volume} ${next.round()}%',
      icon: next <= 0.5 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
      progress: (next / 100.0).clamp(0.0, 1.0),
    );
  }

  /// Cycles video aspect fit mode (`contain` -> `cover` -> `fill`).
  void cycleFitMode() {
    final backend = controller.backend;
    if (backend == null) return;
    final next = switch (backend.status.fitMode) {
      VideoFitMode.contain => VideoFitMode.cover,
      VideoFitMode.cover => VideoFitMode.fill,
      VideoFitMode.fill => VideoFitMode.contain,
    };
    unawaited(backend.setFitMode(next));
    final strings = ref.read(appLocalizationsProvider);
    final label = switch (next) {
      VideoFitMode.contain => strings.fitContain,
      VideoFitMode.cover => strings.fitCover,
      VideoFitMode.fill => strings.fitStretch,
    };
    controller.showHud(label);
  }

  /// Launches the current media item in an external player and syncs return position.
  Future<void> openExternally(BuildContext context) async {
    final activeServerId = controller.serverId;
    if (activeServerId == null || !controller.isMounted()) return;
    final activeBackend = controller.backend;
    final status = activeBackend?.status;
    final resumePos = (status != null && status.position > Duration.zero)
        ? status.position
        : controller.lastKnownGoodPosition;
    final knownDur = (status != null && status.duration > Duration.zero)
        ? status.duration
        : null;
    if (activeBackend != null &&
        status != null &&
        status.state == PlaybackState.playing) {
      controller.persistProgress(status, force: true);
      unawaited(activeBackend.pause());
    }
    final result = await SmartExternalOpener.open(
      context: context,
      ref: ref,
      serverId: activeServerId,
      entry: FileEntry(
        name: controller.currentName,
        path: controller.currentPath,
        isDir: false,
        size: 0,
        modifiedAt: 0,
        fileType: controller.isAudio ? FileType.audio : FileType.video,
      ),
      initialPosition: resumePos > Duration.zero ? resumePos : null,
      knownDuration: knownDur,
      onStatusMessage: controller.showHud,
    );
    if (!controller.isMounted()) return;
    final syncEnabled = ref
        .read(appSettingsProvider)
        .externalPlayerSyncProgress;
    final syncedPosMs = result.positionMs;
    if (syncEnabled && syncedPosMs != null && syncedPosMs > 0) {
      final syncedPos = Duration(milliseconds: syncedPosMs);
      final syncedDurMs = (result.durationMs != null && result.durationMs! > 0)
          ? result.durationMs!
          : (controller.lastKnownDurationMs > 0
                ? controller.lastKnownDurationMs
                : (knownDur?.inMilliseconds ?? 0));
      controller.lastSavedPositionMs = syncedPosMs;
      controller.lastKnownGoodPosition = syncedPos;
      controller.externalSyncedPositionMs = syncedPosMs;
      controller.externalSyncedDurationMs = syncedDurMs;
      if (syncedDurMs > 0) {
        controller.lastKnownDurationMs = syncedDurMs;
      }
      controller.awaitingExternalSeek = true;
      final currentBackend = controller.backend;
      if (currentBackend != null &&
          currentBackend.status.state != PlaybackState.error &&
          currentBackend.status.state != PlaybackState.idle) {
        unawaited(currentBackend.seek(syncedPos));
      }
    }
  }
}
