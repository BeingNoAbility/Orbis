import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// Shared method/event names, payload keys, and error/warning discriminants
/// matching Android `Media3ChannelContract` in `Media3PlaybackStateMachine.kt`.
abstract final class Media3ChannelContract {
  static const String methodChannel = 'com.orbis.orbis/media3_player';
  static const String eventChannel = 'com.orbis.orbis/media3_events';
  static const String surfaceViewType = 'com.orbis.orbis/media3_surface';

  static const String methodOpen = 'open';
  static const String methodPlay = 'play';
  static const String methodPause = 'pause';
  static const String methodSeek = 'seek';
  static const String methodSetRate = 'setRate';
  static const String methodSetVolume = 'setVolume';
  static const String methodSetFitMode = 'setFitMode';
  static const String methodSetHardwareDecode = 'setHardwareDecode';
  static const String methodSetAudioTrack = 'setAudioTrack';
  static const String methodSetSubtitleTrack = 'setSubtitleTrack';
  static const String methodLoadExternalSubtitle = 'loadExternalSubtitle';
  static const String methodSetSubtitleDelay = 'setSubtitleDelay';
  static const String methodDispose = 'dispose';

  static const String eventPosition = 'position';
  static const String eventVideoSize = 'videoSize';
  static const String eventState = 'state';
  static const String eventTracks = 'tracks';
  static const String eventSubtitleCue = 'subtitleCue';
  static const String eventWarning = 'warning';
  static const String eventClearWarning = 'clearWarning';
  static const String eventError = 'error';

  static const String stateIdle = 'idle';
  static const String stateOpening = 'opening';
  static const String statePlaying = 'playing';
  static const String statePaused = 'paused';
  static const String stateCompleted = 'completed';

  static const String warningVideoUnsupported = 'video_unsupported';
  static const String warningAudioUnsupported = 'audio_unsupported';
  static const String warningVideoNoFirstFrame = 'video_no_first_frame';
  static const String warningDecoderFallback = 'decoder_fallback';

  static const String errorCategoryFormatUnsupported = 'format_unsupported';
  static const String errorCategoryNetworkOrIo = 'network_or_io';
  static const String errorCategoryUnknown = 'unknown';
}

/// Typed representation of every event emitted over `com.orbis.orbis/media3_events`.
@immutable
sealed class Media3NativeEvent {
  const Media3NativeEvent();

  /// Decodes a raw platform channel payload into a strongly-typed event, or
  /// returns `null` if the payload is malformed or unrecognized.
  static Media3NativeEvent? tryParse(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final type = raw['type'] as String?;
    return switch (type) {
      Media3ChannelContract.eventPosition => Media3PositionEvent(
        positionMs: ((raw['positionMs'] as num?)?.toInt() ?? 0).clamp(
          0,
          1 << 62,
        ),
        durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
        bufferedMs: ((raw['bufferedMs'] as num?)?.toInt() ?? 0).clamp(
          0,
          1 << 62,
        ),
      ),
      Media3ChannelContract.eventVideoSize => Media3VideoSizeEvent(
        width: (raw['width'] as num?)?.toDouble() ?? 0,
        height: (raw['height'] as num?)?.toDouble() ?? 0,
      ),
      Media3ChannelContract.eventState => _parseStateEvent(raw),
      Media3ChannelContract.eventTracks => Media3TracksEvent(
        audioTracks: _parseTracks(raw['audioTracks']),
        subtitleTracks: _parseTracks(raw['subtitleTracks']),
        activeAudioTrackId: raw['activeAudioTrackId'] as String?,
        activeSubtitleTrackId: raw['activeSubtitleTrackId'] as String?,
      ),
      Media3ChannelContract.eventSubtitleCue => Media3SubtitleCueEvent(
        text: (raw['text'] as String?) ?? '',
      ),
      Media3ChannelContract.eventWarning => _parseWarningEvent(raw),
      Media3ChannelContract.eventClearWarning => Media3ClearWarningEvent(
        code: raw['code'] as String?,
      ),
      Media3ChannelContract.eventError => _parseErrorEvent(raw),
      _ => null,
    };
  }

  static Media3StateEvent? _parseStateEvent(Map<Object?, Object?> raw) {
    final stateName = raw['state'] as String?;
    final nextState = switch (stateName) {
      Media3ChannelContract.stateOpening => PlaybackState.opening,
      Media3ChannelContract.statePlaying => PlaybackState.playing,
      Media3ChannelContract.statePaused => PlaybackState.paused,
      Media3ChannelContract.stateCompleted => PlaybackState.completed,
      Media3ChannelContract.stateIdle => PlaybackState.idle,
      _ => null,
    };
    if (nextState == null) return null;
    return Media3StateEvent(state: nextState);
  }

