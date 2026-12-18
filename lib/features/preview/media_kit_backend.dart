import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// [PlayerBackend] implemented on top of `media_kit` (`libmpv`).
class MediaKitBackend implements PlayerBackend {
  static bool _mediaKitInitialized = false;

  /// Lazily initializes `media_kit` (`libmpv`) once on first actual playback so
  /// pure file browsing avoids loading native libmpv threads and saves desktop RAM.
  static void ensureInitialized() {
    if (_mediaKitInitialized) return;
    MediaKit.ensureInitialized();
    _mediaKitInitialized = true;
  }

  /// Creates the backend, initializing `media_kit` lazily if needed.
  MediaKitBackend({
    String subtitleCodepage = 'uchardet',
    String subtitleFont = 'Noto Sans CJK SC',
    PlayerEngineConfig engineConfig = const PlayerEngineConfig(),
  }) : _engineConfig = engineConfig {
    ensureInitialized();
    _player = Player(
      configuration: PlayerConfiguration(
        bufferSize: engineConfig.bufferMb * 1024 * 1024,
      ),
    );
    final enableHw = engineConfig.hwdecMode != HwdecMode.disabled;
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: enableHw,
        hwdec: enableHw ? engineConfig.hwdecMode.mpvValue : 'no',
      ),
    );
    _status = PlaybackStatus(hardwareDecode: enableHw);
    _configReady = _configureEngine(
      codepage: subtitleCodepage,
      fontFamily: subtitleFont,
      config: engineConfig,
    );
    unawaited(_configReady);
    _subscriptions.addAll(<StreamSubscription<dynamic>>[
      _player.stream.playing.listen((playing) {
        _emit(
          _status.copyWith(
            state: playing ? PlaybackState.playing : PlaybackState.paused,
          ),
        );
      }),
      _player.stream.position.listen((position) {
        // Double-lock start-position guard: while libmpv is opening with a
        // target startPosition, never let early 00:00 ticks clobber the locked
        // resume anchor. Once duration is known, verify convergence, retry up
        // to twice, and release via a post-duration convergence timer (~2.5s)
        // so neither slow remote opens nor large-GOP files break resume/clock.
        final pendingStart = _pendingStartPosition;
        if (_awaitingStartPosition && pendingStart != null) {
          final timedOut =
              _startPositionReadyAt != null &&
              DateTime.now().difference(_startPositionReadyAt!) >=
                  const Duration(milliseconds: 2500);
          final closeEnough =
              _status.duration > Duration.zero &&
              (position - pendingStart).abs() <= const Duration(seconds: 5);
          if (closeEnough || timedOut) {
            _clearStartPositionGuard();
          } else {
            if (_status.duration > Duration.zero &&
                position < const Duration(seconds: 3) &&
                _startSeekRetries < 2) {
              _startSeekRetries += 1;
              unawaited(_player.seek(pendingStart));
            }
            return;
          }
        }
        final now = DateTime.now();
        final jumped =
            (position.inMilliseconds - _status.position.inMilliseconds).abs() >=
            900;
        if (jumped ||
            now.difference(_lastPositionEmitAt).inMilliseconds >= 250) {
          _lastPositionEmitAt = now;
          _emit(_status.copyWith(position: position));
        }
      }),
      _player.stream.duration.listen((duration) {
        _emit(_status.copyWith(duration: duration));
        final pendingStart = _pendingStartPosition;
        if (_awaitingStartPosition &&
            pendingStart != null &&
            duration > Duration.zero) {
          final clampedStart =
              (duration > const Duration(seconds: 2) &&
                  pendingStart >= duration)
              ? duration - const Duration(seconds: 2)
              : pendingStart;
          if (clampedStart != pendingStart) {
            _pendingStartPosition = clampedStart;
          }
          // Start the 2.5s convergence timeout ONLY once media headers & duration
          // are known, so slow remote network opens (>2.5s) never drop resume.
          if (_startPositionReadyAt == null) {
            _startPositionReadyAt = DateTime.now();
            _startPositionGuardTimer?.cancel();
            _startPositionGuardTimer = Timer(
              const Duration(milliseconds: 2500),
              _clearStartPositionGuard,
            );
          }
          final currentPos = _player.state.position;
          if ((currentPos - clampedStart).abs() <= const Duration(seconds: 5)) {
            _clearStartPositionGuard();
          } else if (_startSeekRetries < 2) {
            _startSeekRetries += 1;
            unawaited(_player.seek(clampedStart));
          }
        }
      }),
      _player.stream.rate.listen((rate) {
        _emit(_status.copyWith(rate: rate));
      }),
      _player.stream.volume.listen((volume) {
        _emit(_status.copyWith(volume: volume));
      }),
      _player.stream.tracks.listen((tracks) {
        final audio = tracks.audio
            .where((t) => t.id != 'auto' && t.id != 'no')
            .map(
              (t) => MediaTrackInfo(
                id: t.id,
                title: t.title,
                language: t.language,
                codec: t.codec,
              ),
            )
            .toList(growable: false);
        final subs = tracks.subtitle
            .where((t) => t.id != 'auto' && t.id != 'no')
            .map(
              (t) => MediaTrackInfo(
                id: t.id,
                title: t.title,
                language: t.language,
                codec: t.codec,
                isExternal: t.uri,
                uri: t.uri ? t.id : null,
              ),
            )
            .toList(growable: false);
        _emit(_status.copyWith(audioTracks: audio, subtitleTracks: subs));
        _tryAudioErrorFallback();
      }),
      _player.stream.track.listen((track) {
        final activeAudio = (track.audio.id == 'no' || track.audio.id == 'auto')
            ? null
            : track.audio.id;
        final activeSub =
            (track.subtitle.id == 'no' || track.subtitle.id == 'auto')
            ? null
            : track.subtitle.id;
        _emit(
          _status.copyWith(
            activeAudioTrackId: activeAudio,
            clearAudioTrack: activeAudio == null,
            activeSubtitleTrackId: activeSub,
            clearSubtitleTrack: activeSub == null,
          ),
        );
        _tryAudioErrorFallback();
      }),
      _player.stream.completed.listen((completed) {
        if (completed) {
          _emit(_status.copyWith(state: PlaybackState.completed));
        }
      }),
      _player.stream.error.listen((message) {
        if (PlayerErrorClassifier.isNonFatalWarning(message)) {
          final failedCodec = PlayerErrorClassifier.extractFailedCodec(message);
          if (failedCodec != null) {
            _pendingFailedAudioCodec = failedCodec;
            if (_tryAudioErrorFallback()) {
              return;
            }
          }
          final cleanedCodec = PlayerErrorClassifier.formatCodecDisplayName(
            failedCodec,
          );
          _emit(
            _status.copyWith(
              warningMessage: message,
              warning: PlaybackWarning(
                code: failedCodec != null
                    ? PlaybackWarningCode.audioUnsupported
                    : PlaybackWarningCode.generic,
                codec: cleanedCodec,
                message: message,
                suggestExternal: true,
              ),
            ),
          );
          return;
        }
        _emit(
          _status.copyWith(
            state: PlaybackState.error,
            errorMessage: message,
            errorCategory: PlayerErrorClassifier.classifyError(message),
          ),
        );
      }),
    ]);
  }

  late final Player _player;
  late final VideoController _controller;
  late final Future<void> _configReady;
  PlayerEngineConfig _engineConfig;
  DateTime _lastPositionEmitAt = DateTime.fromMillisecondsSinceEpoch(0);
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];
  final StreamController<PlaybackStatus> _controllerStream =
      StreamController<PlaybackStatus>.broadcast();

  PlaybackStatus _status = const PlaybackStatus();
  String? _pendingFailedAudioCodec;
  String? _lastAutoSwitchedFromId;
  Duration? _pendingStartPosition;
  bool _awaitingStartPosition = false;
  int _startSeekRetries = 0;
  DateTime? _startPositionReadyAt;
  Timer? _startPositionGuardTimer;

  void _clearStartPositionGuard() {
    _startPositionGuardTimer?.cancel();
    _startPositionGuardTimer = null;
    _awaitingStartPosition = false;
    _pendingStartPosition = null;
    _startPositionReadyAt = null;
  }

  /// The controller the `Video` widget renders.
  VideoController get videoController => _controller;

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controllerStream.stream;

  /// Only switches audio track reactively when libmpv actually reports a
  /// missing codec decoder error (e.g. stripped Android libmpv lacking truehd).
  /// Platforms whose libavcodec supports TrueHD/MLP play natively with zero fallback.
  bool _tryAudioErrorFallback() {
    if (_engineConfig.audioPassthrough) return false;
    final failedCodec = _pendingFailedAudioCodec;
    if (failedCodec == null) return false;
    final tracks = _status.audioTracks;
    if (tracks.isEmpty) return false;
    final active =
        tracks.where((t) => t.id == _status.activeAudioTrackId).firstOrNull ??
        tracks.first;
    if (_lastAutoSwitchedFromId == active.id) return false;

    final fallback = PlayerErrorClassifier.pickFallbackAudioTrack(
      tracks,
      failedCodec,
      preferredLanguage: active.language,
      excludeTrackId: active.id,
    );
    if (fallback == null || fallback.id == active.id) return false;

    _lastAutoSwitchedFromId = active.id;
    _pendingFailedAudioCodec = null;
    unawaited(setAudioTrack(fallback.id));
    final codecName =
        PlayerErrorClassifier.formatCodecDisplayName(failedCodec) ??
        failedCodec;
    _emit(
      _status.copyWith(
        warningMessage: codecName,
        warning: PlaybackWarning(
          code: PlaybackWarningCode.decoderFallback,
          codec: codecName,
          fallbackTrack: fallback,
          suggestMedia3: Platform.isAndroid,
          suggestExternal: false,
        ),
      ),
    );
    return true;
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    _pendingFailedAudioCodec = null;
    _lastAutoSwitchedFromId = null;
    _clearStartPositionGuard();
    final effectiveStart =
        (startPosition != null && startPosition > Duration.zero)
        ? startPosition
        : null;
    _pendingStartPosition = effectiveStart;
    _awaitingStartPosition = effectiveStart != null;
    _startSeekRetries = 0;
    _emit(
      _status.copyWith(
        state: PlaybackState.opening,
        position: effectiveStart ?? Duration.zero,
        duration: Duration.zero,
        subtitleDelay: Duration.zero,
        audioTracks: const <MediaTrackInfo>[],
        subtitleTracks: const <MediaTrackInfo>[],
        clearAudioTrack: true,
        clearError: true,
        clearWarning: true,
        clearSubtitleTrack: true,
      ),
    );
    try {
      await _configReady;
      final platform = _player.platform;
      if (platform is NativePlayer) {
        try {
          await platform.setProperty('sub-delay', '0');
        } catch (_) {}
      }
      await _player.open(Media(url, start: effectiveStart), play: autoPlay);
      // Do NOT prematurely synthesize PlaybackState.playing here: libmpv opens
      // asynchronously, and emitting a fake playing state before demuxer headers
      // arrive causes premature seek drops during engine hot-switches.
      if (!autoPlay && _status.state == PlaybackState.opening) {
        _emit(_status.copyWith(state: PlaybackState.paused, clearError: true));
      }
    } catch (error) {
      _clearStartPositionGuard();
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
    _clearStartPositionGuard();
    await _player.seek(position);
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    final savedPos = _status.position;
    _emit(_status.copyWith(hardwareDecode: enabled));
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        final target = enabled
            ? (_engineConfig.hwdecMode == HwdecMode.disabled
                  ? HwdecMode.autoSafe.mpvValue
                  : _engineConfig.hwdecMode.mpvValue)
            : 'no';
        await platform.setProperty('hwdec', target);
        if (savedPos > const Duration(seconds: 3)) {
          await Future<void>.delayed(const Duration(milliseconds: 220));
          if (!_controllerStream.isClosed &&
              _player.state.position < const Duration(seconds: 2)) {
            await _player.seek(savedPos);
          }
        }
      } catch (error) {
        _emit(_status.copyWith(errorMessage: error.toString()));
      }
    }
  }

  @override
  Future<void> setRate(double rate) async {
    final clamped = rate.clamp(0.25, 4.0);
    _emit(_status.copyWith(rate: clamped));
    await _player.setRate(clamped);
  }

  @override
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 100.0);
    _emit(_status.copyWith(volume: clamped));
    await _player.setVolume(clamped);
  }

  @override
  Future<void> setAudioTrack(String trackId) async {
    final match = _player.state.tracks.audio.where((t) => t.id == trackId);
    final track = match.isNotEmpty
        ? match.first
        : AudioTrack(trackId, null, null);
    await _player.setAudioTrack(track);
    _emit(_status.copyWith(activeAudioTrackId: trackId));
  }

  @override
  Future<void> setSubtitleTrack(String? trackId) async {
    if (trackId == null || trackId == 'no') {
      await _player.setSubtitleTrack(SubtitleTrack.no());
      _emit(_status.copyWith(clearSubtitleTrack: true));
      return;
    }
    final match = _player.state.tracks.subtitle.where((t) => t.id == trackId);
    final track = match.isNotEmpty
        ? match.first
        : SubtitleTrack(trackId, null, null);
    await _player.setSubtitleTrack(track);
    _emit(_status.copyWith(activeSubtitleTrackId: trackId));
  }

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {
    final track = SubtitleTrack.uri(uri, title: title, language: language);
    await _player.setSubtitleTrack(track);
    final updatedList = appendExternalSubtitleTrack(
      _status.subtitleTracks,
      uri: uri,
      title: title,
      language: language,
    );
    _emit(
      _status.copyWith(subtitleTracks: updatedList, activeSubtitleTrackId: uri),
    );
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    _emit(_status.copyWith(subtitleDelay: delay));
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        final seconds = (delay.inMilliseconds / 1000.0).toStringAsFixed(2);
        await platform.setProperty('sub-delay', seconds);
      } catch (_) {
        // Non-fatal on unsupported platforms.
      }
    }
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _emit(_status.copyWith(fitMode: mode));
  }

  @override
  Future<void> dispose() async {
    _clearStartPositionGuard();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await _controllerStream.close();
    // Explicitly detach video/MediaCodec decode before `Player.dispose()` so
    // Android TV single-instance OMX hardware decoders (e.g. MS.HEVC.Decoder)
    // are released cleanly before Media3 opens and before media_kit's deferred
    // `mpv_terminate_destroy` runs 5s later (preventing UI-thread ANR).
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        await platform
            .setProperty('pause', 'yes')
            .timeout(const Duration(milliseconds: 500));
        await platform
            .setProperty('vid', 'no')
            .timeout(const Duration(milliseconds: 500));
        await platform
            .setProperty('hwdec', 'no')
            .timeout(const Duration(milliseconds: 500));
      } catch (_) {
        // Best-effort teardown guard.
      }
    }
    try {
      await _player.stop().timeout(const Duration(seconds: 2));
    } catch (_) {
      // Best-effort stop before destroy.
    }
    await _player.dispose();
  }

  /// Applies cross-platform `vo=libmpv`-safe engine tunables and CJK subtitle
  /// anti-garble configuration without touching the Flutter texture renderer.
  Future<void> _configureEngine({
    required String codepage,
    required String fontFamily,
    required PlayerEngineConfig config,
  }) async {
    _engineConfig = config;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;

    Future<void> safeSet(String key, String value) async {
      try {
        await platform.setProperty(key, value);
      } catch (_) {
        // Ignore unsupported property on specific platform builds.
      }
    }

    // 1. Hardware decode mode (`auto-safe` / `auto-copy` / `no`).
    // On Android `vo=gpu`, `auto-safe` resolves to `mediacodec-copy` CPU readback.
    // On 32-bit Android TVs (e.g. MStar/MediaTek `armeabi-v7a`), `OMX.MS.HEVC.Decoder`
    // rejects 10-bit HEVC in `mediacodec-copy` byte-buffer mode (`Error Code: 0 0 2 0`),
    // producing a green/corrupted frame and spinning `MS_OMX_OutputBu` at 92% CPU until
    // UI-thread ANR on engine teardown. Exclude `hevc` from `hwdec-codecs` on 32-bit
    // Android under `autoSafe` so H.264/VP9 stay hardware-accelerated while 10-bit HEVC
    // decodes cleanly via multi-threaded FFmpeg software decode with zero green screen
    // and instant engine-switch teardown.
    await safeSet('hwdec', config.hwdecMode.mpvValue);
    if (Platform.isAndroid) {
      await safeSet('framedrop', 'vo');
      if (config.hwdecMode == HwdecMode.autoSafe &&
          Abi.current() == Abi.androidArm) {
        await safeSet('hwdec-codecs', 'h264,mpeg4,mpeg2video,vp8,vp9');
        await safeSet('vd-lavc-threads', '4');
        await safeSet('vd-lavc-skiploopfilter', 'nonref');
      }
    }

    // 2. Scaling & debanding preset (100% compatible with `vo=libmpv`).
    switch (config.videoQualityProfile) {
      case VideoQualityProfile.fast:
        await safeSet('scale', 'bilinear');
        await safeSet('dscale', 'bilinear');
        await safeSet('cscale', 'bilinear');
        await safeSet('deband', 'no');
      case VideoQualityProfile.balanced:
        await safeSet('scale', 'spline36');
        await safeSet('dscale', 'mitchell');
        await safeSet('cscale', 'bilinear');
        await safeSet('deband', 'no');
      case VideoQualityProfile.high:
        await safeSet('scale', 'ewa_lanczossharp');
        await safeSet('dscale', 'mitchell');
        await safeSet('cscale', 'spline36');
        await safeSet('deband', 'yes');
    }

    // 3. HDR-to-SDR tone mapping.
    await safeSet('tone-mapping', config.hdrToneMapping.mpvValue);

    // 4. Audio resilience, enhancements & passthrough.
    // Ensure unsupported audio codecs (e.g. TrueHD on LGPL builds) never abort video playback.
    await safeSet('audio-fallback-to-null', 'yes');
    if (config.audioPassthrough) {
      await safeSet('audio-spdif', 'ac3,eac3,dts,dts-hd,truehd');
    } else {
      await safeSet('audio-spdif', '');
      await safeSet(
        'audio-channels',
        config.audioDownmixStereo ? 'stereo' : 'auto-safe',
      );
      await safeSet(
        'af',
        config.audioNightMode
            ? 'lavfi=[acompressor=threshold=-20dB:ratio=4:attack=20:release=250:makeup=2]'
            : '',
      );
    }

    // 5. Demuxer cache budget.
    final forwardBytes = config.bufferMb * 1024 * 1024;
    final backBytes = (config.bufferMb ~/ 4).clamp(8, 64) * 1024 * 1024;
    await safeSet('demuxer-max-bytes', '$forwardBytes');
    await safeSet('demuxer-max-back-bytes', '$backBytes');

    // 6. Subtitle anti-garble + visual tuning.
    await safeSet('sub-codepage', codepage);
    await safeSet('embeddedfonts', 'yes');
    await safeSet('sub-scale', config.subtitleScale.toStringAsFixed(2));
    await safeSet('sub-pos', '${config.subtitlePos}');
    await safeSet(
      'sub-ass-override',
      config.subtitleAssOverride ? 'force' : 'no',
    );
    if (fontFamily.trim().isNotEmpty) {
      await safeSet('sub-font', fontFamily.trim());
    }
    try {
      final supportDir = await getApplicationSupportDirectory();
      final fontsDir = Directory(p.join(supportDir.path, 'fonts'));
      if (!await fontsDir.exists()) {
        await fontsDir.create(recursive: true);
      }
      await safeSet('sub-fonts-dir', fontsDir.path);
    } catch (_) {
      // Non-fatal in headless test environments.
    }

    // 7. Sanitized advanced custom `mpv` options (blocks `vo=gpu-next` etc.).
    final custom = PlayerEngineConfig.sanitizeCustomMpvOptions(
      config.customMpvOptions,
    );
    for (final entry in custom.applied.entries) {
      await safeSet(entry.key, entry.value);
    }
  }

  void _emit(PlaybackStatus status) {
    _status = status;
    if (!_controllerStream.isClosed) {
      _controllerStream.add(status);
    }
  }
}

/// Convenience wrapper that renders the real `libmpv` video surface of a [MediaKitBackend].
class MediaKitVideoSurface extends StatelessWidget {
  /// Creates the surface.
  const MediaKitVideoSurface({
    required this.backend,
    this.fitMode = VideoFitMode.contain,
    super.key,
  });

  /// Backend whose texture is rendered.
  final MediaKitBackend backend;

  /// Scaling mode applied to the rendered frame.
  final VideoFitMode fitMode;

  @override
  Widget build(BuildContext context) {
    return Video(
      controller: backend.videoController,
      controls: NoVideoControls,
      fit: boxFitForVideoMode(fitMode),
    );
  }
}
