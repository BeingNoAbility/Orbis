import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player/media_player_controller.dart';
import 'package:orbis/features/preview/player/media_player_gestures.dart';
import 'package:orbis/features/preview/player/media_player_stage.dart';

/// Orbis Cinema Player:
/// - Auto-hiding obsidian frosted top bar & bottom control dock
/// - Native `MediaKitVideoSurface` (`libmpv`) and real AndroidX `Media3VideoSurface`
/// - Keyboard shortcuts, touch/mouse gestures, long-press 2.0x boost
/// - Auto-matched sidecar subtitles, reactive audio-codec fallback, episode playlists
class MediaPlayerPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const MediaPlayerPage({
    required this.remotePath,
    required this.displayName,
    this.serverId,
    super.key,
  });

  /// Virtual path of the media file.
  final String remotePath;

  /// Name shown in the floating top bar.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  @override
  ConsumerState<MediaPlayerPage> createState() => _MediaPlayerPageState();
}

class _MediaPlayerPageState extends ConsumerState<MediaPlayerPage> {
  late final MediaPlayerController _controller;
  late final MediaPlayerGestureController _gestures;

  @override
  void initState() {
    super.initState();
    _controller = MediaPlayerController(
      ref: ref,
      isMounted: () => mounted,
      remotePath: widget.remotePath,
      displayName: widget.displayName,
      serverId: widget.serverId,
    )..addListener(_onControllerChanged);
    _gestures = MediaPlayerGestureController(controller: _controller, ref: ref);
    unawaited(_controller.prepare(fromInitState: true));
  }

  @override
  void didUpdateWidget(covariant MediaPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remotePath != widget.remotePath ||
        oldWidget.serverId != widget.serverId ||
        oldWidget.displayName != widget.displayName) {
      unawaited(
        _controller.reloadTarget(
          remotePath: widget.remotePath,
          displayName: widget.displayName,
          serverId: widget.serverId,
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onControllerChanged)
      ..dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final (shortcuts, seekStep) = ref.watch(
      appSettingsProvider.select((s) => (s.shortcuts, s.playerSeekSeconds)),
    );
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final stageIsError = _controller.stageStatusNotifier.value.isError;
    final hasAnomalyBanner = _controller.hasVisibleAnomalyBanner;
    final tvHudVisible =
        isTv &&
        _controller.controlsVisible &&
        !_controller.loading &&
        _controller.error == null &&
        !stageIsError;
    final tvOverlayFocused =
        isTv && (tvHudVisible || stageIsError || hasAnomalyBanner);

    final bindings = _gestures.buildShortcutBindings(
      context,
      shortcuts: shortcuts,
      seekStep: seekStep,
      isTv: isTv,
      tvHudVisible: tvHudVisible,
      tvOverlayFocused: tvOverlayFocused,
      hasAnomalyBanner: hasAnomalyBanner,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Theme(
        data: AppTheme.dark(),
        child: PopScope(
          canPop: !tvHudVisible && !hasAnomalyBanner,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              if (hasAnomalyBanner) {
                _controller.dismissAnomalyBanner();
              } else if (tvHudVisible) {
                _controller.autoHideTimer?.cancel();
                _controller.setControlsVisible(visible: false);
                _controller.focusNodes.keyboardFocus.requestFocus();
              }
            }
          },
          child: CallbackShortcuts(
            bindings: bindings,
            child: Focus(
              focusNode: _controller.focusNodes.keyboardFocus,
              autofocus: true,
              skipTraversal: true,
              child: Scaffold(
                backgroundColor: CinemaPalette.backdrop,
                body: SafeArea(
                  child: MediaPlayerStageView(
                    controller: _controller,
                    gestures: _gestures,
                    isTv: isTv,
                    seekStep: seekStep,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
