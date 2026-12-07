import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/platform/smart_external_opener.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_kit_backend.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/src/rust/models.dart';

/// Orbis Cinema Player:
/// - Auto-hiding 2B obsidian frosted top bar & bottom control dock
/// - Native `MediaKitVideoSurface` (`libmpv`) and real AndroidX `Media3VideoSurface`
/// - Keyboard shortcuts, touch/mouse gestures, long-press 2.0x boost
/// - Auto-matched sidecar subtitles, proactive TrueHD fallback, episode playlists
class MediaPlayerPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const MediaPlayerPage({
    required this.remotePath,
    required this.displayName,
    super.key,
  });

  /// Virtual path of the media file.
  final String remotePath;

  /// Name shown in the floating top bar.
  final String displayName;

  @override
  ConsumerState<MediaPlayerPage> createState() => _MediaPlayerPageState();
}

class _MediaPlayerPageState extends ConsumerState<MediaPlayerPage> {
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

  CoreRepository? _repository;
  PlayerBackend? _backend;
  StreamSubscription<PlaybackStatus>? _statusSub;
  Timer? _hudTimer;
  Timer? _autoHideTimer;
  Timer? _seekCommitTimer;
  final FocusNode _keyboardFocus = FocusNode(debugLabel: 'orbis-player-keys');
  final FocusNode _topBackFocus = FocusNode(
    debugLabel: 'orbis-player-top-back',
  );
  final FocusNode _topExternalFocus = FocusNode(
    debugLabel: 'orbis-player-top-external',
  );
  final FocusNode _seekBarFocus = FocusNode(debugLabel: 'orbis-player-seekbar');
  final FocusNode _playPauseFocus = FocusNode(
    debugLabel: 'orbis-player-play-pause',
  );

  late String _currentPath;
  late String _currentName;
  String? _serverId;
  String? _proxyUrl;
  String? _error;
  bool _loading = true;
  bool _controlsVisible = true;
  bool _isFullscreen = false;
  bool _activeUseMedia3 = false;
  bool _switchingEngine = false;
  bool _engineLockedByUser = false;
  PlaybackState? _lastPlaybackState;
  String? _lastCheckedAudioSig;
  List<MediaTrackInfo>? _lastAudioTracksRef;
  String? _lastActiveAudioTrackId;
  bool _autoNextEnabled = true;
  bool _advancingEpisode = false;
  int _lastSavedPositionMs = -1;

  final ValueNotifier<PlaybackStatus> _statusNotifier =
      ValueNotifier<PlaybackStatus>(const PlaybackStatus());
  final ValueNotifier<_PlayerStageSnapshot> _stageStatusNotifier =
      ValueNotifier<_PlayerStageSnapshot>(const _PlayerStageSnapshot());
  final ValueNotifier<_GestureHudState?> _gestureHudNotifier =
      ValueNotifier<_GestureHudState?>(null);
  final ValueNotifier<_PendingSeekState?> _pendingSeekNotifier =
      ValueNotifier<_PendingSeekState?>(null);

  double _dragSeekDeltaSec = 0;
  double _rateBeforeLongPress = 1.0;
  double _volumeBeforeMute = 100.0;
  double? _lastDoubleTapDx;
  PlayerVerticalSwipeAction? _activeVerticalAction;
  double _currentBrightness = 0.5;
  double _currentVolume = 0.6;
  bool _modifiedWindowBrightness = false;

  List<SidecarSubtitleCandidate> _sidecarSubtitles =
      const <SidecarSubtitleCandidate>[];
  String? _activeSidecarPath;
  List<FileEntry> _playlist = const <FileEntry>[];
  int _playlistIndex = -1;
  bool _sheetOpen = false;

  bool get _hasDirectAssSidecar => _sidecarSubtitles.any((c) {
    if (!c.isDirectMatch) return false;
    final lower = c.entry.name.toLowerCase();
    return lower.endsWith('.ass') || lower.endsWith('.ssa');
  });

  bool get _canHotSwitchEngine {
    if (ref.read(smartPlayerBackendFactoryProvider) != null) return true;
    if (kIsWeb || !Platform.isAndroid) return false;
    return identical(
      ref.read(playerBackendFactoryProvider),
      ref.read(defaultPlayerBackendFactoryProvider),
    );
  }

  bool get _isAudio {
    final dot = _currentName.lastIndexOf('.');
    if (dot < 0 || dot == _currentName.length - 1) return false;
    return _audioExts.contains(_currentName.substring(dot + 1).toLowerCase());
  }

  String get _parentDir {
    final idx = _currentPath.lastIndexOf('/');
    if (idx <= 0) return '/';
    return _currentPath.substring(0, idx);
  }

  bool get _hasPrevEpisode => _playlistIndex > 0;
  bool get _hasNextEpisode =>
      _playlistIndex >= 0 && _playlistIndex + 1 < _playlist.length;

  @override
  void initState() {
    super.initState();
    _currentPath = widget.remotePath;
    _currentName = widget.displayName.isEmpty
        ? _fileNameOf(widget.remotePath)
        : widget.displayName;
    unawaited(_prepare());
  }

