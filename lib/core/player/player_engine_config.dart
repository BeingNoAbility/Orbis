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

/// Hardware decoding strategy passed to `libmpv` (`hwdec`).
enum HwdecMode {
  /// Safe zero-copy hardware decoding with automatic software fallback (`auto-safe`).
  autoSafe('auto-safe'),

  /// Copy-back hardware decoding (`auto-copy`) — maximizes filter & older-GPU compatibility.
  autoCopy('auto-copy'),

  /// Pure software CPU decoding (`no`).
  disabled('no');

  const HwdecMode(this.mpvValue);

  /// Exact value passed to `libmpv` `hwdec`.
  final String mpvValue;
}

/// Cross-platform `vo=libmpv`-safe video rendering quality preset.
enum VideoQualityProfile {
  /// Power-saving / fast scaling for laptops on battery or low-end TV boxes.
  fast,

  /// Balanced default scaling.
  balanced,

  /// High quality: sharp scaling (`ewa_lanczossharp`) + debanding (`deband=yes`).
  high,
}

/// HDR-to-SDR tone-mapping curve for `libmpv`.
enum HdrToneMapping {
  /// Automatic selection (`auto`).
  auto('auto'),

  /// ITU-R BT.2446 Method A (`bt.2446a`) — natural highlights on SDR screens.
  bt2446a('bt.2446a'),

  /// Filmic Hable curve (`hable`).
  hable('hable'),

  /// Classic Reinhard curve (`reinhard`).
  reinhard('reinhard');

  const HdrToneMapping(this.mpvValue);

  /// Exact value passed to `libmpv` `tone-mapping`.
  final String mpvValue;
}

/// Result of parsing & sanitizing user-entered `key=value` custom `mpv` options.
@immutable
class SanitizedMpvOptions {
  /// Creates a sanitized result.
  const SanitizedMpvOptions({required this.applied, required this.blockedKeys});

  /// Safe `key -> value` pairs ready to apply via `NativePlayer.setProperty`.
  final Map<String, String> applied;

  /// Keys rejected because they break embedded Flutter texture rendering.
  final List<String> blockedKeys;
}

/// Cross-platform safe playback engine tuning parameters.
@immutable
class PlayerEngineConfig {
  /// Creates a playback engine configuration.
  const PlayerEngineConfig({
    this.hwdecMode = HwdecMode.autoSafe,
    this.videoQualityProfile = VideoQualityProfile.balanced,
    this.hdrToneMapping = HdrToneMapping.auto,
    this.audioDownmixStereo = false,
    this.audioNightMode = false,
    this.audioPassthrough = false,
    this.bufferMb = 128,
    this.subtitleScale = 1.0,
    this.subtitlePos = 95,
    this.subtitleAssOverride = false,
    this.customMpvOptions = '',
  });

  /// Hardware decoding mode (`auto-safe` / `auto-copy` / `no`).
  final HwdecMode hwdecMode;

  /// Video scaling & debanding preset.
  final VideoQualityProfile videoQualityProfile;

  /// HDR-to-SDR tone-mapping curve.
  final HdrToneMapping hdrToneMapping;

  /// Downmix 5.1/7.1 surround audio to stereo for laptops/headphones.
  final bool audioDownmixStereo;

  /// Dynamic range compression (`acompressor`) for late-night viewing.
  final bool audioNightMode;

  /// Bitstream passthrough (`ac3,eac3,dts,dts-hd,truehd`) for AV receivers/soundbars.
  final bool audioPassthrough;

  /// Demuxer forward buffer size in MiB (`32` / `128` / `256`).
  final int bufferMb;

  /// Subtitle font scale multiplier (`0.7`..`1.6`).
  final double subtitleScale;

  /// Vertical subtitle position percentage (`80`..`100`).
  final int subtitlePos;

  /// Force override embedded ASS/SSA styles with user subtitle font/size.
  final bool subtitleAssOverride;

  /// Optional advanced `key=value` lines applied after safety filtering.
  final String customMpvOptions;

  /// Keys that break `media_kit`'s embedded `vo=libmpv` texture pipeline
  /// (e.g. `vo=gpu-next` renders to an independent window and causes black screens).
  static const Set<String> unsafeMpvKeys = <String>{
    'vo',
    'wid',
    'gpu-context',
    'gpu-api',
    'ao',
    'terminal',
    'osc',
    'osd-bar',
  };

  /// Parses multi-line `key=value` text, blocking unsafe renderer keys.
  static SanitizedMpvOptions sanitizeCustomMpvOptions(String raw) {
    final applied = <String, String>{};
    final blocked = <String>[];
    for (final rawLine in raw.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final eq = line.indexOf('=');
      if (eq <= 0 || eq >= line.length - 1) continue;
      final key = line.substring(0, eq).trim().toLowerCase();
      final value = line.substring(eq + 1).trim();
      if (key.isEmpty || value.isEmpty) continue;
      if (unsafeMpvKeys.contains(key)) {
        if (!blocked.contains(key)) blocked.add(key);
        continue;
      }
      applied[key] = value;
    }
    return SanitizedMpvOptions(
      applied: Map<String, String>.unmodifiable(applied),
      blockedKeys: List<String>.unmodifiable(blocked),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlayerEngineConfig &&
          hwdecMode == other.hwdecMode &&
          videoQualityProfile == other.videoQualityProfile &&
          hdrToneMapping == other.hdrToneMapping &&
          audioDownmixStereo == other.audioDownmixStereo &&
          audioNightMode == other.audioNightMode &&
          audioPassthrough == other.audioPassthrough &&
          bufferMb == other.bufferMb &&
          subtitleScale == other.subtitleScale &&
          subtitlePos == other.subtitlePos &&
          subtitleAssOverride == other.subtitleAssOverride &&
          customMpvOptions == other.customMpvOptions;

  @override
  int get hashCode => Object.hash(
    hwdecMode,
    videoQualityProfile,
    hdrToneMapping,
    audioDownmixStereo,
    audioNightMode,
    audioPassthrough,
    bufferMb,
    subtitleScale,
    subtitlePos,
    subtitleAssOverride,
    customMpvOptions,
  );
}