  static Media3WarningEvent _parseWarningEvent(Map<Object?, Object?> raw) {
    final rawCode = (raw['code'] as String?) ?? '';
    final code = switch (rawCode) {
      Media3ChannelContract.warningVideoUnsupported =>
        PlaybackWarningCode.videoUnsupported,
      Media3ChannelContract.warningAudioUnsupported =>
        PlaybackWarningCode.audioUnsupported,
      Media3ChannelContract.warningVideoNoFirstFrame =>
        PlaybackWarningCode.videoNoFirstFrame,
      Media3ChannelContract.warningDecoderFallback =>
        PlaybackWarningCode.decoderFallback,
      _ => PlaybackWarningCode.generic,
    };
    return Media3WarningEvent(
      code: code,
      codec: PlayerErrorClassifier.formatCodecDisplayName(
        raw['codec'] as String?,
      ),
      message: (raw['message'] as String?) ?? '',
    );
  }

  static Media3ErrorEvent _parseErrorEvent(Map<Object?, Object?> raw) {
    final rawCategory = raw['errorCategory'] as String?;
    final category = switch (rawCategory) {
      Media3ChannelContract.errorCategoryFormatUnsupported =>
        PlaybackErrorCategory.formatUnsupported,
      Media3ChannelContract.errorCategoryNetworkOrIo =>
        PlaybackErrorCategory.networkOrIo,
      Media3ChannelContract.errorCategoryUnknown =>
        PlaybackErrorCategory.unknown,
      _ => null,
    };
    return Media3ErrorEvent(
      errorCode: raw['errorCode'] as String?,
      errorCategory: category,
      suggestExternal: raw['suggestExternal'] as bool?,
      message: (raw['message'] as String?) ?? 'Media3 playback error',
    );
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
}

/// Playback position, duration, and buffered progress tick.
final class Media3PositionEvent extends Media3NativeEvent {
  /// Creates a position event.
  const Media3PositionEvent({
    required this.positionMs,
    required this.durationMs,
    required this.bufferedMs,
  });

  final int positionMs;
  final int durationMs;
  final int bufferedMs;
}

/// Native decoded video frame dimensions.
final class Media3VideoSizeEvent extends Media3NativeEvent {
  /// Creates a video size event.
  const Media3VideoSizeEvent({required this.width, required this.height});

  final double width;
  final double height;
}

/// Native ExoPlayer lifecycle state transition.
final class Media3StateEvent extends Media3NativeEvent {
  /// Creates a state event.
  const Media3StateEvent({required this.state});

  final PlaybackState state;
}

/// Audio/subtitle track inventory and currently selected track IDs.
final class Media3TracksEvent extends Media3NativeEvent {
  /// Creates a tracks event.
  const Media3TracksEvent({
    required this.audioTracks,
    required this.subtitleTracks,
    this.activeAudioTrackId,
    this.activeSubtitleTrackId,
  });

  final List<MediaTrackInfo> audioTracks;
  final List<MediaTrackInfo> subtitleTracks;
  final String? activeAudioTrackId;
  final String? activeSubtitleTrackId;
}

/// Rendered text subtitle cue event.
final class Media3SubtitleCueEvent extends Media3NativeEvent {
  /// Creates a subtitle cue event.
  const Media3SubtitleCueEvent({required this.text});

  final String text;
}

/// Non-fatal playback anomaly warning event.
final class Media3WarningEvent extends Media3NativeEvent {
  /// Creates a warning event.
  const Media3WarningEvent({
    required this.code,
    required this.message,
    this.codec,
  });

  final PlaybackWarningCode code;
  final String? codec;
  final String message;
}

/// Clears a previously emitted non-fatal warning.
final class Media3ClearWarningEvent extends Media3NativeEvent {
  /// Creates a clear-warning event.
  const Media3ClearWarningEvent({this.code});

  final String? code;
}

/// Fatal Media3 playback error with typed code, category, and external-open hint.
final class Media3ErrorEvent extends Media3NativeEvent {
  /// Creates an error event.
  const Media3ErrorEvent({
    required this.message,
    this.errorCode,
    this.errorCategory,
    this.suggestExternal,
  });