  @override
  void dispose() {
    _hudTimer?.cancel();
    _autoHideTimer?.cancel();
    _seekCommitTimer?.cancel();
    if (_modifiedWindowBrightness && !kIsWeb && Platform.isAndroid) {
      unawaited(AndroidPlatformBridge.setScreenBrightness(-1.0));
    }
    if (_isFullscreen) {
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        unawaited(
          SystemChrome.setPreferredOrientations(DeviceOrientation.values),
        );
        unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      } else {
        unawaited(WindowControlBridge.setFullscreen(enabled: false));
      }
    }
    _persistProgress(_backend?.status, force: true);
    _statusSub?.cancel();
    _backend?.dispose();
    _statusNotifier.dispose();
    _stageStatusNotifier.dispose();
    _gestureHudNotifier.dispose();
    _pendingSeekNotifier.dispose();
    _keyboardFocus.dispose();
    _topBackFocus.dispose();
    _topExternalFocus.dispose();
    _seekBarFocus.dispose();
    _playPauseFocus.dispose();
    super.dispose();
  }

  static String _fileNameOf(String path) {
    final idx = path.lastIndexOf('/');
    return idx >= 0 && idx < path.length - 1 ? path.substring(idx + 1) : path;
  }

  void _scheduleAutoHide() {
    _autoHideTimer?.cancel();
    if (_isAudio || _sheetOpen) return;
    if (_backend?.status.state != PlaybackState.playing) return;
    _autoHideTimer = Timer(const Duration(milliseconds: 3200), () {
      if (mounted &&
          !_sheetOpen &&
          _backend?.status.state == PlaybackState.playing) {
        setState(() => _controlsVisible = false);
        _keyboardFocus.requestFocus();
      }
    });
  }

  Future<void> _runModalSheet(Future<void> Function() openSheet) async {
    _autoHideTimer?.cancel();
    if (mounted) {
      setState(() => _sheetOpen = true);
    }
    try {
      await openSheet();
    } finally {
      if (mounted) {
        setState(() => _sheetOpen = false);
        _revealControls(focusDock: true);
      }
    }
  }

  void _revealControls({bool focusDock = false}) {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleAutoHide();
    if (focusDock) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controlsVisible) {
          _playPauseFocus.requestFocus();
        }
      });
    }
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
    _statusNotifier.value = status;
    final nextStage = _PlayerStageSnapshot.fromStatus(status);
    if (_stageStatusNotifier.value != nextStage) {
      _stageStatusNotifier.value = nextStage;
    }
  }

  void _attachStatusListener(PlayerBackend backend) {
    _statusSub?.cancel();
    _syncBackendStatus(backend.status);
    _statusSub = backend.statusStream.listen((status) {
      _syncBackendStatus(status);
      _persistProgress(status, force: false);
      _checkProactiveAudioFallback(backend, status);
      final prevState = _lastPlaybackState;
      _lastPlaybackState = status.state;
      if (status.state == PlaybackState.playing &&
          prevState != PlaybackState.playing &&
          _controlsVisible) {
        _scheduleAutoHide();
      } else if (status.state == PlaybackState.paused &&
          prevState != PlaybackState.paused) {
        _autoHideTimer?.cancel();
        if (mounted && !_controlsVisible) {
          setState(() => _controlsVisible = true);
        }
      }
      if (status.state == PlaybackState.completed &&
          _autoNextEnabled &&
          !_advancingEpisode &&
          _hasNextEpisode) {
        _advancingEpisode = true;
        unawaited(_switchToEpisode(_playlistIndex + 1));
      }
    });
  }

  Future<void> _hotSwitchEngine() async {
    if (_switchingEngine) return;
    final oldBackend = _backend;
    final serverId = _serverId;
    final repository = _repository;
    if (oldBackend == null || serverId == null || repository == null) return;

    final savedPos =
        _pendingSeekNotifier.value?.target ?? oldBackend.status.position;
    final wasPaused = oldBackend.status.state == PlaybackState.paused;
    final savedSidecarPath = _activeSidecarPath;
    _seekCommitTimer?.cancel();
    _pendingSeekNotifier.value = null;
    setState(() {
      _switchingEngine = true;
    });

    unawaited(_statusSub?.cancel());
    _statusSub = null;
    await oldBackend.dispose();
    if (!mounted) return;

    final nextUseMedia3 = !_activeUseMedia3;
    _activeUseMedia3 = nextUseMedia3;
    _engineLockedByUser = true;
    final newBackend = _createBackend(useMedia3: nextUseMedia3);
    _backend = newBackend;
    _lastPlaybackState = null;
    _lastCheckedAudioSig = null;
    _lastAudioTracksRef = null;
    _lastActiveAudioTrackId = null;
    _attachStatusListener(newBackend);
    setState(() {});

    try {
      final url =
          _proxyUrl ??
          await repository.resolvePlaybackUrl(
            serverId: serverId,
            path: _currentPath,
          );
      if (!mounted) return;
      await newBackend.open(url);
      if (!mounted) return;
      if (savedPos > Duration.zero) {
        await newBackend.seek(savedPos);
      }
      if (wasPaused) {
        await newBackend.pause();
      }
      if (savedSidecarPath != null) {
        final match = _sidecarSubtitles
            .where((c) => c.entry.path == savedSidecarPath)
            .firstOrNull;
        if (match != null) {
          unawaited(_attachSidecarSubtitle(match, silent: true));
        }
      }
      if (!mounted) return;
      final zh = ref.read(appStringsProvider).isZh;
      setState(() {
        _proxyUrl = url;
        _switchingEngine = false;
      });
      _showHud(
        zh
            ? (nextUseMedia3 ? '已切换至 Media3 硬解引擎' : '已切换至 libmpv 字幕引擎')
            : (nextUseMedia3
                  ? 'Switched to Media3 HW Engine'
                  : 'Switched to libmpv Subtitle Engine'),
      );
      _scheduleAutoHide();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _switchingEngine = false;
      });
    }
  }

  Future<void> _toggleFullscreen() async {
    final next = !_isFullscreen;
    setState(() => _isFullscreen = next);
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
    final strings = ref.read(appStringsProvider);
    _showHud(next ? strings.fullscreen : strings.exitFullscreen);
  }

  Future<void> _prepare() async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(() {
        _error = 'No server selected';
        _loading = false;
      });
      return;
    }
    _serverId = serverId;
    final repository = ref.read(coreRepositoryProvider);
    _repository = repository;

    // Load directory context FIRST (cache hit < 1 ms) so smart engine routing
    // knows whether a direct-match styled `.ass`/`.ssa` sidecar exists.
    await _loadDirectoryContext(serverId, repository);
    if (!mounted) return;

    unawaited(_statusSub?.cancel());
    _statusSub = null;
    await _backend?.dispose();
    if (!mounted) return;

    final pref = ref.read(playerEnginePreferenceProvider);
    final isTv = ref.read(nativeAndroidTvProvider);
    final useMedia3 = resolveSmartUseMedia3(
      preference: pref,
      isAndroidTv: isTv,
      fileName: _currentName,
      hasAssSidecar: _hasDirectAssSidecar,
    );
    _activeUseMedia3 = useMedia3;
    final backend = _createBackend(useMedia3: useMedia3);
    _backend = backend;
    _attachStatusListener(backend);

    await _openCurrentMedia(serverId, repository, backend);
  }

  void _checkProactiveAudioFallback(
    PlayerBackend backend,
    PlaybackStatus status,
  ) {
    if (status.audioTracks.isEmpty) return;
    if (identical(status.audioTracks, _lastAudioTracksRef) &&
        status.activeAudioTrackId == _lastActiveAudioTrackId) {
      return;
    }
    _lastAudioTracksRef = status.audioTracks;
    _lastActiveAudioTrackId = status.activeAudioTrackId;
    final active =
        status.audioTracks
            .where((t) => t.id == status.activeAudioTrackId)
            .firstOrNull ??
        status.audioTracks.first;
    final sig = '${active.id}|${active.codec ?? ''}|${active.title ?? ''}';
    if (sig == _lastCheckedAudioSig) return;
    _lastCheckedAudioSig = sig;

    final passthrough = ref.read(appSettingsProvider).audioPassthrough;
    if (passthrough || !PlayerErrorClassifier.isTrueHdTrack(active)) return;
    final fallback = PlayerErrorClassifier.pickFallbackAudioTrack(
      status.audioTracks,
      'truehd',
      preferredLanguage: active.language,
      excludeTrackId: active.id,
    );
    if (fallback != null && fallback.id != active.id) {
      unawaited(backend.setAudioTrack(fallback.id));
      final strings = ref.read(appStringsProvider);
      _showHud(
        strings.isZh
            ? '已自动切换兼容音轨：${fallback.displayLabel}'
            : 'Switched to compatible audio: ${fallback.displayLabel}',
      );
    }
  }

  Future<void> _loadDirectoryContext(
    String serverId,
    CoreRepository repository,
  ) async {
    final browserState = ref.read(browserProvider);
    var entries = browserState.path == _parentDir
        ? browserState.entries
        : const <FileEntry>[];

    if (entries.isEmpty) {
      try {
        final page = await repository.listDirectory(
          serverId: serverId,
          path: _parentDir,
          page: 1,
          perPage: 200,
          refresh: false,
        );
        entries = page.entries;
      } catch (_) {}
    }
    if (!mounted) return;
    _updateDirectoryDerivedState(entries);
  }

  void _updateDirectoryDerivedState(List<FileEntry> entries) {
    final sidecars = _isAudio
        ? const <SidecarSubtitleCandidate>[]
        : SidecarSubtitleMatcher.findCandidates(
            videoFileName: _currentName,
            directoryEntries: entries,
          );
    final playlist = SidecarSubtitleMatcher.siblingMediaPlaylist(
      directoryEntries: entries,
      isAudio: _isAudio,
    );
    final index = playlist.indexWhere((e) => e.path == _currentPath);
    setState(() {
      _sidecarSubtitles = sidecars;
      _playlist = playlist;
      _playlistIndex = index;
    });
  }

  Future<void> _openCurrentMedia(
    String serverId,
    CoreRepository repository,
    PlayerBackend backend,
  ) async {
    setState(() {
      _loading = true;
      _error = null;
      _activeSidecarPath = null;
      _lastSavedPositionMs = -1;
    });
    try {
      final url = await repository.resolvePlaybackUrl(
        serverId: serverId,
        path: _currentPath,
      );
      if (!mounted) return;
      await backend.open(url);
      if (!mounted) return;

      try {
        final saved = await repository.getPlaybackProgress(
          serverId: serverId,
          remotePath: _currentPath,
        );
        if (mounted && saved != null && saved.positionMs > 5000) {
          _lastSavedPositionMs = saved.positionMs;
          await backend.seek(Duration(milliseconds: saved.positionMs));
        }
      } catch (_) {}

      if (!_isAudio && _sidecarSubtitles.isNotEmpty) {
        final autoMatch = _sidecarSubtitles.where((c) => c.isDirectMatch);
        if (autoMatch.isNotEmpty) {
          unawaited(_attachSidecarSubtitle(autoMatch.first, silent: true));
        }
      }

      if (!mounted) return;
      setState(() {
        _proxyUrl = url;
        _loading = false;
        _advancingEpisode = false;
      });
      if ((const bool.fromEnvironment('ORBIS_FORCE_TV') ||
              ref.read(nativeAndroidTvProvider)) &&
          _controlsVisible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _controlsVisible && _playPauseFocus.context != null) {
            _playPauseFocus.requestFocus();
          }
        });
      }
      _scheduleAutoHide();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
        _advancingEpisode = false;
      });
    }
  }

  Future<void> _attachSidecarSubtitle(
    SidecarSubtitleCandidate candidate, {
    bool silent = false,
  }) async {
    final serverId = _serverId;
    final repository = _repository;
    final backend = _backend;
    if (serverId == null || repository == null || backend == null) return;
    try {
      final subUrl = await repository.resolvePassthroughUrl(
        serverId: serverId,
        path: candidate.entry.path,
      );
      if (!mounted) return;
      await backend.loadExternalSubtitle(
        subUrl,
        title: candidate.entry.name,
        language: candidate.languageHint,
      );
      if (!mounted) return;
      setState(() => _activeSidecarPath = candidate.entry.path);
      if (!silent) {
        _showHud(
          '${ref.read(appStringsProvider).subtitles}: ${candidate.entry.name}',
        );
      }
    } catch (_) {
      if (!silent && mounted) {
        _showHud('Failed to load subtitle');
      }
    }
  }

  Future<void> _switchToEpisode(int nextIndex) async {
    if (nextIndex < 0 || nextIndex >= _playlist.length) return;
    final serverId = _serverId;
    final repository = _repository;
    final backend = _backend;
    if (serverId == null || repository == null || backend == null) return;

    _persistProgress(backend.status, force: true);
    _seekCommitTimer?.cancel();
    _pendingSeekNotifier.value = null;
    final entry = _playlist[nextIndex];
    setState(() {
      _currentPath = entry.path;
      _currentName = entry.name;
      _playlistIndex = nextIndex;
    });
    final browserState = ref.read(browserProvider);
    if (browserState.path == _parentDir) {
      _updateDirectoryDerivedState(browserState.entries);
    }
    var activeBackend = backend;
    if (!_engineLockedByUser && _canHotSwitchEngine) {
      final desiredMedia3 = resolveSmartUseMedia3(
        preference: ref.read(playerEnginePreferenceProvider),
        isAndroidTv: ref.read(nativeAndroidTvProvider),
        fileName: _currentName,
        hasAssSidecar: _hasDirectAssSidecar,
      );
      if (desiredMedia3 != _activeUseMedia3) {
        unawaited(_statusSub?.cancel());
        _statusSub = null;
        await backend.dispose();
        if (!mounted) return;
        _activeUseMedia3 = desiredMedia3;
        activeBackend = _createBackend(useMedia3: desiredMedia3);
        _backend = activeBackend;
        _lastPlaybackState = null;
        _lastCheckedAudioSig = null;
        _lastAudioTracksRef = null;
        _lastActiveAudioTrackId = null;
        _attachStatusListener(activeBackend);
      }
    }
    await _openCurrentMedia(serverId, repository, activeBackend);
  }

  void _persistProgress(PlaybackStatus? status, {required bool force}) {
    final serverId = _serverId;
    final repository = _repository;
    if (serverId == null || repository == null || status == null) return;
    final posMs = status.position.inMilliseconds;
    final durMs = status.duration.inMilliseconds;
    if (posMs <= 0) return;
    if (!force &&
        (_lastSavedPositionMs >= 0 &&
            (posMs - _lastSavedPositionMs).abs() < 5000)) {
      return;
    }
    _lastSavedPositionMs = posMs;
    unawaited(
      repository
          .savePlaybackProgress(
            PlaybackProgress(
              serverId: serverId,
              remotePath: _currentPath,
              positionMs: posMs,
              durationMs: durMs,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          )
          .catchError((_) {}),
    );
  }

  void _showHud(
    String message, {
    bool sticky = false,
    IconData? icon,
    double? progress,
  }) {
    _hudTimer?.cancel();
    if (!mounted) return;
    _gestureHudNotifier.value = _GestureHudState(
      label: message,
      icon: icon,
      progress: progress,
    );
    if (!sticky) {
      _hudTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) {
          _gestureHudNotifier.value = null;
        }
      });
    }
  }

  void _clearGestureHud() {
    _hudTimer?.cancel();
    if (!mounted) return;
    _gestureHudNotifier.value = null;
  }

  void _toggleMute() {
    final backend = _backend;
    if (backend == null) return;
    final current = backend.status.volume;
    final zh = ref.read(appStringsProvider).isZh;
    if (current > 0.5) {
      _volumeBeforeMute = current;
      unawaited(backend.setVolume(0));
      _showHud(
        zh ? '已静音' : 'Muted',
        icon: Icons.volume_off_rounded,
        progress: 0,
      );
    } else {
      final restored = _volumeBeforeMute > 1 ? _volumeBeforeMute : 100.0;
      unawaited(backend.setVolume(restored));
      _showHud(
        '${zh ? '音量' : 'Volume'} ${restored.round()}%',
        icon: Icons.volume_up_rounded,
        progress: (restored / 100.0).clamp(0.0, 1.0),
      );
    }
  }

  void _stepSpeed(int direction) {
    final backend = _backend;
    if (backend == null) return;
    final current = backend.status.rate;
    var bestIdx = 0;
    var bestDiff = 999.0;
    for (var i = 0; i < kPlayerSpeedPresets.length; i++) {
      final diff = (kPlayerSpeedPresets[i] - current).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIdx = i;
      }
    }
    final nextIdx = (bestIdx + direction).clamp(
      0,
      kPlayerSpeedPresets.length - 1,
    );
    final nextRate = kPlayerSpeedPresets[nextIdx];
    unawaited(backend.setRate(nextRate));
    _showHud('${formatPlayerRate(nextRate)}x', icon: Icons.speed_rounded);
  }

  void _resetSpeed() {
    final backend = _backend;
    if (backend == null) return;
    unawaited(backend.setRate(1.0));
    _showHud('1.0x', icon: Icons.speed_rounded);
  }

  void _cycleSubtitleTrack() {
    final backend = _backend;
    if (backend == null || _isAudio) return;
    final status = backend.status;
    final strings = ref.read(appStringsProvider);
    final embedded = status.subtitleTracks
        .where((t) => !t.isExternal)
        .toList(growable: false);
    final totalChoices = embedded.length + _sidecarSubtitles.length;
    if (totalChoices == 0) {
      _showHud(
        strings.isZh ? '无可用字幕轨道' : 'No subtitle tracks',
        icon: Icons.subtitles_off_outlined,
      );
      return;
    }

    var currentIndex = -1; // -1 = off
    if (_activeSidecarPath != null) {
      final sidecarIdx = _sidecarSubtitles.indexWhere(
        (c) => c.entry.path == _activeSidecarPath,
      );
      if (sidecarIdx >= 0) {
        currentIndex = embedded.length + sidecarIdx;
      }
    } else if (status.activeSubtitleTrackId != null) {
      final embIdx = embedded.indexWhere(
        (t) => t.id == status.activeSubtitleTrackId,
      );
      if (embIdx >= 0) currentIndex = embIdx;
    }

    final nextIndex = currentIndex + 1;
    if (nextIndex >= totalChoices) {
      unawaited(backend.setSubtitleTrack(null));
      setState(() => _activeSidecarPath = null);
      _showHud(strings.subtitlesOff, icon: Icons.subtitles_off_outlined);
      return;
    }
    if (nextIndex < embedded.length) {
      final track = embedded[nextIndex];
      unawaited(backend.setSubtitleTrack(track.id));
      setState(() => _activeSidecarPath = null);
      _showHud(
        '${strings.subtitles}: ${track.displayLabel}',
        icon: Icons.subtitles_outlined,
      );
    } else {
      final candidate = _sidecarSubtitles[nextIndex - embedded.length];
      unawaited(_attachSidecarSubtitle(candidate));
    }
  }

  void _onVerticalDragStart(DragStartDetails details, double stageWidth) {
    final settings = ref.read(appSettingsProvider);
    final isLeftHalf = details.localPosition.dx < stageWidth / 2;
    final action = isLeftHalf
        ? settings.playerLeftSwipeAction
        : settings.playerRightSwipeAction;
    if (action == PlayerVerticalSwipeAction.off) {
      _activeVerticalAction = null;
      return;
    }
    _activeVerticalAction = action;
    if (action == PlayerVerticalSwipeAction.brightness) {
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.getScreenBrightness().then((v) {
            if (mounted && v != null && v >= 0 && v <= 1) {
              _currentBrightness = v;
            }
          }),
        );
      }
    } else if (action == PlayerVerticalSwipeAction.volume) {
      final backendVol = ((_backend?.status.volume ?? 60.0) / 100.0).clamp(
        0.0,
        1.0,
      );
      _currentVolume = backendVol;
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.getMediaVolume().then((v) {
            if (mounted && v != null && v >= 0 && v <= 1) {
              _currentVolume = v;
            }
          }),
        );
      }
    }
  }

  void _onVerticalDragUpdate(
    DragUpdateDetails details,
    double stageHeight,
    PlayerBackend backend,
  ) {
    final action = _activeVerticalAction;
    if (action == null || action == PlayerVerticalSwipeAction.off) return;
    final denom = (stageHeight * 0.65).clamp(160.0, 720.0);
    final delta = -details.delta.dy / denom;
    final zh = ref.read(appStringsProvider).isZh;

    if (action == PlayerVerticalSwipeAction.brightness) {
      _currentBrightness = (_currentBrightness + delta).clamp(0.02, 1.0);
      _modifiedWindowBrightness = true;
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(
          AndroidPlatformBridge.setScreenBrightness(_currentBrightness),
        );
      }
      _showHud(
        '${zh ? '亮度' : 'Brightness'} ${(_currentBrightness * 100).round()}%',
        sticky: true,
        icon: Icons.brightness_6_rounded,
        progress: _currentBrightness,
      );
    } else if (action == PlayerVerticalSwipeAction.volume) {
      _currentVolume = (_currentVolume + delta).clamp(0.0, 1.0);
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(AndroidPlatformBridge.setMediaVolume(_currentVolume));
      } else {
        unawaited(backend.setVolume(_currentVolume * 100.0));
      }
      _showHud(
        '${zh ? '音量' : 'Volume'} ${(_currentVolume * 100).round()}%',
        sticky: true,
        icon: _currentVolume <= 0.01
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        progress: _currentVolume,
      );
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_activeVerticalAction == null) return;
    _activeVerticalAction = null;
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _clearGestureHud();
    });
  }

  void _togglePlayPause() {
    final backend = _backend;
    if (backend == null) return;
    final zh = ref.read(appStringsProvider).isZh;
    if (backend.status.state == PlaybackState.playing) {
      unawaited(backend.pause());
      _showHud(zh ? '已暂停' : 'Paused');
    } else {
      unawaited(backend.play());
      _showHud(zh ? '继续播放' : 'Playing');
      _scheduleAutoHide();
    }
  }

  void _seekRelativeDebounced(int deltaSeconds) {
    final backend = _backend;
    if (backend == null) return;
    final status = backend.status;
    final totalMs = status.duration.inMilliseconds;
    final maxMs = totalMs > 0 ? totalMs : 3600000;
    final currentPending = _pendingSeekNotifier.value;
    final baseMs = (currentPending?.target ?? status.position).inMilliseconds;
    final targetMs = (baseMs + deltaSeconds * 1000).clamp(0, maxMs);
    final target = Duration(milliseconds: targetMs);

    _seekCommitTimer?.cancel();
    _pendingSeekNotifier.value = _PendingSeekState(
      target: target,
      deltaSeconds: (currentPending?.deltaSeconds ?? 0) + deltaSeconds,
    );

    _seekCommitTimer = Timer(const Duration(milliseconds: 450), () {
      final commitTarget = _pendingSeekNotifier.value?.target;
      final activeBackend = _backend;
      if (commitTarget != null && activeBackend != null) {
        unawaited(activeBackend.seek(commitTarget));
      }
      if (mounted) {
        _pendingSeekNotifier.value = null;
      }
    });
  }

  void _adjustVolume(double delta) {
    final backend = _backend;
    if (backend == null) return;
    final next = (backend.status.volume + delta).clamp(0.0, 100.0);
    unawaited(backend.setVolume(next));
    final zh = ref.read(appStringsProvider).isZh;
    _showHud(
      '${zh ? '音量' : 'Volume'} ${next.round()}%',
      icon: next <= 0.5 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
      progress: (next / 100.0).clamp(0.0, 1.0),
    );
  }

  void _cycleFitMode() {
    final backend = _backend;
    if (backend == null) return;
    final next = switch (backend.status.fitMode) {
      VideoFitMode.contain => VideoFitMode.cover,
      VideoFitMode.cover => VideoFitMode.fill,
      VideoFitMode.fill => VideoFitMode.contain,
    };
    unawaited(backend.setFitMode(next));
    final strings = ref.read(appStringsProvider);
    final label = switch (next) {
      VideoFitMode.contain => strings.fitContain,
      VideoFitMode.cover => strings.fitCover,
      VideoFitMode.fill => strings.fitStretch,
    };
    _showHud(label);
  }

  Future<void> _openExternally() async {
    final serverId = _serverId;
    if (serverId == null || !mounted) return;
    await SmartExternalOpener.open(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: FileEntry(
        name: _currentName,
        path: _currentPath,
        isDir: false,
        size: 0,
        modifiedAt: 0,
        fileType: _isAudio ? FileType.audio : FileType.video,
      ),
      onStatusMessage: _showHud,
    );
  }

  @override
  Widget build(BuildContext context) {
    final (shortcuts, seekStep) = ref.watch(
      appSettingsProvider.select((s) => (s.shortcuts, s.playerSeekSeconds)),
    );
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final tvHudVisible =
        isTv && _controlsVisible && !_loading && _error == null;
    SingleActivator bind(String id, LogicalKeyboardKey fallback) =>
        ShortcutMatcher.parseActivator(shortcuts[id]) ??
        SingleActivator(fallback);

    final bindings = _sheetOpen
        ? const <ShortcutActivator, VoidCallback>{}
        : <ShortcutActivator, VoidCallback>{
            bind('playPause', LogicalKeyboardKey.space): _togglePlayPause,
            const SingleActivator(LogicalKeyboardKey.mediaPlayPause):
                _togglePlayPause,
            bind('fullscreen', LogicalKeyboardKey.keyF): () =>
                unawaited(_toggleFullscreen()),
            bind('mute', LogicalKeyboardKey.keyM): _toggleMute,
            bind('prevEpisode', LogicalKeyboardKey.keyP): () {
              if (_hasPrevEpisode) {
                unawaited(_switchToEpisode(_playlistIndex - 1));
              }
            },
            bind('nextEpisode', LogicalKeyboardKey.keyN): () {
              if (_hasNextEpisode) {
                unawaited(_switchToEpisode(_playlistIndex + 1));
              }
            },
            bind('speedDown', LogicalKeyboardKey.bracketLeft): () =>
                _stepSpeed(-1),
            bind('speedUp', LogicalKeyboardKey.bracketRight): () =>
                _stepSpeed(1),
            bind('speedReset', LogicalKeyboardKey.backslash): _resetSpeed,
            bind('cycleSubtitle', LogicalKeyboardKey.keyS): _cycleSubtitleTrack,
            bind('cycleFitMode', LogicalKeyboardKey.keyA): _cycleFitMode,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (_isFullscreen) {
                unawaited(_toggleFullscreen());
              } else if (tvHudVisible) {
                _autoHideTimer?.cancel();
                setState(() => _controlsVisible = false);
                _keyboardFocus.requestFocus();
              } else {
                Navigator.of(context).maybePop();
              }
            },
            if (!tvHudVisible) ...<ShortcutActivator, VoidCallback>{
              bind('seekBack', LogicalKeyboardKey.arrowLeft): () =>
                  _seekRelativeDebounced(-seekStep),
              bind('seekForward', LogicalKeyboardKey.arrowRight): () =>
                  _seekRelativeDebounced(seekStep),
              if (isTv) ...<ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                    _revealControls(focusDock: true),
                const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                    _revealControls(focusDock: true),
                const SingleActivator(LogicalKeyboardKey.select): () {
                  _togglePlayPause();
                  _revealControls(focusDock: true);
                },
                const SingleActivator(LogicalKeyboardKey.enter): () {
                  _togglePlayPause();
                  _revealControls(focusDock: true);
                },
              } else ...<ShortcutActivator, VoidCallback>{
                bind('volumeUp', LogicalKeyboardKey.arrowUp): () =>
                    _adjustVolume(5),
                bind('volumeDown', LogicalKeyboardKey.arrowDown): () =>
                    _adjustVolume(-5),
              },
            },
          };

    return Theme(
      data: AppTheme.dark(),
      child: PopScope(
        canPop: !tvHudVisible,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && tvHudVisible) {
            _autoHideTimer?.cancel();
            setState(() => _controlsVisible = false);
            _keyboardFocus.requestFocus();
          }
        },
        child: CallbackShortcuts(
          bindings: bindings,
          child: Focus(
            focusNode: _keyboardFocus,
            autofocus: true,
            // Never allow directional traversal to escape onto the invisible root
            // keyboard wrapper while HUD controls are visible on TV.
            skipTraversal: true,
            child: Scaffold(
              backgroundColor: const Color(0xFF060911),
              body: SafeArea(
                child: _buildBody(context, isTv: isTv, seekStep: seekStep),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(PlaybackStatus status, {required bool isTv}) {
    final showEngine = _canHotSwitchEngine && !_loading && _error == null;
    final canExternal = _serverId != null;
    return PlayerTopBar(
      title: _currentName,
      status: status,
      playlistLength: _playlist.length,
      playlistIndex: _playlistIndex,
      canOpenExternally: canExternal,
      isTv: isTv,
      engineLabel: showEngine ? (_activeUseMedia3 ? 'Media3' : 'libmpv') : null,
      backFocusNode: _topBackFocus,
      externalFocusNode: _topExternalFocus,
      onFocusActivity: _scheduleAutoHide,
      onMoveDown: () {
        _scheduleAutoHide();
        if (_seekBarFocus.context != null) {
          _seekBarFocus.requestFocus();
        } else {
          _playPauseFocus.requestFocus();
        }
      },
      onOpenExternally: () => unawaited(_openExternally()),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required bool isTv,
    required int seekStep,
  }) {
    if (_loading) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const Center(
            child: CircularProgressIndicator(color: AppTheme.focusRing),
          ),
          _buildTopBar(const PlaybackStatus(), isTv: isTv),
        ],
      );
    }
    if (_error != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: AppTheme.cinemaGlass(
                enableBlur: !isTv,
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      color: Colors.redAccent,
                      size: 36,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _buildTopBar(const PlaybackStatus(), isTv: isTv),
        ],
      );
    }
    final backend = _backend;
    if (backend == null) {
      return const Center(
        child: Text(
          'No player available',
          style: TextStyle(color: Colors.white70),
        ),
      );
    }

    final hudActive = _controlsVisible && !_sheetOpen;

    return LayoutBuilder(
      builder: (context, stageConstraints) {
        final stageWidth = stageConstraints.maxWidth;
        final stageHeight = stageConstraints.maxHeight;
        final showCenterTransport = !isTv && stageWidth < 640;

        return MouseRegion(
          onHover: (_) => _revealControls(),
          onExit: (_) {
            if (!_isAudio &&
                _controlsVisible &&
                _backend?.status.state == PlaybackState.playing) {
              _autoHideTimer?.cancel();
              setState(() => _controlsVisible = false);
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  setState(() => _controlsVisible = !_controlsVisible);
                  if (_controlsVisible) _scheduleAutoHide();
                },
                onDoubleTapDown: (details) {
                  _lastDoubleTapDx = details.localPosition.dx;
                },
                onDoubleTap: () {
                  final dx = _lastDoubleTapDx;
                  if (ref.read(appSettingsProvider).playerDoubleTapSidesSeek &&
                      dx != null &&
                      stageWidth > 0) {
                    if (dx < stageWidth / 3) {
                      _seekRelativeDebounced(-seekStep);
                      return;
                    }
                    if (dx > stageWidth * 2 / 3) {
                      _seekRelativeDebounced(seekStep);
                      return;
                    }
                  }
                  _togglePlayPause();
                },
                onHorizontalDragStart: (_) => _dragSeekDeltaSec = 0,
                onHorizontalDragUpdate: (details) {
                  _dragSeekDeltaSec += details.delta.dx * 0.25;
                  final sec = _dragSeekDeltaSec.round();
                  _showHud(
                    sec >= 0 ? '+${sec}s' : '${sec}s',
                    sticky: true,
                    icon: sec >= 0
                        ? Icons.fast_forward_rounded
                        : Icons.fast_rewind_rounded,
                  );
                },
                onHorizontalDragEnd: (_) {
                  final status = backend.status;
                  final deltaMs = (_dragSeekDeltaSec * 1000).round();
                  final totalMs = status.duration.inMilliseconds;
                  final targetMs = (status.position.inMilliseconds + deltaMs)
                      .clamp(0, totalMs > 0 ? totalMs : 3600000);
                  unawaited(backend.seek(Duration(milliseconds: targetMs)));
                  _clearGestureHud();
                },
                onVerticalDragStart: (d) => _onVerticalDragStart(d, stageWidth),
                onVerticalDragUpdate: (d) =>
                    _onVerticalDragUpdate(d, stageHeight, backend),
                onVerticalDragEnd: _onVerticalDragEnd,
                onLongPressStart: (_) {
                  _rateBeforeLongPress = backend.status.rate;
                  final boostRate = ref
                      .read(appSettingsProvider)
                      .playerLongPressRate;
                  unawaited(backend.setRate(boostRate));
                  _showHud(
                    '${formatPlayerRate(boostRate)}x',
                    sticky: true,
                    icon: Icons.speed_rounded,
                  );
                },
                onLongPressEnd: (_) {
                  unawaited(backend.setRate(_rateBeforeLongPress));
                  _clearGestureHud();
                },
                child: ValueListenableBuilder<_PlayerStageSnapshot>(
                  valueListenable: _stageStatusNotifier,
                  builder: (context, stageStatus, _) =>
                      _buildStage(context, backend, stageStatus),
                ),
              ),
              if (showCenterTransport)
                ListenableBuilder(
                  listenable: Listenable.merge(<Listenable>[
                    _gestureHudNotifier,
                    _pendingSeekNotifier,
                  ]),
                  builder: (context, _) {
                    if (_gestureHudNotifier.value != null ||
                        _pendingSeekNotifier.value != null) {
                      return const SizedBox.shrink();
                    }
                    return AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: ExcludeFocus(
                        excluding: !_controlsVisible,
                        child: IgnorePointer(
                          ignoring: !_controlsVisible,
                          child: _VisibilityGatedStatusBuilder(
                            listenable: _statusNotifier,
                            active: hudActive,
                            builder: (context, status) =>
                                PlayerCenterTransportOverlay(
                                  playing:
                                      status.state == PlaybackState.playing,
                                  seekSeconds: seekStep,
                                  playlistLength: _playlist.length,
                                  hasPrevEpisode: _hasPrevEpisode,
                                  hasNextEpisode: _hasNextEpisode,
                                  onPrevEpisode: () {
                                    _scheduleAutoHide();
                                    unawaited(
                                      _switchToEpisode(_playlistIndex - 1),
                                    );
                                  },
                                  onNextEpisode: () {
                                    _scheduleAutoHide();
                                    unawaited(
                                      _switchToEpisode(_playlistIndex + 1),
                                    );
                                  },
                                  onTogglePlayPause: _togglePlayPause,
                                  onSeekBackward: () {
                                    _scheduleAutoHide();
                                    _seekRelativeDebounced(-seekStep);
                                  },
                                  onSeekForward: () {
                                    _scheduleAutoHide();
                                    _seekRelativeDebounced(seekStep);
                                  },
                                ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ValueListenableBuilder<_GestureHudState?>(
                valueListenable: _gestureHudNotifier,
                builder: (context, hud, _) {
                  if (hud == null) return const SizedBox.shrink();
                  return IgnorePointer(
                    child: Align(
                      alignment: const Alignment(0, -0.22),
                      child: PlayerGestureHudPill(
                        label: hud.label,
                        icon: hud.icon,
                        progress: hud.progress,
                      ),
                    ),
                  );
                },
              ),
              ValueListenableBuilder<_PendingSeekState?>(
                valueListenable: _pendingSeekNotifier,
                builder: (context, pendingSeek, _) {
                  if (pendingSeek == null) return const SizedBox.shrink();
                  return IgnorePointer(
                    child: Align(
                      alignment: const Alignment(0, 0.56),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: PlayerSeekPreviewBar(
                          deltaSeconds: pendingSeek.deltaSeconds,
                          target: pendingSeek.target,
                          duration: _statusNotifier.value.duration,
                        ),
                      ),
                    ),
                  );
                },
              ),
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: ExcludeFocus(
                  excluding: !hudActive,
                  child: IgnorePointer(
                    ignoring: !hudActive,
                    child: _VisibilityGatedStatusBuilder(
                      listenable: _statusNotifier,
                      active: hudActive,
                      builder: (context, status) =>
                          _buildTopBar(status, isTv: isTv),
                    ),
                  ),
                ),
              ),
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: ExcludeFocus(
                  excluding: !hudActive,
                  child: IgnorePointer(
                    ignoring: !hudActive,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: _VisibilityGatedStatusBuilder(
                        listenable: _statusNotifier,
                        active: hudActive,
                        builder: (context, status) => PlayerBottomDock(
                          backend: backend,
                          status: status,
                          isAudio: _isAudio,
                          isFullscreen: _isFullscreen,
                          isTv: isTv,
                          seekSeconds: seekStep,
                          playlistLength: _playlist.length,
                          hasPrevEpisode: _hasPrevEpisode,
                          hasNextEpisode: _hasNextEpisode,
                          activeEngineLabel: _canHotSwitchEngine
                              ? (_activeUseMedia3 ? 'Media3' : 'libmpv')
                              : null,
                          switchingEngine: _switchingEngine,
                          onHotSwitchEngine: _canHotSwitchEngine
                              ? () => unawaited(_hotSwitchEngine())
                              : null,
                          playPauseFocusNode: _playPauseFocus,
                          seekBarFocusNode: _seekBarFocus,
                          onSeekMoveUp: () {
                            _scheduleAutoHide();
                            if (_serverId != null &&
                                _topExternalFocus.context != null) {
                              _topExternalFocus.requestFocus();
                            } else if (_topBackFocus.context != null) {
                              _topBackFocus.requestFocus();
                            }
                          },
                          onStepSeek: (deltaSec) {
                            _scheduleAutoHide();
                            _seekRelativeDebounced(deltaSec);
                          },
                          onUserActivity: _scheduleAutoHide,
                          onSeek: (target) {
                            _scheduleAutoHide();
                            unawaited(backend.seek(target));
                          },
                          onSeekBackward: () {
                            _scheduleAutoHide();
                            _seekRelativeDebounced(-seekStep);
                          },
                          onSeekForward: () {
                            _scheduleAutoHide();
                            _seekRelativeDebounced(seekStep);
                          },
                          onOpenMore: () => unawaited(
                            _runModalSheet(() {
                              final strings = ref.read(appStringsProvider);
                              final compactDock =
                                  !isTv &&
                                  MediaQuery.sizeOf(context).width < 640;
                              final includeEngineInMore =
                                  _canHotSwitchEngine && compactDock;
                              return showPlayerMoreSheet(
                                context: context,
                                strings: strings,
                                status: backend.status,
                                isAudio: _isAudio,
                                seekSeconds: seekStep,
                                isTv: isTv,
                                onSelectSeekSeconds: (sec) {
                                  ref
                                      .read(appSettingsProvider.notifier)
                                      .setPlayerSeekSeconds(sec);
                                  _showHud(
                                    strings.isZh
                                        ? '快进步进：$sec秒'
                                        : 'Seek step: ${sec}s',
                                  );
                                },
                                onCycleFitMode: _cycleFitMode,
                                onToggleHwdec: (enabled) {
                                  unawaited(
                                    backend.setHardwareDecode(enabled: enabled),
                                  );
                                  _showHud(enabled ? 'HW ON' : 'SW ON');
                                },
                                activeEngineLabel: includeEngineInMore
                                    ? (_activeUseMedia3 ? 'Media3' : 'libmpv')
                                    : null,
                                switchingEngine: _switchingEngine,
                                onHotSwitchEngine: includeEngineInMore
                                    ? () => unawaited(_hotSwitchEngine())
                                    : null,
                              );
                            }),
                          ),
                          onTogglePlayPause: _togglePlayPause,
                          onPrevEpisode: () =>
                              unawaited(_switchToEpisode(_playlistIndex - 1)),
                          onNextEpisode: () =>
                              unawaited(_switchToEpisode(_playlistIndex + 1)),
                          onOpenPlaylist: () => unawaited(
                            _runModalSheet(
                              () => showPlayerPlaylistSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                playlist: _playlist,
                                playlistIndex: _playlistIndex,
                                autoNextEnabled: _autoNextEnabled,
                                isTv: isTv,
                                onAutoNextChanged: (v) =>
                                    setState(() => _autoNextEnabled = v),
                                onSelectEpisode: (idx) =>
                                    unawaited(_switchToEpisode(idx)),
                              ),
                            ),
                          ),
                          onOpenSubtitles: () => unawaited(
                            _runModalSheet(
                              () => showPlayerSubtitleSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                backend: backend,
                                status: backend.status,
                                sidecarSubtitles: _sidecarSubtitles,
                                activeSidecarPath: _activeSidecarPath,
                                isTv: isTv,
                                onClearSidecar: () =>
                                    setState(() => _activeSidecarPath = null),
                                onPickSidecar: (candidate) => unawaited(
                                  _attachSidecarSubtitle(candidate),
                                ),
                                onShowHud: _showHud,
                              ),
                            ),
                          ),
                          onOpenAudio: () => unawaited(
                            _runModalSheet(
                              () => showPlayerAudioSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                backend: backend,
                                status: backend.status,
                                isTv: isTv,
                                onShowHud: _showHud,
                              ),
                            ),
                          ),
                          onOpenSpeed: () => unawaited(
                            _runModalSheet(
                              () => showPlayerSpeedSheet(
                                context: context,
                                strings: ref.read(appStringsProvider),
                                backend: backend,
                                status: backend.status,
                                isTv: isTv,
                                onShowHud: _showHud,
                              ),
                            ),
                          ),
                          onToggleFullscreen: () =>
                              unawaited(_toggleFullscreen()),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStage(
    BuildContext context,
    PlayerBackend backend,
    _PlayerStageSnapshot stageStatus,
  ) {
    if (stageStatus.isError) {
      final strings = ref.watch(appStringsProvider);
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  color: Colors.white70,
                  size: 40,
                ),
                const SizedBox(height: 12),
                Text(
                  stageStatus.errorMessage ??
                      (strings.isZh ? '播放失败' : 'Playback error'),
                  style: const TextStyle(color: Colors.white),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: () => unawaited(_prepare()),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(strings.isZh ? '重试播放' : 'Retry'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_openExternally()),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: Text(strings.openExternalApp),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_isAudio) {
      return PlayerAudioStage(
        parentDir: _parentDir,
        parentDirName: _fileNameOf(_parentDir),
        trackName: _currentName,
      );
    }

    if (backend is MediaKitBackend) {
      return MediaKitVideoSurface(
        backend: backend,
        fitMode: stageStatus.fitMode,
      );
    }

    if (backend is Media3Backend) {
      final (subtitleScale, subtitlePos, subtitleFont) = ref.watch(
        appSettingsProvider.select(
          (s) => (s.subtitleScale, s.subtitlePos, s.subtitleFont),
        ),
      );
      return Media3VideoSurface(
        backend: backend,
        fitMode: stageStatus.fitMode,
        subtitleScale: subtitleScale,
        subtitlePos: subtitlePos,
        subtitleFont: subtitleFont,
      );
    }

    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment.center,
          radius: 0.9,
          colors: <Color>[Color(0xFF10192D), Color(0xFF060911)],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.movie_filter_outlined,
              size: 72,
              color: Colors.white.withValues(alpha: 0.24),
            ),
            const SizedBox(height: 10),
            Text(
              _currentName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.45),
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

@immutable
class _PlayerStageSnapshot {
  const _PlayerStageSnapshot({
    this.isError = false,
    this.errorMessage,
    this.fitMode = VideoFitMode.contain,
  });

  factory _PlayerStageSnapshot.fromStatus(PlaybackStatus status) {
    return _PlayerStageSnapshot(
      isError: status.state == PlaybackState.error,
      errorMessage: status.errorMessage,
      fitMode: status.fitMode,
    );
  }

  final bool isError;
  final String? errorMessage;
  final VideoFitMode fitMode;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is _PlayerStageSnapshot &&
            other.isError == isError &&
            other.errorMessage == errorMessage &&
            other.fitMode == fitMode);
  }

  @override
  int get hashCode => Object.hash(isError, errorMessage, fitMode);
}

@immutable
class _GestureHudState {
  const _GestureHudState({required this.label, this.icon, this.progress});

  final String label;
  final IconData? icon;
  final double? progress;
}

@immutable
class _PendingSeekState {
  const _PendingSeekState({required this.target, required this.deltaSeconds});

  final Duration target;
  final int deltaSeconds;
}

/// Subscribes to [listenable] only while [active] is true so auto-hidden player
/// HUD widgets perform zero rebuilds during steady-state playback.
class _VisibilityGatedStatusBuilder extends StatefulWidget {
  const _VisibilityGatedStatusBuilder({
    required this.listenable,
    required this.active,
    required this.builder,
  });

  final ValueListenable<PlaybackStatus> listenable;
  final bool active;
  final Widget Function(BuildContext context, PlaybackStatus status) builder;

  @override
  State<_VisibilityGatedStatusBuilder> createState() =>
      _VisibilityGatedStatusBuilderState();
}

class _VisibilityGatedStatusBuilderState
    extends State<_VisibilityGatedStatusBuilder> {
  late PlaybackStatus _value;

  @override
  void initState() {
    super.initState();
    _value = widget.listenable.value;
    if (widget.active) {
      widget.listenable.addListener(_onChanged);
    }
  }

  @override
  void didUpdateWidget(covariant _VisibilityGatedStatusBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    final listenableChanged = oldWidget.listenable != widget.listenable;
    final activeChanged = oldWidget.active != widget.active;
    if (listenableChanged) {
      if (oldWidget.active) {
        oldWidget.listenable.removeListener(_onChanged);
      }
      _value = widget.listenable.value;
      if (widget.active) {
        widget.listenable.addListener(_onChanged);
      }
    } else if (activeChanged) {
      if (widget.active) {
        _value = widget.listenable.value;
        widget.listenable.addListener(_onChanged);
      } else {
        widget.listenable.removeListener(_onChanged);
      }
    }
  }

  @override
  void dispose() {
    if (widget.active) {
      widget.listenable.removeListener(_onChanged);
    }
    super.dispose();
  }

  void _onChanged() {
    final next = widget.listenable.value;
    if (!identical(next, _value)) {
      setState(() => _value = next);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}
