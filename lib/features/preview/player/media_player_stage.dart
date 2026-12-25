import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_kit_backend.dart';
import 'package:orbis/features/preview/player/media_player_controller.dart';
import 'package:orbis/features/preview/player/media_player_gestures.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player/player_stage_overlays.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// Top bar, video/audio stage, gesture surface, overlays, anomaly banner, and
/// error/loading views for [MediaPlayerPage].
class MediaPlayerStageView extends ConsumerWidget {
  /// Creates the player stage view.
  const MediaPlayerStageView({
    required this.controller,
    required this.gestures,
    required this.isTv,
    required this.seekStep,
    super.key,
  });

  final MediaPlayerController controller;
  final MediaPlayerGestureController gestures;
  final bool isTv;
  final int seekStep;

  Widget _buildTopBar(BuildContext context, PlaybackStatus status) {
    final showEngine =
        controller.canHotSwitchEngine &&
        !controller.loading &&
        controller.error == null;
    final canExternal = controller.serverId != null;
    return PlayerTopBar(
      title: controller.currentName,
      status: status,
      playlistLength: controller.playlist.length,
      playlistIndex: controller.playlistIndex,
      canOpenExternally: canExternal,
      isTv: isTv,
      engineLabel: showEngine
          ? (controller.activeUseMedia3 ? 'Media3' : 'libmpv')
          : null,
      backFocusNode: controller.focusNodes.topBackFocus,
      externalFocusNode: controller.focusNodes.topExternalFocus,
      onFocusActivity: controller.scheduleAutoHide,
      onMoveDown: _handleTopBarMoveDown,
      onOpenExternally: () => unawaited(gestures.openExternally(context)),
    );
  }