  final String? errorCode;
  final PlaybackErrorCategory? errorCategory;
  final bool? suggestExternal;
  final String message;
}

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
      Media3ChannelContract.methodChannel,
    ),
    EventChannel eventChannel = const EventChannel(
      Media3ChannelContract.eventChannel,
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

  StreamSubscription<Object?>? _eventSub;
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
              errorMessage: error is PlatformException
                  ? (error.message ?? error.code)
                  : '$error',
            ),
          );
        },
      );
    } on MissingPluginException {
      return;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Media3Backend event subscription unavailable: $error');
      }
    }
  }

  /// Processes a single event payload emitted by `Media3PlayerController.kt`.
  @visibleForTesting
  void handleNativeEvent(Object? raw) {
    if (_disposed) return;
    final event = Media3NativeEvent.tryParse(raw);
    if (event == null) return;
    switch (event) {
      case Media3PositionEvent():
        _emit(
          _status.copyWith(
            position: Duration(milliseconds: event.positionMs),
            duration: event.durationMs > 0
                ? Duration(milliseconds: event.durationMs)
                : _status.duration,
          ),
        );
      case Media3VideoSizeEvent():
        if (event.width > 0 && event.height > 0) {
          _videoSize.value = Size(event.width, event.height);
        }
      case Media3StateEvent():
        // ExoPlayer emits STATE_IDLE immediately after a fatal PlaybackException;
        // never let a trailing idle transition erase an active error screen.
        if (event.state == PlaybackState.idle &&
            _status.state == PlaybackState.error) {
          return;
        }
        _emit(_status.copyWith(state: event.state, clearError: true));
      case Media3TracksEvent():
        _emit(
          _status.copyWith(
            audioTracks: event.audioTracks,
            subtitleTracks: event.subtitleTracks,
            activeAudioTrackId: event.activeAudioTrackId,
            clearAudioTrack: event.activeAudioTrackId == null,
            activeSubtitleTrackId: event.activeSubtitleTrackId,
            clearSubtitleTrack: event.activeSubtitleTrackId == null,
          ),
        );
      case Media3SubtitleCueEvent():
        _subtitleCue.value = event.text;
      case Media3WarningEvent():
        _emit(
          _status.copyWith(
            warningMessage: event.message,
            warning: PlaybackWarning(
              code: event.code,
              codec: event.codec,
              message: event.message,
              suggestExternal:
                  event.code != PlaybackWarningCode.decoderFallback,
            ),
          ),
        );
      case Media3ClearWarningEvent():
        _handleClearWarning(event.code);
      case Media3ErrorEvent():
        final category = switch (event.errorCategory) {
          PlaybackErrorCategory.formatUnsupported =>
            PlaybackErrorCategory.formatUnsupported,
          PlaybackErrorCategory.networkOrIo =>
            PlaybackErrorCategory.networkOrIo,
          _ => PlayerErrorClassifier.classifyError(
            event.message,
            errorCode: event.errorCode,
            suggestExternal: event.suggestExternal,
          ),
        };
        _emit(
          _status.copyWith(
            state: PlaybackState.error,
            errorMessage: event.message,
            errorCategory: category,
          ),
        );
    }
  }

  void _handleClearWarning(String? rawCode) {
    final current = _status.warning;
    if (current == null) return;
    final matches =
        rawCode == null ||
        (rawCode == Media3ChannelContract.warningVideoUnsupported &&
            current.code == PlaybackWarningCode.videoUnsupported) ||
        (rawCode == Media3ChannelContract.warningAudioUnsupported &&
            current.code == PlaybackWarningCode.audioUnsupported) ||
        (rawCode == Media3ChannelContract.warningVideoNoFirstFrame &&
            current.code == PlaybackWarningCode.videoNoFirstFrame);
    if (matches) {
      _emit(_status.copyWith(clearWarning: true));
    }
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
      final res = await _channel.invokeMapMethod<String, Object?>(
        Media3ChannelContract.methodOpen,
        <String, Object>{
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
        },
      );
      if (res != null && !_disposed) {
        final texId = (res['textureId'] as num?)?.toInt();
        final sv = res['useSurfaceView'] as bool? ?? false;
        _useSurfaceView.value = sv;
        if (texId != null) {
          _textureId.value = texId;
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
      await _channel.invokeMethod<void>(Media3ChannelContract.methodPlay);
    } on MissingPluginException {
      return;
    }
    _emit(_status.copyWith(state: PlaybackState.playing));
  }

  @override
  Future<void> pause() async {
    try {
      await _channel.invokeMethod<void>(Media3ChannelContract.methodPause);
    } on MissingPluginException {
      return;
    }
    _emit(_status.copyWith(state: PlaybackState.paused));
  }

  @override
  Future<void> seek(Duration position) async {
    try {
      await _channel.invokeMethod<void>(
        Media3ChannelContract.methodSeek,
        <String, Object>{'positionMs': position.inMilliseconds},
      );
    } on MissingPluginException {
      return;
    }
    _emit(_status.copyWith(position: position));
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    _emit(_status.copyWith(hardwareDecode: enabled));
    try {
      final res = await _channel.invokeMapMethod<String, Object?>(
        Media3ChannelContract.methodSetHardwareDecode,
        <String, Object>{'enabled': enabled},
      );
      if (res != null && !_disposed) {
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
      return;
    }
  }

  @override
  Future<void> setRate(double rate) async {
    final clamped = rate.clamp(0.25, 4.0);
    _emit(_status.copyWith(rate: clamped));
    try {
      await _channel.invokeMethod<void>(
        Media3ChannelContract.methodSetRate,
        <String, Object>{'rate': clamped},
      );
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 100.0);
    _emit(_status.copyWith(volume: clamped));
    try {
      await _channel.invokeMethod<void>(
        Media3ChannelContract.methodSetVolume,
        <String, Object>{'volume': clamped / 100.0},
      );
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setAudioTrack(String trackId) async {
    _emit(_status.copyWith(activeAudioTrackId: trackId));
    try {
      await _channel.invokeMethod<void>(
        Media3ChannelContract.methodSetAudioTrack,
        <String, Object>{'trackId': trackId},
      );
    } on MissingPluginException {
      return;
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
      await _channel.invokeMethod<void>(
        Media3ChannelContract.methodSetSubtitleTrack,
        <String, Object?>{'trackId': trackId},
      );
    } on MissingPluginException {
      return;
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
        Media3ChannelContract.methodLoadExternalSubtitle,
        <String, Object?>{'uri': uri, 'title': title, 'language': language},
      );
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    _emit(_status.copyWith(subtitleDelay: delay));
    try {
      await _channel.invokeMethod<bool>(
        Media3ChannelContract.methodSetSubtitleDelay,
        <String, Object>{'delayMs': delay.inMilliseconds},
      );
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _emit(_status.copyWith(fitMode: mode));
    try {
      await _channel.invokeMethod<void>(
        Media3ChannelContract.methodSetFitMode,
        <String, Object>{'mode': mode.name},
      );
    } on MissingPluginException {
      return;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_eventSub != null) {
      unawaited(
        _eventSub!.cancel().catchError((Object error) {
          if (kDebugMode) {
            debugPrint('Media3Backend cancel eventSub: $error');
          }
        }),
      );
      _eventSub = null;
    }
    try {
      await _channel.invokeMethod<void>(Media3ChannelContract.methodDispose);
    } on MissingPluginException catch (error) {
      if (kDebugMode) {
        debugPrint('Media3Backend dispose skipped on non-Android host: $error');
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Media3Backend dispose channel error: $error');
      }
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
                return _buildNativeSurfaceView();
              }
              return _buildGpuTextureSurface(boxFit);
            },
          ),
          _buildSubtitleOverlay(bottomFraction),
        ],
      ),
    );
  }

  Widget _buildNativeSurfaceView() {
    // Native Android SurfaceView rendered via Hybrid Composition so 10-bit
    // HDR10 / HLG / Dolby Vision passes directly to HWC without 8-bit SDR washout.
    return IgnorePointer(
      child: PlatformViewLink(
        viewType: Media3ChannelContract.surfaceViewType,
        surfaceFactory: (context, controller) {
          return AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          );
        },
        onCreatePlatformView: (params) {
          return PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: Media3ChannelContract.surfaceViewType,
              layoutDirection: TextDirection.ltr,
              creationParamsCodec: const StandardMessageCodec(),
              onFocus: () => params.onFocusChanged(true),
            )
            ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
            ..create();
        },
      ),
    );
  }

  Widget _buildGpuTextureSurface(BoxFit boxFit) {
    return ValueListenableBuilder<int?>(
      valueListenable: backend.textureIdListenable,
      builder: (context, textureId, _) {
        if (textureId == null) {
          return const Center(
            child: CircularProgressIndicator(color: CinemaPalette.textMuted),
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
  }

  Widget _buildSubtitleOverlay(double bottomFraction) {
    return ValueListenableBuilder<String>(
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
                        fontSize: (18.0 * subtitleScale).clamp(12.0, 36.0),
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
    );
  }
}
