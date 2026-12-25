import 'dart:ui';

/// Native language autonyms displayed in language pickers regardless of the
/// active UI locale.
abstract final class LocaleAutonyms {
  /// English autonym.
  static const String en = 'English';

  /// Simplified Chinese autonym.
  static const String zh = '简体中文';

  /// Returns the native autonym for [locale].
  static String forLocale(Locale locale) => switch (locale.languageCode) {
    'zh' => zh,
    _ => en,
  };
}
