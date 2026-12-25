import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Resolves the generated [AppLocalizations] bundle for any supported [locale],
/// falling back cleanly to English for unsupported locales.
AppLocalizations l10nForLocale(Locale locale) {
  for (final supported in AppLocalizations.supportedLocales) {
    if (supported.languageCode == locale.languageCode) {
      return lookupAppLocalizations(supported);
    }
  }
  return lookupAppLocalizations(const Locale('en'));
}

/// Active resolved UI [Locale] derived from [appSettingsProvider].
final appLocaleProvider = Provider<Locale>(
  (ref) => ref.watch(appSettingsProvider.select((s) => s.resolveLocale())),
);

/// Active [AppLocalizations] bundle synchronized with [appLocaleProvider].
final appLocalizationsProvider = Provider<AppLocalizations>(
  (ref) => l10nForLocale(ref.watch(appLocaleProvider)),
);

/// Convenience accessor for [AppLocalizations] directly on [BuildContext].
extension OrbisL10nContextX on BuildContext {
  /// Returns the nearest localized string bundle in the widget tree, falling
  /// back via [l10nForLocale] when mounted without delegates (e.g. minimal
  /// widget tests).
  AppLocalizations get l10n =>
      Localizations.of<AppLocalizations>(this, AppLocalizations) ??
      l10nForLocale(Localizations.maybeLocaleOf(this) ?? const Locale('en'));
}

/// Convenience accessors for [AppLocalizations] on Riverpod [WidgetRef].
extension OrbisL10nWidgetRefX on WidgetRef {
  /// Watches the active [AppLocalizations] bundle (for `build` methods).
  AppLocalizations get l10n => watch(appLocalizationsProvider);

  /// Reads the active [AppLocalizations] bundle once (for callbacks/actions).
  AppLocalizations get readL10n => read(appLocalizationsProvider);
}

/// Convenience accessor for [AppLocalizations] on Riverpod [Ref].
extension OrbisL10nRefX on Ref {
  /// Reads the active [AppLocalizations] bundle once.
  AppLocalizations get l10n => read(appLocalizationsProvider);
}
