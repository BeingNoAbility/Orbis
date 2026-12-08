part of '../tv_shell.dart';

/// D-pad focus memory, Continue Watching loader, natural A-Z buckets, and BACK handling.
extension _TvShellFocus on _TvShellState {
  void _ensureContinueNodes(int count) {
    while (_continueNodes.length < count) {
      _continueNodes.add(
        FocusNode(debugLabel: 'tv-continue-${_continueNodes.length}'),
      );
    }
    while (_continueNodes.length > count) {
      _continueNodes.removeLast().dispose();
    }
  }

  Future<void> _loadContinueWatching(String? serverId) async {
    if (serverId == null) {
      if (_continueItems.isNotEmpty && mounted) {
        _updateState(() {
          _continueServerId = null;
          _continueItems = const <PlaybackProgress>[];
          _ensureContinueNodes(0);
        });
      }
      return;
    }
    _continueServerId = serverId;
    try {
      final items = await ref
          .read(coreRepositoryProvider)
          .listRecentPlaybackProgress(serverId: serverId, limit: 8);
      if (!mounted || _continueServerId != serverId) return;
      final filtered = items
          .where((item) {
            final pos = item.positionMs.toInt();
            final dur = item.durationMs.toInt();
            // Skip accidental sub-15s opens and nearly finished items (>= 95%).
            if (pos < 15000) return false;
            if (dur > 0 && pos / dur >= 0.95) return false;
            return true;
          })
          .toList(growable: false);
      _updateState(() {
        _continueItems = filtered;
        _ensureContinueNodes(filtered.length);
      });
    } catch (_) {
      // Non-fatal: Continue Watching is an optional home enhancement.
    }
  }

