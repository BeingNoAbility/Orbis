import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/preview/media_kit_backend.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/src/rust/models.dart';

/// Orbis Cinema Player:
/// - Auto-hiding 2B obsidian frosted top bar & bottom control dock (wakes on mouse
///   move or tap, auto-hides after 3.2s while playing).
/// - Double-click video stage to toggle Play / Pause, fullscreen toggle button &
///   `F` / `Escape` shortcut, bottom-dock Episodes playlist pill in unified dark
///   frosted style, embedded + same-directory auto-matched subtitles, audio tracks,
///   speed selector + long-press 2.0x boost.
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
  static const List<double> _speedPresets = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
  ];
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

  @override
  void initState() {
    super.initState();
    _currentPath = widget.remotePath;
    _currentName = widget.displayName.isEmpty
        ? _fileNameOf(widget.remotePath)
        : widget.displayName;
    _prepare();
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
    var backend = ref.read(playerBackendFactoryProvider)();
    if (backend.runtimeType.toString() == 'Media3Backend') {
      final settings = ref.read(appSettingsProvider);
      final codepage = ref.read(subtitleCodepageProvider);
      final font = ref.read(subtitleFontProvider);
      backend = MediaKitBackend(
        subtitleCodepage: codepage.mpvValue,
        subtitleFont: font,
        engineConfig: PlayerEngineConfig(
          hwdecMode: HwdecMode.autoCopy,
          videoQualityProfile: settings.videoQualityProfile,
          hdrToneMapping: settings.hdrToneMapping,
          audioDownmixStereo: settings.audioDownmixStereo,
          audioNightMode: settings.audioNightMode,
          audioPassthrough: settings.audioPassthrough,
          bufferMb: settings.playerBufferMb,
          subtitleScale: settings.subtitleScale,
          subtitlePos: settings.subtitlePos,
          subtitleAssOverride: settings.subtitleAssOverride,
          customMpvOptions: settings.customMpvOptions,
        ),
      );
    }
    _backend = backend;

    _statusSub = backend.statusStream.listen((status) {
      _persistProgress(status, force: false);
      // Proactive TrueHD check: if active track is TrueHD and passthrough is off,
      // automatically switch to a compatible fallback track (AC3/EAC3/AAC/FLAC).
      if (status.audioTracks.isNotEmpty) {
        final active =
            status.audioTracks
                .where((t) => t.id == status.activeAudioTrackId)
                .firstOrNull ??
            status.audioTracks.first;
        final sig = '${active.id}|${active.codec ?? ''}|${active.title ?? ''}';
        if (sig != _lastCheckedAudioSig) {
          _lastCheckedAudioSig = sig;
          final passthrough = ref.read(appSettingsProvider).audioPassthrough;
          if (!passthrough) {
            if (PlayerErrorClassifier.isTrueHdTrack(active)) {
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
          }
        }
      }
      final prevState = _lastPlaybackState;
      _lastPlaybackState = status.state;
      // Only start auto-hide when transitioning INTO playing (never reset on 200ms ticks!).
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

  Future<void> _loadDirectoryContext(
    String serverId,
    CoreRepository repository,
  ) async {
    final browserState = ref.read(browserProvider);
    List<FileEntry> entries = browserState.path == _parentDir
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
      final subUrl = await repository.resolvePlaybackUrl(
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
      setState(() {
        _activeSidecarPath = candidate.entry.path;
      });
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

  bool get _hasPrevEpisode => _playlistIndex > 0;
  bool get _hasNextEpisode =>
      _playlistIndex >= 0 && _playlistIndex + 1 < _playlist.length;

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

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return Stack(
        fit: StackFit.expand,
        children: [
          const Center(
            child: CircularProgressIndicator(color: AppTheme.focusRing),
          ),
          _buildTopBar(context, const PlaybackStatus()),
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
          _buildTopBar(context, const PlaybackStatus()),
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
              // 1. Full-bleed Video or Ambient Audio Stage + Gestures
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  setState(() => _controlsVisible = !_controlsVisible);
                  if (_controlsVisible) _scheduleAutoHide();
                },
                onDoubleTap: _togglePlayPause,
                onHorizontalDragStart: (_) {
                  _dragSeekDeltaSec = 0;
                },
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

              // 2. Center Gesture / Action HUD Pill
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

              // 3. Floating 2B Frosted Top Bar (Auto-hides cleanly)
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: _buildTopBar(context, status),
                ),
              ),

              // 4. Floating 2B Frosted Bottom Control Dock (Auto-hides cleanly)
              AnimatedOpacity(
                opacity: _controlsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: _buildBottomDock(context, backend, status),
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
      return _buildAudioStage(context);
    }

    if (backend is MediaKitBackend) {
      return MediaKitVideoSurface(backend: backend, fitMode: status.fitMode);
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

  Widget _buildAudioStage(BuildContext context) {
    final folderEntry = FileEntry(
      name: _fileNameOf(_parentDir),
      path: _parentDir,
      isDir: true,
      size: 0,
      modifiedAt: 0,
      fileType: FileType.directory,
    );
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color(0xFF0B1324),
            Color(0xFF0E1B2A),
            Color(0xFF14182B),
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 210,
              height: 210,
              child: EntryArtwork(
                entry: folderEntry,
                borderRadius: AppTheme.radiusXl,
                darkFallback: true,
              ),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                _currentName,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _parentDir,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.55),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, PlaybackStatus status) {
    final strings = ref.watch(appStringsProvider);
    final hasActiveSub = status.activeSubtitleTrackId != null;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        child: AppTheme.cinemaGlass(
          borderRadius: AppTheme.radiusLg,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: strings.back,
                color: Colors.white,
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _currentName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    Row(
                      children: [
                        if (_playlist.length > 1 && _playlistIndex >= 0)
                          _TopChip(
                            label:
                                '${_playlistIndex + 1} / ${_playlist.length}',
                          ),
                        if (hasActiveSub) ...[
                          const SizedBox(width: 6),
                          const _TopChip(label: 'SUB', accent: true),
                        ],
                        if (status.rate != 1.0) ...[
                          const SizedBox(width: 6),
                          _TopChip(
                            label: '${_formatRate(status.rate)}x',
                            accent: true,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: strings.openExternalApp,
                color: Colors.white,
                onPressed: _proxyUrl == null ? null : _openExternally,
                icon: const Icon(Icons.open_in_new_rounded, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomDock(
    BuildContext context,
    PlayerBackend backend,
    PlaybackStatus status,
  ) {
    final strings = ref.watch(appStringsProvider);
    final total = status.duration.inMilliseconds;
    final position = status.position.inMilliseconds.clamp(
      0,
      total == 0 ? 1 : total,
    );
    final playing = status.state == PlaybackState.playing;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: AppTheme.cinemaGlass(
        borderRadius: AppTheme.radiusLg,
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  _formatDuration(status.position),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3.5,
                      activeTrackColor: AppTheme.focusRing,
                      inactiveTrackColor: Colors.white.withValues(alpha: 0.2),
                      thumbColor: Colors.white,
                      overlayColor: AppTheme.focusRing.withValues(alpha: 0.22),
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                    ),
                    child: Slider(
                      value: total == 0 ? 0 : position.toDouble(),
                      max: total == 0 ? 1 : total.toDouble(),
                      onChanged: (value) {
                        _scheduleAutoHide();
                        backend.seek(Duration(milliseconds: value.round()));
                      },
                    ),
                  ),
                ),
                Text(
                  _formatDuration(status.duration),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            LayoutBuilder(
              builder: (context, constraints) {
                final controls = <Widget>[
                  if (_playlist.length > 1)
                    IconButton(
                      tooltip: strings.isZh ? '上一集' : 'Previous episode',
                      color: _hasPrevEpisode ? Colors.white : Colors.white30,
                      onPressed: _hasPrevEpisode
                          ? () => _switchToEpisode(_playlistIndex - 1)
                          : null,
                      icon: const Icon(Icons.skip_previous_rounded),
                    ),
                  Material(
                    color: AppTheme.seed.withValues(alpha: 0.86),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: 0.24),
                      ),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      onTap: _togglePlayPause,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          color: Colors.white,
                          size: 24,
                        ),
                      ),
                    ),
                  ),
                  if (_playlist.length > 1)
                    IconButton(
                      tooltip: strings.isZh ? '下一集' : 'Next episode',
                      color: _hasNextEpisode ? Colors.white : Colors.white30,
                      onPressed: _hasNextEpisode
                          ? () => _switchToEpisode(_playlistIndex + 1)
                          : null,
                      icon: const Icon(Icons.skip_next_rounded),
                    ),
                  const SizedBox(width: 8),
                  if (_playlist.length > 1) ...[
                    _DockPill(
                      icon: Icons.playlist_play_rounded,
                      label: strings.episodes,
                      onTap: () => _showPlaylistSheet(context),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (!_isAudio) ...[
                    _DockPill(
                      icon: Icons.subtitles_outlined,
                      label: strings.subtitles,
                      active: status.activeSubtitleTrackId != null,
                      onTap: () async {
                        await _showSubtitleSheet(context, backend, status);
                        if (mounted) _revealControls();
                      },
                    ),
                    const SizedBox(width: 8),
                  ],
                  _DockPill(
                    icon: Icons.audiotrack_outlined,
                    label: strings.audioTrack,
                    active: status.audioTracks.length > 1,
                    onTap: () async {
                      await _showAudioSheet(context, backend, status);
                      if (mounted) _revealControls();
                    },
                  ),
                  const SizedBox(width: 8),
                  _DockPill(
                    icon: Icons.speed_rounded,
                    label: '${_formatRate(status.rate)}x',
                    active: status.rate != 1.0,
                    onTap: () async {
                      await _showSpeedSheet(context, backend, status);
                      if (mounted) _revealControls();
                    },
                  ),
                  if (!_isAudio) ...[
                    const SizedBox(width: 8),
                    _DockPill(
                      icon: Icons.aspect_ratio_rounded,
                      label: switch (status.fitMode) {
                        VideoFitMode.contain => strings.fitContain,
                        VideoFitMode.cover => strings.fitCover,
                        VideoFitMode.fill => strings.fitStretch,
                      },
                      onTap: _cycleFitMode,
                    ),
                  ],
                  const SizedBox(width: 8),
                  _DockPill(
                    icon: Icons.memory_rounded,
                    label: status.hardwareDecode ? 'HW' : 'SW',
                    active: status.hardwareDecode,
                    tooltip: strings.isZh
                        ? '切换硬件解码'
                        : 'Toggle hardware decoding',
                    onTap: () {
                      final next = !status.hardwareDecode;
                      unawaited(backend.setHardwareDecode(enabled: next));
                      _showHud(next ? 'HW ON' : 'SW ON');
                    },
                  ),
                  const SizedBox(width: 8),
                  _DockPill(
                    icon: _isFullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    label: _isFullscreen
                        ? strings.exitFullscreen
                        : strings.fullscreen,
                    active: _isFullscreen,
                    onTap: () => unawaited(_toggleFullscreen()),
                  ),
                ];
                if (constraints.maxWidth < 560) {
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: controls
                        .where((w) => w is! SizedBox)
                        .toList(growable: false),
                  );
                }
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: controls),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSubtitleSheet(
    BuildContext context,
    PlayerBackend backend,
    PlaybackStatus status,
  ) async {
    final strings = ref.read(appStringsProvider);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final embedded = status.subtitleTracks
            .where((t) => !t.isExternal)
            .toList(growable: false);
        return Padding(
          padding: const EdgeInsets.all(12),
          child: AppTheme.cinemaGlass(
            borderRadius: AppTheme.radiusXl,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: ListView(
              shrinkWrap: true,
              children: [
                Row(
                  children: [
                    Text(
                      strings.subtitles,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    _DelayStepper(
                      delay: status.subtitleDelay,
                      onChanged: (next) {
                        unawaited(backend.setSubtitleDelay(next));
                        Navigator.of(sheetCtx).pop();
                        _showHud(
                          '${(next.inMilliseconds / 1000).toStringAsFixed(1)}s',
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                  leading: const Icon(
                    Icons.subtitles_off_outlined,
                    color: Colors.white70,
                  ),
                  title: Text(
                    strings.subtitlesOff,
                    style: const TextStyle(color: Colors.white),
                  ),
                  trailing: status.activeSubtitleTrackId == null
                      ? const Icon(Icons.check, color: AppTheme.focusRing)
                      : null,
                  onTap: () {
                    unawaited(backend.setSubtitleTrack(null));
                    setState(() => _activeSidecarPath = null);
                    Navigator.of(sheetCtx).pop();
                  },
                ),
                if (embedded.isNotEmpty) ...[
                  _SheetSection(strings.embeddedTracks),
                  for (final track in embedded)
                    ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      leading: const Icon(
                        Icons.closed_caption_outlined,
                        color: Colors.white70,
                      ),
                      title: Text(
                        track.displayLabel,
                        style: const TextStyle(color: Colors.white),
                      ),
                      trailing: status.activeSubtitleTrackId == track.id
                          ? const Icon(Icons.check, color: AppTheme.focusRing)
                          : null,
                      onTap: () {
                        unawaited(backend.setSubtitleTrack(track.id));
                        setState(() => _activeSidecarPath = null);
                        Navigator.of(sheetCtx).pop();
                      },
                    ),
                ],
                if (_sidecarSubtitles.isNotEmpty) ...[
                  _SheetSection(strings.sidecarSubtitles),
                  for (final candidate in _sidecarSubtitles)
                    ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      leading: Icon(
                        Icons.description_outlined,
                        color: candidate.isDirectMatch
                            ? AppTheme.accent
                            : Colors.white60,
                      ),
                      title: Text(
                        candidate.entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                      trailing: _activeSidecarPath == candidate.entry.path
                          ? const Icon(Icons.check, color: AppTheme.focusRing)
                          : null,
                      onTap: () {
                        Navigator.of(sheetCtx).pop();
                        unawaited(_attachSidecarSubtitle(candidate));
                      },
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showAudioSheet(
    BuildContext context,
    PlayerBackend backend,
    PlaybackStatus status,
  ) async {
    final strings = ref.read(appStringsProvider);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return Padding(
          padding: const EdgeInsets.all(12),
          child: AppTheme.cinemaGlass(
            borderRadius: AppTheme.radiusXl,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: ListView(
              shrinkWrap: true,
              children: [
                Text(
                  strings.audioTrack,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                if (status.audioTracks.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      strings.isZh ? '默认音轨' : 'Default audio stream',
                      style: const TextStyle(color: Colors.white60),
                    ),
                  )
                else
                  for (final track in status.audioTracks)
                    ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      leading: const Icon(
                        Icons.graphic_eq_rounded,
                        color: Colors.white70,
                      ),
                      title: Text(
                        track.displayLabel,
                        style: const TextStyle(color: Colors.white),
                      ),
                      trailing: status.activeAudioTrackId == track.id
                          ? const Icon(Icons.check, color: AppTheme.focusRing)
                          : null,
                      onTap: () {
                        unawaited(backend.setAudioTrack(track.id));
                        Navigator.of(sheetCtx).pop();
                        _showHud(track.displayLabel);
                      },
                    ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showSpeedSheet(
    BuildContext context,
    PlayerBackend backend,
    PlaybackStatus status,
  ) async {
    final strings = ref.read(appStringsProvider);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return Padding(
          padding: const EdgeInsets.all(12),
          child: AppTheme.cinemaGlass(
            borderRadius: AppTheme.radiusXl,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.playbackSpeed,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final speed in _speedPresets)
                      ChoiceChip(
                        label: Text('${_formatRate(speed)}x'),
                        selected: (status.rate - speed).abs() < 0.01,
                        selectedColor: AppTheme.seed,
                        backgroundColor: Colors.white.withValues(alpha: 0.08),
                        labelStyle: const TextStyle(color: Colors.white),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                        ),
                        onSelected: (_) {
                          unawaited(backend.setRate(speed));
                          Navigator.of(sheetCtx).pop();
                          _showHud('${_formatRate(speed)}x');
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _showPlaylistSheet(BuildContext context) async {
    final strings = ref.read(appStringsProvider);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return Padding(
          padding: const EdgeInsets.all(12),
          child: AppTheme.cinemaGlass(
            borderRadius: AppTheme.radiusXl,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.playlist_play_rounded,
                      color: AppTheme.focusRing,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${strings.playlist} (${_playlist.length})',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      strings.autoNext,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                    Switch(
                      value: _autoNextEnabled,
                      onChanged: (v) {
                        setState(() => _autoNextEnabled = v);
                        Navigator.of(sheetCtx).pop();
                      },
                    ),
                  ],
                ),
                Divider(color: Colors.white.withValues(alpha: 0.10)),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _playlist.length,
                    itemBuilder: (_, idx) {
                      final item = _playlist[idx];
                      final active = idx == _playlistIndex;
                      return Container(
                        margin: const EdgeInsets.symmetric(vertical: 2),
                        decoration: BoxDecoration(
                          color: active
                              ? AppTheme.seed.withValues(alpha: 0.24)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                        ),
                        child: ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppTheme.radiusMd,
                            ),
                          ),
                          leading: Text(
                            '${idx + 1}',
                            style: TextStyle(
                              color: active
                                  ? AppTheme.focusRing
                                  : Colors.white54,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          title: Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: active ? Colors.white : Colors.white70,
                              fontWeight: active
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          trailing: active
                              ? const Icon(
                                  Icons.play_arrow_rounded,
                                  color: AppTheme.focusRing,
                                )
                              : null,
                          onTap: () {
                            Navigator.of(sheetCtx).pop();
                            unawaited(_switchToEpisode(idx));
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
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

  static String _formatRate(double rate) {
    if (rate == rate.roundToDouble()) return rate.toStringAsFixed(1);
    return rate.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
  }

  static String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }
}

class _TopChip extends StatelessWidget {
  const _TopChip({required this.label, this.accent = false});

  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 2),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: accent
            ? AppTheme.accent.withValues(alpha: 0.25)
            : Colors.white.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent ? AppTheme.accent : Colors.white70,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _DockPill extends StatelessWidget {
  const _DockPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final pill = Material(
      color: active
          ? AppTheme.focusRing.withValues(alpha: 0.22)
          : Colors.white.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            border: Border.all(
              color: active
                  ? AppTheme.focusRing.withValues(alpha: 0.55)
                  : Colors.white.withValues(alpha: 0.12),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 16,
                color: active ? AppTheme.focusRing : Colors.white70,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: pill) : pill;
  }
}

class _SheetSection extends StatelessWidget {
  const _SheetSection(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Text(
        title,
        style: const TextStyle(
          color: AppTheme.focusRing,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _DelayStepper extends StatelessWidget {
  const _DelayStepper({required this.delay, required this.onChanged});

  final Duration delay;
  final ValueChanged<Duration> onChanged;

  @override
  Widget build(BuildContext context) {
    final sec = (delay.inMilliseconds / 1000.0).toStringAsFixed(1);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '-0.5s',
          visualDensity: VisualDensity.compact,
          color: Colors.white70,
          icon: const Icon(Icons.remove_circle_outline, size: 18),
          onPressed: () => onChanged(delay - const Duration(milliseconds: 500)),
        ),
        Text(
          '${delay.inMilliseconds >= 0 ? '+' : ''}${sec}s',
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
        IconButton(
          tooltip: '+0.5s',
          visualDensity: VisualDensity.compact,
          color: Colors.white70,
          icon: const Icon(Icons.add_circle_outline, size: 18),
          onPressed: () => onChanged(delay + const Duration(milliseconds: 500)),
        ),
      ],
    );
  }
}
