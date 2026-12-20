import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/core/providers/atomic_json_store.dart';
import 'package:orbis/features/preview/player_backend.dart';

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

/// Controls whether file downloads prompt for a destination or save straight to
/// the configured default download directory.
enum DownloadDestinationMode {
  /// Platform-smart default (Desktop asks every time; Mobile saves directly).
  auto,

  /// Always prompt for a destination file or directory before downloading.
  askEveryTime,

  /// Save directly into [AppSettingsState.defaultDownloadDir] (or platform default).
  defaultDirectory,
}

/// Persisted Android preferred external media player identity (stored separately
/// for video and audio so video-only players never break audio external opens).
@immutable
class ExternalPlayerPreference {
  /// Creates an external player preference.
  const ExternalPlayerPreference({
    required this.packageName,
    required this.label,
    this.activityName = '',
  });

  /// Target Android application package name (e.g. `org.videolan.vlc`).
  final String packageName;

  /// Optional explicit Activity class name within [packageName].
  final String activityName;

  /// Human-readable application label shown in Settings and fallback toasts.
  final String label;

  /// True when a non-empty package name is configured.
  bool get isConfigured => packageName.trim().isNotEmpty;

  /// Serializes to a JSON-compatible map.
  Map<String, Object?> toJson() => <String, Object?>{
    'packageName': packageName,
    'activityName': activityName,
    'label': label,
  };

