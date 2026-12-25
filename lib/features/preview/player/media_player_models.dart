import 'package:material_ui/material_ui.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// Stage-level playback state snapshot used to decouple video surface rebuilds
/// from per-tick timestamp updates.
@immutable
class PlayerStageSnapshot {
  /// Creates a stage snapshot.
  const PlayerStageSnapshot({
    this.isError = false,
    this.errorMessage,
    this.errorCategory = PlaybackErrorCategory.unknown,
    this.warning,
    this.fitMode = VideoFitMode.contain,
  });

  /// Builds a snapshot from a live [PlaybackStatus].
  factory PlayerStageSnapshot.fromStatus(PlaybackStatus status) {
    return PlayerStageSnapshot(
      isError: status.state == PlaybackState.error,
      errorMessage: status.errorMessage,
      errorCategory: status.errorCategory,
      warning: status.warning,
      fitMode: status.fitMode,
    );
  }

  final bool isError;
  final String? errorMessage;
  final PlaybackErrorCategory errorCategory;
  final PlaybackWarning? warning;
  final VideoFitMode fitMode;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is PlayerStageSnapshot &&
            other.isError == isError &&
            other.errorMessage == errorMessage &&
            other.errorCategory == errorCategory &&
            other.warning == warning &&
            other.fitMode == fitMode);
  }

  @override
  int get hashCode =>
      Object.hash(isError, errorMessage, errorCategory, warning, fitMode);
}

/// Transient HUD pill data shown for brightness, volume, speed, or status.
@immutable
class GestureHudState {
  /// Creates a HUD state.
  const GestureHudState({required this.label, this.icon, this.progress});

  final String label;
  final IconData? icon;
  final double? progress;
}

/// Debounced relative seek preview state.
@immutable
class PendingSeekState {
  /// Creates a pending seek state.
  const PendingSeekState({required this.target, required this.deltaSeconds});

  final Duration target;
  final int deltaSeconds;
}

/// Owns and disposes all deterministic focus nodes for the media player HUD.
class MediaPlayerFocusNodes {
  final FocusNode keyboardFocus = FocusNode(debugLabel: 'orbis-player-keys');
  final FocusNode topBackFocus = FocusNode(debugLabel: 'orbis-player-top-back');
  final FocusNode topExternalFocus = FocusNode(
    debugLabel: 'orbis-player-top-external',
  );
  final FocusNode seekBarFocus = FocusNode(debugLabel: 'orbis-player-seekbar');
  final FocusNode playPauseFocus = FocusNode(
    debugLabel: 'orbis-player-play-pause',
  );
  final FocusNode anomalyExternalFocus = FocusNode(
    debugLabel: 'orbis-player-anomaly-external',
  );
  final FocusNode anomalyDismissFocus = FocusNode(
    debugLabel: 'orbis-player-anomaly-dismiss',
  );
  final FocusNode errorPrimaryFocus = FocusNode(
    debugLabel: 'orbis-player-error-primary',
  );

  /// Disposes every focus node owned by the player.
  void dispose() {
    keyboardFocus.dispose();
    topBackFocus.dispose();
    topExternalFocus.dispose();
    seekBarFocus.dispose();
    playPauseFocus.dispose();
    anomalyExternalFocus.dispose();
    anomalyDismissFocus.dispose();
    errorPrimaryFocus.dispose();
  }
}
