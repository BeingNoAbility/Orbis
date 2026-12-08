import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_kit_backend.dart';
import 'package:orbis/features/preview/player_backend.dart';

/// Subtitle text encoding fallback used by `libmpv` to prevent CJK mojibake.
enum SubtitleCodepagePreference {
  /// Automatic charset detection (`uchardet`: UTF-8 / GB18030 / Big5 / Shift-JIS).
  auto('uchardet', 'Auto (UTF-8 / GBK / Big5)'),

  /// Force UTF-8.
  utf8('utf-8', 'UTF-8'),

  /// Simplified Chinese legacy encoding (GBK / GB18030).
  gb18030('gb18030', 'GB18030 / GBK'),

  /// Traditional Chinese legacy encoding (Big5).
  big5('big5', 'Big5'),

  /// Japanese legacy encoding (Shift-JIS).
  shiftJis('shift-jis', 'Shift-JIS');

  const SubtitleCodepagePreference(this.mpvValue, this.label);

  /// Exact value passed to `libmpv` `sub-codepage`.
  final String mpvValue;

  /// Human-readable label shown in Settings.
  final String label;
}

/// Monotonic counter bumped whenever playback progress is saved to SQLite,
/// allowing TV Home's Continue Watching shelf to refresh immediately upon exit.
class PlaybackProgressRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  /// Increments the revision counter.
  void bump() => state += 1;
}

/// Global playback progress change signal.
final playbackProgressRevisionProvider =
    NotifierProvider<PlaybackProgressRevisionNotifier, int>(
      PlaybackProgressRevisionNotifier.new,
    );

/// The bridge to the Rust core.
final coreRepositoryProvider = Provider<CoreRepository>(
  (ref) => const RustCoreRepository(),
);

/// OS Keychain credential vault (overridden with [MemorySecretStore] in tests).
final secretStoreProvider = Provider<SecretStore>(
  (ref) => PlatformKeychainSecretStore(),
);

/// Forces a specific shell regardless of the real window size.
final formFactorOverrideProvider = Provider<AppFormFactor?>((ref) => null);

/// Native Android TV / Leanback detection resolved once at startup.
final nativeAndroidTvProvider = Provider<bool>((ref) => false);

/// Persisted theme mode proxy (delegates to [appSettingsProvider]).
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() =>
      ref.watch(appSettingsProvider.select((s) => s.themeMode));

  /// Updates the active theme mode and persists to disk.
  void select(ThemeMode mode) {
    ref.read(appSettingsProvider.notifier).setThemeMode(mode);
  }
}

/// Global theme mode provider consumed by [OrbisApp].
final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// Resolved UI language proxy (delegates to [appSettingsProvider], auto-follows OS locale).
class AppLanguageNotifier extends Notifier<AppLanguage> {
  @override
  AppLanguage build() =>
      ref.watch(appSettingsProvider.select((s) => s.resolveLanguage()));

  /// Forces Simplified Chinese or English and persists to disk.
  void select(AppLanguage language) {
    ref
        .read(appSettingsProvider.notifier)
        .setLanguagePreference(
          language == AppLanguage.zh
              ? AppLanguagePreference.zh
              : AppLanguagePreference.en,
        );
  }
}

/// Global resolved UI language provider.
final appLanguageProvider = NotifierProvider<AppLanguageNotifier, AppLanguage>(
  AppLanguageNotifier.new,
);

/// Convenience provider returning the active [AppStrings] bundle.
final appStringsProvider = Provider<AppStrings>(
  (ref) => AppStrings(ref.watch(appLanguageProvider)),
);

/// User-selected media playback engine preference.
class PlayerEnginePreferenceNotifier extends Notifier<PlayerEnginePreference> {
  @override
  PlayerEnginePreference build() =>
      ref.watch(appSettingsProvider.select((s) => s.playerEnginePreference));

  /// Updates the active playback engine preference and persists to disk.
  void select(PlayerEnginePreference preference) {
    ref
        .read(appSettingsProvider.notifier)
        .setPlayerEnginePreference(preference);
  }
}

/// Active player engine preference.
final playerEnginePreferenceProvider =
    NotifierProvider<PlayerEnginePreferenceNotifier, PlayerEnginePreference>(
      PlayerEnginePreferenceNotifier.new,
    );

/// Subtitle charset/encoding fallback preference (prevents CJK garbling on TV/Desktop).
class SubtitleCodepageNotifier extends Notifier<SubtitleCodepagePreference> {
  @override
  SubtitleCodepagePreference build() {
    final name = ref.watch(
      appSettingsProvider.select((s) => s.subtitleCodepageName),
    );
    return SubtitleCodepagePreference.values.firstWhere(
      (p) => p.name == name,
      orElse: () => SubtitleCodepagePreference.auto,
    );
  }

