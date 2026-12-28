import 'package:flutter/widgets.dart';
import 'package:orbis/l10n/app_localizations.dart';

export 'package:orbis/core/player/audio_fallback_coordinator.dart';
export 'package:orbis/core/player/player_engine_config.dart';

/// Maps Orbis's [VideoFitMode] to Flutter's [BoxFit] (shared across backends).
BoxFit boxFitForVideoMode(VideoFitMode mode) => switch (mode) {
  VideoFitMode.contain => BoxFit.contain,
  VideoFitMode.cover => BoxFit.cover,
  VideoFitMode.fill => BoxFit.fill,
};

/// Appends an external subtitle track if its [uri] is not already present.
List<MediaTrackInfo> appendExternalSubtitleTrack(
  List<MediaTrackInfo> current, {
  required String uri,
  String? title,
  String? language,
}) {
  if (current.any((t) => t.id == uri)) {
    return current;
  }
  final trimmedTitle = title?.trim();
  return <MediaTrackInfo>[
    ...current,
    MediaTrackInfo(
      id: uri,
      title: (trimmedTitle != null && trimmedTitle.isNotEmpty)
          ? trimmedTitle
          : null,
      language: language,
      isExternal: true,
      uri: uri,
    ),
  ];
}

/// Playback state exposed to the UI.
enum PlaybackState { idle, opening, playing, paused, completed, error }

/// High-level classification of a fatal playback error used to prioritize
/// either "Open in External Player" or "Retry" in the error overlay.
enum PlaybackErrorCategory {
  /// Unsupported container, codec, decoder init failure, or DRM mismatch.
  formatUnsupported,

  /// Transient network, HTTP status, timeout, or upstream I/O failure.
  networkOrIo,

  /// Unclassified or generic playback error.
  unknown,
}

/// Structured non-fatal playback anomaly codes emitted during active playback.
enum PlaybackWarningCode {
  /// Container has video tracks, but none are supported by the built-in decoder (black screen with audio).
  videoUnsupported,

  /// Container has audio tracks, but none are supported by the built-in decoder (silent video).
  audioUnsupported,

  /// Player is actively advancing READY video playback without rendering a first frame.
  videoNoFirstFrame,

  /// Engine recovered by switching away from an unsupported track (informational).
  decoderFallback,

  /// Other non-fatal engine warning.
  generic,
}

/// Structured non-fatal playback warning surfaced as a non-blocking banner.
@immutable
class PlaybackWarning {
  /// Creates a structured playback warning.
  const PlaybackWarning({
    required this.code,
    this.message = '',
    this.codec,
    this.fallbackTrack,
    this.suggestMedia3 = false,
    this.suggestExternal = true,
  });

  /// Machine-readable anomaly code.
  final PlaybackWarningCode code;

  /// Diagnostic or fallback description.
  final String message;

  /// Optional cleaned or raw codec identifier (e.g. `WMV3`, `Dolby Vision`).
  final String? codec;

  /// Target fallback track metadata when [code] is [PlaybackWarningCode.decoderFallback].
  final MediaTrackInfo? fallbackTrack;

  /// True when switching to Media3 on Android offers native decoding for [codec].
  final bool suggestMedia3;

  /// True when offering a one-click external player handoff makes sense.
  final bool suggestExternal;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackWarning &&
          other.code == code &&
          other.message == message &&
          other.codec == codec &&
          other.fallbackTrack == fallbackTrack &&
          other.suggestMedia3 == suggestMedia3 &&
          other.suggestExternal == suggestExternal;

