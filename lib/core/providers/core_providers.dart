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

/// Creates the media player backend according to [playerEnginePreferenceProvider].
///
/// Overridden in tests so no `libmpv` handle is ever opened headlessly.
final playerBackendFactoryProvider = Provider<PlayerBackendFactory>((ref) {
  final pref = ref.watch(playerEnginePreferenceProvider);
  return switch (pref) {
    PlayerEnginePreference.media3 => createMedia3Backend,
    PlayerEnginePreference.auto ||
    PlayerEnginePreference.mediaKit => createMediaKitBackend,
  };
});
