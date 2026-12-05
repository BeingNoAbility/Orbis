import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// User language choice: follow OS locale, or force Simplified Chinese / English.
enum AppLanguagePreference {
  /// Follow the operating system's locale automatically.
  system,

  /// Simplified Chinese.
  zh,

  /// English.
  en,
}

/// Default customizable keyboard shortcut map.
const Map<String, String> defaultAppShortcuts = <String, String>{
  'playPause': 'Space',
  'fullscreen': 'F',
  'seekBack': 'ArrowLeft',
  'seekForward': 'ArrowRight',
  'volumeUp': 'ArrowUp',
  'volumeDown': 'ArrowDown',
  'newTab': 'Ctrl+T',
  'closeTab': 'Ctrl+W',
  'refresh': 'F5',
  'focusSearch': 'Ctrl+F',
};

/// Immutable persisted user preferences.
@immutable
class AppSettingsState {
  /// Creates a settings snapshot.
  const AppSettingsState({
    this.themeMode = ThemeMode.system,
    this.languagePreference = AppLanguagePreference.system,
    this.uiFontScale = 1.0,
    this.gridInlinePreview = true,
    this.closeToTray = false,
    this.shortcuts = defaultAppShortcuts,
  });

  /// Light / Dark / System theme mode.
  final ThemeMode themeMode;

  /// Language preference (System / Chinese / English).
  final AppLanguagePreference languagePreference;

  /// User-selected UI text scale multiplier (`0.85` to `1.30`).
  final double uiFontScale;

  /// Whether Thumbnail Grid loads live image previews (can be turned off on WAN).
  final bool gridInlinePreview;

  /// Whether clicking close (`×`) on Desktop hides Orbis into the system tray.
  final bool closeToTray;

  /// Customizable keyboard shortcut labels (`actionId -> keySpec`).
  final Map<String, String> shortcuts;

  /// Resolves the effective [AppLanguage] considering OS locale when `system`.
  AppLanguage resolveLanguage({Locale? systemLocale}) {
    return switch (languagePreference) {
      AppLanguagePreference.zh => AppLanguage.zh,
      AppLanguagePreference.en => AppLanguage.en,
      AppLanguagePreference.system => () {
        final loc = systemLocale ?? PlatformDispatcher.instance.locale;
        return loc.languageCode.toLowerCase().startsWith('zh')
            ? AppLanguage.zh
            : AppLanguage.en;
      }(),
    };
  }

  /// Copy with overrides.
  AppSettingsState copyWith({
    ThemeMode? themeMode,
    AppLanguagePreference? languagePreference,
    double? uiFontScale,
    bool? gridInlinePreview,
    bool? closeToTray,
    Map<String, String>? shortcuts,
  }) => AppSettingsState(
    themeMode: themeMode ?? this.themeMode,
    languagePreference: languagePreference ?? this.languagePreference,
    uiFontScale: uiFontScale ?? this.uiFontScale,
    gridInlinePreview: gridInlinePreview ?? this.gridInlinePreview,
    closeToTray: closeToTray ?? this.closeToTray,
    shortcuts: shortcuts ?? this.shortcuts,
  );

  /// Serializes to JSON string.
  String toJsonString() => jsonEncode(<String, Object?>{
    'themeMode': themeMode.name,
    'languagePreference': languagePreference.name,
    'uiFontScale': uiFontScale,
    'gridInlinePreview': gridInlinePreview,
    'closeToTray': closeToTray,
    'shortcuts': shortcuts,
  });

  /// Deserializes from JSON string.
  static AppSettingsState fromJsonString(String raw) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final themeName = map['themeMode'] as String?;
    final theme = ThemeMode.values.firstWhere(
      (m) => m.name == themeName,
      orElse: () => ThemeMode.system,
    );
    final langName = map['languagePreference'] as String?;
    final lang = AppLanguagePreference.values.firstWhere(
      (l) => l.name == langName,
      orElse: () => AppLanguagePreference.system,
    );
    final scale = ((map['uiFontScale'] as num?)?.toDouble() ?? 1.0).clamp(
      0.85,
      1.30,
    );
    final rawShortcuts = map['shortcuts'] as Map<String, dynamic>?;
    final mergedShortcuts = <String, String>{...defaultAppShortcuts};
    if (rawShortcuts != null) {
      for (final entry in rawShortcuts.entries) {
        if (entry.value is String && (entry.value as String).isNotEmpty) {
          mergedShortcuts[entry.key] = entry.value as String;
        }
      }
    }
    return AppSettingsState(
      themeMode: theme,
      languagePreference: lang,
      uiFontScale: scale,
      gridInlinePreview: map['gridInlinePreview'] as bool? ?? true,
      closeToTray: map['closeToTray'] as bool? ?? false,
      shortcuts: Map<String, String>.unmodifiable(mergedShortcuts),
    );
  }
}

