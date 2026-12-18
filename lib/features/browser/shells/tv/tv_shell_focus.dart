part of '../tv_shell.dart';

/// D-pad focus memory, deterministic 2D grid navigation, Continue Watching loader,
/// natural A-Z buckets, favorite dispatch, and BACK handling.
extension _TvShellFocus on _TvShellState {
  void _ensureHomeShelfNodes(int count) {
    while (_homeShelfNodes.length < count) {
      _homeShelfNodes.add(
        FocusNode(debugLabel: 'tv-home-shelf-${_homeShelfNodes.length}'),
      );
    }
    while (_homeShelfNodes.length > count) {
      _homeShelfNodes.removeLast().dispose();
    }
  }

  Future<void> _loadContinueWatching(String? serverId) async {
    if (serverId == null) {
      if (_continueItems.isNotEmpty && mounted) {
        _updateState(() {
          _continueServerId = null;
          _continueItems = const <PlaybackProgress>[];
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
            if (item.remotePath.toLowerCase().endsWith('.epub')) return false;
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
      });
    } catch (_) {
      if (mounted &&
          _continueServerId == serverId &&
          _continueItems.isNotEmpty) {
        _updateState(() => _continueItems = const <PlaybackProgress>[]);
      }
    }
  }

  FocusNode _nodeForIndex(int index) {
    return _cardFocusNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'tv-card-$index'),
    );
  }

  void _pruneFocusNodes(int activeCount, {int? keepAround}) {
    final activeIdx = _focusedIndexNotifier.value;
    final pendingIdx = _pendingFocusIndex;
    final obsoleteKeys = _cardFocusNodes.entries
        .where((e) {
          if (e.value.hasFocus) return false;
          if (e.key == activeIdx || e.key == pendingIdx) return false;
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

  /// Deterministically moves TV grid focus to [targetIndex] — safely handling
  /// rapid `KeyRepeatEvent` holds on large virtualized directories by scrolling
  /// the target row into view synchronously before requesting focus.
  void _focusGridIndex(
    int targetIndex, {
    required int visibleCount,
    required int crossAxisCount,
    required double rowExtent,
    required bool isRepeat,
  }) {
    if (visibleCount <= 0) return;
    final clamped = targetIndex.clamp(0, visibleCount - 1);
    _pendingFocusIndex = clamped;
    if (_focusedIndexNotifier.value != clamped) {
      _focusedIndexNotifier.value = clamped;
    }
    final targetNode = _nodeForIndex(clamped);
    final targetRow = clamped ~/ crossAxisCount;
    if (_gridScrollController.hasClients && rowExtent > 0) {
      final pos = _gridScrollController.position;
      final rowTop = 6.0 + targetRow * rowExtent;
      final rowBottom = rowTop + rowExtent;
      final viewTop = pos.pixels;
      final viewBottom = viewTop + pos.viewportDimension;
      double? desiredOffset;
      if (rowBottom > viewBottom - 16.0) {
        desiredOffset = (rowBottom - pos.viewportDimension + 28.0).clamp(
          0.0,
          pos.maxScrollExtent,
        );
      } else if (rowTop < viewTop + 8.0) {
        desiredOffset = (rowTop - 14.0).clamp(0.0, pos.maxScrollExtent);
      }
      if (desiredOffset != null && (desiredOffset - pos.pixels).abs() > 1.0) {
        if (isRepeat ||
            targetNode.context == null ||
            MediaQuery.disableAnimationsOf(context)) {
          _gridScrollController.jumpTo(desiredOffset);
        } else {
          unawaited(
            _gridScrollController.animateTo(
              desiredOffset,
              duration: const Duration(milliseconds: 90),
              curve: Curves.easeOutCubic,
            ),
          );
        }
      }
    }
    if (targetNode.context != null) {
      _pendingFocusIndex = null;
      targetNode.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _fulfillPendingFocus(clamped);
      });
    }
  }

  void _fulfillPendingFocus(int expectedIndex) {
    if (!mounted || _pendingFocusIndex != expectedIndex) return;
    final node = _cardFocusNodes[expectedIndex];
    if (node != null && node.context != null) {
      _pendingFocusIndex = null;
      node.requestFocus();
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

  String _focusMemoryKey(String? serverId, String path) =>
      '${serverId ?? ''}::$path';

  void _clearFocusMemorySubtree(String? serverId, String path) {
    final normalized = path == '/' || !path.endsWith('/')
        ? path
        : path.substring(0, path.length - 1);
    final exactKey = _focusMemoryKey(serverId, normalized);
    final prefix = normalized == '/'
        ? _focusMemoryKey(serverId, '/')
        : '$exactKey/';
    _focusMemory.removeWhere(
      (key, _) => key == exactKey || key.startsWith(prefix),
    );
  }

  void _parkFocusForDirectoryTransition() {
    _pendingFocusIndex = null;
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (_loadingFocusNode.context != null) {
      _loadingFocusNode.requestFocus();
    }
  }

  void _goUpDirectory(BrowserState state) {
    final serverId = ref.read(activeServerIdProvider);
    _clearFocusMemorySubtree(serverId, state.path);
    _parkFocusForDirectoryTransition();
    unawaited(ref.read(browserProvider.notifier).goUp());
  }

  void _syncFocusOnDirectoryChange(
    BrowserState state, {
    required List<FileEntry> visible,
    required bool mediaOnly,
  }) {
    if (state.isLoading) {
      if (!_wasLoading) {
        _wasLoading = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !ref.read(browserProvider).isLoading) return;
          final route = ModalRoute.of(context);
          if (route != null && !route.isCurrent) return;
          if (_loadingFocusNode.context != null &&
              !_loadingFocusNode.hasFocus) {
            _loadingFocusNode.requestFocus();
          }
        });
      }
      return;
    }
    final finishedLoading = _wasLoading;
    _wasLoading = false;
    final pathChanged = state.path != _lastPath;
    final becameNonEmpty =
        (_lastEntryCount == 0 && state.entries.isNotEmpty) ||
        (_lastVisibleCount == 0 && visible.isNotEmpty);
    final searchingChanged = state.isSearching != _lastWasSearching;
    final grewFromLoadMore =
        !pathChanged &&
        !finishedLoading &&
        _lastEntryCount > 0 &&
        state.entries.length > _lastEntryCount;
    final filterChanged = mediaOnly != _lastMediaOnly;
    if (!pathChanged &&
        !becameNonEmpty &&
        !filterChanged &&
        !finishedLoading &&
        !searchingChanged) {
      _lastEntryCount = state.entries.length;
      _lastVisibleCount = visible.length;
      if (grewFromLoadMore && visible.isNotEmpty) {
        // Guard against any focus detachment during a `loadMore()` list merge/re-sort.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final route = ModalRoute.of(context);
          if (route != null && !route.isCurrent) return;
          if (FocusManager.instance.primaryFocus == null) {
            final restore = (_pendingFocusIndex ?? _focusedIndexNotifier.value)
                .clamp(0, visible.length - 1);
            _focusGridIndex(
              restore,
              visibleCount: visible.length,
              crossAxisCount: _lastCrossAxisCount,
              rowExtent: _lastRowExtent,
              isRepeat: true,
            );
          }
        });
      }
      return;
    }
    _lastPath = state.path;
    _lastEntryCount = state.entries.length;
    _lastVisibleCount = visible.length;
    _lastMediaOnly = mediaOnly;
    _lastWasSearching = state.isSearching;
    if (pathChanged) {
      if (_lastEntryCount > 40) {
        PaintingBinding.instance.imageCache.clearLiveImages();
      }
      _selectedBucket = 'ALL';
      _lastBackHandledAt = null;
      _pendingFocusIndex = null;
    }
    _pruneFocusNodes(visible.length);
    if (visible.isEmpty) {
      _focusedIndexNotifier.value = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && !route.isCurrent) return;
        if (_emptyActionNode.context != null) {
          _emptyActionNode.requestFocus();
        } else if (state.isSearching && _searchPillNode.context != null) {
          _searchPillNode.requestFocus();
        } else if (_sitePillNode.context != null) {
          _sitePillNode.requestFocus();
        }
      });
      return;
    }
    // Opening a directory forward always lands cleanly on index 0 (because
    // `_enterDir` / `_openFavoriteItem` / `_goUpDirectory` clear child memory);
    // returning via BACK restores the parent directory's remembered index.
    final serverId = ref.read(activeServerIdProvider);
    final remembered = (state.isSearching || _selectedBucket != 'ALL')
        ? 0
        : (_focusMemory[_focusMemoryKey(serverId, state.path)] ?? 0);
    final targetIndex = remembered.clamp(0, visible.length - 1);
    _focusedIndexNotifier.value = targetIndex;
    final inBucketStrip = _bucketNodes.any((n) => n.hasFocus);
    final shouldAcquireFocus =
        pathChanged ||
        (finishedLoading && !inBucketStrip) ||
        searchingChanged ||
        _loadingFocusNode.hasFocus ||
        (becameNonEmpty && !inBucketStrip);
    if (shouldAcquireFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && !route.isCurrent) return;
        if (targetIndex == 0) {
          if (_gridScrollController.hasClients &&
              _gridScrollController.offset > 0) {
            _gridScrollController.jumpTo(0);
          }
          final firstNode = _nodeForIndex(0);
          if (firstNode.context != null) {
            _pendingFocusIndex = null;
            firstNode.requestFocus();
          } else {
            _focusGridIndex(
              0,
              visibleCount: visible.length,
              crossAxisCount: _lastCrossAxisCount,
              rowExtent: _lastRowExtent,
              isRepeat: true,
            );
          }
        } else {
          _focusGridIndex(
            targetIndex,
            visibleCount: visible.length,
            crossAxisCount: _lastCrossAxisCount,
            rowExtent: _lastRowExtent,
            isRepeat: true,
          );
        }
      });
    }
  }

  void _selectBucket(String bucket) {
    if (_selectedBucket == bucket) return;
    _focusedIndexNotifier.value = 0;
    _pendingFocusIndex = null;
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
    _pendingFocusIndex = 0;
    _focusedIndexNotifier.value = 0;
    final firstNode = _nodeForIndex(0);
    if (firstNode.context != null) {
      _pendingFocusIndex = null;
      firstNode.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _fulfillPendingFocus(0);
      });
    }
  }

  void _focusSelectedBucketChip() {
    final idx = kTvJumpBuckets
        .indexOf(_selectedBucket)
        .clamp(0, _bucketNodes.length - 1);
    _bucketNodes[idx].requestFocus();
  }

  void _focusPrimaryContentOrEmpty(int visibleCount) {
    if (visibleCount > 0) {
      _focusFirstGridItem(visibleCount);
    } else if (_emptyActionNode.context != null) {
      _emptyActionNode.requestFocus();
    }
  }

  KeyEventResult _handleHeaderKeyEvent({
    required FocusNode current,
    required List<FocusNode> headerNodes,
    required KeyEvent event,
    required bool showHomeShelf,
    required bool showIndexStrip,
    required int visibleCount,
  }) {
    return TvLinearFocusHelper.handleRowKey(
      event,
      current: current,
      nodes: headerNodes,
      onMoveDown: () {
        if (showHomeShelf && _homeShelfNodes.isNotEmpty) {
          TvLinearFocusHelper.focusAndReveal(_homeShelfNodes.first);
        } else if (showIndexStrip) {
          _focusSelectedBucketChip();
        } else {
          _focusPrimaryContentOrEmpty(visibleCount);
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
      _goUpDirectory(state);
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
    final serverId = ref.read(activeServerIdProvider);
    _focusMemory[_focusMemoryKey(serverId, state.path)] = index;
    _clearFocusMemorySubtree(serverId, entry.path);
    _focusedIndexNotifier.value = 0;
    _parkFocusForDirectoryTransition();
    unawaited(ref.read(browserProvider.notifier).enterDirectory(entry));
  }

  void _toggleFavoriteEntry(
    String serverId,
    FileEntry entry,
    AppStrings strings,
  ) {
    final wasFavorite = ref
        .read(libraryProvider)
        .isFavorite(serverId, entry.path);
    ref
        .read(libraryProvider.notifier)
        .toggleFavorite(serverId: serverId, entry: entry);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            wasFavorite
                ? strings.l10n.tvRemovedFromFavorites(entry.name)
                : strings.l10n.tvAddedToFavorites(entry.name),
          ),
        ),
      );
  }

  void _openFavoriteItem(FavoriteItem fav) {
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    final strings = ref.read(appStringsProvider);
    final isUnsupportedLocal = fav.serverId == kLocalServerId;
    if (isUnsupportedLocal || !servers.any((s) => s.id == fav.serverId)) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                isUnsupportedLocal
                    ? strings.l10n.tvUnsupportedLocalSiteNotice
                    : strings.l10n.siteRemovedCannotOpen,
              ),
            ),
          );
      }
      return;
    }
    final currentServerId = ref.read(activeServerIdProvider);
    if (currentServerId != fav.serverId) {
      ref.read(activeServerIdProvider.notifier).select(fav.serverId);
    }
    if (fav.isDir) {
      _selectedBucket = 'ALL';
      if (currentServerId != fav.serverId) {
        _focusMemory.clear();
      } else {
        _clearFocusMemorySubtree(fav.serverId, fav.path);
      }
      _focusedIndexNotifier.value = 0;
      _parkFocusForDirectoryTransition();
      unawaited(ref.read(browserProvider.notifier).navigateTo(fav.path));
    } else {
      widget.onOpenEntry(fav.toFileEntry());
    }
  }
}