  /// Updates the active subtitle encoding fallback and persists to disk.
  void select(SubtitleCodepagePreference preference) {
    ref
        .read(appSettingsProvider.notifier)
        .setSubtitleCodepageName(preference.name);
  }
}

/// Active subtitle encoding preference.
final subtitleCodepageProvider =
    NotifierProvider<SubtitleCodepageNotifier, SubtitleCodepagePreference>(
      SubtitleCodepageNotifier.new,
    );

/// Preferred CJK fallback font family for `libass` / `libmpv` subtitles (especially Android TV).
class SubtitleFontNotifier extends Notifier<String> {
  @override
  String build() =>
      ref.watch(appSettingsProvider.select((s) => s.subtitleFont));

  /// Updates the subtitle fallback font family (`''` = system default) and persists.
  void select(String fontFamily) {
    ref.read(appSettingsProvider.notifier).setSubtitleFont(fontFamily);
  }
}

/// Active subtitle fallback font family.
final subtitleFontProvider = NotifierProvider<SubtitleFontNotifier, String>(
  SubtitleFontNotifier.new,
);

final RegExp _highBitrateOrHdrHint = RegExp(
  r'(?:^|[\s._\-\[\(])(2160p|4k|uhd|hdr|hdr10|hdr10\+|dovi|dolby[\s._-]?vision|dv|10bit|10-bit|hi10p|remux|hevc|x265|h\.?265|av1|bluray|bdremux)(?:$|[\s._\-\]\)])',
  caseSensitive: false,
);

/// Resolves whether the player should instantiate AndroidX Media3 rather than `libmpv`.
bool shouldUseMedia3Backend({
  required PlayerEnginePreference preference,
  required bool isAndroidTv,
}) =>
    preference == PlayerEnginePreference.media3 ||
    (preference == PlayerEnginePreference.auto && isAndroidTv);

/// Decides whether to select AndroidX Media3 or `libmpv` for a given media file.
///
/// Under [PlayerEnginePreference.auto] on Android TV:
/// - 4K / 2160p / HDR / 10-bit / Remux / HEVC streams always prefer Media3 HW decode
///   to prevent green-screen corruption & OOM on 32-bit TV SoCs.
/// - Standard non-4K / non-HDR anime with a matching external `.ass`/`.ssa` subtitle
///   routes to `libmpv` (`libass`) so styled anime subtitles render accurately.
bool resolveSmartUseMedia3({
  required PlayerEnginePreference preference,
  required bool isAndroidTv,
  String fileName = '',
  bool hasAssSidecar = false,
}) {
  if (preference == PlayerEnginePreference.media3) return true;
  if (preference == PlayerEnginePreference.mediaKit) return false;
  if (!isAndroidTv) return false;
  if (_highBitrateOrHdrHint.hasMatch(fileName)) return true;
  if (hasAssSidecar) return false;
  return true;
}

/// Optional smart engine factory override (`useMedia3 -> PlayerBackend`) for
/// deterministic engine routing & live HUD hot-switch tests.
final smartPlayerBackendFactoryProvider =
    Provider<PlayerBackend Function(bool useMedia3)?>((ref) => null);

/// Internal default factory provider used to detect whether a test overrode
/// [playerBackendFactoryProvider].
final defaultPlayerBackendFactoryProvider = Provider<PlayerBackendFactory>((
  ref,
) {
  final pref = ref.watch(playerEnginePreferenceProvider);
  final isAndroidTv = ref.watch(nativeAndroidTvProvider);
  final codepage = ref.watch(subtitleCodepageProvider);
  final font = ref.watch(subtitleFontProvider);
  final engineConfig = ref.watch(
    appSettingsProvider.select((s) => s.playerEngineConfig),
  );
  if (shouldUseMedia3Backend(preference: pref, isAndroidTv: isAndroidTv)) {
    return () => Media3Backend(engineConfig: engineConfig);
  }
  return () => MediaKitBackend(
    subtitleCodepage: codepage.mpvValue,
    subtitleFont: font,
    engineConfig: engineConfig,
  );
});

/// Creates the media player backend according to [playerEnginePreferenceProvider]
/// and the persisted [PlayerEngineConfig] tunables in [appSettingsProvider].
final playerBackendFactoryProvider = Provider<PlayerBackendFactory>(
  (ref) => ref.watch(defaultPlayerBackendFactoryProvider),
);
