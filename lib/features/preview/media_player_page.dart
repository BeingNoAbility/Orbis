import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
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
  final FocusNode _keyboardFocus = FocusNode(debugLabel: 'orbis-player-keys');

  late String _currentPath;
  late String _currentName;
  String? _serverId;
  String? _proxyUrl;
  String? _error;
  bool _loading = true;
  bool _controlsVisible = true;
  bool _isFullscreen = false;
  PlaybackState? _lastPlaybackState;
  String? _lastCheckedAudioSig;
  bool _autoNextEnabled = true;
  bool _advancingEpisode = false;
  int _lastSavedPositionMs = -1;

  String? _gestureHud;
  double _dragSeekDeltaSec = 0;
  double _rateBeforeLongPress = 1.0;

  List<SidecarSubtitleCandidate> _sidecarSubtitles =
      const <SidecarSubtitleCandidate>[];
  String? _activeSidecarPath;
  List<FileEntry> _playlist = const <FileEntry>[];
  int _playlistIndex = -1;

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
    _keyboardFocus.dispose();
    super.dispose();
  }

  static String _fileNameOf(String path) {
    final idx = path.lastIndexOf('/');
    return idx >= 0 && idx < path.length - 1 ? path.substring(idx + 1) : path;
  }

  void _scheduleAutoHide() {
    _autoHideTimer?.cancel();
    if (_isAudio) return;
    if (_backend?.status.state != PlaybackState.playing) return;
    _autoHideTimer = Timer(const Duration(milliseconds: 3200), () {
      if (mounted && _backend?.status.state == PlaybackState.playing) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _revealControls() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleAutoHide();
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
    await _statusSub?.cancel();
    await _backend?.dispose();
    final backend = ref.read(playerBackendFactoryProvider)();
    _backend = backend;

    _statusSub = backend.statusStream.listen((status) {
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

    await _loadDirectoryContext(serverId, repository);
    await _openCurrentMedia(serverId, repository, backend);
  }

  void _checkProactiveAudioFallback(
    PlayerBackend backend,
    PlaybackStatus status,
  ) {
    if (status.audioTracks.isEmpty) return;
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
    await _openCurrentMedia(serverId, repository, backend);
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

  void _showHud(String message, {bool sticky = false}) {
    _hudTimer?.cancel();
    if (!mounted) return;
    setState(() => _gestureHud = message);
    if (!sticky) {
      _hudTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) setState(() => _gestureHud = null);
      });
    }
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

  void _seekRelative(int deltaSeconds) {
    final backend = _backend;
    if (backend == null) return;
    final status = backend.status;
    final totalMs = status.duration.inMilliseconds;
    final targetMs = (status.position.inMilliseconds + deltaSeconds * 1000)
        .clamp(0, totalMs > 0 ? totalMs : 3600000);
    unawaited(backend.seek(Duration(milliseconds: targetMs)));
    _showHud(deltaSeconds >= 0 ? '+${deltaSeconds}s' : '${deltaSeconds}s');
  }

  void _adjustVolume(double delta) {
    final backend = _backend;
    if (backend == null) return;
    final next = (backend.status.volume + delta).clamp(0.0, 100.0);
    unawaited(backend.setVolume(next));
    final zh = ref.read(appStringsProvider).isZh;
    _showHud('${zh ? '音量' : 'Volume'} ${next.round()}%');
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
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    _showHud(
      strings.isZh
          ? '正在缓存到本地（详见传输进度），完成后自动调用本机播放器…'
          : 'Caching locally (see Transfers), opening native app when ready…',
    );
    try {
      final localPath = await NativeFileBridge.cacheViaTransferQueue(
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
      );
      final ok = await NativeFileBridge.openWithNativeApp(localPath);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.isZh
                  ? '无法调用系统默认应用打开此文件'
                  : 'Could not launch a native external app',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final shortcuts = ref.watch(appSettingsProvider).shortcuts;
    SingleActivator bind(String id, LogicalKeyboardKey fallback) =>
        ShortcutMatcher.parseActivator(shortcuts[id]) ??
        SingleActivator(fallback);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        bind('playPause', LogicalKeyboardKey.space): _togglePlayPause,
        bind('fullscreen', LogicalKeyboardKey.keyF): () =>
            unawaited(_toggleFullscreen()),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_isFullscreen) {
            unawaited(_toggleFullscreen());
          } else {
            Navigator.of(context).maybePop();
          }
        },
        bind('seekBack', LogicalKeyboardKey.arrowLeft): () =>
            _seekRelative(-10),
        bind('seekForward', LogicalKeyboardKey.arrowRight): () =>
            _seekRelative(10),
        bind('volumeUp', LogicalKeyboardKey.arrowUp): () => _adjustVolume(5),
        bind('volumeDown', LogicalKeyboardKey.arrowDown): () =>
            _adjustVolume(-5),
      },
      child: Focus(
        focusNode: _keyboardFocus,
        autofocus: true,
        child: Scaffold(
          backgroundColor: const Color(0xFF060911),
          body: SafeArea(child: _buildBody(context)),
        ),
      ),
    );
  }

  Widget _buildTopBar(PlaybackStatus status) {
    return PlayerTopBar(
      title: _currentName,
      status: status,
      playlistLength: _playlist.length,
      playlistIndex: _playlistIndex,
      canOpenExternally: _proxyUrl != null,
      onOpenExternally: () => unawaited(_openExternally()),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const Center(
            child: CircularProgressIndicator(color: AppTheme.focusRing),
          ),
          _buildTopBar(const PlaybackStatus()),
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
          _buildTopBar(const PlaybackStatus()),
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

    return StreamBuilder<PlaybackStatus>(
      stream: backend.statusStream,
      initialData: backend.status,
      builder: (context, snapshot) {
        final status = snapshot.data ?? backend.status;
        final strings = ref.watch(appStringsProvider);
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
                onDoubleTap: _togglePlayPause,
                onHorizontalDragStart: (_) => _dragSeekDeltaSec = 0,
                onHorizontalDragUpdate: (details) {
                  _dragSeekDeltaSec += details.delta.dx * 0.25;
                  final sec = _dragSeekDeltaSec.round();
                  _showHud(sec >= 0 ? '+${sec}s' : '${sec}s', sticky: true);
                },
                onHorizontalDragEnd: (_) {
                  final deltaMs = (_dragSeekDeltaSec * 1000).round();
                  final totalMs = status.duration.inMilliseconds;
                  final targetMs = (status.position.inMilliseconds + deltaMs)
                      .clamp(0, totalMs > 0 ? totalMs : 3600000);
                  unawaited(backend.seek(Duration(milliseconds: targetMs)));
                  setState(() => _gestureHud = null);
                },
                onLongPressStart: (_) {
                  _rateBeforeLongPress = status.rate;
                  unawaited(backend.setRate(2.0));
                  _showHud('2.0x', sticky: true);
                },
                onLongPressEnd: (_) {
                  unawaited(backend.setRate(_rateBeforeLongPress));
                  setState(() => _gestureHud = null);
                },
                child: _buildStage(context, backend, status),
              ),
              if (_gestureHud != null)
                IgnorePointer(
                  child: Center(
                    child: AppTheme.cinemaGlass(
                      borderRadius: AppTheme.radiusXl,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                      child: Text(
                        _gestureHud!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ),
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: _buildTopBar(status),
                ),
              ),
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: PlayerBottomDock(
                      backend: backend,
                      status: status,
                      isAudio: _isAudio,
                      isFullscreen: _isFullscreen,
                      playlistLength: _playlist.length,
                      hasPrevEpisode: _hasPrevEpisode,
                      hasNextEpisode: _hasNextEpisode,
                      onSeek: (target) {
                        _scheduleAutoHide();
                        unawaited(backend.seek(target));
                      },
                      onTogglePlayPause: _togglePlayPause,
                      onPrevEpisode: () =>
                          unawaited(_switchToEpisode(_playlistIndex - 1)),
                      onNextEpisode: () =>
                          unawaited(_switchToEpisode(_playlistIndex + 1)),
                      onOpenPlaylist: () => unawaited(
                        showPlayerPlaylistSheet(
                          context: context,
                          strings: strings,
                          playlist: _playlist,
                          playlistIndex: _playlistIndex,
                          autoNextEnabled: _autoNextEnabled,
                          onAutoNextChanged: (v) =>
                              setState(() => _autoNextEnabled = v),
                          onSelectEpisode: (idx) =>
                              unawaited(_switchToEpisode(idx)),
                        ),
                      ),
                      onOpenSubtitles: () async {
                        await showPlayerSubtitleSheet(
                          context: context,
                          strings: strings,
                          backend: backend,
                          status: status,
                          sidecarSubtitles: _sidecarSubtitles,
                          activeSidecarPath: _activeSidecarPath,
                          onClearSidecar: () =>
                              setState(() => _activeSidecarPath = null),
                          onPickSidecar: (candidate) =>
                              unawaited(_attachSidecarSubtitle(candidate)),
                          onShowHud: _showHud,
                        );
                        if (mounted) _revealControls();
                      },
                      onOpenAudio: () async {
                        await showPlayerAudioSheet(
                          context: context,
                          strings: strings,
                          backend: backend,
                          status: status,
                          onShowHud: _showHud,
                        );
                        if (mounted) _revealControls();
                      },
                      onOpenSpeed: () async {
                        await showPlayerSpeedSheet(
                          context: context,
                          strings: strings,
                          backend: backend,
                          status: status,
                          onShowHud: _showHud,
                        );
                        if (mounted) _revealControls();
                      },
                      onCycleFitMode: _cycleFitMode,
                      onToggleHwdec: (enabled) =>
                          _showHud(enabled ? 'HW ON' : 'SW ON'),
                      onToggleFullscreen: () => unawaited(_toggleFullscreen()),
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
    PlaybackStatus status,
  ) {
    if (status.state == PlaybackState.error) {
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
                  status.errorMessage ??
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
      return MediaKitVideoSurface(backend: backend, fitMode: status.fitMode);
    }

    if (backend is Media3Backend) {
      final settings = ref.watch(appSettingsProvider);
      return Media3VideoSurface(
        backend: backend,
        fitMode: status.fitMode,
        subtitleScale: settings.subtitleScale,
        subtitlePos: settings.subtitlePos,
        subtitleFont: settings.subtitleFont,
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
