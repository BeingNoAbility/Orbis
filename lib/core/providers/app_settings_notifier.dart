import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/core/player/player_engine_config.dart';
import 'package:orbis/core/providers/app_settings_state.dart';
import 'package:orbis/core/providers/settings_storage.dart';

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
      final stored = storage.cachedValue;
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
    } on Object catch (error) {
      // Preserve disk file on unexpected storage read failure instead of
      // allowing default state to overwrite persisted settings.
      debugPrint('AppSettingsNotifier._hydrate read failed: $error');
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
      _pendingMutations.add(mutate);
    }
  }

  void _persist() {
    if (!_hydrated) return;
    unawaited(ref.read(settingsStorageProvider).write(state));
  }

  /// Updates theme mode and persists.
  void setThemeMode(ThemeMode mode) =>
      _applyMutation((cur) => cur.copyWith(themeMode: mode));

  /// Updates language preference (`system` / `zh` / `en`) and persists.
  void setLanguagePreference(AppLanguagePreference pref) =>
      _applyMutation((cur) => cur.copyWith(languagePreference: pref));

  /// Updates UI font scale (`0.85`..`1.30`) and persists.
  void setUiFontScale(double scale) => _applyMutation(
    (cur) => cur.copyWith(uiFontScale: scale.clamp(0.85, 1.30)),
  );

  /// Enables/disables live image previews in Thumbnail Grid mode.
  void setGridInlinePreview(bool enabled) =>
      _applyMutation((cur) => cur.copyWith(gridInlinePreview: enabled));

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
  void resetShortcuts() =>
      _applyMutation((cur) => cur.copyWith(shortcuts: defaultAppShortcuts));

  /// Sets hardware decoding mode (`autoSafe` / `autoCopy` / `disabled`).
  void setHwdecMode(HwdecMode mode) =>
      _applyMutation((cur) => cur.copyWith(hwdecMode: mode));

  /// Sets video quality & debanding preset.
  void setVideoQualityProfile(VideoQualityProfile profile) =>
      _applyMutation((cur) => cur.copyWith(videoQualityProfile: profile));

  /// Sets HDR-to-SDR tone-mapping curve.
  void setHdrToneMapping(HdrToneMapping mapping) =>
      _applyMutation((cur) => cur.copyWith(hdrToneMapping: mapping));

  /// Toggles multi-channel surround to stereo downmix.
  void setAudioDownmixStereo(bool enabled) =>
      _applyMutation((cur) => cur.copyWith(audioDownmixStereo: enabled));

  /// Toggles dynamic range compression (night mode / voice boost).
  void setAudioNightMode(bool enabled) =>
      _applyMutation((cur) => cur.copyWith(audioNightMode: enabled));

  /// Toggles HDMI/S-PDIF audio passthrough.
  void setAudioPassthrough(bool enabled) =>
      _applyMutation((cur) => cur.copyWith(audioPassthrough: enabled));

  /// Sets demuxer forward buffer size in MiB.
  void setPlayerBufferMb(int mb) => _applyMutation(
    (cur) => cur.copyWith(playerBufferMb: sanitizePlayerBufferMb(mb)),
  );

  /// Sets subtitle scale multiplier (`0.7`..`1.6`).
  void setSubtitleScale(double scale) => _applyMutation(
    (cur) => cur.copyWith(subtitleScale: scale.clamp(0.7, 1.6)),
  );

  /// Sets subtitle vertical position (`80`..`100`).
  void setSubtitlePos(int pos) =>
      _applyMutation((cur) => cur.copyWith(subtitlePos: pos.clamp(80, 100)));

  /// Toggles ASS/SSA style override.
  void setSubtitleAssOverride(bool enabled) =>
      _applyMutation((cur) => cur.copyWith(subtitleAssOverride: enabled));

  /// Updates optional custom `mpv` `key=value` lines.
  void setCustomMpvOptions(String raw) =>
      _applyMutation((cur) => cur.copyWith(customMpvOptions: raw));

  /// Persists preferred player engine (`auto` / `mediaKit` / `media3`).
  void setPlayerEnginePreference(PlayerEnginePreference pref) =>
      _applyMutation((cur) => cur.copyWith(playerEnginePreference: pref));

  /// Persists subtitle encoding preference name.
  void setSubtitleCodepageName(String name) => _applyMutation(
    (cur) =>
        cur.copyWith(subtitleCodepageName: sanitizeSubtitleCodepageName(name)),
  );

  /// Updates the custom local temp cache directory (`''` = system temp).
  void setTempCacheDir(String path) =>
      _applyMutation((cur) => cur.copyWith(tempCacheDir: path.trim()));

  /// Persists CJK subtitle fallback font family.
  void setSubtitleFont(String fontFamily) =>
      _applyMutation((cur) => cur.copyWith(subtitleFont: fontFamily));

  /// Persists the most recently selected site ID for seamless auto-open on boot.
  void setLastActiveServerId(String? serverId) => _applyMutation(
    (cur) => cur.copyWith(
      lastActiveServerId: serverId,
      clearLastActiveServerId: serverId == null,
    ),
  );

  /// Marks the first-run onboarding wizard as completed or resets it.
  void setOnboardingCompleted(bool completed) => _applyMutation(
    (cur) => cur.onboardingCompleted == completed
        ? cur
        : cur.copyWith(onboardingCompleted: completed),
  );

  /// Toggles TV media-only whitelist filter (default true).
  void setTvMediaOnlyFilter(bool enabled) => _applyMutation(
    (cur) => cur.tvMediaOnlyFilter == enabled
        ? cur
        : cur.copyWith(tvMediaOnlyFilter: enabled),
  );

  /// Updates customizable player seek step in seconds (`1`..`300`).
  void setPlayerSeekSeconds(int seconds) => _applyMutation(
    (cur) => cur.copyWith(playerSeekSeconds: seconds.clamp(1, 300)),
  );

  /// Updates mobile player left-half vertical swipe action.
  void setPlayerLeftSwipeAction(PlayerVerticalSwipeAction action) =>
      _applyMutation((cur) => cur.copyWith(playerLeftSwipeAction: action));

  /// Updates mobile player right-half vertical swipe action.
  void setPlayerRightSwipeAction(PlayerVerticalSwipeAction action) =>
      _applyMutation((cur) => cur.copyWith(playerRightSwipeAction: action));

  /// Toggles double-tap left/right thirds seeking in player.
  void setPlayerDoubleTapSidesSeek(bool enabled) =>
      _applyMutation((cur) => cur.copyWith(playerDoubleTapSidesSeek: enabled));

  /// Updates long-press speed multiplier (`0.0` disables long-press boost).
  void setPlayerLongPressRate(double rate) => _applyMutation(
    (cur) => cur.copyWith(playerLongPressRate: rate.clamp(0.0, 4.0)),
  );

  /// Updates and persists Desktop Details column widths.
  void setDesktopColumnWidths({double? sizeWidth, double? modifiedWidth}) =>
      _applyMutation(
        (cur) => cur.copyWith(
          desktopSizeColWidth: sizeWidth?.clamp(72.0, 220.0),
          desktopModifiedColWidth: modifiedWidth?.clamp(116.0, 280.0),
        ),
      );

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
  void setExternalPlayerPath(String path) =>
      _applyMutation((cur) => cur.copyWith(externalPlayerPath: path.trim()));

  /// Toggles optional Android external-player playback progress return sync.
  void setExternalPlayerSyncProgress(bool enabled) => _applyMutation(
    (cur) => cur.copyWith(externalPlayerSyncProgress: enabled),
  );

  /// Persists the active file-browser sort column and direction across restarts.
  void setBrowserSort({required String field, required bool ascending}) =>
      _applyMutation(
        (cur) =>
            cur.browserSortField == field &&
                cur.browserSortAscending == ascending
            ? cur
            : cur.copyWith(
                browserSortField: field,
                browserSortAscending: ascending,
              ),
      );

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
  void restoreLocalRoot(String path) => _applyMutation(
    (cur) => !cur.hiddenLocalRoots.contains(path)
        ? cur
        : cur.copyWith(
            hiddenLocalRoots: List<String>.unmodifiable(
              cur.hiddenLocalRoots.where((p) => p != path),
            ),
          ),
  );

  /// Restores all default OS local roots to the Desktop sidebar.
  void restoreAllLocalRoots() => _applyMutation(
    (cur) => cur.hiddenLocalRoots.isEmpty
        ? cur
        : cur.copyWith(hiddenLocalRoots: const <String>[]),
  );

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
  void removeCustomLocalRoot(String path) => _applyMutation(
    (cur) => !cur.customLocalRoots.contains(path)
        ? cur
        : cur.copyWith(
            customLocalRoots: List<String>.unmodifiable(
              cur.customLocalRoots.where((p) => p != path),
            ),
          ),
  );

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

  /// Updates the download destination mode.
  void setDownloadDestinationMode(DownloadDestinationMode mode) =>
      _applyMutation(
        (cur) => cur.downloadDestinationMode == mode
            ? cur
            : cur.copyWith(downloadDestinationMode: mode),
      );

  /// Updates the custom default download directory (`''` restores platform default).
  void setDefaultDownloadDir(String path) =>
      _applyMutation((cur) => cur.copyWith(defaultDownloadDir: path.trim()));

  /// Atomically updates download destination mode and/or directory.
  void setDownloadDestination({
    DownloadDestinationMode? mode,
    String? directory,
  }) => _applyMutation(
    (cur) => cur.copyWith(
      downloadDestinationMode: mode,
      defaultDownloadDir: directory?.trim(),
    ),
  );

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

  /// Resets the preferred Android external player for video or audio back to system chooser.
  void clearAndroidExternalPlayer({required bool isAudio}) => _applyMutation(
    (cur) => isAudio
        ? cur.copyWith(clearAndroidExternalAudioPlayer: true)
        : cur.copyWith(clearAndroidExternalVideoPlayer: true),
  );
}

/// Unified persisted app settings provider.
final appSettingsProvider =
    NotifierProvider<AppSettingsNotifier, AppSettingsState>(
      AppSettingsNotifier.new,
    );
