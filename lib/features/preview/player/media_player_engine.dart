part of '../media_player_page.dart';

/// Backend lifecycle, engine hot-switch, episode switching, subtitles, and progress persistence.
extension _MediaPlayerEngine on _MediaPlayerPageState {
  void _scheduleAutoHide() {
    _autoHideTimer?.cancel();
    if (_isAudio || _sheetOpen || _hasVisibleAnomalyBanner) return;
    // Note: Do NOT gate auto-hide on `MediaQuery.accessibleNavigationOf(context)`:
    // Android TV OEMs (TCL, Xiaomi, Hisense, etc.) and Android password managers
    // commonly enable a system AccessibilityService (`accessibility_enabled=1`)
    // without TalkBack touch-exploration, which previously prevented the TV
    // playback HUD from ever auto-hiding over movies.
    if (_backend?.status.state != PlaybackState.playing) return;
    _autoHideTimer = Timer(const Duration(milliseconds: 3200), () {
      if (mounted &&
          !_sheetOpen &&
          !_hasVisibleAnomalyBanner &&
          _backend?.status.state == PlaybackState.playing) {
        _updateState(() => _controlsVisible = false);
        _keyboardFocus.requestFocus();
      }
    });
  }

  Future<void> _runModalSheet(Future<void> Function() openSheet) async {
    _autoHideTimer?.cancel();
    final returnFocus = FocusManager.instance.primaryFocus;
    if (mounted) {
      _updateState(() => _sheetOpen = true);
    }
    try {
      await openSheet();
    } finally {
      if (mounted) {
        _updateState(() => _sheetOpen = false);
        _revealControls(focusDock: true, preferredFocus: returnFocus);
      }
    }
  }

