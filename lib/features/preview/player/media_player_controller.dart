import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/media/tv_poster_cache.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_kit_backend.dart';
import 'package:orbis/features/preview/player/media_player_models.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/player_providers.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/src/rust/models.dart';

export 'package:orbis/features/preview/player/media_player_models.dart';

/// Owns media player backend lifecycle, engine hot-switching, episode switching,
/// sidecar subtitles, progress persistence, HUD timers, and focus nodes.
class MediaPlayerController extends ChangeNotifier {
  /// Creates a player controller bound to [ref] and initial target metadata.
  MediaPlayerController({
    required this.ref,
    required this.isMounted,
    required String remotePath,
    required String displayName,
    String? serverId,
  }) : _explicitServerId = serverId,
       currentPath = remotePath,
       currentName = displayName.isEmpty ? fileNameOf(remotePath) : displayName;

  static const Set<String> _audioExts = <String>{
    'mp3',
    'flac',
    'wav',
    'aac',
    'ogg',
    'opus',
    'm4a',
    'ape',
    'alac',
  };

  final WidgetRef ref;
  final bool Function() isMounted;
  String? _explicitServerId;

  CoreRepository? _repository;
  PlaybackProgressRevisionNotifier? _progressRevNotifier;
  TvPosterCache? _posterCache;
  String? _snapshottedCoverKey;
  bool _tvPosterSnapshottingEnabled = false;
  String? _allowInsecureTlsHost;
  PlayerBackend? backend;
  StreamSubscription<PlaybackStatus>? _statusSub;
  Timer? hudTimer;
  Timer? autoHideTimer;
  Timer? seekCommitTimer;

  final MediaPlayerFocusNodes focusNodes = MediaPlayerFocusNodes();

  final ValueNotifier<PlaybackStatus> statusNotifier =
      ValueNotifier<PlaybackStatus>(const PlaybackStatus());
  final ValueNotifier<PlayerStageSnapshot> stageStatusNotifier =
      ValueNotifier<PlayerStageSnapshot>(const PlayerStageSnapshot());
  final ValueNotifier<GestureHudState?> gestureHudNotifier =
      ValueNotifier<GestureHudState?>(null);
  final ValueNotifier<PendingSeekState?> pendingSeekNotifier =
      ValueNotifier<PendingSeekState?>(null);

  String currentPath;
  String currentName;
  String? serverId;
  String? proxyUrl;
  String? error;
  bool loading = true;
  bool controlsVisible = true;
  bool isFullscreen = false;
  bool activeUseMedia3 = false;
  bool switchingEngine = false;
  bool engineLockedByUser = false;
  PlaybackState? lastPlaybackState;
  bool autoNextEnabled = true;
  bool advancingEpisode = false;
  int lastSavedPositionMs = -1;
  Duration lastKnownGoodPosition = Duration.zero;
  int lastKnownDurationMs = 0;
  int? externalSyncedPositionMs;
  int externalSyncedDurationMs = 0;
  bool awaitingExternalSeek = false;
  int mediaEpoch = 0;
  bool modifiedWindowBrightness = false;

  List<FileEntry> directoryEntries = const <FileEntry>[];
  List<SidecarSubtitleCandidate> sidecarSubtitles =
      const <SidecarSubtitleCandidate>[];
  String? activeSidecarPath;
  List<FileEntry> playlist = const <FileEntry>[];
  int playlistIndex = -1;
  bool sheetOpen = false;
  PlaybackWarningCode? dismissedWarningCode;
  PlaybackWarningCode? lastFocusedWarningCode;
  bool hasErrorFocused = false;
  Duration? pendingEngineResumePos;
  bool pendingEngineResumeWasPaused = false;
  bool engineResumeSeekIssued = false;
  bool _disposed = false;

  /// Extracts the trailing filename segment of a virtual [path].
  static String fileNameOf(String path) {
    final idx = path.lastIndexOf('/');
    return idx >= 0 && idx < path.length - 1 ? path.substring(idx + 1) : path;
  }

  /// True when an undismissed non-fatal playback warning banner is visible.
  bool get hasVisibleAnomalyBanner {
    final stage = stageStatusNotifier.value;
    if (stage.isError || loading || error != null) return false;
    final warning = stage.warning;
    if (warning == null) return false;
    return warning.code != dismissedWarningCode;
  }

  bool get _hasDirectAssSidecar => sidecarSubtitles.any((c) {
    if (!c.isDirectMatch) return false;
    final lower = c.entry.name.toLowerCase();
    return lower.endsWith('.ass') || lower.endsWith('.ssa');
  });

  /// True when live engine hot-switching is available (smart factory override).
  bool get canHotSwitchEngine =>
      ref.read(smartPlayerBackendFactoryProvider) != null;

