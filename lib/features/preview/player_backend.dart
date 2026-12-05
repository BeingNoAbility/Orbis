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

/// Video scaling/aspect fill mode.
enum VideoFitMode {
  /// Fit entire frame inside viewport (default).
  contain,

  /// Fill viewport while preserving aspect ratio (crops black bars).
  cover,

  /// Stretch to fill viewport.
  fill,
}

/// Metadata for an embedded or external audio/subtitle track.
@immutable
class MediaTrackInfo {
  /// Creates track metadata.
  const MediaTrackInfo({
    required this.id,
    this.title,
    this.language,
    this.codec,
    this.isExternal = false,
    this.uri,
  });

  /// Engine-assigned track identifier (or URI for external subtitles).
  final String id;

  /// Human-readable title (e.g. "Chinese (Simplified)" or file name).
  final String? title;

  /// ISO language tag when available (e.g. "zh", "en", "ja").
  final String? language;

  /// Codec name when available (e.g. "aac", "ass", "subrip").
  final String? codec;

  /// True when loaded from a same-directory external subtitle file.
  final bool isExternal;

  /// Source URI for external tracks.
  final String? uri;

  /// Concise display label for track picker sheets.
  String get displayLabel {
    final parts = <String>[
      if (title != null && title!.trim().isNotEmpty) title!.trim(),
      if (language != null && language!.trim().isNotEmpty)
        language!.trim().toUpperCase(),
      if (codec != null && codec!.trim().isNotEmpty)
        codec!.trim().toUpperCase(),
    ];
    if (parts.isEmpty) {
      return 'Track $id';
    }
    return parts.join(' · ');
  }
}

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
    this.rate = 1.0,
    this.volume = 100.0,
    this.audioTracks = const <MediaTrackInfo>[],
    this.activeAudioTrackId,
    this.subtitleTracks = const <MediaTrackInfo>[],
    this.activeSubtitleTrackId,
    this.subtitleDelay = Duration.zero,
    this.fitMode = VideoFitMode.contain,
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

  /// Current playback speed multiplier (e.g. 1.0, 1.5, 2.0).
  final double rate;

  /// Current volume (`0.0` to `100.0`).
  final double volume;

  /// Available audio tracks.
  final List<MediaTrackInfo> audioTracks;

  /// Active audio track id, if known.
  final String? activeAudioTrackId;

  /// Available embedded/loaded subtitle tracks.
  final List<MediaTrackInfo> subtitleTracks;

  /// Active subtitle track id (`null` or `'no'` when disabled).
  final String? activeSubtitleTrackId;

  /// Subtitle timing offset.
  final Duration subtitleDelay;

  /// Current viewport scaling mode.
  final VideoFitMode fitMode;

  /// Copy with overrides.
  PlaybackStatus copyWith({
    PlaybackState? state,
    Duration? position,
    Duration? duration,
    String? errorMessage,
    bool clearError = false,
    bool? hardwareDecode,
    double? rate,
    double? volume,
    List<MediaTrackInfo>? audioTracks,
    String? activeAudioTrackId,
    bool clearAudioTrack = false,
    List<MediaTrackInfo>? subtitleTracks,
    String? activeSubtitleTrackId,
    bool clearSubtitleTrack = false,
    Duration? subtitleDelay,
    VideoFitMode? fitMode,
  }) {
    return PlaybackStatus(
      state: state ?? this.state,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      hardwareDecode: hardwareDecode ?? this.hardwareDecode,
      rate: rate ?? this.rate,
      volume: volume ?? this.volume,
      audioTracks: audioTracks ?? this.audioTracks,
      activeAudioTrackId: clearAudioTrack
          ? null
          : (activeAudioTrackId ?? this.activeAudioTrackId),
      subtitleTracks: subtitleTracks ?? this.subtitleTracks,
      activeSubtitleTrackId: clearSubtitleTrack
          ? null
          : (activeSubtitleTrackId ?? this.activeSubtitleTrackId),
      subtitleDelay: subtitleDelay ?? this.subtitleDelay,
      fitMode: fitMode ?? this.fitMode,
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
/// Ships [MediaKitBackend] (`libmpv` primary) and [Media3Backend] (Android TV
/// hardware decode fallback).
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

  /// Sets playback speed multiplier (`0.25` to `4.0`).
  Future<void> setRate(double rate);

  /// Sets playback volume (`0.0` to `100.0`).
  Future<void> setVolume(double volume);

  /// Selects an embedded audio track by [trackId].
  Future<void> setAudioTrack(String trackId);

  /// Selects an embedded subtitle track by [trackId], or disables subtitles when `null`.
  Future<void> setSubtitleTrack(String? trackId);

  /// Loads and activates an external subtitle from [uri] (e.g. loopback proxy URL).
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  });

  /// Adjusts subtitle synchronization delay.
  Future<void> setSubtitleDelay(Duration delay);

  /// Sets video fit/scaling mode.
  Future<void> setFitMode(VideoFitMode mode);

  /// Releases native resources.
  Future<void> dispose();

  /// State stream consumed by the UI.
  Stream<PlaybackStatus> get statusStream;

  /// Latest known status.
  PlaybackStatus get status;
}

/// Creates a [PlayerBackend].
typedef PlayerBackendFactory = PlayerBackend Function();