  FocusNode _nodeForIndex(int index) {
    return _cardFocusNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'tv-card-$index'),
    );
  }

  void _pruneFocusNodes(int activeCount, {int? keepAround}) {
    final obsoleteKeys = _cardFocusNodes.entries
        .where((e) {
          if (e.value.hasFocus) return false;
          if (e.key >= activeCount) return true;
          if (keepAround != null &&
              e.key != 0 &&
              (e.key - keepAround).abs() > 80) {
            return true;
          }
          return false;
        })
        .map((e) => e.key)
        .toList(growable: false);
    for (final key in obsoleteKeys) {
      _cardFocusNodes.remove(key)?.dispose();
    }
  }

  List<String> _naturalBucketsFor(List<FileEntry> mediaEntries) {
    final sig = mediaEntries.isEmpty
        ? ''
        : '${mediaEntries.first.path}|${mediaEntries.last.path}|${mediaEntries.length}';
    if (_bucketCacheCount == mediaEntries.length &&
        _bucketCacheSignature == sig &&
        _cachedEntryBuckets.length == mediaEntries.length) {
      return _cachedEntryBuckets;
    }
    _bucketCacheCount = mediaEntries.length;
    _bucketCacheSignature = sig;
    if (mediaEntries.isEmpty) {
      _cachedEntryBuckets = const <String>[];
      return _cachedEntryBuckets;
    }
    // Never block Flutter's UI thread with sync ICU4X FFI on large TV libraries:
    // populate an instant pure-Dart initial bucket slice and upgrade asynchronously
    // via Rust's spawn_blocking Pinyin/Kana worker.
    final fallback = mediaEntries
        .map((e) => initialBucketForName(e.name))
        .toList(growable: false);
    _cachedEntryBuckets = fallback;
    final names = mediaEntries.map((e) => e.name).toList(growable: false);
    final repo = ref.read(coreRepositoryProvider);
    unawaited(
      repo
          .classifyEntryBucketsAsync(names)
          .then((resolved) {
            if (!mounted ||
                _bucketCacheSignature != sig ||
                resolved.length != names.length) {
              return;
            }
            _updateState(() {
              _cachedEntryBuckets = resolved;
            });
          })
          .catchError((_) {}),
    );
    return _cachedEntryBuckets;
  }

  List<FileEntry> _visibleEntriesFromMedia(
    List<FileEntry> mediaEntries,
    BrowserState state,
  ) {
    if (_selectedBucket == 'ALL' || state.isSearching) {
      return mediaEntries;
    }
    final buckets = _naturalBucketsFor(mediaEntries);
    return filterEntriesByNaturalBuckets(
      mediaEntries,
      buckets,
      _selectedBucket,
    );
  }

  void _syncFocusOnDirectoryChange(
    BrowserState state, {
    required List<FileEntry> visible,
    required bool mediaOnly,
  }) {
    if (state.isLoading) return;
    final pathChanged = state.path != _lastPath;
    final becameNonEmpty = _lastEntryCount == 0 && state.entries.isNotEmpty;
    final filterChanged = mediaOnly != _lastMediaOnly;
    if (!pathChanged && !becameNonEmpty && !filterChanged) {
      _lastEntryCount = state.entries.length;
      return;
    }
    _lastPath = state.path;
    _lastEntryCount = state.entries.length;
    _lastMediaOnly = mediaOnly;
    if (pathChanged) {
      if (_lastEntryCount > 40) {
        PaintingBinding.instance.imageCache.clearLiveImages();
      }
      _selectedBucket = 'ALL';
      _lastBackHandledAt = null;
    }
    _pruneFocusNodes(visible.length);
    if (visible.isEmpty) {
      _focusedIndexNotifier.value = 0;
      final hiddenByMediaFilter = mediaOnly && state.entries.isNotEmpty;
      if (state.isAtRoot && !hiddenByMediaFilter) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _sitePillNode.context != null) {
            _sitePillNode.requestFocus();
          }
        });
      }
      return;
    }
    // Always restore parent focus position when returning, or start cleanly at
    // index 0 when entering a new directory (never auto-jump to another file).
    final remembered = _focusMemory[state.path] ?? 0;
    final targetIndex = remembered.clamp(0, visible.length - 1);
    _focusedIndexNotifier.value = targetIndex;
    if (pathChanged || becameNonEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (targetIndex == 0 &&
            _gridScrollController.hasClients &&
            _gridScrollController.offset > 0) {
          _gridScrollController.jumpTo(0);
        }
        final targetNode = _nodeForIndex(targetIndex);
        if (targetNode.context != null) {
          TvLinearFocusHelper.focusAndReveal(targetNode);
        } else {
          targetNode.requestFocus();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final ctx = targetNode.context;
            if (ctx != null) {
              unawaited(
                Scrollable.ensureVisible(
                  ctx,
                  alignment: 0.35,
                  duration: const Duration(milliseconds: 180),
                ),
              );
            }
          });
        }
      });
    }
  }

  void _selectBucket(String bucket) {
    if (_selectedBucket == bucket) return;
    _focusedIndexNotifier.value = 0;
    _updateState(() {
      _selectedBucket = bucket;
    });
    if (_gridScrollController.hasClients && _gridScrollController.offset > 0) {
      _gridScrollController.jumpTo(0);
    }
    if (bucket != 'ALL') {
      final current = ref.read(browserProvider);
      if (current.hasMore && !current.isLoading && !current.isLoadingMore) {
        unawaited(ref.read(browserProvider.notifier).loadAllForFilter());
      }
    }
  }

  void _focusFirstGridItem(int visibleCount) {
    if (visibleCount <= 0) return;
    if (_gridScrollController.hasClients && _gridScrollController.offset > 0) {
      _gridScrollController.jumpTo(0);
    }
    _focusedIndexNotifier.value = 0;
    final firstNode = _nodeForIndex(0);
    if (firstNode.context != null) {
      firstNode.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nodeForIndex(0).requestFocus();
      });
    }
  }

  void _focusSelectedBucketChip() {
    final idx = kTvJumpBuckets
        .indexOf(_selectedBucket)
        .clamp(0, _bucketNodes.length - 1);
    _bucketNodes[idx].requestFocus();
  }

  KeyEventResult _handleHeaderKeyEvent({
    required FocusNode current,
    required List<FocusNode> headerNodes,
    required KeyEvent event,
    required bool showContinueShelf,
    required bool showIndexStrip,
    required int visibleCount,
  }) {
    return TvLinearFocusHelper.handleRowKey(
      event,
      current: current,
      nodes: headerNodes,
      onMoveDown: () {
        if (showContinueShelf && _continueNodes.isNotEmpty) {
          TvLinearFocusHelper.focusAndReveal(_continueNodes.first);
        } else if (showIndexStrip) {
          _focusSelectedBucketChip();
        } else {
          _focusFirstGridItem(visibleCount);
        }
      },
      clampHorizontal: true,
      clampUp: true,
      clampDown: true,
    );
  }

  void _handleBackStep(
    BrowserState state,
    AppStrings strings, {
    required bool allowExit,
  }) {
    final now = DateTime.now();
    // Guard against duplicate key+system-pop delivery on the same remote press.
    if (_lastBackHandledAt != null &&
        now.difference(_lastBackHandledAt!) <
            const Duration(milliseconds: 180)) {
      return;
    }
    _lastBackHandledAt = now;

    if (state.isSearching) {
      unawaited(ref.read(browserProvider.notifier).clearSearch());
      return;
    }
    if (_selectedBucket != 'ALL') {
      _selectBucket('ALL');
      return;
    }
    if (!state.isAtRoot) {
      unawaited(ref.read(browserProvider.notifier).goUp());
      return;
    }
    if (!allowExit) return;

    if (_lastBackAttempt != null &&
        now.difference(_lastBackAttempt!) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackAttempt = now;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(strings.l10n.pressBackAgainToExit2),
        ),
      );
  }

  void _enterDir(BrowserState state, int index, FileEntry entry) {
    _focusMemory[state.path] = index;
    ref.read(browserProvider.notifier).enterDirectory(entry);
  }
}
