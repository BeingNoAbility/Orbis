import 'dart:convert';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/player/player_engine_config.dart';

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
    if (raw is! Map<Object?, Object?>) return null;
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

/// Action IDs belonging to the Desktop File Manager shortcut group.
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

/// Allowed buffer presets in MiB.
const List<int> kValidPlayerBufferMb = <int>[16, 32, 48, 64, 128, 256];

/// Sanitizes [mb] to the closest supported buffer preset.
int sanitizePlayerBufferMb(int mb) {
  return kValidPlayerBufferMb.reduce(
    (a, b) => (a - mb).abs() <= (b - mb).abs() ? a : b,
  );
}

/// Allowed persisted subtitle codepage preference names.
const Set<String> kValidSubtitleCodepages = <String>{
  'auto',
  'utf8',
  'gb18030',
  'big5',
  'shiftJis',
};

/// Sanitizes a persisted subtitle codepage identifier.
String sanitizeSubtitleCodepageName(String? raw) {
  final name = raw?.trim() ?? '';
  if (kValidSubtitleCodepages.contains(name)) {
    return name;
  }
  return 'auto';
}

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

  final ThemeMode themeMode;
  final AppLanguagePreference languagePreference;
  final double uiFontScale;
  final bool gridInlinePreview;
  final bool closeToTray;
  final Map<String, String> shortcuts;
  final HwdecMode hwdecMode;
  final VideoQualityProfile videoQualityProfile;
  final HdrToneMapping hdrToneMapping;
  final bool audioDownmixStereo;
  final bool audioNightMode;
  final bool audioPassthrough;
  final int playerBufferMb;
  final double subtitleScale;
  final int subtitlePos;
  final bool subtitleAssOverride;
  final String customMpvOptions;
  final PlayerEnginePreference playerEnginePreference;
  final String subtitleCodepageName;
  final String subtitleFont;
  final String? lastActiveServerId;
  final String tempCacheDir;
  final bool onboardingCompleted;
  final bool tvMediaOnlyFilter;
  final int playerSeekSeconds;
  final PlayerVerticalSwipeAction playerLeftSwipeAction;
  final PlayerVerticalSwipeAction playerRightSwipeAction;
  final bool playerDoubleTapSidesSeek;
  final double playerLongPressRate;
  final double desktopSizeColWidth;
  final double desktopModifiedColWidth;
  final double desktopSplitRatio;
  final String externalPlayerPath;
  final bool externalPlayerSyncProgress;
  final String browserSortField;
  final bool browserSortAscending;
  final List<String> hiddenLocalRoots;
  final List<String> customLocalRoots;
  final StartupLocationMode startupLocationMode;
  final String? startupServerId;
  final String startupPath;
  final String lastVisitedPath;
  final DownloadDestinationMode downloadDestinationMode;
  final String defaultDownloadDir;
  final ExternalPlayerPreference? androidExternalVideoPlayer;
  final ExternalPlayerPreference? androidExternalAudioPlayer;

  /// Resolves the effective [DownloadDestinationMode] for the active platform.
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

  /// Resolves the effective UI [Locale] considering OS locale when `system`.
  Locale resolveLocale({Locale? systemLocale}) {
    return switch (languagePreference) {
      AppLanguagePreference.zh => const Locale('zh'),
      AppLanguagePreference.en => const Locale('en'),
      AppLanguagePreference.system => () {
        final loc = systemLocale ?? PlatformDispatcher.instance.locale;
        return loc.languageCode.toLowerCase().startsWith('zh')
            ? const Locale('zh')
            : const Locale('en');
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
    final map = jsonDecode(raw) as Map<String, Object?>;
    final rawShortcuts = map['shortcuts'];
    final mergedShortcuts = <String, String>{...defaultAppShortcuts};
    if (rawShortcuts is Map<Object?, Object?>) {
      for (final entry in rawShortcuts.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is String && value.isNotEmpty) {
          mergedShortcuts[key] = value;
        }
      }
    }
    return _fromDecodedMap(
      map,
      Map<String, String>.unmodifiable(mergedShortcuts),
    );
  }

  static AppSettingsState _fromDecodedMap(
    Map<String, Object?> map,
    Map<String, String> mergedShortcuts,
  ) {
    final rawBuffer = (map['playerBufferMb'] as num?)?.toInt() ?? 128;
    return AppSettingsState(
      themeMode: _enumByName(
        ThemeMode.values,
        map['themeMode'],
        ThemeMode.system,
      ),
      languagePreference: _enumByName(
        AppLanguagePreference.values,
        map['languagePreference'],
        AppLanguagePreference.system,
      ),
      uiFontScale: ((map['uiFontScale'] as num?)?.toDouble() ?? 1.0).clamp(
        0.85,
        1.30,
      ),
      gridInlinePreview: map['gridInlinePreview'] as bool? ?? true,
      closeToTray: map['closeToTray'] as bool? ?? false,
      shortcuts: mergedShortcuts,
      hwdecMode: _enumByName(
        HwdecMode.values,
        map['hwdecMode'],
        HwdecMode.autoSafe,
      ),
      videoQualityProfile: _enumByName(
        VideoQualityProfile.values,
        map['videoQualityProfile'],
        VideoQualityProfile.balanced,
      ),
      hdrToneMapping: _enumByName(
        HdrToneMapping.values,
        map['hdrToneMapping'],
        HdrToneMapping.auto,
      ),
      audioDownmixStereo: map['audioDownmixStereo'] as bool? ?? false,
      audioNightMode: map['audioNightMode'] as bool? ?? false,
      audioPassthrough: map['audioPassthrough'] as bool? ?? false,
      playerBufferMb: sanitizePlayerBufferMb(rawBuffer),
      subtitleScale: ((map['subtitleScale'] as num?)?.toDouble() ?? 1.0).clamp(
        0.7,
        1.6,
      ),
      subtitlePos: ((map['subtitlePos'] as num?)?.toInt() ?? 95).clamp(80, 100),
      subtitleAssOverride: map['subtitleAssOverride'] as bool? ?? false,
      customMpvOptions: map['customMpvOptions'] as String? ?? '',
      playerEnginePreference: _enumByName(
        PlayerEnginePreference.values,
        map['playerEnginePreference'],
        PlayerEnginePreference.auto,
      ),
      subtitleCodepageName: sanitizeSubtitleCodepageName(
        map['subtitleCodepageName'] as String?,
      ),
      subtitleFont: map['subtitleFont'] as String? ?? 'Noto Sans CJK SC',
      lastActiveServerId: map['lastActiveServerId'] as String?,
      tempCacheDir: map['tempCacheDir'] as String? ?? '',
      onboardingCompleted: map['onboardingCompleted'] as bool? ?? false,
      tvMediaOnlyFilter: map['tvMediaOnlyFilter'] as bool? ?? true,
      playerSeekSeconds: ((map['playerSeekSeconds'] as num?)?.toInt() ?? 10)
          .clamp(1, 300),
      playerLeftSwipeAction: _enumByName(
        PlayerVerticalSwipeAction.values,
        map['playerLeftSwipeAction'],
        PlayerVerticalSwipeAction.brightness,
      ),
      playerRightSwipeAction: _enumByName(
        PlayerVerticalSwipeAction.values,
        map['playerRightSwipeAction'],
        PlayerVerticalSwipeAction.volume,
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
      hiddenLocalRoots: _stringList(map['hiddenLocalRoots']),
      customLocalRoots: _stringList(map['customLocalRoots']),
      startupLocationMode: _enumByName(
        StartupLocationMode.values,
        map['startupLocationMode'],
        StartupLocationMode.home,
      ),
      startupServerId: map['startupServerId'] as String?,
      startupPath: _nonEmptyPath(map['startupPath']),
      lastVisitedPath: _nonEmptyPath(map['lastVisitedPath']),
      downloadDestinationMode: _enumByName(
        DownloadDestinationMode.values,
        map['downloadDestinationMode'],
        DownloadDestinationMode.auto,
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

T _enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) {
  for (final v in values) {
    if (v.name == raw) return v;
  }
  return fallback;
}

List<String> _stringList(Object? raw) {
  if (raw is! List<Object?>) return const <String>[];
  return List<String>.unmodifiable(raw.whereType<String>());
}

String _nonEmptyPath(Object? raw) {
  final text = (raw as String?)?.trim() ?? '';
  return text.isNotEmpty ? text : '/';
}