  /// True when the active file extension is an audio format.
  bool get isAudio {
    final dot = currentName.lastIndexOf('.');
    if (dot < 0 || dot == currentName.length - 1) return false;
    return _audioExts.contains(currentName.substring(dot + 1).toLowerCase());
  }

  /// Parent virtual directory of [currentPath].
  String get parentDir {
    final idx = currentPath.lastIndexOf('/');
    if (idx <= 0) return '/';
    return currentPath.substring(0, idx);
  }

  bool get hasPrevEpisode => playlistIndex > 0;
  bool get hasNextEpisode =>
      playlistIndex >= 0 && playlistIndex + 1 < playlist.length;

  void _notify() {
    if (!_disposed && isMounted()) {
      notifyListeners();
    }
  }

  /// Reloads the player when route widget parameters change.
  Future<void> reloadTarget({
    required String remotePath,
    required String displayName,
    String? serverId,
  }) async {
    persistProgress(backend?.status, force: true);
    seekCommitTimer?.cancel();
    pendingSeekNotifier.value = null;
    mediaEpoch += 1;
    _explicitServerId = serverId;
    currentPath = remotePath;
    currentName = displayName.isEmpty ? fileNameOf(remotePath) : displayName;
    proxyUrl = null;
    error = null;
    loading = true;
    engineLockedByUser = false;
    directoryEntries = const <FileEntry>[];
    sidecarSubtitles = const <SidecarSubtitleCandidate>[];
    activeSidecarPath = null;
    playlist = const <FileEntry>[];
    playlistIndex = -1;
    _notify();
    await prepare();
  }

  /// Dismisses the active anomaly warning banner and returns focus to stage.
  void dismissAnomalyBanner() {
    final code = stageStatusNotifier.value.warning?.code;
    if (code == null) return;
    dismissedWarningCode = code;
    _notify();
    focusNodes.keyboardFocus.requestFocus();
    scheduleAutoHide();
  }

  /// Sets controls visibility directly and notifies listeners.
  void setControlsVisible({required bool visible}) {
    if (controlsVisible == visible) return;
    controlsVisible = visible;
    _notify();
  }

  /// Clears active sidecar path selection.
  void clearActiveSidecar() {
    if (activeSidecarPath == null) return;
    activeSidecarPath = null;
    _notify();
  }

  /// Updates auto-next episode toggle.
  void setAutoNextEnabled({required bool enabled}) {
    if (autoNextEnabled == enabled) return;
    autoNextEnabled = enabled;
    _notify();
  }

  /// Schedules automatic HUD hide after 3.2 seconds during active playback.
  void scheduleAutoHide() {
    autoHideTimer?.cancel();
    if (isAudio || sheetOpen || hasVisibleAnomalyBanner) return;
    if (backend?.status.state != PlaybackState.playing) return;
    autoHideTimer = Timer(const Duration(milliseconds: 3200), () {
      if (!_disposed &&
          isMounted() &&
          !sheetOpen &&
          !hasVisibleAnomalyBanner &&
          backend?.status.state == PlaybackState.playing) {
        controlsVisible = false;
        _notify();
        focusNodes.keyboardFocus.requestFocus();
      }
    });
  }

  /// Opens a modal picker sheet while pausing HUD auto-hide and restoring focus.
  Future<void> runModalSheet(Future<void> Function() openSheet) async {
    autoHideTimer?.cancel();
    final returnFocus = FocusManager.instance.primaryFocus;
    if (isMounted()) {
      sheetOpen = true;
      _notify();
    }
    try {
      await openSheet();
    } finally {
      if (!_disposed && isMounted()) {
        sheetOpen = false;
        _notify();
        revealControls(focusDock: true, preferredFocus: returnFocus);
      }
    }
  }

