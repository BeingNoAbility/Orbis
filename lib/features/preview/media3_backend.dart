import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// Production AndroidX Media3 (ExoPlayer) playback backend bridged to Flutter's
/// GPU `TextureRegistry.SurfaceProducer`.
///
/// Commands are dispatched over `com.orbis.orbis/media3_player` and real-time
/// playback state, timestamps, dimensions, audio/subtitle tracks, and subtitle
/// cues stream back over `com.orbis.orbis/media3_events`.
class Media3Backend implements PlayerBackend {
  /// Creates the Media3 backend.
  Media3Backend({
    MethodChannel channel = const MethodChannel(
      'com.orbis.orbis/media3_player',
    ),
    EventChannel eventChannel = const EventChannel(
      'com.orbis.orbis/media3_events',
    ),
    PlayerEngineConfig engineConfig = const PlayerEngineConfig(),
  }) : this._(channel, eventChannel, engineConfig);

  Media3Backend._(this._channel, this._eventChannel, this._engineConfig)
    : _status = PlaybackStatus(
        hardwareDecode: _engineConfig.hwdecMode != HwdecMode.disabled,
        supportsSubtitleDelay: true,
      );

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  final PlayerEngineConfig _engineConfig;
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  final ValueNotifier<int?> _textureId = ValueNotifier<int?>(null);
  final ValueNotifier<bool> _useSurfaceView = ValueNotifier<bool>(false);
  final ValueNotifier<Size> _videoSize = ValueNotifier<Size>(
    const Size(1280, 720),
  );
  final ValueNotifier<String> _subtitleCue = ValueNotifier<String>('');

  StreamSubscription<dynamic>? _eventSub;
  PlaybackStatus _status;
  bool _disposed = false;
  ({String uri, String? title, String? language})? _queuedInitialSubtitle;