  /// Parses from a JSON map (`null` if missing or invalid).
  static ExternalPlayerPreference? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final pkg = (raw['packageName'] as String?)?.trim() ?? '';
    if (pkg.isEmpty) return null;
    final act = (raw['activityName'] as String?)?.trim() ?? '';
    final lbl = (raw['label'] as String?)?.trim() ?? '';
    return ExternalPlayerPreference(
      packageName: pkg,
      activityName: act,
      label: lbl.isEmpty ? pkg : lbl,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExternalPlayerPreference &&
          packageName == other.packageName &&
          activityName == other.activityName &&
          label == other.label;

  @override
  int get hashCode => Object.hash(packageName, activityName, label);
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
  'undo': 'Ctrl+Z',
  'redo': 'Ctrl+Y',
  'toggleViewMode': 'Ctrl+Shift+V',
  'toggleSplitView': 'Ctrl+\\',
  'toggleTransfers': 'Ctrl+J',
  'toggleInspector': 'Ctrl+I',
};

/// Action IDs belonging to the Desktop File Manager shortcut group (excludes
/// Player shortcuts so file-list type-ahead never collides with player keys).
const Set<String> kFileManagerShortcutIds = <String>{
  'newTab',
  'closeTab',
  'refresh',
  'focusSearch',
  'goUp',
  'newFolder',
  'copy',
  'cut',
  'paste',
  'rename',
  'delete',
  'selectAll',
  'undo',
  'redo',
  'toggleViewMode',
  'toggleSplitView',
  'toggleTransfers',
  'toggleInspector',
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
    this.desktopSplitRatio = 0.5,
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
    this.downloadDestinationMode = DownloadDestinationMode.auto,
    this.defaultDownloadDir = '',
    this.androidExternalVideoPlayer,
    this.androidExternalAudioPlayer,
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

  /// Persisted left-pane width ratio (`0.25`..`0.75`) for Desktop Split View.
  final double desktopSplitRatio;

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

  /// Download destination policy (`auto` / `askEveryTime` / `defaultDirectory`).
  final DownloadDestinationMode downloadDestinationMode;

  /// Optional custom default download directory path (`''` = platform default).
  final String defaultDownloadDir;

  /// Optional preferred Android external video player (`null` = system chooser).
  final ExternalPlayerPreference? androidExternalVideoPlayer;

  /// Optional preferred Android external audio player (`null` = system chooser).
  final ExternalPlayerPreference? androidExternalAudioPlayer;

  /// Resolves the effective [DownloadDestinationMode] for the active platform
  /// (`auto` maps to `askEveryTime` on Desktop and `defaultDirectory` on Mobile).
  DownloadDestinationMode effectiveDownloadMode({required bool isMobile}) {
    if (downloadDestinationMode != DownloadDestinationMode.auto) {
      return downloadDestinationMode;
    }
    return isMobile
        ? DownloadDestinationMode.defaultDirectory
        : DownloadDestinationMode.askEveryTime;
  }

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
    double? desktopSplitRatio,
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
    DownloadDestinationMode? downloadDestinationMode,
    String? defaultDownloadDir,
    ExternalPlayerPreference? androidExternalVideoPlayer,
    bool clearAndroidExternalVideoPlayer = false,
    ExternalPlayerPreference? androidExternalAudioPlayer,
    bool clearAndroidExternalAudioPlayer = false,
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
    desktopSplitRatio: desktopSplitRatio ?? this.desktopSplitRatio,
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
    downloadDestinationMode:
        downloadDestinationMode ?? this.downloadDestinationMode,
    defaultDownloadDir: defaultDownloadDir ?? this.defaultDownloadDir,
    androidExternalVideoPlayer: clearAndroidExternalVideoPlayer
        ? null
        : (androidExternalVideoPlayer ?? this.androidExternalVideoPlayer),
    androidExternalAudioPlayer: clearAndroidExternalAudioPlayer
        ? null
        : (androidExternalAudioPlayer ?? this.androidExternalAudioPlayer),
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
    'desktopSplitRatio': desktopSplitRatio,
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
    'downloadDestinationMode': downloadDestinationMode.name,
    'defaultDownloadDir': defaultDownloadDir,
    'androidExternalVideoPlayer': androidExternalVideoPlayer?.toJson(),
    'androidExternalAudioPlayer': androidExternalAudioPlayer?.toJson(),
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
      subtitleCodepageName: _sanitizeSubtitleCodepageName(
        map['subtitleCodepageName'] as String?,
      ),
      subtitleFont: map['subtitleFont'] as String? ?? 'Noto Sans CJK SC',
      lastActiveServerId: map['lastActiveServerId'] as String?,
      tempCacheDir: map['tempCacheDir'] as String? ?? '',
      onboardingCompleted: map['onboardingCompleted'] as bool? ?? false,
      tvMediaOnlyFilter: map['tvMediaOnlyFilter'] as bool? ?? true,
      playerSeekSeconds: ((map['playerSeekSeconds'] as num?)?.toInt() ?? 10)
          .clamp(1, 300),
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
      desktopSplitRatio: ((map['desktopSplitRatio'] as num?)?.toDouble() ?? 0.5)
          .clamp(0.25, 0.75),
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
      downloadDestinationMode: DownloadDestinationMode.values.firstWhere(
        (v) => v.name == map['downloadDestinationMode'],
        orElse: () => DownloadDestinationMode.auto,
      ),
      defaultDownloadDir: (map['defaultDownloadDir'] as String?)?.trim() ?? '',
      androidExternalVideoPlayer: ExternalPlayerPreference.fromJson(
        map['androidExternalVideoPlayer'],
      ),
      androidExternalAudioPlayer: ExternalPlayerPreference.fromJson(
        map['androidExternalAudioPlayer'],
      ),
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

/// Allowed buffer presets in MiB.
const List<int> kValidPlayerBufferMb = <int>[16, 32, 48, 64, 128, 256];

int _sanitizePlayerBufferMb(int mb) {
  return kValidPlayerBufferMb.reduce(
    (a, b) => (a - mb).abs() <= (b - mb).abs() ? a : b,
  );
}

/// Allowed persisted subtitle codepage preference names matching
/// `SubtitleCodepagePreference.values`.
const Set<String> kValidSubtitleCodepages = <String>{
  'auto',
  'utf8',
  'gb18030',
  'big5',
  'shiftJis',
};

String _sanitizeSubtitleCodepageName(String? raw) {
  final name = raw?.trim() ?? '';
  if (kValidSubtitleCodepages.contains(name)) {
    return name;
  }
  return 'auto';
}

/// Atomic JSON settings file under OS app-support directory with single-slot
/// coalesced serialized writes and unique temp files.
class FileSettingsStorage implements SettingsStorage {
  /// Optionally reuses a pre-resolved [supportDirectory] to avoid redundant
  /// platform-channel lookups at startup.
  FileSettingsStorage({this.supportDirectory})
    : _store = AtomicJsonStore<AppSettingsState>(
        fileName: 'orbis_settings.json',
        encode: (state) => state.toJsonString(),
        decode: AppSettingsState.fromJsonString,
        supportDirectory: supportDirectory,
      );

  /// Optional pre-resolved application support directory.
  final Directory? supportDirectory;

  final AtomicJsonStore<AppSettingsState> _store;

  @override
  Future<AppSettingsState?> read() => _store.read();

  @override
  Future<void> write(AppSettingsState state) => _store.write(state);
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
  bool _hydrated = false;
  int _hydrationGen = 0;
  final List<AppSettingsState Function(AppSettingsState)> _pendingMutations =
      <AppSettingsState Function(AppSettingsState)>[];

  @override
  AppSettingsState build() {
    final gen = ++_hydrationGen;
    _pendingMutations.clear();
    final preloaded = ref.watch(initialAppSettingsProvider);
    if (preloaded != null) {
      _hydrated = true;
      unawaited(
        WindowControlBridge.setCloseToTray(enabled: preloaded.closeToTray),
      );
      return preloaded;
    }
    final storage = ref.read(settingsStorageProvider);
    if (storage.runtimeType == MemorySettingsStorage &&
        storage is MemorySettingsStorage) {
      _hydrated = true;
      final stored = storage._stored;
      if (stored != null) {
        unawaited(
          WindowControlBridge.setCloseToTray(enabled: stored.closeToTray),
        );
        return stored;
      }
      return const AppSettingsState();
    }
    _hydrated = false;
    unawaited(_hydrate(gen, storage));
    return const AppSettingsState();
  }

  Future<void> _hydrate(int gen, SettingsStorage storage) async {
    final AppSettingsState? loaded;
    try {
      loaded = await storage.read();
    } catch (_) {
      // Preserve disk file on unexpected storage read failure instead of
      // allowing default state to overwrite persisted settings.
      return;
    }
    if (gen != _hydrationGen) return;
    final queued = List<AppSettingsState Function(AppSettingsState)>.of(
      _pendingMutations,
    );
    _pendingMutations.clear();
    if (loaded != null) {
      var merged = loaded;
      var mutatedLoaded = false;
      for (final op in queued) {
        final next = op(merged);
        if (!identical(next, merged)) {
          merged = next;
          mutatedLoaded = true;
        }
      }
      if (ref.mounted) {
        _hydrated = true;
        state = merged;
        unawaited(
          WindowControlBridge.setCloseToTray(enabled: merged.closeToTray),
        );
      }
      if (mutatedLoaded) {
        unawaited(storage.write(merged));
      }
    } else {
      if (ref.mounted) {
        _hydrated = true;
      }
      if (queued.isNotEmpty) {
        var merged = const AppSettingsState();
        var mutated = false;
        for (final op in queued) {
          final next = op(merged);
          if (!identical(next, merged)) {
            merged = next;
            mutated = true;
          }
        }
        if (mutated) {
          if (ref.mounted) {
            state = merged;
          }
          unawaited(storage.write(merged));
        }
      }
    }
  }

  void _applyMutation(
    AppSettingsState Function(AppSettingsState current) mutate,
  ) {
    final next = mutate(state);
    final changed = !identical(next, state);
    if (changed) {
      state = next;
    }
    if (_hydrated) {
      if (changed) {
        _persist();
      }
    } else {
      // Hold disk writes until `_hydrate()` finishes so an early cold-start
      // update can never overwrite persisted settings in `orbis_settings.json`.
      _pendingMutations.add(mutate);
    }
  }

  void _persist() {
    if (!_hydrated) return;
    unawaited(ref.read(settingsStorageProvider).write(state));
  }

  /// Updates theme mode and persists.
  void setThemeMode(ThemeMode mode) {
    _applyMutation((cur) => cur.copyWith(themeMode: mode));
  }

  /// Updates language preference (`system` / `zh` / `en`) and persists.
  void setLanguagePreference(AppLanguagePreference pref) {
    _applyMutation((cur) => cur.copyWith(languagePreference: pref));
  }

  /// Updates UI font scale (`0.85`..`1.30`) and persists.
  void setUiFontScale(double scale) {
    final clamped = scale.clamp(0.85, 1.30);
    _applyMutation((cur) => cur.copyWith(uiFontScale: clamped));
  }

  /// Enables/disables live image previews in Thumbnail Grid mode.
  void setGridInlinePreview(bool enabled) {
    _applyMutation((cur) => cur.copyWith(gridInlinePreview: enabled));
  }

  /// Enables/disables Close-to-System-Tray on Desktop and notifies native runner.
  void setCloseToTray(bool enabled) {
    _applyMutation((cur) => cur.copyWith(closeToTray: enabled));
    unawaited(WindowControlBridge.setCloseToTray(enabled: enabled));
  }

  /// Rebinds a single keyboard shortcut and persists.
  void setShortcut(String actionId, String keySpec) {
    _applyMutation((cur) {
      final next = Map<String, String>.from(cur.shortcuts);
      next[actionId] = keySpec;
      return cur.copyWith(shortcuts: Map<String, String>.unmodifiable(next));
    });
  }

  /// Restores default keyboard shortcuts.
  void resetShortcuts() {
    _applyMutation((cur) => cur.copyWith(shortcuts: defaultAppShortcuts));
  }

  /// Sets hardware decoding mode (`autoSafe` / `autoCopy` / `disabled`).
  void setHwdecMode(HwdecMode mode) {
    _applyMutation((cur) => cur.copyWith(hwdecMode: mode));
  }

  /// Sets video quality & debanding preset.
  void setVideoQualityProfile(VideoQualityProfile profile) {
    _applyMutation((cur) => cur.copyWith(videoQualityProfile: profile));
  }

  /// Sets HDR-to-SDR tone-mapping curve.
  void setHdrToneMapping(HdrToneMapping mapping) {
    _applyMutation((cur) => cur.copyWith(hdrToneMapping: mapping));
  }

  /// Toggles multi-channel surround to stereo downmix.
  void setAudioDownmixStereo(bool enabled) {
    _applyMutation((cur) => cur.copyWith(audioDownmixStereo: enabled));
  }

  /// Toggles dynamic range compression (night mode / voice boost).
  void setAudioNightMode(bool enabled) {
    _applyMutation((cur) => cur.copyWith(audioNightMode: enabled));
  }

  /// Toggles HDMI/S-PDIF audio passthrough.
  void setAudioPassthrough(bool enabled) {
    _applyMutation((cur) => cur.copyWith(audioPassthrough: enabled));
  }

  /// Sets demuxer forward buffer size in MiB (`16` / `32` / `48` / `64` / `128` / `256`).
  void setPlayerBufferMb(int mb) {
    final sanitized = _sanitizePlayerBufferMb(mb);
    _applyMutation((cur) => cur.copyWith(playerBufferMb: sanitized));
  }

  /// Sets subtitle scale multiplier (`0.7`..`1.6`).
  void setSubtitleScale(double scale) {
    final clamped = scale.clamp(0.7, 1.6);
    _applyMutation((cur) => cur.copyWith(subtitleScale: clamped));
  }

  /// Sets subtitle vertical position (`80`..`100`).
  void setSubtitlePos(int pos) {
    final clamped = pos.clamp(80, 100);
    _applyMutation((cur) => cur.copyWith(subtitlePos: clamped));
  }

  /// Toggles ASS/SSA style override.
  void setSubtitleAssOverride(bool enabled) {
    _applyMutation((cur) => cur.copyWith(subtitleAssOverride: enabled));
  }

  /// Updates optional custom `mpv` `key=value` lines.
  void setCustomMpvOptions(String raw) {
    _applyMutation((cur) => cur.copyWith(customMpvOptions: raw));
  }

  /// Persists preferred player engine (`auto` / `mediaKit` / `media3`).
  void setPlayerEnginePreference(PlayerEnginePreference pref) {
    _applyMutation((cur) => cur.copyWith(playerEnginePreference: pref));
  }

  /// Persists subtitle encoding preference name (validated against [SubtitleCodepage]).
  void setSubtitleCodepageName(String name) {
    final sanitized = _sanitizeSubtitleCodepageName(name);
    _applyMutation((cur) => cur.copyWith(subtitleCodepageName: sanitized));
  }

  /// Updates the custom local temp cache directory (`''` = system temp).
  void setTempCacheDir(String path) {
    final trimmed = path.trim();
    _applyMutation((cur) => cur.copyWith(tempCacheDir: trimmed));
  }

  /// Persists CJK subtitle fallback font family.
  void setSubtitleFont(String fontFamily) {
    _applyMutation((cur) => cur.copyWith(subtitleFont: fontFamily));
  }

  /// Persists the most recently selected site ID for seamless auto-open on boot.
  void setLastActiveServerId(String? serverId) {
    _applyMutation(
      (cur) => cur.copyWith(
        lastActiveServerId: serverId,
        clearLastActiveServerId: serverId == null,
      ),
    );
  }

  /// Marks the first-run onboarding wizard as completed or resets it.
  void setOnboardingCompleted(bool completed) {
    _applyMutation(
      (cur) => cur.onboardingCompleted == completed
          ? cur
          : cur.copyWith(onboardingCompleted: completed),
    );
  }

  /// Toggles TV media-only whitelist filter (default true).
  void setTvMediaOnlyFilter(bool enabled) {
    _applyMutation(
      (cur) => cur.tvMediaOnlyFilter == enabled
          ? cur
          : cur.copyWith(tvMediaOnlyFilter: enabled),
    );
  }

  /// Updates customizable player seek step in seconds (`1`..`300`).
  void setPlayerSeekSeconds(int seconds) {
    final clamped = seconds.clamp(1, 300);
    _applyMutation((cur) => cur.copyWith(playerSeekSeconds: clamped));
  }

  /// Updates mobile player left-half vertical swipe action.
  void setPlayerLeftSwipeAction(PlayerVerticalSwipeAction action) {
    _applyMutation((cur) => cur.copyWith(playerLeftSwipeAction: action));
  }

  /// Updates mobile player right-half vertical swipe action.
  void setPlayerRightSwipeAction(PlayerVerticalSwipeAction action) {
    _applyMutation((cur) => cur.copyWith(playerRightSwipeAction: action));
  }

  /// Toggles double-tap left/right thirds seeking in player.
  void setPlayerDoubleTapSidesSeek(bool enabled) {
    _applyMutation((cur) => cur.copyWith(playerDoubleTapSidesSeek: enabled));
  }

  /// Updates long-press speed multiplier (`0.0` disables long-press boost).
  void setPlayerLongPressRate(double rate) {
    final clamped = rate.clamp(0.0, 4.0);
    _applyMutation((cur) => cur.copyWith(playerLongPressRate: clamped));
  }

  /// Updates and persists Desktop Details column widths.
  void setDesktopColumnWidths({double? sizeWidth, double? modifiedWidth}) {
    final nextSize = sizeWidth?.clamp(72.0, 220.0);
    final nextModified = modifiedWidth?.clamp(116.0, 280.0);
    _applyMutation(
      (cur) => cur.copyWith(
        desktopSizeColWidth: nextSize,
        desktopModifiedColWidth: nextModified,
      ),
    );
  }

  /// Updates and persists the Desktop Split View primary-pane width ratio (`0.25`..`0.75`).
  void setDesktopSplitRatio(double ratio) {
    final clamped = ratio.clamp(0.25, 0.75);
    _applyMutation(
      (cur) => (cur.desktopSplitRatio - clamped).abs() < 0.0005
          ? cur
          : cur.copyWith(desktopSplitRatio: clamped),
    );
  }

  /// Sets an optional Desktop external player binary path (`''` = auto-detect).
  void setExternalPlayerPath(String path) {
    final trimmed = path.trim();
    _applyMutation((cur) => cur.copyWith(externalPlayerPath: trimmed));
  }

  /// Toggles optional Android external-player playback progress return sync.
  void setExternalPlayerSyncProgress(bool enabled) {
    _applyMutation((cur) => cur.copyWith(externalPlayerSyncProgress: enabled));
  }

  /// Persists the active file-browser sort column and direction across restarts.
  void setBrowserSort({required String field, required bool ascending}) {
    _applyMutation(
      (cur) =>
          cur.browserSortField == field && cur.browserSortAscending == ascending
          ? cur
          : cur.copyWith(
              browserSortField: field,
              browserSortAscending: ascending,
            ),
    );
  }

  /// Hides a default OS local root from the Desktop sidebar.
  void hideLocalRoot(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    _applyMutation(
      (cur) => cur.hiddenLocalRoots.contains(trimmed)
          ? cur
          : cur.copyWith(
              hiddenLocalRoots: List<String>.unmodifiable(<String>[
                ...cur.hiddenLocalRoots,
                trimmed,
              ]),
            ),
    );
  }

  /// Restores a previously hidden default local root to the Desktop sidebar.
  void restoreLocalRoot(String path) {
    _applyMutation(
      (cur) => !cur.hiddenLocalRoots.contains(path)
          ? cur
          : cur.copyWith(
              hiddenLocalRoots: List<String>.unmodifiable(
                cur.hiddenLocalRoots.where((p) => p != path),
              ),
            ),
    );
  }

  /// Restores all default OS local roots to the Desktop sidebar.
  void restoreAllLocalRoots() {
    _applyMutation(
      (cur) => cur.hiddenLocalRoots.isEmpty
          ? cur
          : cur.copyWith(hiddenLocalRoots: const <String>[]),
    );
  }

  /// Adds a user-chosen custom local directory shortcut to the Desktop sidebar.
  void addCustomLocalRoot(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    _applyMutation((cur) {
      final nextHidden = cur.hiddenLocalRoots
          .where((p) => p != trimmed)
          .toList(growable: false);
      final nextCustom = cur.customLocalRoots.contains(trimmed)
          ? cur.customLocalRoots
          : List<String>.unmodifiable(<String>[
              ...cur.customLocalRoots,
              trimmed,
            ]);
      return cur.copyWith(
        hiddenLocalRoots: List<String>.unmodifiable(nextHidden),
        customLocalRoots: nextCustom,
      );
    });
  }

  /// Removes a user-chosen custom local directory shortcut from the Desktop sidebar.
  void removeCustomLocalRoot(String path) {
    _applyMutation(
      (cur) => !cur.customLocalRoots.contains(path)
          ? cur
          : cur.copyWith(
              customLocalRoots: List<String>.unmodifiable(
                cur.customLocalRoots.where((p) => p != path),
              ),
            ),
    );
  }

  /// Updates the startup location mode and optional specific target storage/path.
  void setStartupLocation({
    required StartupLocationMode mode,
    String? serverId,
    bool clearServerId = false,
    String? path,
  }) {
    final trimmedPath = path?.trim().isNotEmpty == true ? path!.trim() : null;
    _applyMutation(
      (cur) => cur.copyWith(
        startupLocationMode: mode,
        startupServerId: serverId,
        clearStartupServerId: clearServerId,
        startupPath: trimmedPath,
      ),
    );
  }

  /// Records the most recently browsed directory path for `lastVisited` startup mode.
  void setLastVisitedPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    _applyMutation(
      (cur) => cur.lastVisitedPath == trimmed
          ? cur
          : cur.copyWith(lastVisitedPath: trimmed),
    );
  }

  /// Updates the download destination mode (`auto` / `askEveryTime` / `defaultDirectory`).
  void setDownloadDestinationMode(DownloadDestinationMode mode) {
    _applyMutation(
      (cur) => cur.downloadDestinationMode == mode
          ? cur
          : cur.copyWith(downloadDestinationMode: mode),
    );
  }

  /// Updates the custom default download directory (`''` restores platform default).
  void setDefaultDownloadDir(String path) {
    final trimmed = path.trim();
    _applyMutation(
      (cur) => cur.defaultDownloadDir == trimmed
          ? cur
          : cur.copyWith(defaultDownloadDir: trimmed),
    );
  }

  /// Atomically updates download destination mode and/or directory.
  void setDownloadDestination({
    DownloadDestinationMode? mode,
    String? directory,
  }) {
    final trimmedDir = directory?.trim();
    _applyMutation(
      (cur) => cur.copyWith(
        downloadDestinationMode: mode,
        defaultDownloadDir: trimmedDir,
      ),
    );
  }

  /// Persists the preferred Android external player for video or audio.
  void setAndroidExternalPlayer({
    required bool isAudio,
    required ExternalPlayerPreference pref,
  }) {
    if (!pref.isConfigured) {
      clearAndroidExternalPlayer(isAudio: isAudio);
      return;
    }
    _applyMutation(
      (cur) => isAudio
          ? cur.copyWith(androidExternalAudioPlayer: pref)
          : cur.copyWith(androidExternalVideoPlayer: pref),
    );
  }

  /// Resets the preferred Android external player for video or audio back to
  /// system chooser.
  void clearAndroidExternalPlayer({required bool isAudio}) {
    _applyMutation(
      (cur) => isAudio
          ? cur.copyWith(clearAndroidExternalAudioPlayer: true)
          : cur.copyWith(clearAndroidExternalVideoPlayer: true),
    );
  }
}

/// Unified persisted app settings provider.
final appSettingsProvider =
    NotifierProvider<AppSettingsNotifier, AppSettingsState>(
      AppSettingsNotifier.new,
    );
