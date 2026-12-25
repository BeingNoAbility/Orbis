import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Coordinates D-pad focus memory, deterministic 2D grid navigation,
/// Continue Watching loading, natural A-Z bucket caching, favorite dispatch,
/// and single-level BACK handling for [TvShell].
class TvFocusCoordinator {
  /// Creates a TV focus coordinator owned by [TvShell]'s state.
  TvFocusCoordinator({
    required this.ref,
    required this.getContext,
    required this.isMounted,
    required this.updateState,
    required this.onOpenEntry,
  });

  final WidgetRef ref;
  final BuildContext Function() getContext;
  final bool Function() isMounted;
  final void Function(VoidCallback fn) updateState;
  final void Function(FileEntry entry) onOpenEntry;

  final ScrollController gridScrollController = ScrollController(
    keepScrollOffset: false,
  );
  final FocusNode loadingFocusNode = FocusNode(
    debugLabel: 'tv-loading-anchor',
    skipTraversal: true,
  );
  final FocusNode emptyActionNode = FocusNode(debugLabel: 'tv-empty-action');
  final FocusNode errorSecondaryActionNode = FocusNode(
    debugLabel: 'tv-error-secondary-action',
  );
  final FocusNode sitePillNode = FocusNode(debugLabel: 'tv-hdr-site');
  final FocusNode favoritesPillNode = FocusNode(debugLabel: 'tv-hdr-favorites');
  final FocusNode mediaFilterPillNode = FocusNode(debugLabel: 'tv-hdr-media');
  final FocusNode searchPillNode = FocusNode(debugLabel: 'tv-hdr-search');
  final FocusNode pairPillNode = FocusNode(debugLabel: 'tv-hdr-pair');
  final FocusNode settingsPillNode = FocusNode(debugLabel: 'tv-hdr-settings');
  late final List<FocusNode> bucketNodes = List<FocusNode>.generate(
    kTvJumpBuckets.length,
    (i) => FocusNode(debugLabel: 'tv-bucket-${kTvJumpBuckets[i]}'),
    growable: false,
  );
  final List<FocusNode> homeShelfNodes = <FocusNode>[];
  final ValueNotifier<int> focusedIndexNotifier = ValueNotifier<int>(0);

  final Map<String, int> _focusMemory = <String, int>{};
  final Map<int, FocusNode> _cardFocusNodes = <int, FocusNode>{};
  int? pendingFocusIndex;
  int? _lastAttemptedFocusIndex;
  String? _pendingForwardTargetPath;
  int lastCrossAxisCount = 6;
  double lastRowExtent = 280.0;
  String? _lastServerId;
  String _lastPath = '';
  int _lastEntryCount = 0;
  int _lastVisibleCount = 0;
  bool _lastMediaOnly = true;
  bool _wasLoading = false;
  bool _lastWasSearching = false;
  String _selectedBucket = 'ALL';
  DateTime? _lastBackAttempt;
  DateTime? _lastBackHandledAt;

  int _bucketCacheCount = -1;
  String _bucketCacheSignature = '';
  List<String> _cachedEntryBuckets = const <String>[];

  String? _continueServerId;
  List<PlaybackProgress> _continueItems = const <PlaybackProgress>[];

  String get selectedBucket => _selectedBucket;
  List<PlaybackProgress> get continueItems => _continueItems;

  void dispose() {
    focusedIndexNotifier.dispose();
    gridScrollController.dispose();
    loadingFocusNode.dispose();
    emptyActionNode.dispose();
    errorSecondaryActionNode.dispose();
    sitePillNode.dispose();
    favoritesPillNode.dispose();
    mediaFilterPillNode.dispose();
    searchPillNode.dispose();
    pairPillNode.dispose();
    settingsPillNode.dispose();
    for (final node in bucketNodes) {
      node.dispose();
    }
    for (final node in homeShelfNodes) {
      node.dispose();
    }
    for (final node in _cardFocusNodes.values) {
      node.dispose();
    }
  }

