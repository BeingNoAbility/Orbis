import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// Creates the production `libmpv`-backed player.
PlayerBackend createMediaKitBackend() => MediaKitBackend();

/// [PlayerBackend] implemented on top of `media_kit` (`libmpv`).
class MediaKitBackend implements PlayerBackend {
  /// Creates the backend. `MediaKit.ensureInitialized()` must already have run.
  MediaKitBackend() {
    _player = Player();
    _controller = VideoController(_player);
    _subscriptions.addAll(<StreamSubscription<dynamic>>[
      _player.stream.playing.listen((playing) {
        _emit(
          _status.copyWith(
            state: playing ? PlaybackState.playing : PlaybackState.paused,
          ),
        );
      }),
      _player.stream.position.listen((position) {
        _emit(_status.copyWith(position: position));
      }),
      _player.stream.duration.listen((duration) {
        _emit(_status.copyWith(duration: duration));
      }),
      _player.stream.completed.listen((completed) {
        if (completed) {
          _emit(_status.copyWith(state: PlaybackState.completed));
        }
      }),
      _player.stream.error.listen((message) {
        _emit(
          _status.copyWith(state: PlaybackState.error, errorMessage: message),
        );
      }),
    ]);
  }

  late final Player _player;
  late final VideoController _controller;
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];
  final StreamController<PlaybackStatus> _controllerStream =
      StreamController<PlaybackStatus>.broadcast();

  PlaybackStatus _status = const PlaybackStatus();

  /// The controller the `Video` widget renders.
  VideoController get videoController => _controller;

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controllerStream.stream;

  @override
  Future<void> open(String url, {bool autoPlay = true}) async {
    _emit(_status.copyWith(state: PlaybackState.opening, clearError: true));
    try {
      await _player.open(Media(url), play: autoPlay);
      _emit(
        _status.copyWith(
          state: autoPlay ? PlaybackState.playing : PlaybackState.paused,
          clearError: true,
        ),
      );
    } catch (error) {
      _emit(
        _status.copyWith(
          state: PlaybackState.error,
          errorMessage: error.toString(),
        ),
      );
    }
  }

  @override
  Future<void> play() async {
    await _player.play();
  }

  @override
  Future<void> pause() async {
    await _player.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    await _player.seek(position);
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    _emit(_status.copyWith(hardwareDecode: enabled));
    // `hwdec=auto` means "use hardware decoding whenever the codec allows it".
    // `setProperty` only exists on the native (libmpv) platform implementation,
    // so the call is guarded instead of assumed.
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('hwdec', enabled ? 'auto' : 'no');
      } catch (error) {
        _emit(_status.copyWith(errorMessage: error.toString()));
      }
    }
  }

  @override
  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _controllerStream.close();
    await _player.dispose();
  }

  void _emit(PlaybackStatus status) {
    _status = status;
    if (!_controllerStream.isClosed) {
      _controllerStream.add(status);
    }
  }
}

/// Convenience wrapper that renders the video surface of a [MediaKitBackend].
class MediaKitVideoSurface extends StatelessWidget {
  /// Creates the surface.
  const MediaKitVideoSurface({required this.backend, super.key});

  /// Backend whose texture is rendered.
  final MediaKitBackend backend;

  @override
  Widget build(BuildContext context) {
    return Video(
      controller: backend.videoController,
      controls: NoVideoControls,
    );
  }
}
