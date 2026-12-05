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
    _emit(_status.copyWith(state: PlaybackState.opening, clearError: true));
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