  /// Queues a sidecar external subtitle to attach atomically on the next [open]
  /// call so Media3 prepares the video + sidecar in a single `prepare()` pass.
  void queueInitialExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) {
    _queuedInitialSubtitle = (uri: uri, title: title, language: language);
  }

  /// Active engine configuration applied when opening streams.
  PlayerEngineConfig get engineConfig => _engineConfig;

  /// Native Flutter GPU texture ID produced by `TextureRegistry.SurfaceProducer`.
  ValueListenable<int?> get textureIdListenable => _textureId;

  /// True when the Android host registered native HDR `SurfaceView` PlatformView.
  ValueListenable<bool> get useSurfaceViewListenable => _useSurfaceView;

  /// Latest video frame dimensions reported by ExoPlayer.
  ValueListenable<Size> get videoSizeListenable => _videoSize;

  /// Latest rendered subtitle cue text reported by ExoPlayer.
  ValueListenable<String> get subtitleCueListenable => _subtitleCue;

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

  void _ensureEventSubscription() {
    if (_eventSub != null || _disposed) return;
    try {
      _eventSub = _eventChannel.receiveBroadcastStream().listen(
        handleNativeEvent,
        onError: (Object error, StackTrace _) {
          if (error is MissingPluginException) {
            return;
          }
          _emit(
            _status.copyWith(
              state: PlaybackState.error,
              errorMessage: error.toString(),
            ),
          );
        },
      );
    } on MissingPluginException {
      // Non-Android host or unit test without an EventChannel mock.
    } catch (_) {
      // Ignore if ServicesBinding is not initialized in pure Dart unit tests.
    }
  }

  /// Processes a single event map emitted by `Media3PlayerController.kt`.
  @visibleForTesting
  void handleNativeEvent(dynamic raw) {
    if (_disposed || raw is! Map<Object?, Object?>) return;
    final type = raw['type'] as String?;
    switch (type) {
      case 'position':
        final posMs = (raw['positionMs'] as num?)?.toInt() ?? 0;
        final durMs = (raw['durationMs'] as num?)?.toInt() ?? 0;
        _emit(
          _status.copyWith(
            position: Duration(milliseconds: posMs < 0 ? 0 : posMs),
            duration: durMs > 0
                ? Duration(milliseconds: durMs)
                : _status.duration,
          ),
        );
      case 'videoSize':
        final width = (raw['width'] as num?)?.toDouble() ?? 0;
        final height = (raw['height'] as num?)?.toDouble() ?? 0;
        if (width > 0 && height > 0) {
          _videoSize.value = Size(width, height);
        }
      case 'state':
        final stateName = raw['state'] as String?;
        final nextState = switch (stateName) {
          'opening' => PlaybackState.opening,
          'playing' => PlaybackState.playing,
          'paused' => PlaybackState.paused,
          'completed' => PlaybackState.completed,
          'idle' => PlaybackState.idle,
          _ => null,
        };
        if (nextState != null) {
          // ExoPlayer emits STATE_IDLE immediately after a fatal PlaybackException;
          // never let a trailing idle transition erase an active error screen.
          if (nextState == PlaybackState.idle &&
              _status.state == PlaybackState.error) {
            break;
          }
          _emit(_status.copyWith(state: nextState, clearError: true));
        }
      case 'tracks':
        final audio = _parseTracks(raw['audioTracks']);
        final subs = _parseTracks(raw['subtitleTracks']);
        final activeAudio = raw['activeAudioTrackId'] as String?;
        final activeSub = raw['activeSubtitleTrackId'] as String?;
        _emit(
          _status.copyWith(
            audioTracks: audio,
            subtitleTracks: subs,
            activeAudioTrackId: activeAudio,
            clearAudioTrack: activeAudio == null,
            activeSubtitleTrackId: activeSub,
            clearSubtitleTrack: activeSub == null,
          ),
        );
      case 'subtitleCue':
        _subtitleCue.value = (raw['text'] as String?) ?? '';
      case 'warning':
        final rawCode = (raw['code'] as String?) ?? '';
        final code = switch (rawCode) {
          'video_unsupported' => PlaybackWarningCode.videoUnsupported,
          'audio_unsupported' => PlaybackWarningCode.audioUnsupported,
          'video_no_first_frame' => PlaybackWarningCode.videoNoFirstFrame,
          'decoder_fallback' => PlaybackWarningCode.decoderFallback,
          _ => PlaybackWarningCode.generic,
        };
        final codec = PlayerErrorClassifier.formatCodecDisplayName(
          raw['codec'] as String?,
        );
        final message = (raw['message'] as String?) ?? 'Playback anomaly';
        _emit(
          _status.copyWith(
            warningMessage: message,
            warning: PlaybackWarning(
              code: code,
              codec: codec,
              message: message,
              suggestExternal: code != PlaybackWarningCode.decoderFallback,
            ),
          ),
        );
      case 'clearWarning':
        final rawCode = raw['code'] as String?;
        final current = _status.warning;
        if (current != null) {
          final matches =
              rawCode == null ||
              (rawCode == 'video_unsupported' &&
                  current.code == PlaybackWarningCode.videoUnsupported) ||
              (rawCode == 'audio_unsupported' &&
                  current.code == PlaybackWarningCode.audioUnsupported) ||
              (rawCode == 'video_no_first_frame' &&
                  current.code == PlaybackWarningCode.videoNoFirstFrame);
          if (matches) {
            _emit(_status.copyWith(clearWarning: true));
          }
        }
      case 'error':
        final message = (raw['message'] as String?) ?? 'Media3 playback error';
        final errorCode = raw['errorCode'] as String?;
        final suggestExternal = raw['suggestExternal'] as bool?;
        final category = PlayerErrorClassifier.classifyError(
          message,
          errorCode: errorCode,
          suggestExternal: suggestExternal,
        );
        _emit(
          _status.copyWith(
            state: PlaybackState.error,
            errorMessage: message,
            errorCategory: category,
          ),
        );
    }
  }

  static List<MediaTrackInfo> _parseTracks(Object? rawList) {
    if (rawList is! List<Object?>) return const <MediaTrackInfo>[];
    final parsed = <MediaTrackInfo>[];
    for (final item in rawList) {
      if (item is! Map<Object?, Object?>) continue;
      final id = item['id']?.toString();
      if (id == null || id.isEmpty) continue;
      parsed.add(
        MediaTrackInfo(
          id: id,
          title: item['title'] as String?,
          language: item['language'] as String?,
          codec: item['codec'] as String?,
          isExternal: item['isExternal'] as bool? ?? false,
          uri: item['uri'] as String?,
        ),
      );
    }
    return List<MediaTrackInfo>.unmodifiable(parsed);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    _ensureEventSubscription();
    _subtitleCue.value = '';
    final initialPos = (startPosition != null && startPosition > Duration.zero)
        ? startPosition
        : Duration.zero;
    _emit(
      _status.copyWith(
        state: PlaybackState.opening,
        position: initialPos,
        duration: Duration.zero,
        subtitleDelay: Duration.zero,
        audioTracks: const <MediaTrackInfo>[],
        subtitleTracks: const <MediaTrackInfo>[],
        clearAudioTrack: true,
        clearSubtitleTrack: true,
        clearError: true,
        clearWarning: true,
      ),
    );
    try {
      final initialSub = _queuedInitialSubtitle;
      _queuedInitialSubtitle = null;
      final res = await _channel.invokeMethod<dynamic>('open', <String, Object>{
        'url': url,
        'autoPlay': autoPlay,
        'hardwareDecode': _status.hardwareDecode,
        'bufferMb': _engineConfig.bufferMb,
        'startPositionMs': initialPos.inMilliseconds,
        'hdrToneMapping': _engineConfig.hdrToneMapping == HdrToneMapping.auto
            ? 'auto'
            : 'force',
        if (initialSub != null) 'initialSubUri': initialSub.uri,
        if (initialSub?.title != null) 'initialSubTitle': initialSub!.title!,
        if (initialSub?.language != null)
          'initialSubLanguage': initialSub!.language!,
      });
      if (res is Map<Object?, Object?>) {
        final texId = (res['textureId'] as num?)?.toInt();
        final sv = res['useSurfaceView'] as bool? ?? false;
        if (!_disposed) {
          _useSurfaceView.value = sv;
          if (texId != null) {
            _textureId.value = texId;
          }
        }
      }
      // Keep PlaybackState.opening until native STATE_READY arrives when resuming
      // from a non-zero startPosition, so consecutive engine switches never mistake
      // an unbuffered Media3 instance for ready playback.
      if (!_disposed &&
          _status.state == PlaybackState.opening &&
          initialPos == Duration.zero) {
        _emit(
          _status.copyWith(
            state: autoPlay ? PlaybackState.playing : PlaybackState.paused,
          ),
        );
      }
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
      final res = await _channel.invokeMethod<dynamic>(
        'setHardwareDecode',
        <String, Object>{'enabled': enabled},
      );
      if (res is Map<Object?, Object?> && !_disposed) {
        final texId = (res['textureId'] as num?)?.toInt();
        final sv = res['useSurfaceView'] as bool?;
        if (sv != null) {
          _useSurfaceView.value = sv;
        }
        if (texId != null) {
          _textureId.value = texId;
        }
      }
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
    final disable = trackId == null || trackId == 'no';
    if (disable) {
      _subtitleCue.value = '';
    }
    _emit(
      _status.copyWith(
        activeSubtitleTrackId: disable ? null : trackId,
        clearSubtitleTrack: disable,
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
    final updatedList = appendExternalSubtitleTrack(
      _status.subtitleTracks,
      uri: uri,
      title: title,
      language: language,
    );
    _emit(
      _status.copyWith(
        subtitleTracks: updatedList,
        activeSubtitleTrackId: uri,
        subtitleDelay: Duration.zero,
      ),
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
      await _channel.invokeMethod<bool>('setSubtitleDelay', <String, Object>{
        'delayMs': delay.inMilliseconds,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _emit(_status.copyWith(fitMode: mode));
    try {
      await _channel.invokeMethod<void>('setFitMode', <String, Object>{
        'mode': mode.name,
      });
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final sub = _eventSub;
    _eventSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((_) {}));
    }
    try {
      await _channel.invokeMethod<void>('dispose');
    } on MissingPluginException {
      // Ignored on non-Android hosts.
    } catch (_) {
      // Ignore shutdown races when binding is torn down.
    }
    _textureId.value = null;
    _textureId.dispose();
    _useSurfaceView.dispose();
    _videoSize.dispose();
    _subtitleCue.dispose();
    await _controller.close();
  }
}

/// Renders the native AndroidX Media3 GPU [Texture] along with crisp subtitle cues.
class Media3VideoSurface extends StatelessWidget {
  /// Creates the Media3 video surface.
  const Media3VideoSurface({
    required this.backend,
    this.fitMode = VideoFitMode.contain,
    this.subtitleScale = 1.0,
    this.subtitlePos = 95,
    this.subtitleFont = '',
    super.key,
  });

  /// Media3 backend providing the GPU texture ID, video dimensions, and cues.
  final Media3Backend backend;

  /// Scaling mode applied to the rendered frame.
  final VideoFitMode fitMode;

  /// User subtitle font scale multiplier (`0.7`..`1.6`).
  final double subtitleScale;

  /// User subtitle vertical position percentage (`80`..`100`).
  final int subtitlePos;

  /// Optional preferred subtitle font family.
  final String subtitleFont;

  @override
  Widget build(BuildContext context) {
    final boxFit = boxFitForVideoMode(fitMode);
    final bottomFraction = ((100 - subtitlePos).clamp(0, 25)) / 100.0;

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: backend.useSurfaceViewListenable,
            builder: (context, useSurfaceView, _) {
              if (useSurfaceView &&
                  !kIsWeb &&
                  defaultTargetPlatform == TargetPlatform.android) {
                // Native Android SurfaceView rendered via Hybrid Composition so
                // 10-bit HDR10 / HLG / Dolby Vision passes directly to HWC
                // without 8-bit SDR GPU texture washout.
                return IgnorePointer(
                  child: PlatformViewLink(
                    viewType: 'com.orbis.orbis/media3_surface',
                    surfaceFactory: (context, controller) {
                      return AndroidViewSurface(
                        controller: controller as AndroidViewController,
                        gestureRecognizers:
                            const <Factory<OneSequenceGestureRecognizer>>{},
                        hitTestBehavior:
                            PlatformViewHitTestBehavior.transparent,
                      );
                    },
                    onCreatePlatformView: (params) {
                      return PlatformViewsService.initExpensiveAndroidView(
                          id: params.id,
                          viewType: 'com.orbis.orbis/media3_surface',
                          layoutDirection: TextDirection.ltr,
                          creationParamsCodec: const StandardMessageCodec(),
                          onFocus: () => params.onFocusChanged(true),
                        )
                        ..addOnPlatformViewCreatedListener(
                          params.onPlatformViewCreated,
                        )
                        ..create();
                    },
                  ),
                );
              }
              return ValueListenableBuilder<int?>(
                valueListenable: backend.textureIdListenable,
                builder: (context, textureId, _) {
                  if (textureId == null) {
                    return const Center(
                      child: CircularProgressIndicator(color: Colors.white54),
                    );
                  }
                  return ValueListenableBuilder<Size>(
                    valueListenable: backend.videoSizeListenable,
                    builder: (context, size, _) {
                      final safeWidth = size.width > 0 ? size.width : 1280.0;
                      final safeHeight = size.height > 0 ? size.height : 720.0;
                      return FittedBox(
                        fit: boxFit,
                        clipBehavior: Clip.hardEdge,
                        child: SizedBox(
                          width: safeWidth,
                          height: safeHeight,
                          child: Texture(
                            textureId: textureId,
                            filterQuality: FilterQuality.medium,
                          ),
                        ),
                      );
                    },
                  );
                },
              );
            },
          ),
          ValueListenableBuilder<String>(
            valueListenable: backend.subtitleCueListenable,
            builder: (context, cue, _) {
              if (cue.trim().isEmpty) return const SizedBox.shrink();
              return IgnorePointer(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final bottomPadding =
                        24.0 + constraints.maxHeight * bottomFraction;
                    return Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(24, 0, 24, bottomPadding),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.62),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            cue,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: (18.0 * subtitleScale).clamp(
                                12.0,
                                36.0,
                              ),
                              fontFamily: subtitleFont.trim().isEmpty
                                  ? null
                                  : subtitleFont.trim(),
                              fontWeight: FontWeight.w500,
                              height: 1.35,
                              shadows: const <Shadow>[
                                Shadow(
                                  color: Colors.black,
                                  blurRadius: 4,
                                  offset: Offset(0, 1),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
