import 'dart:io';

import 'package:flutter/foundation.dart';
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
import 'package:package_info_plus/package_info_plus.dart';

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

  /// Human-readable fallback label.
  final String label;

  /// Localized label shown in Settings.
  String localizedLabel(AppStrings strings) =>
      this == auto ? strings.l10n.subtitleCodepageAuto : label;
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

/// True when running on an Android host (overridable in headless widget tests).
final isAndroidHostProvider = Provider<bool>(
  (ref) => !kIsWeb && Platform.isAndroid,
);

/// Fallback semantic version (without leading `v`) used when host package
/// metadata is unavailable (e.g. headless widget tests without platform channels).
const String kAppFallbackVersion = '3.1.0';

/// Formats a raw semantic version string as a display label (e.g. `v3.1.0`).
String formatAppVersionLabel(String? rawVersion) {
  var trimmed = (rawVersion ?? '').trim();
  if (trimmed.startsWith('v') || trimmed.startsWith('V')) {
    trimmed = trimmed.substring(1).trim();
  }
  if (trimmed.isEmpty) return 'v$kAppFallbackVersion';
  return 'v$trimmed';
}

/// Platform metadata reader behind [appVersionProvider] (overridable in tests
/// without mutating [PackageInfo]'s global static cache).
final packageVersionReaderProvider = Provider<Future<String?> Function()>(
  (ref) =>
      () async => (await PackageInfo.fromPlatform()).version,
);

/// Reads the host application's display version (`vX.Y.Z`) from
/// `package_info_plus`, falling back cleanly to `v$kAppFallbackVersion`
/// when platform metadata is unavailable.
final appVersionProvider = FutureProvider<String>((ref) async {
  final reader = ref.watch(packageVersionReaderProvider);
  try {
    return formatAppVersionLabel(await reader());
  } catch (_) {
    return 'v$kAppFallbackVersion';
  }
});

/// Synchronous display version label (`vX.Y.Z`) backed by [appVersionProvider],
/// immediately returning `v$kAppFallbackVersion` while loading or in tests.
final appVersionLabelProvider = Provider<String>((ref) {
  return ref.watch(appVersionProvider).asData?.value ?? 'v$kAppFallbackVersion';
});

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

/// Resolves whether the player should instantiate AndroidX Media3 rather than `libmpv`.
///
/// On Android (TV, Phone, and Tablet), Orbis unifies onto the single complete
/// **Media3 + NextLib** engine (4K HDR10 HWC + TrueHD 7.1 Atmos + native `libass`
/// styled `.ass` subtitles + real-time subtitle delay). Desktop/iOS use `libmpv`.
bool shouldUseMedia3Backend({
  required PlayerEnginePreference preference,
  required bool isAndroidTv,
  bool? isAndroid,
}) {
  final android = isAndroid ?? (!kIsWeb && Platform.isAndroid);
  if (android || isAndroidTv) return true;
  return preference == PlayerEnginePreference.media3;
}

/// Decides whether to select AndroidX Media3 or `libmpv` for a given media file.
///
/// - On Android (TV / Phone / Tablet): always returns `true` — Media3 + NextLib
///   natively handles 4K HDR10 HWC, lossless TrueHD/DTS, and `libass 0.17.5`
///   styled `.ass`/`.ssa` subtitles (including MKV embedded fonts), eliminating
///   dual-engine switching and Android `libmpv.so` ABI bloat.
/// - On Desktop / iOS: returns `false` (`MediaKitBackend` / `libmpv`), unless
///   explicitly forced via [PlayerEnginePreference.media3] in tests.
bool resolveSmartUseMedia3({
  required PlayerEnginePreference preference,
  required bool isAndroidTv,
  bool? isAndroid,
  String fileName = '',
  bool hasAssSidecar = false,
}) {
  final android = isAndroid ?? (!kIsWeb && Platform.isAndroid);
  if (android || isAndroidTv) return true;
  return preference == PlayerEnginePreference.media3;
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