/// Persistence abstraction for [AppSettingsState].
abstract interface class SettingsStorage {
  /// Reads persisted settings if present.
  Future<AppSettingsState?> read();

  /// Writes updated settings.
  Future<void> write(AppSettingsState state);
}

/// Atomic JSON settings file under OS app-support directory.
class FileSettingsStorage implements SettingsStorage {
  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'orbis_settings.json'));
  }

  @override
  Future<AppSettingsState?> read() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      return AppSettingsState.fromJsonString(await f.readAsString());
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(AppSettingsState state) async {
    try {
      final f = await _file();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(state.toJsonString(), flush: true);
      await tmp.rename(f.path);
    } catch (_) {
      // Non-fatal in headless tests.
    }
  }
}

/// In-memory settings storage for deterministic widget tests.
class MemorySettingsStorage implements SettingsStorage {
  AppSettingsState? _stored;

  @override
  Future<AppSettingsState?> read() async => _stored;

  @override
  Future<void> write(AppSettingsState state) async {
    _stored = state;
  }
}

/// Active settings persistence backend.
final settingsStorageProvider = Provider<SettingsStorage>(
  (ref) => FileSettingsStorage(),
);

/// Manages persisted user settings (language, theme, font scale, grid preview, tray, shortcuts).
class AppSettingsNotifier extends Notifier<AppSettingsState> {
  @override
  AppSettingsState build() {
    unawaited(_hydrate());
    return const AppSettingsState();
  }

  Future<void> _hydrate() async {
    final loaded = await ref.read(settingsStorageProvider).read();
    if (loaded != null && ref.mounted) {
      state = loaded;
      unawaited(
        WindowControlBridge.setCloseToTray(enabled: loaded.closeToTray),
      );
    }
  }

  void _persist() {
    unawaited(ref.read(settingsStorageProvider).write(state));
  }

  /// Updates theme mode and persists.
  void setThemeMode(ThemeMode mode) {
    state = state.copyWith(themeMode: mode);
    _persist();
  }

  /// Updates language preference (`system` / `zh` / `en`) and persists.
  void setLanguagePreference(AppLanguagePreference pref) {
    state = state.copyWith(languagePreference: pref);
    _persist();
  }

  /// Updates UI font scale (`0.85`..`1.30`) and persists.
  void setUiFontScale(double scale) {
    state = state.copyWith(uiFontScale: scale.clamp(0.85, 1.30));
    _persist();
  }

  /// Enables/disables live image previews in Thumbnail Grid mode.
  void setGridInlinePreview(bool enabled) {
    state = state.copyWith(gridInlinePreview: enabled);
    _persist();
  }

  /// Enables/disables Close-to-System-Tray on Desktop and notifies native runner.
  void setCloseToTray(bool enabled) {
    state = state.copyWith(closeToTray: enabled);
    _persist();
    unawaited(WindowControlBridge.setCloseToTray(enabled: enabled));
  }

  /// Rebinds a single keyboard shortcut and persists.
  void setShortcut(String actionId, String keySpec) {
    final next = Map<String, String>.from(state.shortcuts);
    next[actionId] = keySpec;
    state = state.copyWith(shortcuts: Map<String, String>.unmodifiable(next));
    _persist();
  }

  /// Restores default keyboard shortcuts.
  void resetShortcuts() {
    state = state.copyWith(shortcuts: defaultAppShortcuts);
    _persist();
  }
}

/// Unified persisted app settings provider.
final appSettingsProvider =
    NotifierProvider<AppSettingsNotifier, AppSettingsState>(
      AppSettingsNotifier.new,
    );