  /// Reveals HUD controls and optionally focuses the dock on TV.
  void revealControls({bool focusDock = false, FocusNode? preferredFocus}) {
    if (!controlsVisible) {
      controlsVisible = true;
      _notify();
    }
    scheduleAutoHide();
    if (focusDock) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed || !isMounted() || !controlsVisible) return;
        if (preferredFocus != null &&
            preferredFocus != focusNodes.keyboardFocus &&
            preferredFocus.canRequestFocus &&
            preferredFocus.context != null) {
          preferredFocus.requestFocus();
        } else {
          focusNodes.playPauseFocus.requestFocus();
        }
      });
    }
  }

  /// Displays a transient or sticky cinema HUD pill.
  void showHud(
    String message, {
    bool sticky = false,
    IconData? icon,
    double? progress,
  }) {
    hudTimer?.cancel();
    if (_disposed || !isMounted()) return;
    gestureHudNotifier.value = GestureHudState(
      label: message,
      icon: icon,
      progress: progress,
    );
    if (!sticky) {
      hudTimer = Timer(const Duration(milliseconds: 1400), () {
        if (!_disposed && isMounted()) {
          gestureHudNotifier.value = null;
        }
      });
    }
  }

  /// Dismisses the transient gesture HUD pill.
  void clearGestureHud() {
    hudTimer?.cancel();
    if (_disposed || !isMounted()) return;
    gestureHudNotifier.value = null;
  }

  /// Applies an explicit seek from the seek bar or drag scrub.
  void seekToTarget(Duration target) {
    final activeBackend = backend;
    if (activeBackend == null) return;
    awaitingExternalSeek = false;
    pendingEngineResumePos = null;
    engineResumeSeekIssued = false;
    lastKnownGoodPosition = target;
    unawaited(activeBackend.seek(target));
  }

  PlayerBackend _createBackend({required bool useMedia3}) {
    final smartFactory = ref.read(smartPlayerBackendFactoryProvider);
    if (smartFactory != null) {
      return smartFactory(useMedia3);
    }
    final factory = ref.read(playerBackendFactoryProvider);
    final defaultFactory = ref.read(defaultPlayerBackendFactoryProvider);
    if (!identical(factory, defaultFactory)) {
      return factory();
    }
    final engineConfig = ref.read(appSettingsProvider).playerEngineConfig;
    if (useMedia3) {
      return Media3Backend(engineConfig: engineConfig);
    }
    final codepage = ref.read(subtitleCodepageProvider);
    final font = ref.read(subtitleFontProvider);
    return MediaKitBackend(
      subtitleCodepage: codepage.mpvValue,
      subtitleFont: font,
      engineConfig: engineConfig,
    );
  }

  void _syncBackendStatus(PlaybackStatus status) {
    statusNotifier.value = status;
    final prevStage = stageStatusNotifier.value;
    final nextStage = PlayerStageSnapshot.fromStatus(status);
    if (prevStage == nextStage) return;

    stageStatusNotifier.value = nextStage;
    final errorChanged = prevStage.isError != nextStage.isError;
    final warningChanged = prevStage.warning != nextStage.warning;
    if (warningChanged && nextStage.warning == null) {
      dismissedWarningCode = null;
      lastFocusedWarningCode = null;
    }
    if (errorChanged && !nextStage.isError) {
      hasErrorFocused = false;
    }
    if ((errorChanged || warningChanged) && isMounted()) {
      _notify();
      _focusStageOverlayIfNeeded(nextStage);
    }
  }

  void _focusStageOverlayIfNeeded(PlayerStageSnapshot nextStage) {
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.read(nativeAndroidTvProvider);
    if (nextStage.isError && !hasErrorFocused) {
      hasErrorFocused = true;
      autoHideTimer?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed &&
            isMounted() &&
            stageStatusNotifier.value.isError &&
            focusNodes.errorPrimaryFocus.context != null) {
          focusNodes.errorPrimaryFocus.requestFocus();
        }
      });
      return;
    }
    if (isTv &&
        !nextStage.isError &&
        nextStage.warning != null &&
        nextStage.warning!.code != dismissedWarningCode &&
        nextStage.warning!.code != lastFocusedWarningCode &&
        !sheetOpen) {
      final wantExternal = nextStage.warning!.suggestExternal;
      lastFocusedWarningCode = nextStage.warning!.code;
      autoHideTimer?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed || !isMounted() || sheetOpen) return;
        if (wantExternal && focusNodes.anomalyExternalFocus.context != null) {
          focusNodes.anomalyExternalFocus.requestFocus();
        } else if (focusNodes.anomalyDismissFocus.context != null) {
          focusNodes.anomalyDismissFocus.requestFocus();
        }
      });
    }
  }

  void _attachStatusListener(PlayerBackend targetBackend) {
    unawaited(_statusSub?.cancel());
    _syncBackendStatus(targetBackend.status);
    _statusSub = targetBackend.statusStream.listen((status) {
      _handleStatusUpdate(targetBackend, status);
    });
  }

  void _handleStatusUpdate(PlayerBackend targetBackend, PlaybackStatus status) {
    _syncBackendStatus(status);
    if (status.duration > Duration.zero) {
      lastKnownDurationMs = status.duration.inMilliseconds;
    }
    if (awaitingExternalSeek && externalSyncedPositionMs != null) {
      if ((status.position.inMilliseconds - externalSyncedPositionMs!).abs() <=
          5000) {
        awaitingExternalSeek = false;
      }
    }
    _applyPendingEngineResume(targetBackend, status);
    persistProgress(status, force: false);
    _handleStateTransition(status);
  }

  void _applyPendingEngineResume(
    PlayerBackend targetBackend,
    PlaybackStatus status,
  ) {
    final pendingResume = pendingEngineResumePos;
    if (pendingResume != null && status.duration > Duration.zero) {
      final arrived =
          (status.position - pendingResume).abs() <= const Duration(seconds: 5);
      if (arrived) {
        final wasPaused = pendingEngineResumeWasPaused;
        pendingEngineResumePos = null;
        pendingEngineResumeWasPaused = false;
        engineResumeSeekIssued = false;
        lastKnownGoodPosition = status.position;
        if (wasPaused && status.state == PlaybackState.playing) {
          unawaited(targetBackend.pause());
        } else if (!wasPaused && status.state != PlaybackState.playing) {
          unawaited(targetBackend.play());
        }
      } else if (!engineResumeSeekIssued) {
        engineResumeSeekIssued = true;
        final wasPaused = pendingEngineResumeWasPaused;
        unawaited(() async {
          await targetBackend.seek(pendingResume);
          if (_disposed || !isMounted() || !identical(backend, targetBackend)) {
            return;
          }
          if (wasPaused) {
            await targetBackend.pause();
          } else if (targetBackend.status.state != PlaybackState.playing) {
            await targetBackend.play();
          }
        }());
      }
      return;
    }
    if (!switchingEngine &&
        !awaitingExternalSeek &&
        pendingResume == null &&
        status.state != PlaybackState.opening &&
        status.position > Duration.zero) {
      lastKnownGoodPosition = status.position;
    }
  }

  void _handleStateTransition(PlaybackStatus status) {
    final prevState = lastPlaybackState;
    lastPlaybackState = status.state;
    if (status.state == PlaybackState.playing &&
        controlsVisible &&
        (prevState != PlaybackState.playing ||
            autoHideTimer == null ||
            !autoHideTimer!.isActive)) {
      scheduleAutoHide();
    } else if (status.state == PlaybackState.paused &&
        prevState != PlaybackState.paused) {
      autoHideTimer?.cancel();
      if (isMounted() && !controlsVisible) {
        controlsVisible = true;
        _notify();
      }
    }
    if (status.state == PlaybackState.completed) {
      if (autoNextEnabled && !advancingEpisode && hasNextEpisode) {
        advancingEpisode = true;
        unawaited(switchToEpisode(playlistIndex + 1));
      } else if (prevState != PlaybackState.completed) {
        autoHideTimer?.cancel();
        if (isMounted()) {
          final isTv =
              const bool.fromEnvironment('ORBIS_FORCE_TV') ||
              ref.read(nativeAndroidTvProvider);
          revealControls(focusDock: isTv);
        }
      }
    }
  }

  Duration _captureHotSwitchResumePosition(PlayerBackend oldBackend) {
    final livePos = oldBackend.status.position;
    final pendingAnchor = pendingEngineResumePos;
    if (pendingSeekNotifier.value != null) {
      return pendingSeekNotifier.value!.target;
    }
    if (pendingAnchor != null &&
        (livePos <= const Duration(seconds: 2) ||
            oldBackend.status.state == PlaybackState.opening)) {
      return pendingAnchor;
    }
    if (livePos > const Duration(seconds: 1)) {
      return livePos;
    }
    if (pendingAnchor != null && pendingAnchor > Duration.zero) {
      return pendingAnchor;
    }
    return lastKnownGoodPosition;
  }

  /// Hot-switches between Media3 and libmpv while preserving playback position
  /// and active sidecar subtitles.
  Future<void> hotSwitchEngine() async {
    if (switchingEngine) return;
    final oldBackend = backend;
    final activeServerId = serverId;
    final repository = _repository;
    if (oldBackend == null || activeServerId == null || repository == null) {
      return;
    }

    final savedPos = _captureHotSwitchResumePosition(oldBackend);
    final wasPaused =
        pendingEngineResumePos != null &&
            oldBackend.status.state == PlaybackState.opening
        ? pendingEngineResumeWasPaused
        : oldBackend.status.state == PlaybackState.paused;
    final savedSidecarPath = activeSidecarPath;
    if (savedPos > Duration.zero) {
      lastKnownGoodPosition = savedPos;
      persistProgress(
        oldBackend.status.copyWith(position: savedPos),
        force: true,
      );
    }
    seekCommitTimer?.cancel();
    pendingSeekNotifier.value = null;
    pendingEngineResumePos = savedPos > Duration.zero ? savedPos : null;
    pendingEngineResumeWasPaused = wasPaused;
    engineResumeSeekIssued = false;
    switchingEngine = true;
    _notify();

    unawaited(_statusSub?.cancel());
    _statusSub = null;
    await oldBackend.dispose();
    final delay = ref.read(engineHotSwitchDelayProvider);
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    if (_disposed || !isMounted()) return;

    final nextUseMedia3 = !activeUseMedia3;
    activeUseMedia3 = nextUseMedia3;
    engineLockedByUser = true;
    final newBackend = _createBackend(useMedia3: nextUseMedia3);
    backend = newBackend;
    lastPlaybackState = null;
    _attachStatusListener(newBackend);
    _notify();

    await _reopenAfterHotSwitch(
      repository: repository,
      activeServerId: activeServerId,
      newBackend: newBackend,
      nextUseMedia3: nextUseMedia3,
      savedPos: savedPos,
      wasPaused: wasPaused,
      savedSidecarPath: savedSidecarPath,
    );
  }

  Future<void> _reopenAfterHotSwitch({
    required CoreRepository repository,
    required String activeServerId,
    required PlayerBackend newBackend,
    required bool nextUseMedia3,
    required Duration savedPos,
    required bool wasPaused,
    required String? savedSidecarPath,
  }) async {
    try {
      final url =
          proxyUrl ??
          await repository.resolvePlaybackUrl(
            serverId: activeServerId,
            path: currentPath,
          );
      if (_disposed || !isMounted()) return;
      await newBackend.open(
        url,
        autoPlay: !wasPaused,
        startPosition: savedPos > Duration.zero ? savedPos : null,
      );
      if (_disposed || !isMounted()) return;
      await _verifyImmediateResume(
        newBackend,
        savedPos: savedPos,
        wasPaused: wasPaused,
      );
      if (_disposed || !isMounted()) return;
      if (savedSidecarPath != null) {
        final match = sidecarSubtitles
            .where((c) => c.entry.path == savedSidecarPath)
            .firstOrNull;
        if (match != null) {
          unawaited(attachSidecarSubtitle(match, silent: true));
        }
      }
      final l10n = ref.read(appLocalizationsProvider);
      proxyUrl = url;
      switchingEngine = false;
      _notify();
      showHud(
        nextUseMedia3
            ? l10n.switchedToMedia3HwEngine
            : l10n.switchedToLibmpvSubtitleEngine,
      );
      scheduleAutoHide();
    } catch (err) {
      if (_disposed || !isMounted()) return;
      final l10n = ref.read(appLocalizationsProvider);
      error = formatCoreError(
        err,
        l10n,
        isLocal: activeServerId == kLocalServerId,
      );
      switchingEngine = false;
      _notify();
    }
  }

  Future<void> _verifyImmediateResume(
    PlayerBackend newBackend, {
    required Duration savedPos,
    required bool wasPaused,
  }) async {
    if (savedPos <= Duration.zero ||
        newBackend.status.duration <= Duration.zero) {
      return;
    }
    final arrived =
        (newBackend.status.position - savedPos).abs() <=
        const Duration(seconds: 5);
    if (arrived) {
      pendingEngineResumePos = null;
      pendingEngineResumeWasPaused = false;
      engineResumeSeekIssued = false;
    } else if (!engineResumeSeekIssued) {
      engineResumeSeekIssued = true;
      await newBackend.seek(savedPos);
      if (_disposed || !isMounted()) return;
      if ((newBackend.status.position - savedPos).abs() <=
          const Duration(seconds: 5)) {
        pendingEngineResumePos = null;
        pendingEngineResumeWasPaused = false;
        engineResumeSeekIssued = false;
      }
    }
    if (wasPaused) {
      await newBackend.pause();
    } else if (newBackend.status.state != PlaybackState.playing) {
      await newBackend.play();
    }
  }

  /// Toggles mobile immersive landscape or desktop window fullscreen mode.
  Future<void> toggleFullscreen() async {
    final next = !isFullscreen;
    isFullscreen = next;
    _notify();
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      if (next) {
        await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    } else {
      await WindowControlBridge.setFullscreen(enabled: next);
    }
    if (_disposed || !isMounted()) return;
    final strings = ref.read(appLocalizationsProvider);
    showHud(next ? strings.fullscreen : strings.exitFullscreen);
  }

  /// Initializes directory context, creates the appropriate backend, and opens media.
  Future<void> prepare({bool fromInitState = false}) async {
    final resolvedServerId =
        _explicitServerId ?? ref.read(activeServerIdProvider);
    if (resolvedServerId == null) {
      error = ref.read(appLocalizationsProvider).noServerSelectedError;
      loading = false;
      if (!fromInitState) _notify();
      return;
    }
    serverId = resolvedServerId;
    final repository = ref.read(coreRepositoryProvider);
    _repository = repository;
    _progressRevNotifier = ref.read(playbackProgressRevisionProvider.notifier);
    _posterCache = ref.read(tvPosterCacheProvider);
    _tvPosterSnapshottingEnabled =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.read(nativeAndroidTvProvider) ||
        ref.read(formFactorOverrideProvider) == AppFormFactor.tv;
    _allowInsecureTlsHost = _resolveInsecureTlsHost(resolvedServerId);

    await _loadDirectoryContext(
      resolvedServerId,
      repository,
      fromInitState: fromInitState,
    );
    if (_disposed || !isMounted()) return;

    unawaited(_statusSub?.cancel());
    _statusSub = null;
    await backend?.dispose();
    if (_disposed || !isMounted()) return;

    final pref = ref.read(playerEnginePreferenceProvider);
    final isTv = ref.read(nativeAndroidTvProvider);
    final useMedia3 = resolveSmartUseMedia3(
      preference: pref,
      isAndroidTv: isTv,
      fileName: currentName,
      hasAssSidecar: _hasDirectAssSidecar,
    );
    activeUseMedia3 = useMedia3;
    final created = _createBackend(useMedia3: useMedia3);
    backend = created;
    _attachStatusListener(created);

    await _openCurrentMedia(resolvedServerId, repository, created);
  }

  Future<void> _loadDirectoryContext(
    String activeServerId,
    CoreRepository repository, {
    bool fromInitState = false,
  }) async {
    final activeSid = ref.read(activeServerIdProvider);
    final browserState = ref.read(browserProvider);
    var entries =
        (activeServerId == activeSid && browserState.path == parentDir)
        ? browserState.entries
        : const <FileEntry>[];

    if (entries.isEmpty) {
      try {
        final page = await repository.listDirectory(
          serverId: activeServerId,
          path: parentDir,
          page: 1,
          perPage: 200,
          refresh: false,
        );
        entries = page.entries;
      } catch (err) {
        _logNonFatal('listDirectory context', err);
      }
    }
    if (_disposed || !isMounted()) return;
    directoryEntries = entries;
    _updateDirectoryDerivedState(entries, notify: !fromInitState);
  }

  void _updateDirectoryDerivedState(
    List<FileEntry> entries, {
    bool notify = true,
  }) {
    final sidecars = isAudio
        ? const <SidecarSubtitleCandidate>[]
        : SidecarSubtitleMatcher.findCandidates(
            videoFileName: currentName,
            directoryEntries: entries,
          );
    final siblingPlaylist = SidecarSubtitleMatcher.siblingMediaPlaylist(
      directoryEntries: entries,
      isAudio: isAudio,
    );
    final index = siblingPlaylist.indexWhere((e) => e.path == currentPath);
    sidecarSubtitles = sidecars;
    playlist = siblingPlaylist;
    playlistIndex = index;
    if (notify) _notify();
  }

  Future<void> _openCurrentMedia(
    String activeServerId,
    CoreRepository repository,
    PlayerBackend activeBackend, {
    int? expectedEpoch,
  }) async {
    final epoch = expectedEpoch ?? ++mediaEpoch;
    _resetPerMediaState();
    _notify();
    try {
      final autoSidecar = (!isAudio && sidecarSubtitles.isNotEmpty)
          ? sidecarSubtitles.where((c) => c.isDirectMatch).firstOrNull
          : null;
      final preloadSidecarOnOpen =
          autoSidecar != null && activeBackend is Media3Backend;

      final urlFuture = repository.resolvePlaybackUrl(
        serverId: activeServerId,
        path: currentPath,
      );
      final savedFuture = repository
          .getPlaybackProgress(
            serverId: activeServerId,
            remotePath: currentPath,
          )
          .catchError((Object err) {
            _logNonFatal('getPlaybackProgress', err);
            return null;
          });
      final sidecarUrlFuture = preloadSidecarOnOpen
          ? repository
                .resolvePassthroughUrl(
                  serverId: activeServerId,
                  path: autoSidecar.entry.path,
                )
                .then<String?>((v) => v)
                .catchError((Object err) {
                  _logNonFatal('resolvePassthroughUrl sidecar', err);
                  return null;
                })
          : Future<String?>.value(null);

      final url = await urlFuture;
      final saved = await savedFuture;
      final preloadedSubUrl = await sidecarUrlFuture;
      if (_disposed || !isMounted() || epoch != mediaEpoch) return;

      final resumePos = (saved != null && saved.positionMs > 5000)
          ? Duration(milliseconds: saved.positionMs)
          : null;
      if (resumePos != null) {
        lastSavedPositionMs = saved!.positionMs;
      }
      if (saved != null && saved.durationMs > 0) {
        lastKnownDurationMs = saved.durationMs;
      }

      if (preloadSidecarOnOpen && preloadedSubUrl != null) {
        activeBackend.queueInitialExternalSubtitle(
          preloadedSubUrl,
          title: autoSidecar.entry.name,
          language: autoSidecar.languageHint,
        );
      }

      await activeBackend.open(url, startPosition: resumePos);
      if (_disposed || !isMounted() || epoch != mediaEpoch) return;
      if (resumePos != null &&
          activeBackend.status.duration > Duration.zero &&
          (activeBackend.status.position - resumePos).abs() >
              const Duration(seconds: 5)) {
        await activeBackend.seek(resumePos);
        if (_disposed || !isMounted() || epoch != mediaEpoch) return;
      }

      if (preloadSidecarOnOpen && preloadedSubUrl != null) {
        activeSidecarPath = autoSidecar.entry.path;
      } else if (autoSidecar != null) {
        unawaited(attachSidecarSubtitle(autoSidecar, silent: true));
      }

      if (_disposed || !isMounted() || epoch != mediaEpoch) return;
      proxyUrl = url;
      loading = false;
      advancingEpisode = false;
      _notify();
      _focusPlayPauseOnTvIfVisible();
      scheduleAutoHide();
    } catch (err) {
      if (_disposed || !isMounted() || epoch != mediaEpoch) return;
      final l10n = ref.read(appLocalizationsProvider);
      error = formatCoreError(
        err,
        l10n,
        isLocal: activeServerId == kLocalServerId,
      );
      loading = false;
      advancingEpisode = false;
      _notify();
    }
  }

  void _resetPerMediaState() {
    loading = true;
    error = null;
    activeSidecarPath = null;
    dismissedWarningCode = null;
    lastFocusedWarningCode = null;
    hasErrorFocused = false;
    lastSavedPositionMs = -1;
    lastKnownGoodPosition = Duration.zero;
    lastKnownDurationMs = 0;
    externalSyncedPositionMs = null;
    externalSyncedDurationMs = 0;
    awaitingExternalSeek = false;
    pendingEngineResumePos = null;
    pendingEngineResumeWasPaused = false;
    engineResumeSeekIssued = false;
  }

  void _focusPlayPauseOnTvIfVisible() {
    if ((const bool.fromEnvironment('ORBIS_FORCE_TV') ||
            ref.read(nativeAndroidTvProvider)) &&
        controlsVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed &&
            isMounted() &&
            controlsVisible &&
            focusNodes.playPauseFocus.context != null) {
          focusNodes.playPauseFocus.requestFocus();
        }
      });
    }
  }

  /// Resolves and loads an external sidecar subtitle track into the backend.
  Future<void> attachSidecarSubtitle(
    SidecarSubtitleCandidate candidate, {
    bool silent = false,
  }) async {
    final activeServerId = serverId;
    final repository = _repository;
    final activeBackend = backend;
    if (activeServerId == null || repository == null || activeBackend == null) {
      return;
    }
    final epoch = mediaEpoch;
    try {
      final subUrl = await repository.resolvePassthroughUrl(
        serverId: activeServerId,
        path: candidate.entry.path,
      );
      if (_disposed ||
          !isMounted() ||
          epoch != mediaEpoch ||
          !identical(backend, activeBackend)) {
        return;
      }
      await activeBackend.loadExternalSubtitle(
        subUrl,
        title: candidate.entry.name,
        language: candidate.languageHint,
      );
      if (_disposed || !isMounted() || epoch != mediaEpoch) return;
      activeSidecarPath = candidate.entry.path;
      _notify();
      if (!silent) {
        showHud(
          '${ref.read(appLocalizationsProvider).subtitles}: ${candidate.entry.name}',
        );
      }
    } catch (err) {
      _logNonFatal('attachSidecarSubtitle', err);
      if (!silent && !_disposed && isMounted() && epoch == mediaEpoch) {
        showHud(ref.read(appLocalizationsProvider).failedToLoadSubtitle);
      }
    }
  }

  /// Switches playback to sibling playlist episode at [nextIndex].
  Future<void> switchToEpisode(int nextIndex) async {
    if (nextIndex < 0 || nextIndex >= playlist.length) return;
    final activeServerId = serverId;
    final repository = _repository;
    final currentBackend = backend;
    if (activeServerId == null ||
        repository == null ||
        currentBackend == null) {
      return;
    }

    final switchEpoch = ++mediaEpoch;
    persistProgress(currentBackend.status, force: true);
    seekCommitTimer?.cancel();
    pendingSeekNotifier.value = null;
    final entry = playlist[nextIndex];
    currentPath = entry.path;
    currentName = entry.name;
    playlistIndex = nextIndex;
    _notify();

    final browserState = ref.read(browserProvider);
    final entries =
        (activeServerId == ref.read(activeServerIdProvider) &&
            browserState.path == parentDir &&
            browserState.entries.isNotEmpty)
        ? browserState.entries
        : directoryEntries;
    if (entries.isNotEmpty) {
      directoryEntries = entries;
      _updateDirectoryDerivedState(entries);
    } else {
      sidecarSubtitles = const <SidecarSubtitleCandidate>[];
      _notify();
    }

    var activeBackend = currentBackend;
    if (!engineLockedByUser && canHotSwitchEngine) {
      final desiredMedia3 = resolveSmartUseMedia3(
        preference: ref.read(playerEnginePreferenceProvider),
        isAndroidTv: ref.read(nativeAndroidTvProvider),
        fileName: currentName,
        hasAssSidecar: _hasDirectAssSidecar,
      );
      if (desiredMedia3 != activeUseMedia3) {
        unawaited(_statusSub?.cancel());
        _statusSub = null;
        await currentBackend.dispose();
        if (_disposed || !isMounted() || switchEpoch != mediaEpoch) return;
        activeUseMedia3 = desiredMedia3;
        activeBackend = _createBackend(useMedia3: desiredMedia3);
        backend = activeBackend;
        lastPlaybackState = null;
        _attachStatusListener(activeBackend);
      }
    }
    if (_disposed || !isMounted() || switchEpoch != mediaEpoch) return;
    await _openCurrentMedia(
      activeServerId,
      repository,
      activeBackend,
      expectedEpoch: switchEpoch,
    );
  }

  /// Persists playback progress to SQLite, throttled to 5s unless [force] is true.
  void persistProgress(PlaybackStatus? status, {required bool force}) {
    final activeServerId = serverId;
    final repository = _repository;
    if (activeServerId == null || repository == null || status == null) return;
    if (awaitingExternalSeek && externalSyncedPositionMs != null) {
      final internalPos = status.position.inMilliseconds;
      final converged =
          status.state != PlaybackState.error &&
          status.state != PlaybackState.idle &&
          (internalPos - externalSyncedPositionMs!).abs() <= 5000;
      if (!converged) return;
    }
    final rawPosMs = status.position.inMilliseconds;
    final fallbackAnchorMs =
        (pendingEngineResumePos ?? lastKnownGoodPosition).inMilliseconds;
    final posMs = (force && rawPosMs <= 0 && fallbackAnchorMs > 0)
        ? fallbackAnchorMs
        : rawPosMs;
    final rawDurMs = status.duration.inMilliseconds;
    final durMs = rawDurMs > 0
        ? rawDurMs
        : (lastKnownDurationMs > 0
              ? lastKnownDurationMs
              : externalSyncedDurationMs);
    if (posMs <= 0) return;
    if (!force &&
        (lastSavedPositionMs >= 0 &&
            (posMs - lastSavedPositionMs).abs() < 5000)) {
      return;
    }
    lastSavedPositionMs = posMs;
    final revNotifier = _progressRevNotifier;
    final coverPath = TvPosterCache.pickCanonicalCoverPath(
      directoryEntries: directoryEntries,
      mediaPath: currentPath,
    );
    final snapKey = '$activeServerId:$currentPath';
    if (_tvPosterSnapshottingEnabled &&
        _snapshottedCoverKey != snapKey &&
        _posterCache != null) {
      _snapshottedCoverKey = snapKey;
      unawaited(
        _posterCache!.snapshotForMedia(
          repository: repository,
          serverId: activeServerId,
          mediaPath: currentPath,
          directoryEntries: directoryEntries,
          coverPath: coverPath,
          allowInsecureTlsHost: _allowInsecureTlsHost,
        ),
      );
    }
    unawaited(
      repository
          .savePlaybackProgress(
            PlaybackProgress(
              serverId: activeServerId,
              remotePath: currentPath,
              positionMs: posMs,
              durationMs: durMs,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
              coverPath: coverPath,
            ),
          )
          .then((_) {
            try {
              revNotifier?.bump();
            } catch (err) {
              _logNonFatal('bump playbackProgressRevisionProvider', err);
            }
          })
          .catchError((Object err) {
            _logNonFatal('savePlaybackProgress', err);
          }),
    );
  }

  String? _resolveInsecureTlsHost(String resolvedServerId) {
    if (resolvedServerId == kLocalServerId) return null;
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    for (final s in servers) {
      if (s.id == resolvedServerId) {
        return s.allowInsecureTls ? Uri.tryParse(s.baseUrl)?.host : null;
      }
    }
    return null;
  }

  void _logNonFatal(String label, Object err) {
    if (kDebugMode) {
      debugPrint('MediaPlayerController [$label]: $err');
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    hudTimer?.cancel();
    autoHideTimer?.cancel();
    seekCommitTimer?.cancel();
    if (modifiedWindowBrightness && !kIsWeb && Platform.isAndroid) {
      unawaited(AndroidPlatformBridge.setScreenBrightness(-1.0));
    }
    if (isFullscreen) {
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        unawaited(
          SystemChrome.setPreferredOrientations(DeviceOrientation.values),
        );
        unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      } else {
        unawaited(WindowControlBridge.setFullscreen(enabled: false));
      }
    }
    persistProgress(backend?.status, force: true);
    unawaited(_statusSub?.cancel());
    unawaited(backend?.dispose());
    PaintingBinding.instance.imageCache.clearLiveImages();
    statusNotifier.dispose();
    stageStatusNotifier.dispose();
    gestureHudNotifier.dispose();
    pendingSeekNotifier.dispose();
    focusNodes.dispose();
    super.dispose();
  }
}
