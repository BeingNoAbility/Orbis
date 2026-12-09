import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/features/preview/player_backend.dart';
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

/// Where the Mobile Files tab opens on cold launch.
enum StartupLocationMode {
  /// Always open on the unified Files Home overview (Local Storage + Sites).
  home,

  /// Resume the most recently browsed storage and directory.
  lastVisited,

  /// Always open a user-chosen storage (Local or a specific Site) and path.
  specific,
}

/// Action bound to a vertical swipe gesture on the left or right half of the player.
enum PlayerVerticalSwipeAction {
  /// Adjust per-window screen brightness.
  brightness,

  /// Adjust hardware/player audio volume.
  volume,

  /// Disable vertical swipe on this side.
  off,
}

/// Default customizable keyboard shortcut map (Player + File Manager).
const Map<String, String> defaultAppShortcuts = <String, String>{
  // Player
  'playPause': 'Space',
  'fullscreen': 'F',
  'seekBack': 'ArrowLeft',
  'seekForward': 'ArrowRight',
  'volumeUp': 'ArrowUp',
  'volumeDown': 'ArrowDown',
  'mute': 'M',
  'prevEpisode': 'P',
  'nextEpisode': 'N',
  'speedDown': '[',
  'speedUp': ']',
  'speedReset': '\\',
  'cycleSubtitle': 'S',
  'cycleFitMode': 'A',
  // File Manager
  'newTab': 'Ctrl+T',
  'closeTab': 'Ctrl+W',
  'refresh': 'F5',
  'focusSearch': 'Ctrl+F',
  'goUp': 'Backspace',
  'newFolder': 'Ctrl+Shift+N',
  'copy': 'Ctrl+C',
  'cut': 'Ctrl+X',
  'paste': 'Ctrl+V',
  'rename': 'F2',
  'delete': 'Delete',
  'selectAll': 'Ctrl+A',
  'toggleViewMode': 'Ctrl+Shift+V',
  'toggleSplitView': 'Ctrl+\\',
  'toggleTransfers': 'Ctrl+J',
  'toggleInspector': 'Ctrl+I',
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
    this.hwdecMode = HwdecMode.autoSafe,
    this.videoQualityProfile = VideoQualityProfile.balanced,
    this.hdrToneMapping = HdrToneMapping.auto,
    this.audioDownmixStereo = false,
    this.audioNightMode = false,
    this.audioPassthrough = false,
    this.playerBufferMb = 128,
    this.subtitleScale = 1.0,
    this.subtitlePos = 95,
    this.subtitleAssOverride = false,
    this.customMpvOptions = '',
    this.playerEnginePreference = PlayerEnginePreference.auto,
    this.subtitleCodepageName = 'auto',
    this.subtitleFont = 'Noto Sans CJK SC',
    this.lastActiveServerId,
    this.tempCacheDir = '',
    this.onboardingCompleted = false,
    this.tvMediaOnlyFilter = true,
    this.playerSeekSeconds = 10,
    this.playerLeftSwipeAction = PlayerVerticalSwipeAction.brightness,
    this.playerRightSwipeAction = PlayerVerticalSwipeAction.volume,
    this.playerDoubleTapSidesSeek = true,
    this.playerLongPressRate = 2.0,
    this.desktopSizeColWidth = 108,
    this.desktopModifiedColWidth = 172,
    this.externalPlayerPath = '',
    this.externalPlayerSyncProgress = true,
    this.browserSortField = 'name',
    this.browserSortAscending = true,
    this.hiddenLocalRoots = const <String>[],
    this.customLocalRoots = const <String>[],
    this.startupLocationMode = StartupLocationMode.home,
    this.startupServerId,
    this.startupPath = '/',
    this.lastVisitedPath = '/',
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

  /// Hardware decoding strategy (`auto-safe` / `auto-copy` / `no`).
  final HwdecMode hwdecMode;

  /// Cross-platform `libmpv` video quality & debanding preset.
  final VideoQualityProfile videoQualityProfile;

  /// HDR-to-SDR tone-mapping curve.
  final HdrToneMapping hdrToneMapping;

  /// Downmix surround channels to stereo for laptops/headphones.
  final bool audioDownmixStereo;

  /// Dynamic range compression (`acompressor`) for late-night viewing.
  final bool audioNightMode;

  /// Bitstream passthrough (`ac3,eac3,dts,dts-hd,truehd`) for AVRs/soundbars.
  final bool audioPassthrough;

  /// Demuxer buffer budget in MiB (`32` / `128` / `256`).
  final int playerBufferMb;

  /// Subtitle scale factor (`0.7`..`1.6`).
  final double subtitleScale;

  /// Subtitle vertical position (`80`..`100`).
  final int subtitlePos;

  /// Force override embedded ASS/SSA styles.
  final bool subtitleAssOverride;

  /// Optional advanced `key=value` `mpv` options (sanitized at apply time).
  final String customMpvOptions;

  /// Persisted playback engine choice (`auto` / `mediaKit` / `media3`).
  final PlayerEnginePreference playerEnginePreference;

  /// Persisted subtitle encoding preference name (`auto` / `utf8` / `gb18030` / `big5` / `shiftJis`).
  final String subtitleCodepageName;

  /// Persisted CJK subtitle fallback font family (`''` = system default).
  final String subtitleFont;

  /// Last selected site ID so the app auto-opens it on startup.
  final String? lastActiveServerId;

  /// Optional custom local temp cache directory for external-open & OS copy (`''` = system temp).
  final String tempCacheDir;

  /// Whether the first-run onboarding wizard has been completed or dismissed.
  final bool onboardingCompleted;

  /// When true on Android TV, hides non-media sidecars (`.ass`, `.srt`, `.nfo`,
  /// `.txt`, etc.) and keeps folders, videos, audio, and images (plus hides
  /// cover artwork inside video directories).
  final bool tvMediaOnlyFilter;

  /// Customizable seek step in seconds (`1`..`120`, default `10`) shared across
  /// player transport buttons, keyboard arrows, mobile double-tap, and TV D-pad.
  final int playerSeekSeconds;

  /// Mobile player left-half vertical swipe action (default: brightness).
  final PlayerVerticalSwipeAction playerLeftSwipeAction;

  /// Mobile player right-half vertical swipe action (default: volume).
  final PlayerVerticalSwipeAction playerRightSwipeAction;

  /// Whether double-tapping left/right thirds of the player rewinds/fast-forwards.
  final bool playerDoubleTapSidesSeek;

  /// Playback speed held during long-press (`0.0` = disabled; default `2.0`).
  final double playerLongPressRate;

  /// Persisted width (px) of the Desktop Details `Size` column.
  final double desktopSizeColWidth;

  /// Persisted width (px) of the Desktop Details `Modified` column.
  final double desktopModifiedColWidth;

  /// Optional custom external video/audio player binary path on Desktop
  /// (`''` = auto-detect IINA / PotPlayer / mpv / VLC / OS default).
  final String externalPlayerPath;

  /// Whether Android external player launches request & persist returned
  /// playback progress (`MX Player` / `Nova` / `mpvKt` / `VLC` / `JustPlayer`).
  final bool externalPlayerSyncProgress;

  /// Persisted browser sort field (`name` / `size` / `modifiedAt`).
  final String browserSortField;

  /// Persisted browser sort direction (`true` = ascending).
  final bool browserSortAscending;

  /// Default local root paths removed by the user from the Desktop sidebar.
  final List<String> hiddenLocalRoots;

  /// Extra user-chosen local directory paths pinned in the Desktop sidebar.
  final List<String> customLocalRoots;

  /// Where the Mobile Files tab lands on launch (`home` / `lastVisited` / `specific`).
  final StartupLocationMode startupLocationMode;

  /// Target storage ID (`kLocalServerId` or a saved site ID) when [startupLocationMode]
  /// is [StartupLocationMode.specific].
  final String? startupServerId;

  /// Target directory path inside [startupServerId] when [startupLocationMode]
  /// is [StartupLocationMode.specific].
  final String startupPath;

  /// Most recently visited directory path paired with [lastActiveServerId] for
  /// [StartupLocationMode.lastVisited].
  final String lastVisitedPath;

  /// Projects playback tunables into a [PlayerEngineConfig].
  PlayerEngineConfig get playerEngineConfig => PlayerEngineConfig(
    hwdecMode: hwdecMode,
    videoQualityProfile: videoQualityProfile,
    hdrToneMapping: hdrToneMapping,
    audioDownmixStereo: audioDownmixStereo,
    audioNightMode: audioNightMode,
    audioPassthrough: audioPassthrough,
    bufferMb: playerBufferMb,
    subtitleScale: subtitleScale,
    subtitlePos: subtitlePos,
    subtitleAssOverride: subtitleAssOverride,
    customMpvOptions: customMpvOptions,
  );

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
    HwdecMode? hwdecMode,
    VideoQualityProfile? videoQualityProfile,
    HdrToneMapping? hdrToneMapping,
    bool? audioDownmixStereo,
    bool? audioNightMode,
    bool? audioPassthrough,
    int? playerBufferMb,
    double? subtitleScale,
    int? subtitlePos,
    bool? subtitleAssOverride,
    String? customMpvOptions,
    PlayerEnginePreference? playerEnginePreference,
    String? subtitleCodepageName,
    String? subtitleFont,
    String? lastActiveServerId,
    bool clearLastActiveServerId = false,
    String? tempCacheDir,
    bool? onboardingCompleted,
    bool? tvMediaOnlyFilter,
    int? playerSeekSeconds,
    PlayerVerticalSwipeAction? playerLeftSwipeAction,
    PlayerVerticalSwipeAction? playerRightSwipeAction,
    bool? playerDoubleTapSidesSeek,
    double? playerLongPressRate,
    double? desktopSizeColWidth,
    double? desktopModifiedColWidth,
    String? externalPlayerPath,
    bool? externalPlayerSyncProgress,
    String? browserSortField,
    bool? browserSortAscending,
    List<String>? hiddenLocalRoots,
    List<String>? customLocalRoots,
    StartupLocationMode? startupLocationMode,
    String? startupServerId,
    bool clearStartupServerId = false,
    String? startupPath,
    String? lastVisitedPath,
  }) => AppSettingsState(
    themeMode: themeMode ?? this.themeMode,
    languagePreference: languagePreference ?? this.languagePreference,
    uiFontScale: uiFontScale ?? this.uiFontScale,
    gridInlinePreview: gridInlinePreview ?? this.gridInlinePreview,
    closeToTray: closeToTray ?? this.closeToTray,
    shortcuts: shortcuts ?? this.shortcuts,
    hwdecMode: hwdecMode ?? this.hwdecMode,
    videoQualityProfile: videoQualityProfile ?? this.videoQualityProfile,
    hdrToneMapping: hdrToneMapping ?? this.hdrToneMapping,
    audioDownmixStereo: audioDownmixStereo ?? this.audioDownmixStereo,
    audioNightMode: audioNightMode ?? this.audioNightMode,
    audioPassthrough: audioPassthrough ?? this.audioPassthrough,
    playerBufferMb: playerBufferMb ?? this.playerBufferMb,
    subtitleScale: subtitleScale ?? this.subtitleScale,
    subtitlePos: subtitlePos ?? this.subtitlePos,
    subtitleAssOverride: subtitleAssOverride ?? this.subtitleAssOverride,
    customMpvOptions: customMpvOptions ?? this.customMpvOptions,
    playerEnginePreference:
        playerEnginePreference ?? this.playerEnginePreference,
    subtitleCodepageName: subtitleCodepageName ?? this.subtitleCodepageName,
    subtitleFont: subtitleFont ?? this.subtitleFont,
    lastActiveServerId: clearLastActiveServerId
        ? null
        : (lastActiveServerId ?? this.lastActiveServerId),
    tempCacheDir: tempCacheDir ?? this.tempCacheDir,
    onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
    tvMediaOnlyFilter: tvMediaOnlyFilter ?? this.tvMediaOnlyFilter,
    playerSeekSeconds: playerSeekSeconds ?? this.playerSeekSeconds,
    playerLeftSwipeAction: playerLeftSwipeAction ?? this.playerLeftSwipeAction,
    playerRightSwipeAction:
        playerRightSwipeAction ?? this.playerRightSwipeAction,
    playerDoubleTapSidesSeek:
        playerDoubleTapSidesSeek ?? this.playerDoubleTapSidesSeek,
    playerLongPressRate: playerLongPressRate ?? this.playerLongPressRate,
    desktopSizeColWidth: desktopSizeColWidth ?? this.desktopSizeColWidth,
    desktopModifiedColWidth:
        desktopModifiedColWidth ?? this.desktopModifiedColWidth,
    externalPlayerPath: externalPlayerPath ?? this.externalPlayerPath,
    externalPlayerSyncProgress:
        externalPlayerSyncProgress ?? this.externalPlayerSyncProgress,
    browserSortField: browserSortField ?? this.browserSortField,
    browserSortAscending: browserSortAscending ?? this.browserSortAscending,
    hiddenLocalRoots: hiddenLocalRoots ?? this.hiddenLocalRoots,
    customLocalRoots: customLocalRoots ?? this.customLocalRoots,
    startupLocationMode: startupLocationMode ?? this.startupLocationMode,
    startupServerId: clearStartupServerId
        ? null
        : (startupServerId ?? this.startupServerId),
    startupPath: startupPath ?? this.startupPath,
    lastVisitedPath: lastVisitedPath ?? this.lastVisitedPath,
  );

  /// Serializes to JSON string.
  String toJsonString() => jsonEncode(<String, Object?>{
    'themeMode': themeMode.name,
    'languagePreference': languagePreference.name,
    'uiFontScale': uiFontScale,
    'gridInlinePreview': gridInlinePreview,
    'closeToTray': closeToTray,
    'shortcuts': shortcuts,
    'hwdecMode': hwdecMode.name,
    'videoQualityProfile': videoQualityProfile.name,
    'hdrToneMapping': hdrToneMapping.name,
    'audioDownmixStereo': audioDownmixStereo,
    'audioNightMode': audioNightMode,
    'audioPassthrough': audioPassthrough,
    'playerBufferMb': playerBufferMb,
    'subtitleScale': subtitleScale,
    'subtitlePos': subtitlePos,
    'subtitleAssOverride': subtitleAssOverride,
    'customMpvOptions': customMpvOptions,
    'playerEnginePreference': playerEnginePreference.name,
    'subtitleCodepageName': subtitleCodepageName,
    'subtitleFont': subtitleFont,
    'lastActiveServerId': lastActiveServerId,
    'tempCacheDir': tempCacheDir,
    'onboardingCompleted': onboardingCompleted,
    'tvMediaOnlyFilter': tvMediaOnlyFilter,
    'playerSeekSeconds': playerSeekSeconds,
    'playerLeftSwipeAction': playerLeftSwipeAction.name,
    'playerRightSwipeAction': playerRightSwipeAction.name,
    'playerDoubleTapSidesSeek': playerDoubleTapSidesSeek,
    'playerLongPressRate': playerLongPressRate,
    'desktopSizeColWidth': desktopSizeColWidth,
    'desktopModifiedColWidth': desktopModifiedColWidth,
    'externalPlayerPath': externalPlayerPath,
    'externalPlayerSyncProgress': externalPlayerSyncProgress,
    'browserSortField': browserSortField,
    'browserSortAscending': browserSortAscending,
    'hiddenLocalRoots': hiddenLocalRoots,
    'customLocalRoots': customLocalRoots,
    'startupLocationMode': startupLocationMode.name,
    'startupServerId': startupServerId,
    'startupPath': startupPath,
    'lastVisitedPath': lastVisitedPath,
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
    final hwdecName = map['hwdecMode'] as String?;
    final hwdec = HwdecMode.values.firstWhere(
      (v) => v.name == hwdecName,
      orElse: () => HwdecMode.autoSafe,
    );
    final qualityName = map['videoQualityProfile'] as String?;
    final quality = VideoQualityProfile.values.firstWhere(
      (v) => v.name == qualityName,
      orElse: () => VideoQualityProfile.balanced,
    );
    final toneName = map['hdrToneMapping'] as String?;
    final tone = HdrToneMapping.values.firstWhere(
      (v) => v.name == toneName,
      orElse: () => HdrToneMapping.auto,
    );
    final rawBuffer = (map['playerBufferMb'] as num?)?.toInt() ?? 128;
    const validBuffers = <int>[16, 32, 48, 64, 128, 256];
    final bufferMb = validBuffers.reduce(
      (a, b) => (a - rawBuffer).abs() <= (b - rawBuffer).abs() ? a : b,
    );
    final subScale = ((map['subtitleScale'] as num?)?.toDouble() ?? 1.0).clamp(
      0.7,
      1.6,
    );
    final subPos = ((map['subtitlePos'] as num?)?.toInt() ?? 95).clamp(80, 100);
    return AppSettingsState(
      themeMode: theme,
      languagePreference: lang,
      uiFontScale: scale,
      gridInlinePreview: map['gridInlinePreview'] as bool? ?? true,
      closeToTray: map['closeToTray'] as bool? ?? false,
      shortcuts: Map<String, String>.unmodifiable(mergedShortcuts),
      hwdecMode: hwdec,
      videoQualityProfile: quality,
      hdrToneMapping: tone,
      audioDownmixStereo: map['audioDownmixStereo'] as bool? ?? false,
      audioNightMode: map['audioNightMode'] as bool? ?? false,
      audioPassthrough: map['audioPassthrough'] as bool? ?? false,
      playerBufferMb: bufferMb,
      subtitleScale: subScale,
      subtitlePos: subPos,
      subtitleAssOverride: map['subtitleAssOverride'] as bool? ?? false,
      customMpvOptions: map['customMpvOptions'] as String? ?? '',
      playerEnginePreference: PlayerEnginePreference.values.firstWhere(
        (v) => v.name == map['playerEnginePreference'],
        orElse: () => PlayerEnginePreference.auto,
      ),
      subtitleCodepageName: map['subtitleCodepageName'] as String? ?? 'auto',
      subtitleFont: map['subtitleFont'] as String? ?? 'Noto Sans CJK SC',
      lastActiveServerId: map['lastActiveServerId'] as String?,
      tempCacheDir: map['tempCacheDir'] as String? ?? '',
      onboardingCompleted: map['onboardingCompleted'] as bool? ?? false,
      tvMediaOnlyFilter: map['tvMediaOnlyFilter'] as bool? ?? true,
      playerSeekSeconds: ((map['playerSeekSeconds'] as num?)?.toInt() ?? 10)
          .clamp(1, 120),
      playerLeftSwipeAction: PlayerVerticalSwipeAction.values.firstWhere(
        (v) => v.name == map['playerLeftSwipeAction'],
        orElse: () => PlayerVerticalSwipeAction.brightness,
      ),
      playerRightSwipeAction: PlayerVerticalSwipeAction.values.firstWhere(
        (v) => v.name == map['playerRightSwipeAction'],
        orElse: () => PlayerVerticalSwipeAction.volume,
      ),
      playerDoubleTapSidesSeek:
          map['playerDoubleTapSidesSeek'] as bool? ?? true,
      playerLongPressRate:
          ((map['playerLongPressRate'] as num?)?.toDouble() ?? 2.0).clamp(
            0.0,
            4.0,
          ),
      desktopSizeColWidth:
          ((map['desktopSizeColWidth'] as num?)?.toDouble() ?? 108.0).clamp(
            72.0,
            220.0,
          ),
      desktopModifiedColWidth:
          ((map['desktopModifiedColWidth'] as num?)?.toDouble() ?? 172.0).clamp(
            116.0,
            280.0,
          ),
      externalPlayerPath: map['externalPlayerPath'] as String? ?? '',
      externalPlayerSyncProgress:
          map['externalPlayerSyncProgress'] as bool? ?? true,
      browserSortField: map['browserSortField'] as String? ?? 'name',
      browserSortAscending: map['browserSortAscending'] as bool? ?? true,
      hiddenLocalRoots: List<String>.unmodifiable(
        (map['hiddenLocalRoots'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<String>(),
      ),
      customLocalRoots: List<String>.unmodifiable(
        (map['customLocalRoots'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<String>(),
      ),
      startupLocationMode: StartupLocationMode.values.firstWhere(
        (v) => v.name == map['startupLocationMode'],
        orElse: () => StartupLocationMode.home,
      ),
      startupServerId: map['startupServerId'] as String?,
      startupPath: (map['startupPath'] as String?)?.trim().isNotEmpty == true
          ? (map['startupPath'] as String).trim()
          : '/',
      lastVisitedPath:
          (map['lastVisitedPath'] as String?)?.trim().isNotEmpty == true
          ? (map['lastVisitedPath'] as String).trim()
          : '/',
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
  /// Optionally reuses a pre-resolved [supportDirectory] to avoid redundant
  /// platform-channel lookups at startup.
  FileSettingsStorage({this.supportDirectory});

  /// Optional pre-resolved application support directory.
  final Directory? supportDirectory;

  Future<File> _file() async {
    final dir = supportDirectory ?? await getApplicationSupportDirectory();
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

/// Optional pre-loaded settings injected by `main()` before `runApp()` to avoid
/// a first-frame theme or onboarding flash on cold launch.
final initialAppSettingsProvider = Provider<AppSettingsState?>((ref) => null);

/// Manages persisted user settings (language, theme, font scale, grid preview, tray, shortcuts, playback).
class AppSettingsNotifier extends Notifier<AppSettingsState> {
  @override
  AppSettingsState build() {
    final preloaded = ref.watch(initialAppSettingsProvider);
    if (preloaded != null) {
      unawaited(
        WindowControlBridge.setCloseToTray(enabled: preloaded.closeToTray),
      );
      return preloaded;
    }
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

  /// Sets hardware decoding mode (`autoSafe` / `autoCopy` / `disabled`).
  void setHwdecMode(HwdecMode mode) {
    state = state.copyWith(hwdecMode: mode);
    _persist();
  }

  /// Sets video quality & debanding preset.
  void setVideoQualityProfile(VideoQualityProfile profile) {
    state = state.copyWith(videoQualityProfile: profile);
    _persist();
  }

  /// Sets HDR-to-SDR tone-mapping curve.
  void setHdrToneMapping(HdrToneMapping mapping) {
    state = state.copyWith(hdrToneMapping: mapping);
    _persist();
  }

  /// Toggles multi-channel surround to stereo downmix.
  void setAudioDownmixStereo(bool enabled) {
    state = state.copyWith(audioDownmixStereo: enabled);
    _persist();
  }

  /// Toggles dynamic range compression (night mode / voice boost).
  void setAudioNightMode(bool enabled) {
    state = state.copyWith(audioNightMode: enabled);
    _persist();
  }

  /// Toggles HDMI/S-PDIF audio passthrough.
  void setAudioPassthrough(bool enabled) {
    state = state.copyWith(audioPassthrough: enabled);
    _persist();
  }

  /// Sets demuxer forward buffer size in MiB (`32` / `128` / `256`).
  void setPlayerBufferMb(int mb) {
    state = state.copyWith(playerBufferMb: mb);
    _persist();
  }

  /// Sets subtitle scale multiplier (`0.7`..`1.6`).
  void setSubtitleScale(double scale) {
    state = state.copyWith(subtitleScale: scale.clamp(0.7, 1.6));
    _persist();
  }

  /// Sets subtitle vertical position (`80`..`100`).
  void setSubtitlePos(int pos) {
    state = state.copyWith(subtitlePos: pos.clamp(80, 100));
    _persist();
  }

  /// Toggles ASS/SSA style override.
  void setSubtitleAssOverride(bool enabled) {
    state = state.copyWith(subtitleAssOverride: enabled);
    _persist();
  }

  /// Updates optional custom `mpv` `key=value` lines.
  void setCustomMpvOptions(String raw) {
    state = state.copyWith(customMpvOptions: raw);
    _persist();
  }

  /// Persists preferred player engine (`auto` / `mediaKit` / `media3`).
  void setPlayerEnginePreference(PlayerEnginePreference pref) {
    state = state.copyWith(playerEnginePreference: pref);
    _persist();
  }

  /// Persists subtitle encoding preference name.
  void setSubtitleCodepageName(String name) {
    state = state.copyWith(subtitleCodepageName: name);
    _persist();
  }

  /// Persists CJK subtitle fallback font family.
  /// Updates the custom local temp cache directory (`''` = system temp).
  void setTempCacheDir(String path) {
    state = state.copyWith(tempCacheDir: path.trim());
    _persist();
  }

  void setSubtitleFont(String fontFamily) {
    state = state.copyWith(subtitleFont: fontFamily);
    _persist();
  }

  /// Persists the most recently selected site ID for seamless auto-open on boot.
  void setLastActiveServerId(String? serverId) {
    state = state.copyWith(
      lastActiveServerId: serverId,
      clearLastActiveServerId: serverId == null,
    );
    _persist();
  }

  /// Marks the first-run onboarding wizard as completed or resets it.
  void setOnboardingCompleted(bool completed) {
    if (state.onboardingCompleted == completed) return;
    state = state.copyWith(onboardingCompleted: completed);
    _persist();
  }

  /// Toggles TV media-only whitelist filter (default true).
  void setTvMediaOnlyFilter(bool enabled) {
    if (state.tvMediaOnlyFilter == enabled) return;
    state = state.copyWith(tvMediaOnlyFilter: enabled);
    _persist();
  }

  /// Updates customizable player seek step in seconds (`1`..`120`).
  void setPlayerSeekSeconds(int seconds) {
    state = state.copyWith(playerSeekSeconds: seconds.clamp(1, 120));
    _persist();
  }

  /// Updates mobile player left-half vertical swipe action.
  void setPlayerLeftSwipeAction(PlayerVerticalSwipeAction action) {
    state = state.copyWith(playerLeftSwipeAction: action);
    _persist();
  }

  /// Updates mobile player right-half vertical swipe action.
  void setPlayerRightSwipeAction(PlayerVerticalSwipeAction action) {
    state = state.copyWith(playerRightSwipeAction: action);
    _persist();
  }

  /// Toggles double-tap left/right thirds seeking in player.
  void setPlayerDoubleTapSidesSeek(bool enabled) {
    state = state.copyWith(playerDoubleTapSidesSeek: enabled);
    _persist();
  }

  /// Updates long-press speed multiplier (`0.0` disables long-press boost).
  void setPlayerLongPressRate(double rate) {
    state = state.copyWith(playerLongPressRate: rate.clamp(0.0, 4.0));
    _persist();
  }

  /// Updates and persists Desktop Details column widths.
  void setDesktopColumnWidths({double? sizeWidth, double? modifiedWidth}) {
    state = state.copyWith(
      desktopSizeColWidth: sizeWidth?.clamp(72.0, 220.0),
      desktopModifiedColWidth: modifiedWidth?.clamp(116.0, 280.0),
    );
    _persist();
  }

  /// Sets an optional Desktop external player binary path (`''` = auto-detect).
  void setExternalPlayerPath(String path) {
    state = state.copyWith(externalPlayerPath: path.trim());
    _persist();
  }

  /// Toggles optional Android external-player playback progress return sync.
  void setExternalPlayerSyncProgress(bool enabled) {
    state = state.copyWith(externalPlayerSyncProgress: enabled);
    _persist();
  }

  /// Persists the active file-browser sort column and direction across restarts.
  void setBrowserSort({required String field, required bool ascending}) {
    if (state.browserSortField == field &&
        state.browserSortAscending == ascending) {
      return;
    }
    state = state.copyWith(
      browserSortField: field,
      browserSortAscending: ascending,
    );
    _persist();
  }

  /// Hides a default OS local root from the Desktop sidebar.
  void hideLocalRoot(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty || state.hiddenLocalRoots.contains(trimmed)) return;
    state = state.copyWith(
      hiddenLocalRoots: List<String>.unmodifiable(<String>[
        ...state.hiddenLocalRoots,
        trimmed,
      ]),
    );
    _persist();
  }

  /// Restores a previously hidden default local root to the Desktop sidebar.
  void restoreLocalRoot(String path) {
    if (!state.hiddenLocalRoots.contains(path)) return;
    state = state.copyWith(
      hiddenLocalRoots: List<String>.unmodifiable(
        state.hiddenLocalRoots.where((p) => p != path),
      ),
    );
    _persist();
  }

  /// Restores all default OS local roots to the Desktop sidebar.
  void restoreAllLocalRoots() {
    if (state.hiddenLocalRoots.isEmpty) return;
    state = state.copyWith(hiddenLocalRoots: const <String>[]);
    _persist();
  }

  /// Adds a user-chosen custom local directory shortcut to the Desktop sidebar.
  void addCustomLocalRoot(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    final nextHidden = state.hiddenLocalRoots
        .where((p) => p != trimmed)
        .toList(growable: false);
    final nextCustom = state.customLocalRoots.contains(trimmed)
        ? state.customLocalRoots
        : List<String>.unmodifiable(<String>[
            ...state.customLocalRoots,
            trimmed,
          ]);
    state = state.copyWith(
      hiddenLocalRoots: List<String>.unmodifiable(nextHidden),
      customLocalRoots: nextCustom,
    );
    _persist();
  }

  /// Removes a user-chosen custom local directory shortcut from the Desktop sidebar.
  void removeCustomLocalRoot(String path) {
    if (!state.customLocalRoots.contains(path)) return;
    state = state.copyWith(
      customLocalRoots: List<String>.unmodifiable(
        state.customLocalRoots.where((p) => p != path),
      ),
    );
    _persist();
  }

  /// Updates the startup location mode and optional specific target storage/path.
  void setStartupLocation({
    required StartupLocationMode mode,
    String? serverId,
    bool clearServerId = false,
    String? path,
  }) {
    state = state.copyWith(
      startupLocationMode: mode,
      startupServerId: serverId,
      clearStartupServerId: clearServerId,
      startupPath: path?.trim().isNotEmpty == true ? path!.trim() : null,
    );
    _persist();
  }

  /// Records the most recently browsed directory path for `lastVisited` startup mode.
  void setLastVisitedPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty || state.lastVisitedPath == trimmed) return;
    state = state.copyWith(lastVisitedPath: trimmed);
    _persist();
  }
}

/// Unified persisted app settings provider.
final appSettingsProvider =
    NotifierProvider<AppSettingsNotifier, AppSettingsState>(
      AppSettingsNotifier.new,
    );
