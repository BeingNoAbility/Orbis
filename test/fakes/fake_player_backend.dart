import 'dart:async';

import 'package:orbis/core/player/player_backend.dart';

/// Custom hook invoked when [FakePlayerBackend.open] is called.
typedef FakePlayerOpenHandler = PlaybackStatus Function(
  PlaybackStatus current,
  String url,
  bool autoPlay,
  Duration? startPosition,
);

/// Unified configurable in-memory [PlayerBackend] fake shared across all test
/// suites and screenshot scripts (replaces 14 per-file duplicates).
class FakePlayerBackend implements PlayerBackend {
  /// Creates a fake backend with optional [initialStatus], [engineTag], and
  /// custom [onOpen] transition logic.
  FakePlayerBackend({
    PlaybackStatus initialStatus = const PlaybackStatus(),
    this.engineTag = 'fake',
    this.onOpen,
    this.appendExternalSubtitleToTracks = true,
  }) : _status = initialStatus;

  /// Optional identifier used by engine-switch tests.
  final String engineTag;

  /// Optional handler producing the next [PlaybackStatus] during [open].
  final FakePlayerOpenHandler? onOpen;

  /// When true, [loadExternalSubtitle] appends the external track metadata to
  /// `status.subtitleTracks` using [appendExternalSubtitleTrack].
  final bool appendExternalSubtitleToTracks;

  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status;

  /// All URLs passed to [open] in order.
  final List<String> openedUrls = <String>[];

  /// Most recent `startPosition` passed to [open].
  Duration? openedStartPosition;

  /// Number of [play] calls.
  int playCalls = 0;

  /// Number of [pause] calls.
  int pauseCalls = 0;

  /// All targets passed to [seek] in order.
  final List<Duration> seeks = <Duration>[];

  /// All speed multipliers passed to [setRate] in order.
  final List<double> rates = <double>[];

  /// All volume values passed to [setVolume] in order.
  final List<double> volumes = <double>[];

  /// All fit modes passed to [setFitMode] in order.
  final List<VideoFitMode> fitModes = <VideoFitMode>[];

  /// All track IDs passed to [setAudioTrack] in order.
  final List<String> audioTrackSelections = <String>[];

  /// All URIs passed to [loadExternalSubtitle] in order.
  final List<String> externalSubtitles = <String>[];

  /// Whether [dispose] has been called.
  bool disposed = false;

  /// Most recently opened URL, or `null` before [open].
  String? get openedUrl => openedUrls.isEmpty ? null : openedUrls.last;

  /// Most recent seek target, or `null` before [seek].
  Duration? get lastSeek => seeks.isEmpty ? null : seeks.last;

  /// Most recent playback rate, or `null` before [setRate].
  double? get lastRate => rates.isEmpty ? null : rates.last;

  /// Most recent volume, or `null` before [setVolume].
  double? get lastVolume => volumes.isEmpty ? null : volumes.last;

  /// Most recent fit mode, or `null` before [setFitMode].
  VideoFitMode? get lastFit => fitModes.isEmpty ? null : fitModes.last;

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  /// Pushes a synthetic [PlaybackStatus] snapshot to listeners.
  void emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  /// Convenience helper emitting a playing state at [position].
  void emitPosition(Duration position) {
    emit(_status.copyWith(state: PlaybackState.playing, position: position));
  }

  /// Convenience helper emitting [PlaybackState.completed].
  void triggerCompleted() {
    emit(_status.copyWith(state: PlaybackState.completed));
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    openedUrls.add(url);
    openedStartPosition = startPosition;
    if (onOpen != null) {
      emit(onOpen!(_status, url, autoPlay, startPosition));
      return;
    }
    emit(
      _status.copyWith(
        state: autoPlay ? PlaybackState.playing : PlaybackState.paused,
        position: startPosition ?? _status.position,
      ),
    );
  }

  @override
  Future<void> play() async {
    playCalls += 1;
    emit(_status.copyWith(state: PlaybackState.playing));
  }

  @override
  Future<void> pause() async {
    pauseCalls += 1;
    emit(_status.copyWith(state: PlaybackState.paused));
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    emit(_status.copyWith(position: position));
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    emit(_status.copyWith(hardwareDecode: enabled));
  }

  @override
  Future<void> setRate(double rate) async {
    rates.add(rate);
    emit(_status.copyWith(rate: rate));
  }

  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
    emit(_status.copyWith(volume: volume));
  }

  @override
  Future<void> setAudioTrack(String trackId) async {
    audioTrackSelections.add(trackId);
    emit(_status.copyWith(activeAudioTrackId: trackId));
  }

  @override
  Future<void> setSubtitleTrack(String? trackId) async {
    emit(
      _status.copyWith(
        activeSubtitleTrackId: trackId,
        clearSubtitleTrack: trackId == null,
      ),
    );
  }

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {
    externalSubtitles.add(uri);
    final tracks = appendExternalSubtitleToTracks
        ? appendExternalSubtitleTrack(
            _status.subtitleTracks,
            uri: uri,
            title: title,
            language: language,
          )
        : _status.subtitleTracks;
    emit(_status.copyWith(subtitleTracks: tracks, activeSubtitleTrackId: uri));
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    emit(_status.copyWith(subtitleDelay: delay));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    fitModes.add(mode);
    emit(_status.copyWith(fitMode: mode));
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}