  void syncServerSelection(String? activeId, String? activeServerId) {
    if (activeId != _lastServerId) {
      _lastServerId = activeId;
      _focusMemory.clear();
      _selectedBucket = 'ALL';
      pendingFocusIndex = null;
      _lastAttemptedFocusIndex = null;
      _pendingForwardTargetPath = null;
      focusedIndexNotifier.value = 0;
      _lastPath = '';
      _lastEntryCount = 0;
      _lastVisibleCount = 0;
    }
    if (activeServerId != _continueServerId) {
      _continueServerId = activeServerId;
      _continueItems = const <PlaybackProgress>[];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (isMounted()) {
          unawaited(loadContinueWatching(activeServerId));
        }
      });
    }
  }

  void reloadContinueWatching() {
    final sid = _continueServerId ?? ref.read(activeServerIdProvider);
    if (isMounted() && sid != null) {
      unawaited(loadContinueWatching(sid));
    }
  }

  void prepareForBuildPathChange(BrowserState state) {
    if (!state.isLoading && state.path != _lastPath) {
      _selectedBucket = 'ALL';
      _lastBackHandledAt = null;
      pendingFocusIndex = null;
      _lastAttemptedFocusIndex = null;
    }
  }

  void ensureHomeShelfNodes(int count) {
    while (homeShelfNodes.length < count) {
      homeShelfNodes.add(
        FocusNode(debugLabel: 'tv-home-shelf-${homeShelfNodes.length}'),
      );
    }
    while (homeShelfNodes.length > count) {
      homeShelfNodes.removeLast().dispose();
    }
  }

  Future<void> loadContinueWatching(String? serverId) async {
    if (serverId == null) {
      if (_continueItems.isNotEmpty && isMounted()) {
        updateState(() {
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
      if (!isMounted() || _continueServerId != serverId) return;
      final filtered = items
          .where((item) {
            if (item.remotePath.toLowerCase().endsWith('.epub')) return false;
            final pos = item.positionMs.toInt();
            final dur = item.durationMs.toInt();
            if (pos < 15000) return false;
            if (dur > 0 && pos / dur >= 0.95) return false;
            return true;
          })
          .toList(growable: false);
      updateState(() {
        _continueItems = filtered;
      });
    } catch (err) {
      debugPrint('TV continue watching load failed: $err');
      if (isMounted() &&
          _continueServerId == serverId &&
          _continueItems.isNotEmpty) {
        updateState(() => _continueItems = const <PlaybackProgress>[]);
      }
    }
  }

  FocusNode nodeForIndex(int index) {
    return _cardFocusNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'tv-card-$index'),
    );
  }

  void pruneFocusNodes(int activeCount, {int? keepAround}) {
    final activeIdx = focusedIndexNotifier.value;
    final pendingIdx = pendingFocusIndex;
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
  void focusGridIndex(
    int targetIndex, {
    required int visibleCount,
    required int crossAxisCount,
    required double rowExtent,
    required bool isRepeat,
  }) {
    if (visibleCount <= 0) return;
    final clamped = targetIndex.clamp(0, visibleCount - 1);
    pendingFocusIndex = clamped;
    if (focusedIndexNotifier.value != clamped) {
      focusedIndexNotifier.value = clamped;
    }
    final targetNode = nodeForIndex(clamped);
    final targetRow = clamped ~/ crossAxisCount;
    if (gridScrollController.hasClients && rowExtent > 0) {
      final pos = gridScrollController.position;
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
            MediaQuery.disableAnimationsOf(getContext())) {
          gridScrollController.jumpTo(desiredOffset);
        } else {
          unawaited(
            gridScrollController.animateTo(
              desiredOffset,
              duration: const Duration(milliseconds: 90),
              curve: Curves.easeOutCubic,
            ),
          );
        }
      }
    }
    if (targetNode.context != null) {
      pendingFocusIndex = null;
      targetNode.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        fulfillPendingFocus(clamped);
      });
    }
  }

  void fulfillPendingFocus(int expectedIndex) {
    if (!isMounted() || pendingFocusIndex != expectedIndex) return;
    final node = _cardFocusNodes[expectedIndex];
    if (node != null && node.context != null) {
      pendingFocusIndex = null;
      node.requestFocus();
    }
  }

  void recordCardFocused({
    required int index,
    required String? serverId,
    required BrowserState state,
    required int visibleCount,
    required int crossAxisCount,
  }) {
    if (pendingFocusIndex == index) {
      pendingFocusIndex = null;
    }
    if (_selectedBucket == 'ALL' && !state.isSearching) {
      _focusMemory[_focusMemoryKey(serverId, state.path)] = index;
    }
    if (focusedIndexNotifier.value != index) {
      focusedIndexNotifier.value = index;
    }
    if (_cardFocusNodes.length > 160) {
      pruneFocusNodes(visibleCount, keepAround: index);
    }
    final prefetchLookahead = math.min(
      crossAxisCount * 3,
      math.max(crossAxisCount, visibleCount ~/ 2),
    );
    if (_selectedBucket == 'ALL' &&
        state.hasMore &&
        !state.isLoadingMore &&
        index >= visibleCount - prefetchLookahead) {
      unawaited(ref.read(browserProvider.notifier).loadMore());
    }
  }

  List<String> naturalBucketsFor(List<FileEntry> mediaEntries) {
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
            if (!isMounted() ||
                _bucketCacheSignature != sig ||
                resolved.length != names.length) {
              return;
            }
            updateState(() {
              _cachedEntryBuckets = resolved;
            });
          })
          .catchError((Object err) {
            debugPrint('TV natural bucket classification fallback: $err');
          }),
    );
    return _cachedEntryBuckets;
  }

  List<FileEntry> visibleEntriesFromMedia(
    List<FileEntry> mediaEntries,
    BrowserState state,
  ) {
    if (_selectedBucket == 'ALL' || state.isSearching) {
      return mediaEntries;
    }
    final buckets = naturalBucketsFor(mediaEntries);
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

  void parkFocusForDirectoryTransition() {
    pendingFocusIndex = null;
    _wasLoading = true;
    if (!isMounted()) return;
    final route = ModalRoute.of(getContext());
    if (route != null && !route.isCurrent) return;
    if (loadingFocusNode.context != null) {
      loadingFocusNode.requestFocus();
    }
  }

  void _restoreTvFocusAfterModal() {
    if (!isMounted()) return;
    final s = ref.read(browserProvider);
    if (s.isLoading) return;
    final route = ModalRoute.of(getContext());
    if (route != null && !route.isCurrent) return;
    if (FocusManager.instance.primaryFocus != null &&
        !loadingFocusNode.hasFocus) {
      return;
    }
    final mediaOnly = ref.read(appSettingsProvider).tvMediaOnlyFilter;
    final mediaEntries = filterTvMediaEntries(s.entries, mediaOnly: mediaOnly);
    final visible = visibleEntriesFromMedia(mediaEntries, s);
    if (visible.isNotEmpty) {
      final serverId = ref.read(activeServerIdProvider);
      final preferred =
          _lastAttemptedFocusIndex ??
          ((s.isSearching || _selectedBucket != 'ALL')
              ? focusedIndexNotifier.value
              : (_focusMemory[_focusMemoryKey(serverId, s.path)] ??
                    focusedIndexNotifier.value));
      final restoreIdx = preferred.clamp(0, visible.length - 1);
      _lastAttemptedFocusIndex = null;
      if (!s.requiresPassword && !s.requires2fa) {
        _pendingForwardTargetPath = null;
      }
      focusGridIndex(
        restoreIdx,
        visibleCount: visible.length,
        crossAxisCount: lastCrossAxisCount,
        rowExtent: lastRowExtent,
        isRepeat: true,
      );
    } else if (emptyActionNode.context != null) {
      emptyActionNode.requestFocus();
    } else if (s.isSearching && searchPillNode.context != null) {
      searchPillNode.requestFocus();
    } else if (sitePillNode.context != null) {
      sitePillNode.requestFocus();
    }
  }

  void scheduleTvFocusRestoreAfterModal() {
    if (!isMounted()) return;
    _restoreTvFocusAfterModal();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreTvFocusAfterModal();
    });
  }

  void goUpDirectory(BrowserState state) {
    final serverId = ref.read(activeServerIdProvider);
    final departedPath = state.path;
    _lastAttemptedFocusIndex = focusedIndexNotifier.value;
    parkFocusForDirectoryTransition();
    unawaited(
      ref.read(browserProvider.notifier).goUp().then((ok) {
        if (ok && isMounted()) {
          _clearFocusMemorySubtree(serverId, departedPath);
        }
      }),
    );
  }

  void syncFocusOnDirectoryChange(
    BrowserState state, {
    required List<FileEntry> visible,
    required bool mediaOnly,
  }) {
    if (state.isLoading) {
      _scheduleLoadingFocusHold();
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
        !loadingFocusNode.hasFocus) {
      _lastEntryCount = state.entries.length;
      _lastVisibleCount = visible.length;
      if (grewFromLoadMore && visible.isNotEmpty) {
        _guardLoadMoreFocus(visible.length);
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
      pendingFocusIndex = null;
    }
    pruneFocusNodes(visible.length);
    if (visible.isEmpty) {
      focusedIndexNotifier.value = 0;
      _scheduleEmptyFocusFallback(isSearching: state.isSearching);
      return;
    }

    final targetIndex = _resolveRememberedTargetIndex(
      state,
      visibleCount: visible.length,
      pathChanged: pathChanged,
      finishedLoading: finishedLoading,
    );
    focusedIndexNotifier.value = targetIndex;
    final inBucketStrip = bucketNodes.any((n) => n.hasFocus);
    final shouldAcquireFocus =
        pathChanged ||
        (finishedLoading && !inBucketStrip) ||
        searchingChanged ||
        loadingFocusNode.hasFocus ||
        (becameNonEmpty && !inBucketStrip);
    if (shouldAcquireFocus) {
      _scheduleGridFocusAcquisition(targetIndex, visible.length);
    }
  }

  void _scheduleLoadingFocusHold() {
    if (_wasLoading && loadingFocusNode.hasFocus) return;
    _wasLoading = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted() || !ref.read(browserProvider).isLoading) return;
      final route = ModalRoute.of(getContext());
      if (route != null && !route.isCurrent) return;
      if (loadingFocusNode.context != null && !loadingFocusNode.hasFocus) {
        loadingFocusNode.requestFocus();
      }
    });
  }

  void _guardLoadMoreFocus(int visibleCount) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted()) return;
      final route = ModalRoute.of(getContext());
      if (route != null && !route.isCurrent) return;
      if (FocusManager.instance.primaryFocus == null) {
        final restore = (pendingFocusIndex ?? focusedIndexNotifier.value).clamp(
          0,
          visibleCount - 1,
        );
        focusGridIndex(
          restore,
          visibleCount: visibleCount,
          crossAxisCount: lastCrossAxisCount,
          rowExtent: lastRowExtent,
          isRepeat: true,
        );
      }
    });
  }

  void _scheduleEmptyFocusFallback({required bool isSearching}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted()) return;
      final route = ModalRoute.of(getContext());
      if (route != null && !route.isCurrent) return;
      if (emptyActionNode.context != null) {
        emptyActionNode.requestFocus();
      } else if (isSearching && searchPillNode.context != null) {
        searchPillNode.requestFocus();
      } else if (sitePillNode.context != null) {
        sitePillNode.requestFocus();
      }
    });
  }

  int _resolveRememberedTargetIndex(
    BrowserState state, {
    required int visibleCount,
    required bool pathChanged,
    required bool finishedLoading,
  }) {
    final serverId = ref.read(activeServerIdProvider);
    if (pathChanged &&
        _pendingForwardTargetPath != null &&
        normalizeBoundaryPath(_pendingForwardTargetPath!) ==
            normalizeBoundaryPath(state.path)) {
      _clearFocusMemorySubtree(serverId, state.path);
      _pendingForwardTargetPath = null;
    }
    final int remembered;
    if ((finishedLoading || loadingFocusNode.hasFocus) &&
        !pathChanged &&
        _lastAttemptedFocusIndex != null) {
      remembered = _lastAttemptedFocusIndex!;
    } else if (state.isSearching || _selectedBucket != 'ALL') {
      remembered = 0;
    } else {
      remembered = _focusMemory[_focusMemoryKey(serverId, state.path)] ?? 0;
    }
    return remembered.clamp(0, visibleCount - 1);
  }

  void _scheduleGridFocusAcquisition(int targetIndex, int visibleCount) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted()) return;
      final route = ModalRoute.of(getContext());
      if (route != null && !route.isCurrent) return;
      _lastAttemptedFocusIndex = null;
      if (targetIndex == 0) {
        if (gridScrollController.hasClients &&
            gridScrollController.offset > 0) {
          gridScrollController.jumpTo(0);
        }
        final firstNode = nodeForIndex(0);
        if (firstNode.context != null) {
          pendingFocusIndex = null;
          firstNode.requestFocus();
        } else {
          focusGridIndex(
            0,
            visibleCount: visibleCount,
            crossAxisCount: lastCrossAxisCount,
            rowExtent: lastRowExtent,
            isRepeat: true,
          );
        }
      } else {
        focusGridIndex(
          targetIndex,
          visibleCount: visibleCount,
          crossAxisCount: lastCrossAxisCount,
          rowExtent: lastRowExtent,
          isRepeat: true,
        );
      }
    });
  }

  void resetBucketToAll() {
    updateState(() => _selectedBucket = 'ALL');
  }

  void selectBucket(String bucket) {
    if (_selectedBucket == bucket) return;
    focusedIndexNotifier.value = 0;
    pendingFocusIndex = null;
    updateState(() {
      _selectedBucket = bucket;
    });
    if (gridScrollController.hasClients && gridScrollController.offset > 0) {
      gridScrollController.jumpTo(0);
    }
    if (bucket != 'ALL') {
      final current = ref.read(browserProvider);
      if (current.hasMore && !current.isLoading && !current.isLoadingMore) {
        unawaited(ref.read(browserProvider.notifier).loadAllForFilter());
      }
    }
  }

  void focusFirstGridItem(int visibleCount) {
    if (visibleCount <= 0) return;
    if (gridScrollController.hasClients && gridScrollController.offset > 0) {
      gridScrollController.jumpTo(0);
    }
    pendingFocusIndex = 0;
    focusedIndexNotifier.value = 0;
    final firstNode = nodeForIndex(0);
    if (firstNode.context != null) {
      pendingFocusIndex = null;
      firstNode.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        fulfillPendingFocus(0);
      });
    }
  }

  void focusSelectedBucketChip() {
    final idx = kTvJumpBuckets
        .indexOf(_selectedBucket)
        .clamp(0, bucketNodes.length - 1);
    bucketNodes[idx].requestFocus();
  }

  void focusPrimaryContentOrEmpty(int visibleCount) {
    if (visibleCount > 0) {
      focusFirstGridItem(visibleCount);
    } else if (emptyActionNode.context != null) {
      emptyActionNode.requestFocus();
    }
  }

  KeyEventResult handleHeaderKeyEvent({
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
        if (showHomeShelf && homeShelfNodes.isNotEmpty) {
          TvLinearFocusHelper.focusAndReveal(homeShelfNodes.first);
        } else if (showIndexStrip) {
          focusSelectedBucketChip();
        } else {
          focusPrimaryContentOrEmpty(visibleCount);
        }
      },
      clampHorizontal: true,
      clampUp: true,
      clampDown: true,
    );
  }

  void handleBackStep(
    BrowserState state,
    AppLocalizations strings, {
    required bool allowExit,
  }) {
    final now = DateTime.now();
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
      selectBucket('ALL');
      return;
    }
    if (!state.isAtRoot) {
      goUpDirectory(state);
      return;
    }
    if (!allowExit) return;

    if (_lastBackAttempt != null &&
        now.difference(_lastBackAttempt!) < const Duration(seconds: 2)) {
      unawaited(SystemNavigator.pop());
      return;
    }
    _lastBackAttempt = now;
    ScaffoldMessenger.of(getContext())
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(strings.pressBackAgainToExitTv),
        ),
      );
  }

  void enterDir(BrowserState state, int index, FileEntry entry) {
    final serverId = ref.read(activeServerIdProvider);
    _lastAttemptedFocusIndex = index;
    _pendingForwardTargetPath = entry.path;
    if (_selectedBucket == 'ALL' && !state.isSearching) {
      _focusMemory[_focusMemoryKey(serverId, state.path)] = index;
    }
    parkFocusForDirectoryTransition();
    unawaited(
      ref.read(browserProvider.notifier).enterDirectory(entry).then((ok) {
        if (!ok && isMounted() && _pendingForwardTargetPath == entry.path) {
          final current = ref.read(browserProvider);
          if (!current.requiresPassword && !current.requires2fa) {
            _pendingForwardTargetPath = null;
          }
        }
      }),
    );
  }

  void toggleFavoriteEntry(
    String serverId,
    FileEntry entry,
    AppLocalizations strings,
  ) {
    final wasFavorite = ref
        .read(libraryProvider)
        .isFavorite(serverId, entry.path);
    ref
        .read(libraryProvider.notifier)
        .toggleFavorite(serverId: serverId, entry: entry);
    if (!isMounted()) return;
    ScaffoldMessenger.of(getContext())
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            wasFavorite
                ? strings.tvRemovedFromFavorites(entry.name)
                : strings.tvAddedToFavorites(entry.name),
          ),
        ),
      );
  }

  void openFavoriteItem(FavoriteItem fav) {
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    final strings = ref.read(appLocalizationsProvider);
    final isUnsupportedLocal = fav.serverId == kLocalServerId;
    if (isUnsupportedLocal || !servers.any((s) => s.id == fav.serverId)) {
      if (isMounted()) {
        ScaffoldMessenger.of(getContext())
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                isUnsupportedLocal
                    ? strings.tvUnsupportedLocalSiteNotice
                    : strings.siteRemovedCannotOpen,
              ),
            ),
          );
      }
      return;
    }
    final currentServerId = ref.read(activeServerIdProvider);
    final crossSite = currentServerId != fav.serverId;
    if (fav.isDir) {
      _openFavoriteDirectory(fav, crossSite: crossSite);
    } else {
      if (crossSite) {
        ref.read(activeServerIdProvider.notifier).select(fav.serverId);
      }
      onOpenEntry(fav.toFileEntry());
    }
  }

  void _openFavoriteDirectory(FavoriteItem fav, {required bool crossSite}) {
    _pendingForwardTargetPath = fav.path;
    parkFocusForDirectoryTransition();
    if (crossSite) {
      _selectedBucket = 'ALL';
      _focusMemory.clear();
      focusedIndexNotifier.value = 0;
      _lastAttemptedFocusIndex = null;
      unawaited(
        ref
            .read(browserProvider.notifier)
            .openLocation(fav.serverId, fav.path, replaceCurrentListing: true)
            .then((ok) {
              if (!ok && isMounted() && _pendingForwardTargetPath == fav.path) {
                final current = ref.read(browserProvider);
                if (!current.requiresPassword && !current.requires2fa) {
                  _pendingForwardTargetPath = null;
                }
              }
            }),
      );
      return;
    }
    _lastAttemptedFocusIndex = focusedIndexNotifier.value;
    unawaited(
      ref.read(browserProvider.notifier).navigateTo(fav.path).then((ok) {
        if (!isMounted()) return;
        if (ok) {
          if (_selectedBucket != 'ALL') {
            updateState(() => _selectedBucket = 'ALL');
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
}