  @override
  int get hashCode => Object.hash(
    code,
    message,
    codec,
    fallbackTrack,
    suggestMedia3,
    suggestExternal,
  );
}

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

  /// Concise localized display label for track picker sheets and HUD.
  String localizedDisplayLabel(AppLocalizations l10n) {
    final parts = <String>[
      if (title != null && title!.trim().isNotEmpty)
        title!.trim()
      else if (isExternal)
        l10n.externalSubtitle,
      if (language != null && language!.trim().isNotEmpty)
        language!.trim().toUpperCase(),
      if (codec != null && codec!.trim().isNotEmpty)
        codec!.trim().toUpperCase(),
    ];
    if (parts.isEmpty) {
      return l10n.trackLabel(id);
    }
    return parts.join(' · ');
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MediaTrackInfo &&
          other.id == id &&
          other.title == title &&
          other.language == language &&
          other.codec == codec &&
          other.isExternal == isExternal &&
          other.uri == uri;

  @override
  int get hashCode => Object.hash(id, title, language, codec, isExternal, uri);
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
    this.errorCategory = PlaybackErrorCategory.unknown,
    this.warningMessage,
    this.warning,
    this.hardwareDecode = true,
    this.rate = 1.0,
    this.volume = 100.0,
    this.audioTracks = const <MediaTrackInfo>[],
    this.activeAudioTrackId,
    this.subtitleTracks = const <MediaTrackInfo>[],
    this.activeSubtitleTrackId,
    this.subtitleDelay = Duration.zero,
    this.supportsSubtitleDelay = true,
    this.fitMode = VideoFitMode.contain,
  });

  /// Current state.
  final PlaybackState state;

  /// Current position.
  final Duration position;

  /// Total duration (`Duration.zero` until known).
  final Duration duration;

  /// Last fatal playback error, if any.
  final String? errorMessage;

  /// Classification of [errorMessage] (format/codec vs network/IO).
  final PlaybackErrorCategory errorCategory;

  /// Non-fatal engine warning (e.g. auto-switched away from unsupported TrueHD audio).
  final String? warningMessage;

  /// Structured non-fatal playback anomaly surfaced in the player overlay.
  final PlaybackWarning? warning;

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

  /// Whether the active backend honors dynamic runtime subtitle timing offsets.
  final bool supportsSubtitleDelay;

  /// Current viewport scaling mode.
  final VideoFitMode fitMode;

  /// Copy with overrides.
  PlaybackStatus copyWith({
    PlaybackState? state,
    Duration? position,
    Duration? duration,
    String? errorMessage,
    PlaybackErrorCategory? errorCategory,
    bool clearError = false,
    String? warningMessage,
    PlaybackWarning? warning,
    bool clearWarning = false,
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
    bool? supportsSubtitleDelay,
    VideoFitMode? fitMode,
  }) {
    return PlaybackStatus(
      state: state ?? this.state,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      errorCategory: clearError
          ? PlaybackErrorCategory.unknown
          : (errorCategory ?? this.errorCategory),
      warningMessage: clearWarning
          ? null
          : (warningMessage ?? this.warningMessage),
      warning: clearWarning ? null : (warning ?? this.warning),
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
      supportsSubtitleDelay:
          supportsSubtitleDelay ?? this.supportsSubtitleDelay,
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
abstract interface class PlayerBackend {
  /// Opens a URL (usually the loopback proxy URL) and starts playing it,
  /// optionally seeking natively to [startPosition] from the very first frame.
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  });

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

/// Classifies raw `libmpv` error stream messages into fatal stream errors vs
/// non-fatal decoder/subtitle warnings (such as missing TrueHD audio decoder)
/// and selects compatible fallback audio tracks automatically.
abstract final class PlayerErrorClassifier {
  static final RegExp _codecPattern = RegExp(
    r"decoder for codec '([^']+)'",
    caseSensitive: false,
  );

  /// Extracts the failing codec name (e.g. `truehd`) if present.
  static String? extractFailedCodec(String message) {
    final match = _codecPattern.firstMatch(message);
    return match?.group(1)?.trim().toLowerCase();
  }

  /// Classifies a fatal playback error from either Android Media3 or `libmpv`.
  static PlaybackErrorCategory classifyError(
    String? errorMessage, {
    String? errorCode,
    bool? suggestExternal,
  }) {
    if (suggestExternal == true) {
      return PlaybackErrorCategory.formatUnsupported;
    }
    final code = (errorCode ?? '').trim().toUpperCase();
    if (code.isNotEmpty) {
      if (code.contains('PARSING_') ||
          code.contains('DECODER_') ||
          code.contains('DECODING_') ||
          code.contains('AUDIO_TRACK_') ||
          code.contains('DRM_')) {
        return PlaybackErrorCategory.formatUnsupported;
      }
      if (code.contains('_IO_') ||
          code.contains('NETWORK') ||
          code.contains('HTTP') ||
          code.contains('TIMEOUT')) {
        return PlaybackErrorCategory.networkOrIo;
      }
    }
    final lower = (errorMessage ?? '').toLowerCase();
    if (lower.isEmpty) {
      return PlaybackErrorCategory.unknown;
    }
    if (lower.contains('error_code_parsing_') ||
        lower.contains('error_code_decoder_') ||
        lower.contains('error_code_decoding_') ||
        lower.contains('error_code_audio_track_') ||
        lower.contains('error_code_drm_') ||
        lower.contains('unrecognizedinputformatexception') ||
        lower.contains('failed to recognize file format') ||
        lower.contains('unsupported format') ||
        lower.contains('unsupported codec') ||
        lower.contains('format_unsupported') ||
        lower.contains('exceeds_capabilities') ||
        lower.contains('could not open codec') ||
        lower.contains('no video or audio streams') ||
        lower.contains('decoder init failed') ||
        (lower.contains('mediacodec') && lower.contains('failed'))) {
      return PlaybackErrorCategory.formatUnsupported;
    }
    if (lower.contains('error_code_io_') ||
        lower.contains('socketexception') ||
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('connection refused') ||
        lower.contains('connection reset') ||
        lower.contains('network') ||
        lower.contains('http 4') ||
        lower.contains('http 5') ||
        lower.contains('status code 4') ||
        lower.contains('status code 5') ||
        (lower.contains('failed to open') && lower.contains('http'))) {
      return PlaybackErrorCategory.networkOrIo;
    }
    return PlaybackErrorCategory.unknown;
  }

  /// Normalizes a raw MIME type or RFC 6381 codec string into a short label
  /// suitable for user-facing anomaly banners.
  static String? formatCodecDisplayName(String? rawCodec) {
    final trimmed = (rawCodec ?? '').trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower.contains('dolby-vision') ||
        lower.startsWith('dvhe') ||
        lower.startsWith('dvh1') ||
        lower.startsWith('dav1')) {
      return 'Dolby Vision';
    }
    if (lower.contains('hevc') ||
        lower.startsWith('hvc1') ||
        lower.startsWith('hev1')) {
      return 'HEVC';
    }
    if (lower.contains('avc') || lower.startsWith('avc1')) {
      return 'H.264';
    }
    if (lower.contains('av01') || lower.endsWith('/av01')) {
      return 'AV1';
    }
    if (lower.contains('wmv') ||
        lower.contains('vc1') ||
        lower.contains('vc-1')) {
      return 'WMV / VC-1';
    }
    if (lower.contains('rv40') ||
        lower.contains('rv30') ||
        lower.contains('realvideo') ||
        lower.contains('vnd.rn-realvideo')) {
      return 'RealVideo';
    }
    if (lower.contains('truehd') ||
        lower.contains('true-hd') ||
        lower.contains('mlp')) {
      return 'TrueHD';
    }
    if (lower.contains('dts')) {
      return 'DTS';
    }
    if (lower.contains('eac3') || lower.contains('ec-3')) {
      return 'E-AC-3';
    }
    if (lower.contains('ac3') || lower.contains('ac-3')) {
      return 'AC-3';
    }
    final slash = trimmed.indexOf('/');
    final stripped = slash >= 0 && slash < trimmed.length - 1
        ? trimmed.substring(slash + 1)
        : trimmed;
    final cleaned = stripped
        .replaceFirst(RegExp(r'^(x-|vnd\.)', caseSensitive: false), '')
        .trim();
    if (cleaned.isEmpty) return trimmed.toUpperCase();
    return cleaned.length <= 20
        ? cleaned.toUpperCase()
        : '${cleaned.substring(0, 20).toUpperCase()}…';
  }

  /// Returns `true` when [message] is a non-fatal warning that should NOT
  /// replace the active video surface with a fatal error screen.
  static bool isNonFatalWarning(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('failed to initialize a decoder for codec') ||
        lower.contains('could not open codec') ||
        lower.contains('audio decoder') ||
        lower.contains('sub-add') ||
        lower.contains('subtitle') ||
        (lower.contains('cannot load') && lower.contains('sub'))) {
      return true;
    }
    return false;
  }

  static const Set<String> _kUnspecificCodecs = <String>{
    '',
    'unknown',
    'none',
    'auto',
    'und',
    'raw',
    'audio',
    'video',
    'audio/unknown',
    'application/octet-stream',
  };

  static const List<String> _kSceneReleaseTokens = <String>[
    '2160p',
    '1080p',
    '720p',
    '4k',
    'uhd',
    'bluray',
    'blu-ray',
    'bdrip',
    'web-dl',
    'webdl',
    'remux',
    'x265',
    'x264',
    'h265',
    'h264',
    'hevc',
    '10bit',
    'hdr',
    'hdr10',
    'dovi',
    'atmos',
  ];

  /// Returns `true` when [rawCodec] names a concrete codec rather than an
  /// absent or generic placeholder (`unknown`, `none`, `und`, `raw`, etc.).
  static bool hasAuthoritativeCodec(String? rawCodec) {
    final trimmed = (rawCodec ?? '').trim().toLowerCase();
    return !_kUnspecificCodecs.contains(trimmed);
  }

  /// Normalizes `libmpv` FFmpeg names, RFC 6381 strings, and Android Media3
  /// MIME types into canonical lowercase codec-family tokens so `true-hd` and
  /// `mlp` align with `truehd`, and `eac3` stays strictly distinct from `ac3`.
  static String normalizeCodecFamily(String? rawCodec) {
    var token = (rawCodec ?? '').trim().toLowerCase();
    if (token.isEmpty) return '';
    if (token.startsWith('audio/')) {
      token = token.substring('audio/'.length);
    } else if (token.startsWith('video/')) {
      token = token.substring('video/'.length);
    }
    if (token.startsWith('vnd.')) {
      token = token.substring('vnd.'.length);
    } else if (token.startsWith('x-')) {
      token = token.substring('x-'.length);
    }
    final buf = StringBuffer();
    for (var i = 0; i < token.length; i++) {
      final c = token.codeUnitAt(i);
      final isAlnum = (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x7A);
      if (isAlnum) buf.writeCharCode(c);
    }
    final compact = buf.toString();
    if (compact.isEmpty) return '';
    if (compact.contains('truehd') ||
        compact == 'mlp' ||
        compact == 'mlpa' ||
        compact.endsWith('mlp')) {
      return 'truehd';
    }
    if (compact.startsWith('eac3') ||
        compact.startsWith('ec3') ||
        compact.contains('eac3')) {
      return 'eac3';
    }
    if (compact == 'ac3' || compact.startsWith('ac3')) {
      return 'ac3';
    }
    if (compact == 'dts' || compact.startsWith('dts') || compact == 'dca') {
      return 'dts';
    }
    if (compact == 'aac' ||
        compact.startsWith('mp4a') ||
        compact.startsWith('aac')) {
      return 'aac';
    }
    if (compact.contains('flac')) return 'flac';
    if (compact.contains('opus')) return 'opus';
    if (compact == 'mp3' || compact == 'mpeg' || compact == 'mp3float') {
      return 'mp3';
    }
    return compact;
  }

  /// Returns `true` when [track] looks like a release-group filename pasted
  /// into MKV track metadata, is duplicated verbatim across multiple sibling
  /// tracks, or contradicts [track]'s own authoritative [MediaTrackInfo.codec].
  static bool isPollutedTrackTitle(
    MediaTrackInfo track, {
    List<MediaTrackInfo>? siblingTracks,
  }) {
    final trimmed = (track.title ?? '').trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();

    if (trimmed.length >= 28 &&
        siblingTracks != null &&
        siblingTracks.length >= 2) {
      var dupCount = 0;
      for (final sibling in siblingTracks) {
        if ((sibling.title ?? '').trim().toLowerCase() == lower) {
          dupCount++;
          if (dupCount >= 2) return true;
        }
      }
    }

    if (trimmed.length >= 36) {
      var dotCount = 0;
      var spaceCount = 0;
      for (var i = 0; i < trimmed.length; i++) {
        final c = trimmed.codeUnitAt(i);
        if (c == 0x2E) dotCount++;
        if (c == 0x20) spaceCount++;
      }
      if (dotCount >= 4 && spaceCount == 0) return true;
      var sceneHits = 0;
      for (final token in _kSceneReleaseTokens) {
        if (lower.contains(token)) {
          sceneHits++;
          if (sceneHits >= 2) return true;
        }
      }
    }

    if (hasAuthoritativeCodec(track.codec)) {
      final fam = normalizeCodecFamily(track.codec);
      if (fam != 'truehd' &&
          (lower.contains('truehd') || lower.contains('true-hd'))) {
        return true;
      }
      if (fam != 'dts' &&
          (lower.contains('dts-hd') ||
              lower.contains('dts.hd') ||
              _containsStandaloneWord(lower, 'dts'))) {
        return true;
      }
    }
    return false;
  }

  static bool _containsStandaloneWord(String lower, String word) {
    var start = 0;
    while (true) {
      final idx = lower.indexOf(word, start);
      if (idx < 0) return false;
      final beforeOk = idx == 0 || !_isAsciiAlphaNum(lower.codeUnitAt(idx - 1));
      final afterIdx = idx + word.length;
      final afterOk =
          afterIdx >= lower.length ||
          !_isAsciiAlphaNum(lower.codeUnitAt(afterIdx));
      if (beforeOk && afterOk) return true;
      start = idx + 1;
    }
  }

  static bool _isAsciiAlphaNum(int c) =>
      (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x7A);

  /// Returns `true` when [track] matches any normalized codec family in
  /// [blockedFamilies], strictly trusting authoritative [MediaTrackInfo.codec]
  /// and falling back to title heuristics ONLY when codec metadata is missing.
  static bool trackMatchesAnyCodecFamily(
    MediaTrackInfo track,
    Set<String> blockedFamilies,
  ) {
    if (blockedFamilies.isEmpty) return false;
    if (hasAuthoritativeCodec(track.codec)) {
      return blockedFamilies.contains(normalizeCodecFamily(track.codec));
    }
    if (blockedFamilies.contains('truehd') && isTrueHdTrack(track)) {
      return true;
    }
    final title = (track.title ?? '').toLowerCase();
    if (title.isEmpty) return false;
    for (final fam in blockedFamilies) {
      if (fam == 'eac3') {
        if (title.contains('eac3') ||
            title.contains('e-ac-3') ||
            title.contains('ec-3') ||
            title.contains('dd+') ||
            title.contains('ddp')) {
          return true;
        }
      } else if (fam == 'ac3') {
        final withoutEac3 = title
            .replaceAll('eac3', '')
            .replaceAll('e-ac-3', '');
        if (withoutEac3.contains('ac3') || withoutEac3.contains('ac-3')) {
          return true;
        }
      } else if (fam == 'dts') {
        if (_containsStandaloneWord(title, 'dts') ||
            title.contains('dts-hd') ||
            title.contains('dts.hd')) {
          return true;
        }
      } else if (_containsStandaloneWord(title, fam)) {
        return true;
      }
    }
    return false;
  }

  /// Returns true when a track's authoritative codec (or title, ONLY when codec
  /// is absent/unspecific) indicates TrueHD / MLP lossless audio.
  static bool isTrueHdTrack(MediaTrackInfo track, {String? activeCodecName}) {
    if (hasAuthoritativeCodec(activeCodecName)) {
      return normalizeCodecFamily(activeCodecName) == 'truehd';
    }
    if (hasAuthoritativeCodec(track.codec)) {
      return normalizeCodecFamily(track.codec) == 'truehd';
    }
    final title = (track.title ?? '').toLowerCase();
    if (title.contains('truehd') || title.contains('true-hd')) return true;
    if (title.contains('atmos') &&
        !title.contains('ddp') &&
        !title.contains('dd+') &&
        !title.contains('eac3') &&
        !title.contains('e-ac-3')) {
      return true;
    }
    return false;
  }

  /// Returns `true` when [track] looks like a commentary, audio-description,
  /// isolated score, or other secondary track rather than the main feature audio.
  static bool isCommentaryOrSecondaryTrack(MediaTrackInfo track) {
    final title = (track.title ?? '').toLowerCase();
    if (title.isEmpty) return false;
    const secondaryKeywords = <String>[
      'commentary',
      'comment',
      'director',
      'cast',
      'crew',
      'audio description',
      'descriptive',
      'visually impaired',
      'narration',
      'isolated score',
      'music only',
      'sdh',
      '评论',
      '解说',
      '导评',
      '花絮',
      '旁白',
      '口述',
    ];
    for (final keyword in secondaryKeywords) {
      if (title.contains(keyword)) return true;
    }
    return false;
  }

  /// Picks the best compatible fallback audio track when [failedCodec] fails.
  static MediaTrackInfo? pickFallbackAudioTrack(
    List<MediaTrackInfo> tracks,
    String failedCodec, {
    String? preferredLanguage,
    String? excludeTrackId,
    Set<String>? excludeTrackIds,
    Set<String>? blockedCodecs,
  }) {
    final blockedFamilies = <String>{
      normalizeCodecFamily(failedCodec),
      if (blockedCodecs != null)
        for (final codec in blockedCodecs) normalizeCodecFamily(codec),
    }..removeWhere((c) => c.isEmpty);
    final excludedIds = <String>{?excludeTrackId, ...?excludeTrackIds};
    final prefLang = (preferredLanguage ?? '').trim().toLowerCase();
    final indexedCandidates = <(int, MediaTrackInfo)>[];
    for (var i = 0; i < tracks.length; i++) {
      final t = tracks[i];
      if (excludedIds.contains(t.id)) continue;
      if (trackMatchesAnyCodecFamily(t, blockedFamilies)) continue;
      indexedCandidates.add((i, t));
    }
    if (indexedCandidates.isEmpty) return null;

    int score(MediaTrackInfo t) {
      final fam = normalizeCodecFamily(t.codec);
      final polluted = isPollutedTrackTitle(t, siblingTracks: tracks);
      final title = polluted ? '' : (t.title ?? '').toLowerCase();
      var base = switch (fam) {
        'eac3' => 100,
        'ac3' => 95,
        'aac' => 90,
        'opus' => 85,
        'flac' => 80,
        'dts' => 70,
        'mp3' => 60,
        _ => 50,
      };
      final lang = (t.language ?? '').trim().toLowerCase();
      if (prefLang.isNotEmpty && lang == prefLang) {
        base += 50;
      }
      if (title.contains('7.1') ||
          title.contains('5.1') ||
          title.contains('surround')) {
        base += 25;
      }
      if (!polluted && isCommentaryOrSecondaryTrack(t)) {
        base -= 300;
      }
      return base;
    }

    indexedCandidates.sort((a, b) {
      final diff = score(b.$2).compareTo(score(a.$2));
      return diff != 0 ? diff : a.$1.compareTo(b.$1);
    });
    return indexedCandidates.first.$2;
  }
}
