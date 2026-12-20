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
    _wasLoading = true;
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (_loadingFocusNode.context != null) {
      _loadingFocusNode.requestFocus();
    }
  }

  void _restoreTvFocusAfterModal() {
    if (!mounted) return;
    final s = ref.read(browserProvider);
    if (s.isLoading) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (FocusManager.instance.primaryFocus != null &&
        !_loadingFocusNode.hasFocus) {
      return;
    }
    final mediaOnly = ref.read(appSettingsProvider).tvMediaOnlyFilter;
    final mediaEntries = filterTvMediaEntries(s.entries, mediaOnly: mediaOnly);
    final visible = _visibleEntriesFromMedia(mediaEntries, s);
    if (visible.isNotEmpty) {
      final serverId = ref.read(activeServerIdProvider);
      final preferred =
          _lastAttemptedFocusIndex ??
          ((s.isSearching || _selectedBucket != 'ALL')
              ? _focusedIndexNotifier.value
              : (_focusMemory[_focusMemoryKey(serverId, s.path)] ??
                    _focusedIndexNotifier.value));
      final restoreIdx = preferred.clamp(0, visible.length - 1);
      _lastAttemptedFocusIndex = null;
      if (!s.requiresPassword && !s.requires2fa) {
        _pendingForwardTargetPath = null;
      }
      _focusGridIndex(
        restoreIdx,
        visibleCount: visible.length,
        crossAxisCount: _lastCrossAxisCount,
        rowExtent: _lastRowExtent,
        isRepeat: true,
      );
    } else if (_emptyActionNode.context != null) {
      _emptyActionNode.requestFocus();
    } else if (s.isSearching && _searchPillNode.context != null) {
      _searchPillNode.requestFocus();
    } else if (_sitePillNode.context != null) {
      _sitePillNode.requestFocus();
    }
  }

  void _scheduleTvFocusRestoreAfterModal() {
    if (!mounted) return;
    _restoreTvFocusAfterModal();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreTvFocusAfterModal();
    });
  }

  void _goUpDirectory(BrowserState state) {
    final serverId = ref.read(activeServerIdProvider);
    final departedPath = state.path;
    _lastAttemptedFocusIndex = _focusedIndexNotifier.value;
    _parkFocusForDirectoryTransition();
    unawaited(
      ref.read(browserProvider.notifier).goUp().then((ok) {
        if (ok && mounted) {
          _clearFocusMemorySubtree(serverId, departedPath);
        }
      }),
    );
  }

  void _syncFocusOnDirectoryChange(
    BrowserState state, {
    required List<FileEntry> visible,
    required bool mediaOnly,
  }) {
    if (state.isLoading) {
      if (!_wasLoading || !_loadingFocusNode.hasFocus) {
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
        !searchingChanged &&
        !_loadingFocusNode.hasFocus) {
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
    // Opening a directory forward always lands cleanly on index 0 (clearing
    // target subtree memory only once the target path actually commits);
    // returning via BACK or recovering from a failed child entry restores the
    // exact card index (including inside Search or A-Z filtered buckets).
    final serverId = ref.read(activeServerIdProvider);
    if (pathChanged &&
        _pendingForwardTargetPath != null &&
        normalizeBoundaryPath(_pendingForwardTargetPath!) ==
            normalizeBoundaryPath(state.path)) {
      _clearFocusMemorySubtree(serverId, state.path);
      _pendingForwardTargetPath = null;
    }
    final int remembered;
    if ((finishedLoading || _loadingFocusNode.hasFocus) &&
        !pathChanged &&
        _lastAttemptedFocusIndex != null) {
      remembered = _lastAttemptedFocusIndex!;
    } else if (state.isSearching || _selectedBucket != 'ALL') {
      remembered = 0;
    } else {
      remembered = _focusMemory[_focusMemoryKey(serverId, state.path)] ?? 0;
    }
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
        _lastAttemptedFocusIndex = null;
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
    _lastAttemptedFocusIndex = index;
    _pendingForwardTargetPath = entry.path;
    if (_selectedBucket == 'ALL' && !state.isSearching) {
      _focusMemory[_focusMemoryKey(serverId, state.path)] = index;
    }
    _parkFocusForDirectoryTransition();
    unawaited(
      ref.read(browserProvider.notifier).enterDirectory(entry).then((ok) {
        if (!ok && mounted && _pendingForwardTargetPath == entry.path) {
          final current = ref.read(browserProvider);
          if (!current.requiresPassword && !current.requires2fa) {
            _pendingForwardTargetPath = null;
          }
        }
      }),
    );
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
    final crossSite = currentServerId != fav.serverId;
    if (fav.isDir) {
      _pendingForwardTargetPath = fav.path;
      _parkFocusForDirectoryTransition();
      if (crossSite) {
        _selectedBucket = 'ALL';
        _focusMemory.clear();
        _focusedIndexNotifier.value = 0;
        _lastAttemptedFocusIndex = null;
        unawaited(
          ref
              .read(browserProvider.notifier)
              .openLocation(fav.serverId, fav.path, replaceCurrentListing: true)
              .then((ok) {
                if (!ok && mounted && _pendingForwardTargetPath == fav.path) {
                  final current = ref.read(browserProvider);
                  if (!current.requiresPassword && !current.requires2fa) {
                    _pendingForwardTargetPath = null;
                  }
                }
              }),
        );
      } else {
        _lastAttemptedFocusIndex = _focusedIndexNotifier.value;
        unawaited(
          ref.read(browserProvider.notifier).navigateTo(fav.path).then((ok) {
            if (!mounted) return;
            if (ok) {
              if (_selectedBucket != 'ALL') {
                _updateState(() => _selectedBucket = 'ALL');
              }
            } else if (_pendingForwardTargetPath == fav.path) {
              final current = ref.read(browserProvider);
              if (!current.requiresPassword && !current.requires2fa) {
                _pendingForwardTargetPath = null;
              }
            }
          }),
        );
      }
    } else {
      if (crossSite) {
        ref.read(activeServerIdProvider.notifier).select(fav.serverId);
      }
      widget.onOpenEntry(fav.toFileEntry());
    }
  }
}