  void _revealControls({bool focusDock = false, FocusNode? preferredFocus}) {
    if (!_controlsVisible) {
      _updateState(() => _controlsVisible = true);
    }
    _scheduleAutoHide();
    if (focusDock) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controlsVisible) return;
        if (preferredFocus != null &&
            preferredFocus != _keyboardFocus &&
            preferredFocus.canRequestFocus &&
            preferredFocus.context != null) {
          preferredFocus.requestFocus();
        } else {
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
    final prevStage = _stageStatusNotifier.value;
    final nextStage = _PlayerStageSnapshot.fromStatus(status);
    if (prevStage != nextStage) {
      _stageStatusNotifier.value = nextStage;
      final errorChanged = prevStage.isError != nextStage.isError;
      final warningChanged = prevStage.warning != nextStage.warning;
      if (warningChanged && nextStage.warning == null) {
        _dismissedWarningCode = null;
        _lastFocusedWarningCode = null;
      }
      if (errorChanged && !nextStage.isError) {
        _hasErrorFocused = false;
      }
      if ((errorChanged || warningChanged) && mounted) {
        _updateState(() {});
        final isTv =
            const bool.fromEnvironment('ORBIS_FORCE_TV') ||
            ref.read(nativeAndroidTvProvider);
        if (nextStage.isError && !_hasErrorFocused) {
          _hasErrorFocused = true;
          _autoHideTimer?.cancel();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                _stageStatusNotifier.value.isError &&
                _errorPrimaryFocus.context != null) {
              _errorPrimaryFocus.requestFocus();
            }
          });
        } else if (isTv &&
            !nextStage.isError &&
            nextStage.warning != null &&
            nextStage.warning!.code != _dismissedWarningCode &&
            nextStage.warning!.code != _lastFocusedWarningCode &&
            !_sheetOpen) {
          final wantExternal = nextStage.warning!.suggestExternal;
          _lastFocusedWarningCode = nextStage.warning!.code;
          _autoHideTimer?.cancel();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _sheetOpen) return;
            if (wantExternal && _anomalyExternalFocus.context != null) {
              _anomalyExternalFocus.requestFocus();
            } else if (_anomalyDismissFocus.context != null) {
              _anomalyDismissFocus.requestFocus();
            }
          });
        }
      }
    }
  }

  void _attachStatusListener(PlayerBackend backend) {
    _statusSub?.cancel();
    _syncBackendStatus(backend.status);
    _statusSub = backend.statusStream.listen((status) {
      _syncBackendStatus(status);
      if (status.duration > Duration.zero) {
        _lastKnownDurationMs = status.duration.inMilliseconds;
      }
      if (_awaitingExternalSeek && _externalSyncedPositionMs != null) {
        if ((status.position.inMilliseconds - _externalSyncedPositionMs!)
                .abs() <=
            5000) {
          _awaitingExternalSeek = false;
        }
      }
      // Apply and verify deferred engine-switch resume ONLY once the new
      // demuxer reports a valid duration (> 0). Never consume the resume anchor
      // on a premature opening/playing emission while duration is still 0, and
      // keep the anchor alive across rapid consecutive engine switches until
      // playback actually converges near the target timestamp.
      final pendingResume = _pendingEngineResumePos;
      if (pendingResume != null && status.duration > Duration.zero) {
        final arrived =
            (status.position - pendingResume).abs() <=
            const Duration(seconds: 5);
        if (arrived) {
          final wasPaused = _pendingEngineResumeWasPaused;
          _pendingEngineResumePos = null;
          _pendingEngineResumeWasPaused = false;
          _engineResumeSeekIssued = false;
          _lastKnownGoodPosition = status.position;
          if (wasPaused && status.state == PlaybackState.playing) {
            unawaited(backend.pause());
          } else if (!wasPaused && status.state != PlaybackState.playing) {
            unawaited(backend.play());
          }
        } else if (!_engineResumeSeekIssued) {
          _engineResumeSeekIssued = true;
          final wasPaused = _pendingEngineResumeWasPaused;
          unawaited(() async {
            await backend.seek(pendingResume);
            if (!mounted || !identical(_backend, backend)) return;
            if (wasPaused) {
              await backend.pause();
            } else if (backend.status.state != PlaybackState.playing) {
              await backend.play();
            }
          }());
        }
      } else if (!_switchingEngine &&
          !_awaitingExternalSeek &&
          pendingResume == null &&
          status.state != PlaybackState.opening &&
          status.position > Duration.zero) {
        _lastKnownGoodPosition = status.position;
      }
      _persistProgress(status, force: false);
      final prevState = _lastPlaybackState;
      _lastPlaybackState = status.state;
      if (status.state == PlaybackState.playing &&
          _controlsVisible &&
          (prevState != PlaybackState.playing ||
              _autoHideTimer == null ||
              !_autoHideTimer!.isActive)) {
        _scheduleAutoHide();
      } else if (status.state == PlaybackState.paused &&
          prevState != PlaybackState.paused) {
        _autoHideTimer?.cancel();
        if (mounted && !_controlsVisible) {
          _updateState(() => _controlsVisible = true);
        }
      }
      if (status.state == PlaybackState.completed) {
        if (_autoNextEnabled && !_advancingEpisode && _hasNextEpisode) {
          _advancingEpisode = true;
          unawaited(_switchToEpisode(_playlistIndex + 1));
        } else if (prevState != PlaybackState.completed) {
          _autoHideTimer?.cancel();
          if (mounted) {
            final isTv =
                const bool.fromEnvironment('ORBIS_FORCE_TV') ||
                ref.read(nativeAndroidTvProvider);
            _revealControls(focusDock: isTv);
          }
        }
      }
    });
  }

  Future<void> _hotSwitchEngine() async {
    if (_switchingEngine) return;
    final oldBackend = _backend;
    final serverId = _serverId;
    final repository = _repository;
    if (oldBackend == null || serverId == null || repository == null) return;

    // Monotonic resume-anchor capture: survive rapid consecutive engine
    // switches (Media3 -> libmpv -> Media3 -> libmpv) even if the previous
    // engine was still opening/buffering with position == 00:00.
    final livePos = oldBackend.status.position;
    final pendingAnchor = _pendingEngineResumePos;
    final Duration savedPos;
    if (_pendingSeekNotifier.value != null) {
      savedPos = _pendingSeekNotifier.value!.target;
    } else if (pendingAnchor != null &&
        (livePos <= const Duration(seconds: 2) ||
            oldBackend.status.state == PlaybackState.opening)) {
      savedPos = pendingAnchor;
    } else if (livePos > const Duration(seconds: 1)) {
      savedPos = livePos;
    } else if (pendingAnchor != null && pendingAnchor > Duration.zero) {
      savedPos = pendingAnchor;
    } else {
      savedPos = _lastKnownGoodPosition;
    }
    final wasPaused =
        pendingAnchor != null &&
            oldBackend.status.state == PlaybackState.opening
        ? _pendingEngineResumeWasPaused
        : oldBackend.status.state == PlaybackState.paused;
    final savedSidecarPath = _activeSidecarPath;
    if (savedPos > Duration.zero) {
      _lastKnownGoodPosition = savedPos;
      _persistProgress(
        oldBackend.status.copyWith(position: savedPos),
        force: true,
      );
    }
    _seekCommitTimer?.cancel();
    _pendingSeekNotifier.value = null;
    _pendingEngineResumePos = savedPos > Duration.zero ? savedPos : null;
    _pendingEngineResumeWasPaused = wasPaused;
    _engineResumeSeekIssued = false;
    _updateState(() {
      _switchingEngine = true;
    });

    unawaited(_statusSub?.cancel());
    _statusSub = null;
    await oldBackend.dispose();
    // Give Android MediaCodec / OMX HAL a brief handoff window so single-slot
    // TV hardware decoders finish releasing before the alternate engine opens.
    if (!kIsWeb &&
        Platform.isAndroid &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (!mounted) return;

    final nextUseMedia3 = !_activeUseMedia3;
    _activeUseMedia3 = nextUseMedia3;
    _engineLockedByUser = true;
    final newBackend = _createBackend(useMedia3: nextUseMedia3);
    _backend = newBackend;
    _lastPlaybackState = null;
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
      await newBackend.open(
        url,
        autoPlay: !wasPaused,
        startPosition: savedPos > Duration.zero ? savedPos : null,
      );
      if (!mounted) return;
      // If the backend already has duration (e.g. synchronous fake backend or
      // instant open) and did not start at savedPos, issue a verified seek now.
      if (savedPos > Duration.zero &&
          newBackend.status.duration > Duration.zero) {
        final arrived =
            (newBackend.status.position - savedPos).abs() <=
            const Duration(seconds: 5);
        if (arrived) {
          _pendingEngineResumePos = null;
          _pendingEngineResumeWasPaused = false;
          _engineResumeSeekIssued = false;
        } else if (!_engineResumeSeekIssued) {
          _engineResumeSeekIssued = true;
          await newBackend.seek(savedPos);
          if (!mounted) return;
          if ((newBackend.status.position - savedPos).abs() <=
              const Duration(seconds: 5)) {
            _pendingEngineResumePos = null;
            _pendingEngineResumeWasPaused = false;
            _engineResumeSeekIssued = false;
          }
        }
        if (wasPaused) {
          await newBackend.pause();
        } else if (newBackend.status.state != PlaybackState.playing) {
          await newBackend.play();
        }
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
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      _updateState(() {
        _error = ref.read(appStringsProvider).l10n.noServerSelectedError;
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

  Future<void> _loadDirectoryContext(
    String serverId,
    CoreRepository repository,
  ) async {
    final activeSid = ref.read(activeServerIdProvider);
    final browserState = ref.read(browserProvider);
    var entries = (serverId == activeSid && browserState.path == _parentDir)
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
    _directoryEntries = entries;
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
    PlayerBackend backend, {
    int? expectedEpoch,
  }) async {
    final epoch = expectedEpoch ?? ++_mediaEpoch;
    _updateState(() {
      _loading = true;
      _error = null;
      _activeSidecarPath = null;
      _dismissedWarningCode = null;
      _lastFocusedWarningCode = null;
      _hasErrorFocused = false;
      _lastSavedPositionMs = -1;
      _lastKnownGoodPosition = Duration.zero;
      _lastKnownDurationMs = 0;
      _externalSyncedPositionMs = null;
      _externalSyncedDurationMs = 0;
      _awaitingExternalSeek = false;
      _pendingEngineResumePos = null;
      _pendingEngineResumeWasPaused = false;
      _engineResumeSeekIssued = false;
    });
    try {
      final autoSidecar = (!_isAudio && _sidecarSubtitles.isNotEmpty)
          ? _sidecarSubtitles.where((c) => c.isDirectMatch).firstOrNull
          : null;
      final preloadSidecarOnOpen =
          autoSidecar != null && backend is Media3Backend;

      // Resolve playback URL, saved SQLite resume point, and (for Media3)
      // direct-match sidecar subtitle URL in parallel so the player opens in
      // ONE single prepare/seek pass with zero redundant restarts.
      final urlFuture = repository.resolvePlaybackUrl(
        serverId: serverId,
        path: _currentPath,
      );
      final savedFuture = repository
          .getPlaybackProgress(serverId: serverId, remotePath: _currentPath)
          .catchError((_) => null);
      final sidecarUrlFuture = preloadSidecarOnOpen
          ? repository
                .resolvePassthroughUrl(
                  serverId: serverId,
                  path: autoSidecar.entry.path,
                )
                .then<String?>((v) => v)
                .catchError((_) => null)
          : Future<String?>.value(null);

      final url = await urlFuture;
      final saved = await savedFuture;
      final preloadedSubUrl = await sidecarUrlFuture;
      if (!mounted || epoch != _mediaEpoch) return;

      final resumePos = (saved != null && saved.positionMs > 5000)
          ? Duration(milliseconds: saved.positionMs)
          : null;
      if (resumePos != null) {
        _lastSavedPositionMs = saved!.positionMs;
      }
      if (saved != null && saved.durationMs > 0) {
        _lastKnownDurationMs = saved.durationMs;
      }

      if (preloadSidecarOnOpen && preloadedSubUrl != null) {
        backend.queueInitialExternalSubtitle(
          preloadedSubUrl,
          title: autoSidecar.entry.name,
          language: autoSidecar.languageHint,
        );
      }

      await backend.open(url, startPosition: resumePos);
      if (!mounted || epoch != _mediaEpoch) return;
      // Fallback seek only for backends that ignore `startPosition` on synchronous open.
      if (resumePos != null &&
          backend.status.duration > Duration.zero &&
          (backend.status.position - resumePos).abs() >
              const Duration(seconds: 5)) {
        await backend.seek(resumePos);
        if (!mounted || epoch != _mediaEpoch) return;
      }

      if (preloadSidecarOnOpen && preloadedSubUrl != null) {
        _updateState(() => _activeSidecarPath = autoSidecar.entry.path);
      } else if (autoSidecar != null) {
        unawaited(_attachSidecarSubtitle(autoSidecar, silent: true));
      }

      if (!mounted || epoch != _mediaEpoch) return;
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
      if (!mounted || epoch != _mediaEpoch) return;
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
    final epoch = _mediaEpoch;
    try {
      final subUrl = await repository.resolvePassthroughUrl(
        serverId: serverId,
        path: candidate.entry.path,
      );
      if (!mounted || epoch != _mediaEpoch || !identical(_backend, backend)) {
        return;
      }
      await backend.loadExternalSubtitle(
        subUrl,
        title: candidate.entry.name,
        language: candidate.languageHint,
      );
      if (!mounted || epoch != _mediaEpoch) return;
      _updateState(() => _activeSidecarPath = candidate.entry.path);
      if (!silent) {
        _showHud(
          '${ref.read(appStringsProvider).subtitles}: ${candidate.entry.name}',
        );
      }
    } catch (_) {
      if (!silent && mounted && epoch == _mediaEpoch) {
        _showHud(ref.read(appStringsProvider).l10n.failedToLoadSubtitle);
      }
    }
  }

  Future<void> _switchToEpisode(int nextIndex) async {
    if (nextIndex < 0 || nextIndex >= _playlist.length) return;
    final serverId = _serverId;
    final repository = _repository;
    final backend = _backend;
    if (serverId == null || repository == null || backend == null) return;

    final switchEpoch = ++_mediaEpoch;
    _persistProgress(backend.status, force: true);
    _seekCommitTimer?.cancel();
    _pendingSeekNotifier.value = null;
    final entry = _playlist[nextIndex];
    _updateState(() {
      _currentPath = entry.path;
      _currentName = entry.name;
      _playlistIndex = nextIndex;
    });
    // Always re-match sidecar subtitles for the new episode even when opened
    // from TV Continue Watching, Favorites, History, Search, or Split Pane.
    final browserState = ref.read(browserProvider);
    final entries =
        (serverId == ref.read(activeServerIdProvider) &&
            browserState.path == _parentDir &&
            browserState.entries.isNotEmpty)
        ? browserState.entries
        : _directoryEntries;
    if (entries.isNotEmpty) {
      _directoryEntries = entries;
      _updateDirectoryDerivedState(entries);
    } else {
      _updateState(
        () => _sidecarSubtitles = const <SidecarSubtitleCandidate>[],
      );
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
        if (!mounted || switchEpoch != _mediaEpoch) return;
        _activeUseMedia3 = desiredMedia3;
        activeBackend = _createBackend(useMedia3: desiredMedia3);
        _backend = activeBackend;
        _lastPlaybackState = null;
        _attachStatusListener(activeBackend);
      }
    }
    if (!mounted || switchEpoch != _mediaEpoch) return;
    await _openCurrentMedia(
      serverId,
      repository,
      activeBackend,
      expectedEpoch: switchEpoch,
    );
  }

  void _persistProgress(PlaybackStatus? status, {required bool force}) {
    final serverId = _serverId;
    final repository = _repository;
    if (serverId == null || repository == null || status == null) return;
    // Never overwrite a freshly synced external-player progress record with a
    // stale pre-seek internal position or an error-state 0 duration on exit.
    if (_awaitingExternalSeek && _externalSyncedPositionMs != null) {
      final internalPos = status.position.inMilliseconds;
      final converged =
          status.state != PlaybackState.error &&
          status.state != PlaybackState.idle &&
          (internalPos - _externalSyncedPositionMs!).abs() <= 5000;
      if (!converged) return;
    }
    final rawPosMs = status.position.inMilliseconds;
    final fallbackAnchorMs =
        (_pendingEngineResumePos ?? _lastKnownGoodPosition).inMilliseconds;
    final posMs = (force && rawPosMs <= 0 && fallbackAnchorMs > 0)
        ? fallbackAnchorMs
        : rawPosMs;
    final rawDurMs = status.duration.inMilliseconds;
    final durMs = rawDurMs > 0
        ? rawDurMs
        : (_lastKnownDurationMs > 0
              ? _lastKnownDurationMs
              : _externalSyncedDurationMs);
    if (posMs <= 0) return;
    if (!force &&
        (_lastSavedPositionMs >= 0 &&
            (posMs - _lastSavedPositionMs).abs() < 5000)) {
      return;
    }
    _lastSavedPositionMs = posMs;
    // Capture the revision notifier synchronously BEFORE the async write so
    // `dispose()`'s final save STILL bumps TV Continue Watching after unmount.
    PlaybackProgressRevisionNotifier? revNotifier;
    try {
      revNotifier = ref.read(playbackProgressRevisionProvider.notifier);
    } catch (_) {}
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
          .then((_) {
            try {
              revNotifier?.bump();
            } catch (_) {}
          })
          .catchError((_) {}),
    );
  }
}