  void _handleTopBarMoveDown() {
    controller.scheduleAutoHide();
    final nodes = controller.focusNodes;
    if (controller.stageStatusNotifier.value.isError &&
        nodes.errorPrimaryFocus.context != null) {
      nodes.errorPrimaryFocus.requestFocus();
      return;
    }
    if (controller.hasVisibleAnomalyBanner) {
      if (nodes.anomalyExternalFocus.context != null) {
        nodes.anomalyExternalFocus.requestFocus();
        return;
      }
      if (nodes.anomalyDismissFocus.context != null) {
        nodes.anomalyDismissFocus.requestFocus();
        return;
      }
    }
    if (nodes.seekBarFocus.context != null) {
      nodes.seekBarFocus.requestFocus();
    } else {
      nodes.playPauseFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (controller.loading) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const Center(
            child: CircularProgressIndicator(color: AppTheme.focusRing),
          ),
          _buildTopBar(context, const PlaybackStatus()),
        ],
      );
    }
    if (controller.error != null) {
      return _buildFatalLoadError(context, controller.error!);
    }
    final backend = controller.backend;
    if (backend == null) {
      final strings = ref.watch(appLocalizationsProvider);
      return Center(
        child: Text(
          strings.noPlayerAvailable,
          style: const TextStyle(color: CinemaPalette.textSecondary),
        ),
      );
    }

    final stageIsError = controller.stageStatusNotifier.value.isError;
    final hudActive = controller.controlsVisible && !controller.sheetOpen;
    final topBarActive = (hudActive || stageIsError) && !controller.sheetOpen;
    final dockActive = hudActive && !stageIsError;

    return LayoutBuilder(
      builder: (context, stageConstraints) {
        final stageWidth = stageConstraints.maxWidth;
        final stageHeight = stageConstraints.maxHeight;
        final showCenterTransport = !isTv && !stageIsError && stageWidth < 640;

        return MouseRegion(
          onHover: (_) => controller.revealControls(),
          onExit: (_) {
            if (!controller.isAudio &&
                controller.controlsVisible &&
                controller.backend?.status.state == PlaybackState.playing) {
              controller.autoHideTimer?.cancel();
              controller.setControlsVisible(visible: false);
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildGestureStageSurface(
                context,
                ref,
                backend: backend,
                stageWidth: stageWidth,
                stageHeight: stageHeight,
              ),
              if (showCenterTransport)
                _buildCenterTransport(context, hudActive: hudActive),
              _buildGestureHudOverlay(),
              _buildPendingSeekOverlay(),
              if (controller.switchingEngine) _buildSwitchingEngineOverlay(ref),
              _buildAnimatedTopBar(context, topBarActive: topBarActive),
              _buildAnomalyOverlay(),
              if (!stageIsError)
                _buildAnimatedBottomDock(
                  context,
                  ref,
                  backend: backend,
                  dockActive: dockActive,
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFatalLoadError(BuildContext context, String message) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Semantics(
              container: true,
              liveRegion: true,
              child: AppTheme.cinemaGlass(
                enableBlur: !isTv,
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      color: OrbisPalettes.dangerDark,
                      size: 36,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        _buildTopBar(context, const PlaybackStatus()),
      ],
    );
  }

  Widget _buildGestureStageSurface(
    BuildContext context,
    WidgetRef ref, {
    required PlayerBackend backend,
    required double stageWidth,
    required double stageHeight,
  }) {
    return Listener(
      onPointerCancel: (_) => gestures.onPointerCancel(backend),
      child: Semantics(
        label: controller.controlsVisible
            ? null
            : ref.watch(appLocalizationsProvider).tapToShowControls,
        button: !controller.controlsVisible,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            final next = !controller.controlsVisible;
            controller.setControlsVisible(visible: next);
            if (next) controller.scheduleAutoHide();
          },
          onDoubleTapDown: gestures.onDoubleTapDown,
          onDoubleTap: () =>
              gestures.onDoubleTap(stageWidth: stageWidth, seekStep: seekStep),
          onHorizontalDragStart: gestures.onHorizontalDragStart,
          onHorizontalDragUpdate: gestures.onHorizontalDragUpdate,
          onHorizontalDragEnd: (d) => gestures.onHorizontalDragEnd(d, backend),
          onHorizontalDragCancel: controller.clearGestureHud,
          onVerticalDragStart: (d) =>
              gestures.onVerticalDragStart(d, stageWidth),
          onVerticalDragUpdate: (d) =>
              gestures.onVerticalDragUpdate(d, stageHeight, backend),
          onVerticalDragEnd: gestures.onVerticalDragEnd,
          onVerticalDragCancel: () =>
              gestures.onVerticalDragEnd(DragEndDetails()),
          onLongPressStart: (_) => gestures.onLongPressStart(backend),
          onLongPressEnd: (_) => gestures.endLongPressBoost(backend),
          onLongPressCancel: () => gestures.endLongPressBoost(backend),
          child: ValueListenableBuilder<PlayerStageSnapshot>(
            valueListenable: controller.stageStatusNotifier,
            builder: (context, stageStatus, _) => _PlayerSurfaceCanvas(
              controller: controller,
              gestures: gestures,
              backend: backend,
              stageStatus: stageStatus,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCenterTransport(
    BuildContext context, {
    required bool hudActive,
  }) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        controller.gestureHudNotifier,
        controller.pendingSeekNotifier,
      ]),
      builder: (context, _) {
        if (controller.gestureHudNotifier.value != null ||
            controller.pendingSeekNotifier.value != null) {
          return const SizedBox.shrink();
        }
        return AnimatedOpacity(
          opacity: controller.controlsVisible ? 1 : 0,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 200),
          child: ExcludeSemantics(
            excluding: !controller.controlsVisible,
            child: ExcludeFocus(
              excluding: !controller.controlsVisible,
              child: IgnorePointer(
                ignoring: !controller.controlsVisible,
                child: VisibilityGatedStatusBuilder(
                  listenable: controller.statusNotifier,
                  active: hudActive,
                  builder: (context, status) => PlayerCenterTransportOverlay(
                    playing: status.state == PlaybackState.playing,
                    seekSeconds: seekStep,
                    playlistLength: controller.playlist.length,
                    hasPrevEpisode: controller.hasPrevEpisode,
                    hasNextEpisode: controller.hasNextEpisode,
                    onPrevEpisode: () {
                      controller.scheduleAutoHide();
                      unawaited(
                        controller.switchToEpisode(
                          controller.playlistIndex - 1,
                        ),
                      );
                    },
                    onNextEpisode: () {
                      controller.scheduleAutoHide();
                      unawaited(
                        controller.switchToEpisode(
                          controller.playlistIndex + 1,
                        ),
                      );
                    },
                    onTogglePlayPause: gestures.togglePlayPause,
                    onSeekBackward: () {
                      controller.scheduleAutoHide();
                      gestures.seekRelativeDebounced(-seekStep);
                    },
                    onSeekForward: () {
                      controller.scheduleAutoHide();
                      gestures.seekRelativeDebounced(seekStep);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildGestureHudOverlay() {
    return ValueListenableBuilder<GestureHudState?>(
      valueListenable: controller.gestureHudNotifier,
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
    );
  }

  Widget _buildPendingSeekOverlay() {
    return ValueListenableBuilder<PendingSeekState?>(
      valueListenable: controller.pendingSeekNotifier,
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
                  duration: controller.statusNotifier.value.duration,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSwitchingEngineOverlay(WidgetRef ref) {
    return Center(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: CinemaPalette.overlaySurface.withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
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
                ref.watch(appLocalizationsProvider).switchingEngineResuming,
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
    );
  }

  Widget _buildAnimatedTopBar(
    BuildContext context, {
    required bool topBarActive,
  }) {
    return AnimatedOpacity(
      opacity: topBarActive ? 1 : 0,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      child: ExcludeSemantics(
        excluding: !topBarActive,
        child: ExcludeFocus(
          excluding: !topBarActive,
          child: IgnorePointer(
            ignoring: !topBarActive,
            child: VisibilityGatedStatusBuilder(
              listenable: controller.statusNotifier,
              active: topBarActive,
              builder: _buildTopBar,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAnomalyOverlay() {
    return ValueListenableBuilder<PlayerStageSnapshot>(
      valueListenable: controller.stageStatusNotifier,
      builder: (context, stageStatus, _) {
        final warning = stageStatus.warning;
        if (stageStatus.isError ||
            warning == null ||
            warning.code == controller.dismissedWarningCode) {
          return const SizedBox.shrink();
        }
        return PlayerAnomalyBanner(
          controller: controller,
          gestures: gestures,
          warning: warning,
          isTv: isTv,
        );
      },
    );
  }

  Widget _buildAnimatedBottomDock(
    BuildContext context,
    WidgetRef ref, {
    required PlayerBackend backend,
    required bool dockActive,
  }) {
    return AnimatedOpacity(
      opacity: controller.controlsVisible ? 1 : 0,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      child: ExcludeSemantics(
        excluding: !dockActive,
        child: ExcludeFocus(
          excluding: !dockActive,
          child: IgnorePointer(
            ignoring: !dockActive,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: VisibilityGatedStatusBuilder(
                listenable: controller.statusNotifier,
                active: dockActive,
                builder: (ctx, status) => _buildDockWidget(
                  ctx,
                  ref,
                  backend: backend,
                  status: status,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDockWidget(
    BuildContext context,
    WidgetRef ref, {
    required PlayerBackend backend,
    required PlaybackStatus status,
  }) {
    final nodes = controller.focusNodes;
    return PlayerBottomDock(
      backend: backend,
      status: status,
      isAudio: controller.isAudio,
      isFullscreen: controller.isFullscreen,
      isTv: isTv,
      seekSeconds: seekStep,
      playlistLength: controller.playlist.length,
      hasPrevEpisode: controller.hasPrevEpisode,
      hasNextEpisode: controller.hasNextEpisode,
      activeEngineLabel: controller.canHotSwitchEngine
          ? (controller.activeUseMedia3 ? 'Media3' : 'libmpv')
          : null,
      switchingEngine: controller.switchingEngine,
      onHotSwitchEngine: controller.canHotSwitchEngine
          ? () => unawaited(controller.hotSwitchEngine())
          : null,
      playPauseFocusNode: nodes.playPauseFocus,
      seekBarFocusNode: nodes.seekBarFocus,
      onSeekMoveUp: () {
        controller.scheduleAutoHide();
        if (controller.serverId != null &&
            nodes.topExternalFocus.context != null) {
          nodes.topExternalFocus.requestFocus();
        } else if (nodes.topBackFocus.context != null) {
          nodes.topBackFocus.requestFocus();
        }
      },
      onStepSeek: (deltaSec) {
        controller.scheduleAutoHide();
        gestures.seekRelativeDebounced(deltaSec);
      },
      onUserActivity: controller.scheduleAutoHide,
      onSeek: (target) {
        controller.scheduleAutoHide();
        controller.seekToTarget(target);
      },
      onSeekBackward: () {
        controller.scheduleAutoHide();
        gestures.seekRelativeDebounced(-seekStep);
      },
      onSeekForward: () {
        controller.scheduleAutoHide();
        gestures.seekRelativeDebounced(seekStep);
      },
      onOpenMore: () => _openMoreSheet(context, ref, backend),
      onTogglePlayPause: gestures.togglePlayPause,
      onPrevEpisode: () =>
          unawaited(controller.switchToEpisode(controller.playlistIndex - 1)),
      onNextEpisode: () =>
          unawaited(controller.switchToEpisode(controller.playlistIndex + 1)),
      onOpenPlaylist: () => unawaited(
        controller.runModalSheet(
          () => showPlayerPlaylistSheet(
            context: context,
            strings: ref.read(appLocalizationsProvider),
            playlist: controller.playlist,
            playlistIndex: controller.playlistIndex,
            autoNextEnabled: controller.autoNextEnabled,
            isTv: isTv,
            onAutoNextChanged: (v) => controller.setAutoNextEnabled(enabled: v),
            onSelectEpisode: (idx) =>
                unawaited(controller.switchToEpisode(idx)),
          ),
        ),
      ),
      onOpenSubtitles: () => unawaited(
        controller.runModalSheet(
          () => showPlayerSubtitleSheet(
            context: context,
            strings: ref.read(appLocalizationsProvider),
            backend: backend,
            status: backend.status,
            sidecarSubtitles: controller.sidecarSubtitles,
            activeSidecarPath: controller.activeSidecarPath,
            isTv: isTv,
            onClearSidecar: controller.clearActiveSidecar,
            onPickSidecar: (candidate) =>
                unawaited(controller.attachSidecarSubtitle(candidate)),
            onShowHud: controller.showHud,
          ),
        ),
      ),
      onOpenAudio: () => unawaited(
        controller.runModalSheet(
          () => showPlayerAudioSheet(
            context: context,
            strings: ref.read(appLocalizationsProvider),
            backend: backend,
            status: backend.status,
            isTv: isTv,
            onShowHud: controller.showHud,
          ),
        ),
      ),
      onOpenSpeed: () => unawaited(
        controller.runModalSheet(
          () => showPlayerSpeedSheet(
            context: context,
            strings: ref.read(appLocalizationsProvider),
            backend: backend,
            status: backend.status,
            isTv: isTv,
            onShowHud: controller.showHud,
          ),
        ),
      ),
      onToggleFullscreen: () => unawaited(controller.toggleFullscreen()),
    );
  }

  void _openMoreSheet(
    BuildContext context,
    WidgetRef ref,
    PlayerBackend backend,
  ) {
    unawaited(
      controller.runModalSheet(() {
        final strings = ref.read(appLocalizationsProvider);
        final compactDock = !isTv && MediaQuery.sizeOf(context).width < 640;
        final includeEngineInMore =
            controller.canHotSwitchEngine && compactDock;
        return showPlayerMoreSheet(
          context: context,
          strings: strings,
          status: backend.status,
          isAudio: controller.isAudio,
          seekSeconds: seekStep,
          isTv: isTv,
          onSelectSeekSeconds: (sec) {
            ref.read(appSettingsProvider.notifier).setPlayerSeekSeconds(sec);
            controller.showHud(strings.seekStepS(sec));
          },
          onCycleFitMode: gestures.cycleFitMode,
          onToggleHwdec: (enabled) {
            unawaited(backend.setHardwareDecode(enabled: enabled));
            controller.showHud(
              enabled ? strings.hardwareDecodingOn : strings.softwareDecodingOn,
            );
          },
          activeEngineLabel: includeEngineInMore
              ? (controller.activeUseMedia3 ? 'Media3' : 'libmpv')
              : null,
          switchingEngine: controller.switchingEngine,
          onHotSwitchEngine: includeEngineInMore
              ? () => unawaited(controller.hotSwitchEngine())
              : null,
        );
      }),
    );
  }
}

class _PlayerSurfaceCanvas extends ConsumerWidget {
  const _PlayerSurfaceCanvas({
    required this.controller,
    required this.gestures,
    required this.backend,
    required this.stageStatus,
  });

  final MediaPlayerController controller;
  final MediaPlayerGestureController gestures;
  final PlayerBackend backend;
  final PlayerStageSnapshot stageStatus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (stageStatus.isError) {
      return PlayerErrorStage(
        controller: controller,
        gestures: gestures,
        stageStatus: stageStatus,
      );
    }

    if (controller.isAudio) {
      return PlayerAudioStage(
        parentDir: controller.parentDir,
        parentDirName: MediaPlayerController.fileNameOf(controller.parentDir),
        trackName: controller.currentName,
      );
    }

    if (backend is MediaKitBackend) {
      return MediaKitVideoSurface(
        backend: backend as MediaKitBackend,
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
        backend: backend as Media3Backend,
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
          colors: <Color>[CinemaPalette.overlayCard, CinemaPalette.backdrop],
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
              controller.currentName,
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
