import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/form_factor.dart';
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
  gb18030('gb18030', 'GB18030 / GBK (简体)'),

  /// Traditional Chinese legacy encoding (Big5).
  big5('big5', 'Big5 (繁体)'),

  /// Japanese legacy encoding (Shift-JIS).
  shiftJis('shift-jis', 'Shift-JIS (日本語)');

  const SubtitleCodepagePreference(this.mpvValue, this.label);

  /// Exact value passed to `libmpv` `sub-codepage`.
  final String mpvValue;

  /// Human-readable label shown in Settings.
  final String label;
}

/// The bridge to the Rust core.
///
/// Overridden in tests with a pure in-memory fake, which is what keeps
/// `flutter test` free of any native library.
final coreRepositoryProvider = Provider<CoreRepository>(
  (ref) => const RustCoreRepository(),
);

/// OS Keychain credential vault (overridden with [MemorySecretStore] in tests).
final secretStoreProvider = Provider<SecretStore>(
  (ref) => PlatformKeychainSecretStore(),
);

/// Forces a specific shell regardless of the real window size.
///
/// `null` (the default) means "derive it from the platform and viewport".
final formFactorOverrideProvider = Provider<AppFormFactor?>((ref) => null);

/// Active theme mode (System / Light / Dark).
class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ThemeMode.system;

  /// Updates the active theme mode.
  void select(ThemeMode mode) {
    state = mode;
  }
}

/// Global theme mode provider consumed by [OrbisApp].
final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// Active UI language (English / Simplified Chinese).
class AppLanguageNotifier extends Notifier<AppLanguage> {
  @override
  AppLanguage build() => AppLanguage.en;

  /// Updates the active UI display language.
  void select(AppLanguage language) {
    state = language;
  }
}

/// Global UI language provider.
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
  PlayerEnginePreference build() => PlayerEnginePreference.auto;

  /// Updates the active playback engine preference.
  void select(PlayerEnginePreference preference) {
    state = preference;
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
  SubtitleCodepagePreference build() => SubtitleCodepagePreference.auto;

  /// Updates the active subtitle encoding fallback.
  void select(SubtitleCodepagePreference preference) {
    state = preference;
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
  String build() => 'Noto Sans CJK SC';

  /// Updates the subtitle fallback font family (`''` = system default).
  void select(String fontFamily) {
    state = fontFamily;
  }
}

/// Active subtitle fallback font family.
final subtitleFontProvider = NotifierProvider<SubtitleFontNotifier, String>(
  SubtitleFontNotifier.new,
);

/// Creates the media player backend according to [playerEnginePreferenceProvider].
///
/// Overridden in tests so no `libmpv` handle is ever opened headlessly.
final playerBackendFactoryProvider = Provider<PlayerBackendFactory>((ref) {
  final pref = ref.watch(playerEnginePreferenceProvider);
  final codepage = ref.watch(subtitleCodepageProvider);
  final font = ref.watch(subtitleFontProvider);
  return switch (pref) {
    PlayerEnginePreference.media3 => createMedia3Backend,
    PlayerEnginePreference.auto ||
    PlayerEnginePreference.mediaKit => () => MediaKitBackend(
      subtitleCodepage: codepage.mpvValue,
      subtitleFont: font,
    ),
  };
});
