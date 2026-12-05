import 'package:flutter/foundation.dart';

/// Preferred playback engine.
enum PlayerEnginePreference {
  /// Use `media_kit` (`libmpv`) by default, with Media3 fallback on Android TV.
  auto,

  /// Force `media_kit` (`libmpv`).
  mediaKit,

  /// Force AndroidX Media3 (hardware decode fallback for Android TV).
  media3,
}

/// Playback state exposed to the UI.
enum PlaybackState { idle, opening, playing, paused, completed, error }

/// Snapshot of a player.
@immutable
class PlaybackStatus {
  /// Creates a snapshot.
  const PlaybackStatus({
    this.state = PlaybackState.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.errorMessage,
    this.hardwareDecode = true,
  });

  /// Current state.
  final PlaybackState state;

  /// Current position.
  final Duration position;

  /// Total duration (`Duration.zero` until known).
  final Duration duration;

  /// Last error, if any.
  final String? errorMessage;

  /// Whether hardware decoding is requested.
  final bool hardwareDecode;

  /// Copy with overrides.
  PlaybackStatus copyWith({
    PlaybackState? state,
    Duration? position,
    Duration? duration,
    String? errorMessage,
    bool clearError = false,
    bool? hardwareDecode,
  }) {
    return PlaybackStatus(
      state: state ?? this.state,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      hardwareDecode: hardwareDecode ?? this.hardwareDecode,
    );
  }

  /// Progress in `[0, 1]`, or `0` while the duration is unknown.
  double get progress {
    final total = duration.inMilliseconds;
    if (total <= 0) return 0;
    return (position.inMilliseconds / total).clamp(0.0, 1.0);
  }
}

/// Everything the media page needs from a player, independent of the engine.
///
/// Stage 1 ships exactly one implementation ([MediaKitBackend]); Stage 2 adds an
/// AndroidX Media3 backend for Android TV hardware decode fallback.
abstract interface class PlayerBackend {
  /// Opens a URL (usually the loopback proxy URL) and starts playing it.
  Future<void> open(String url, {bool autoPlay = true});

  /// Resumes playback.
  Future<void> play();

  /// Pauses playback.
  Future<void> pause();

  /// Seeks to an absolute position.
  Future<void> seek(Duration position);

  /// Requests hardware decoding on or off.
  Future<void> setHardwareDecode({required bool enabled});

  /// Releases native resources.
  Future<void> dispose();

  /// State stream consumed by the UI.
  Stream<PlaybackStatus> get statusStream;

  /// Latest known status.
  PlaybackStatus get status;

  // Implementations: MediaKitBackend (primary) and Media3Backend (Android TV fallback).
}

/// Creates a [PlayerBackend].
typedef PlayerBackendFactory = PlayerBackend Function();
