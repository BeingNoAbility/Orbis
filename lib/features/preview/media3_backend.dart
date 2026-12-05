import 'dart:async';

import 'package:flutter/services.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// AndroidX Media3 (ExoPlayer) hardware-decode fallback backend for Android TV.
///
/// Communicates with the Android native Media3 bridge over a dedicated
/// [MethodChannel] while preserving the exact [PlayerBackend] contract used by
/// [MediaPlayerPage].
class Media3Backend implements PlayerBackend {
  /// Creates the Media3 backend.
  Media3Backend({
    MethodChannel channel = const MethodChannel(
      'com.orbis.orbis/media3_player',
    ),
  }) : this._(channel);

  Media3Backend._(this._channel);

  final MethodChannel _channel;
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus();

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  @override
  PlaybackStatus get status => _status;

  void _emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  Future<void> open(String url, {bool autoPlay = true}) async {
    _emit(
      _status.copyWith(
        state: PlaybackState.opening,
        position: Duration.zero,
        duration: Duration.zero,
        subtitleDelay: Duration.zero,
        clearError: true,
        clearSubtitleTrack: true,
      ),
    );
    try {
      await _channel.invokeMethod<void>('open', <String, Object>{
        'url': url,
        'autoPlay': autoPlay,
        'hardwareDecode': _status.hardwareDecode,
      });
      _emit(
        _status.copyWith(
          state: autoPlay ? PlaybackState.playing : PlaybackState.paused,
        ),
      );
    } on MissingPluginException {
      _emit(
        _status.copyWith(
          state: PlaybackState.error,
          errorMessage: 'Media3 native player is only available on Android.',
        ),
      );
    } on PlatformException catch (e) {
      _emit(
        _status.copyWith(
          state: PlaybackState.error,
          errorMessage: e.message ?? 'Media3 playback error',
        ),
      );
    }
  }

  @override
  Future<void> play() async {
    try {
      await _channel.invokeMethod<void>('play');
    } on MissingPluginException {
      return;
    }
    _emit(_status.copyWith(state: PlaybackState.playing));
  }

  @override
  Future<void> pause() async {
    try {
      await _channel.invokeMethod<void>('pause');
    } on MissingPluginException {
      return;
    }
    _emit(_status.copyWith(state: PlaybackState.paused));
  }

  @override
  Future<void> seek(Duration position) async {
    try {
      await _channel.invokeMethod<void>('seek', <String, Object>{
        'positionMs': position.inMilliseconds,
      });
    } on MissingPluginException {
      return;
    }
    _emit(_status.copyWith(position: position));
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    _emit(_status.copyWith(hardwareDecode: enabled));
    try {
      await _channel.invokeMethod<void>('setHardwareDecode', <String, Object>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> setRate(double rate) async {
    final clamped = rate.clamp(0.25, 4.0);
    _emit(_status.copyWith(rate: clamped));
    try {
      await _channel.invokeMethod<void>('setRate', <String, Object>{
        'rate': clamped,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 100.0);
    _emit(_status.copyWith(volume: clamped));
    try {
      await _channel.invokeMethod<void>('setVolume', <String, Object>{
        'volume': clamped / 100.0,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> setAudioTrack(String trackId) async {
    _emit(_status.copyWith(activeAudioTrackId: trackId));
    try {
      await _channel.invokeMethod<void>('setAudioTrack', <String, Object>{
        'trackId': trackId,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> setSubtitleTrack(String? trackId) async {
    _emit(
      _status.copyWith(
        activeSubtitleTrackId: trackId,
        clearSubtitleTrack: trackId == null || trackId == 'no',
      ),
    );
    try {
      await _channel.invokeMethod<void>('setSubtitleTrack', <String, Object?>{
        'trackId': trackId,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {
    final existing = _status.subtitleTracks.any((t) => t.id == uri);
    final updatedList = existing
        ? _status.subtitleTracks
        : <MediaTrackInfo>[
            ..._status.subtitleTracks,
            MediaTrackInfo(
              id: uri,
              title: title ?? 'External subtitle',
              language: language,
              isExternal: true,
              uri: uri,
            ),
          ];
    _emit(
      _status.copyWith(subtitleTracks: updatedList, activeSubtitleTrackId: uri),
    );
    try {
      await _channel.invokeMethod<void>(
        'loadExternalSubtitle',
        <String, Object?>{'uri': uri, 'title': title, 'language': language},
      );
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    _emit(_status.copyWith(subtitleDelay: delay));
    try {
      await _channel.invokeMethod<void>('setSubtitleDelay', <String, Object>{
        'delayMs': delay.inMilliseconds,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _emit(_status.copyWith(fitMode: mode));
  }

  @override
  Future<void> dispose() async {
    try {
      await _channel.invokeMethod<void>('dispose');
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
    await _controller.close();
  }
}

/// Factory function matching [PlayerBackendFactory].
PlayerBackend createMedia3Backend() => Media3Backend();
