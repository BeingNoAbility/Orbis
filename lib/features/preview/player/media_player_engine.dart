part of '../media_player_page.dart';

/// Backend lifecycle, engine hot-switch, episode switching, subtitles, and progress persistence.
extension _MediaPlayerEngine on _MediaPlayerPageState {
  void _scheduleAutoHide() {
    _autoHideTimer?.cancel();
    if (_isAudio || _sheetOpen) return;
    if (_backend?.status.state != PlaybackState.playing) return;
    _autoHideTimer = Timer(const Duration(milliseconds: 3200), () {
      if (mounted &&
          !_sheetOpen &&
          _backend?.status.state == PlaybackState.playing) {
        _updateState(() => _controlsVisible = false);
        _keyboardFocus.requestFocus();
      }
    });
  }

  Future<void> _runModalSheet(Future<void> Function() openSheet) async {
    _autoHideTimer?.cancel();
    if (mounted) {
      _updateState(() => _sheetOpen = true);
    }
    try {
      await openSheet();
    } finally {
      if (mounted) {
        _updateState(() => _sheetOpen = false);
        _revealControls(focusDock: true);
      }
    }
  }

  void _revealControls({bool focusDock = false}) {
    if (!_controlsVisible) {
      _updateState(() => _controlsVisible = true);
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
      // Apply deferred engine-switch resume once the new demuxer (especially
      // libmpv) reports a valid duration or begins playback, so seek() is never
      // silently dropped before stream headers finish parsing.
      final pendingResume = _pendingEngineResumePos;
      if (pendingResume != null &&
          (status.duration > Duration.zero ||
              status.state == PlaybackState.playing)) {
        final wasPaused = _pendingEngineResumeWasPaused;
        _pendingEngineResumePos = null;
        _pendingEngineResumeWasPaused = false;
        unawaited(() async {
          await backend.seek(pendingResume);
          if (wasPaused) {
            await backend.pause();
          } else if (backend.status.state != PlaybackState.playing) {
            await backend.play();
          }
        }());
      }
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
          _updateState(() => _controlsVisible = true);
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
    _updateState(() {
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
    _updateState(() {});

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
        if (newBackend.status.duration > Duration.zero) {
          await newBackend.seek(savedPos);
          if (wasPaused) {
            await newBackend.pause();
          } else if (newBackend.status.state != PlaybackState.playing) {
            await newBackend.play();
          }
        } else {
          // Defer seek until demuxer header/duration arrives in _attachStatusListener.
          _pendingEngineResumePos = savedPos;
          _pendingEngineResumeWasPaused = wasPaused;
          if (!wasPaused) {
            await newBackend.play();
          }
        }
      } else if (wasPaused) {
        await newBackend.pause();
      } else if (newBackend.status.state != PlaybackState.playing) {
        await newBackend.play();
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
      _updateState(() {
        _proxyUrl = url;
        _switchingEngine = false;
      });
      _showHud(
        nextUseMedia3
            ? (AppStrings.l10nFor(zh).switchedToMedia3HwEngine)
            : (AppStrings.l10nFor(zh).switchedToLibmpvSubtitleEngine),
      );
      _scheduleAutoHide();
    } catch (error) {
      if (!mounted) return;
      _updateState(() {
        _error = error.toString();
        _switchingEngine = false;
      });
    }
  }

  Future<void> _toggleFullscreen() async {
    final next = !_isFullscreen;
    _updateState(() => _isFullscreen = next);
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
      _updateState(() {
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
        strings.l10n.switchedToCompatibleAudio(fallback.displayLabel),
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
    _updateState(() {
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
    _updateState(() {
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
      _updateState(() {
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
      _updateState(() {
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
      _updateState(() => _activeSidecarPath = candidate.entry.path);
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
    _updateState(() {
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

}
