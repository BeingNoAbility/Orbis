import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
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
import 'package:orbis/features/preview/player_providers.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Orbis Cinema Player:
/// - Auto-hiding 2B obsidian frosted top bar & bottom control dock
/// - Native `MediaKitVideoSurface` (`libmpv`) and real AndroidX `Media3VideoSurface`
/// - Keyboard shortcuts, touch/mouse gestures, long-press 2.0x boost

part 'player/media_player_engine.dart';
part 'player/media_player_gestures.dart';
part 'player/media_player_stage.dart';

/// - Auto-matched sidecar subtitles, proactive TrueHD fallback, episode playlists
class MediaPlayerPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const MediaPlayerPage({
    required this.remotePath,
    required this.displayName,
    this.serverId,
    super.key,
  });

  /// Virtual path of the media file.
  final String remotePath;

  /// Name shown in the floating top bar.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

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
  final FocusNode _anomalyExternalFocus = FocusNode(
    debugLabel: 'orbis-player-anomaly-external',
  );
  final FocusNode _anomalyDismissFocus = FocusNode(
    debugLabel: 'orbis-player-anomaly-dismiss',
  );
  final FocusNode _errorPrimaryFocus = FocusNode(
    debugLabel: 'orbis-player-error-primary',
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
  bool _autoNextEnabled = true;
  bool _advancingEpisode = false;
  int _lastSavedPositionMs = -1;
  Duration _lastKnownGoodPosition = Duration.zero;
  int _lastKnownDurationMs = 0;
  int? _externalSyncedPositionMs;
  int _externalSyncedDurationMs = 0;
  bool _awaitingExternalSeek = false;
  int _mediaEpoch = 0;
  int _verticalDragSeq = 0;
  bool _verticalDragMoved = false;
  bool _longPressActive = false;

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

  List<FileEntry> _directoryEntries = const <FileEntry>[];
  List<SidecarSubtitleCandidate> _sidecarSubtitles =
      const <SidecarSubtitleCandidate>[];
  String? _activeSidecarPath;
  List<FileEntry> _playlist = const <FileEntry>[];
  int _playlistIndex = -1;
  bool _sheetOpen = false;
  PlaybackWarningCode? _dismissedWarningCode;
  PlaybackWarningCode? _lastFocusedWarningCode;
  bool _hasErrorFocused = false;
  Duration? _pendingEngineResumePos;
  bool _pendingEngineResumeWasPaused = false;
  bool _engineResumeSeekIssued = false;

  bool get _hasVisibleAnomalyBanner {
    final stage = _stageStatusNotifier.value;
    if (stage.isError || _loading || _error != null) return false;
    final warning = stage.warning;
    if (warning == null) return false;
    return warning.code != _dismissedWarningCode;
  }

  void _dismissAnomalyBanner() {
    final code = _stageStatusNotifier.value.warning?.code;
    if (code == null) return;
    _updateState(() {
      _dismissedWarningCode = code;
    });
    _keyboardFocus.requestFocus();
    _scheduleAutoHide();
  }

  bool get _hasDirectAssSidecar => _sidecarSubtitles.any((c) {
    if (!c.isDirectMatch) return false;
    final lower = c.entry.name.toLowerCase();
    return lower.endsWith('.ass') || lower.endsWith('.ssa');
  });

  bool get _canHotSwitchEngine {
    // Android unifies onto Media3 + NextLib (libmpv is no longer bundled on Android),
    // so live hot-switching is only active when a test injects a mock smart factory.
    return ref.read(smartPlayerBackendFactoryProvider) != null;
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
    // Release decoded image buffers when leaving the player to curb TV RAM retention.
    PaintingBinding.instance.imageCache.clearLiveImages();
    _statusNotifier.dispose();
    _stageStatusNotifier.dispose();
    _gestureHudNotifier.dispose();
    _pendingSeekNotifier.dispose();
    _keyboardFocus.dispose();
    _topBackFocus.dispose();
    _topExternalFocus.dispose();
    _seekBarFocus.dispose();
    _playPauseFocus.dispose();
    _anomalyExternalFocus.dispose();
    _anomalyDismissFocus.dispose();
    _errorPrimaryFocus.dispose();
    super.dispose();
  }

  static String _fileNameOf(String path) {
    final idx = path.lastIndexOf('/');
    return idx >= 0 && idx < path.length - 1 ? path.substring(idx + 1) : path;
  }

  void _updateState(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    final (shortcuts, seekStep) = ref.watch(
      appSettingsProvider.select((s) => (s.shortcuts, s.playerSeekSeconds)),
    );
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final stageIsError = _stageStatusNotifier.value.isError;
    final hasAnomalyBanner = _hasVisibleAnomalyBanner;
    final tvHudVisible =
        isTv &&
        _controlsVisible &&
        !_loading &&
        _error == null &&
        !stageIsError;
    final tvOverlayFocused =
        isTv && (tvHudVisible || stageIsError || hasAnomalyBanner);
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
              } else if (hasAnomalyBanner) {
                _dismissAnomalyBanner();
              } else if (tvHudVisible) {
                _autoHideTimer?.cancel();
                setState(() => _controlsVisible = false);
                _keyboardFocus.requestFocus();
              } else {
                Navigator.of(context).maybePop();
              }
            },
            if (!tvOverlayFocused) ...<ShortcutActivator, VoidCallback>{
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

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Theme(
        data: AppTheme.dark(),
        child: PopScope(
          canPop: !tvHudVisible && !hasAnomalyBanner,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              if (hasAnomalyBanner) {
                _dismissAnomalyBanner();
              } else if (tvHudVisible) {
                _autoHideTimer?.cancel();
                setState(() => _controlsVisible = false);
                _keyboardFocus.requestFocus();
              }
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
      ),
    );
  }
}

class _PlayerStageSnapshot {
  const _PlayerStageSnapshot({
    this.isError = false,
    this.errorMessage,
    this.errorCategory = PlaybackErrorCategory.unknown,
    this.warning,
    this.fitMode = VideoFitMode.contain,
  });

  factory _PlayerStageSnapshot.fromStatus(PlaybackStatus status) {
    return _PlayerStageSnapshot(
      isError: status.state == PlaybackState.error,
      errorMessage: status.errorMessage,
      errorCategory: status.errorCategory,
      warning: status.warning,
      fitMode: status.fitMode,
    );
  }

  final bool isError;
  final String? errorMessage;
  final PlaybackErrorCategory errorCategory;
  final PlaybackWarning? warning;
  final VideoFitMode fitMode;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is _PlayerStageSnapshot &&
            other.isError == isError &&
            other.errorMessage == errorMessage &&
            other.errorCategory == errorCategory &&
            other.warning == warning &&
            other.fitMode == fitMode);
  }

  @override
  int get hashCode =>
      Object.hash(isError, errorMessage, errorCategory, warning, fitMode);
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
