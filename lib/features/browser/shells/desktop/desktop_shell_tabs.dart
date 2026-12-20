part of '../desktop_shell.dart';

/// Tab lifecycle, selection state, navigation history, column resizing, and context menus.
extension _DesktopShellTabs on _DesktopShellState {
  void _resizeDesktopColumns({double? sizeDelta, double? modifiedDelta}) {
    final settings = ref.read(appSettingsProvider);
    final current = _dragColWidths.value;
    var sizeW = current.size ?? settings.desktopSizeColWidth;
    var modW = current.modified ?? settings.desktopModifiedColWidth;
    if (sizeDelta != null) {
      // Dragging the Name | Size handle left widens Size; right widens Name.
      sizeW = (sizeW - sizeDelta).clamp(72.0, 220.0);
    }
    if (modifiedDelta != null) {
      // Dragging the Size | Modified handle left widens Modified; right widens Size.
      modW = (modW - modifiedDelta).clamp(116.0, 280.0);
    }
    _dragColWidths.value = (size: sizeW, modified: modW);
    _colPersistTimer?.cancel();
    _colPersistTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      ref
          .read(appSettingsProvider.notifier)
          .setDesktopColumnWidths(sizeWidth: sizeW, modifiedWidth: modW);
    });
  }

  void _resetDesktopColumns() {
    _colPersistTimer?.cancel();
    _dragColWidths.value = (size: 108, modified: 172);
    ref
        .read(appSettingsProvider.notifier)
        .setDesktopColumnWidths(sizeWidth: 108, modifiedWidth: 172);
  }

  void _resizeSplitRatio({
    required double dx,
    required double splitTotalWidth,
    required double effectiveMin,
  }) {
    if (splitTotalWidth <= 0) return;
    final maxPrimaryW = splitTotalWidth - effectiveMin;
    if (maxPrimaryW <= effectiveMin) return;
    // Derive current rendered width from the live drag ValueNotifier (not a
    // frame-captured closure width) so multiple PointerMoveEvents within one
    // frame accumulate without losing deltas, while clamping to effectiveMin
    // eliminates narrow-window drag deadzones.
    final currentRatio =
        (_dragSplitRatio.value ??
                ref.read(appSettingsProvider).desktopSplitRatio)
            .clamp(0.25, 0.75);
    final currentPrimaryW = (splitTotalWidth * currentRatio).clamp(
      effectiveMin,
      maxPrimaryW,
    );
    final nextPrimaryW = (currentPrimaryW + dx).clamp(
      effectiveMin,
      maxPrimaryW,
    );
    final nextRatio = (nextPrimaryW / splitTotalWidth).clamp(0.25, 0.75);
    _dragSplitRatio.value = nextRatio;
    _splitPersistTimer?.cancel();
    _splitPersistTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      ref.read(appSettingsProvider.notifier).setDesktopSplitRatio(nextRatio);
      _dragSplitRatio.value = null;
    });
  }

  void _resetSplitRatio() {
    _splitPersistTimer?.cancel();
    _dragSplitRatio.value = null;
    ref.read(appSettingsProvider.notifier).setDesktopSplitRatio(0.5);
  }

  void _syncTabsForDirectoryMutations(
    String serverId, {
    required Set<String> affectedDirs,
    Set<String> removedDirs = const <String>{},
    List<UndoRelocatedDir> relocatedDirs = const <UndoRelocatedDir>[],
  }) {
    final caseInsensitive = FileUndoNotifier.isCaseInsensitiveLocalForServer(
      serverId,
    );
    final localRoots = ref.read(localRootsProvider);
    final isAndroid = ref.read(isAndroidHostProvider);

    String? matchingRemovedFor(String path) {
      String? shallowest;
      for (final removed in removedDirs) {
        if (isSameOrInsideStrictDir(
          path,
          removed,
          caseInsensitive: caseInsensitive,
        )) {
          if (shallowest == null || removed.length < shallowest.length) {
            shallowest = removed;
          }
        }
      }
      return shallowest;
    }

    String? relocatedPathFor(String path) => resolveRelocatedPath(
      path,
      relocatedDirs,
      caseInsensitive: caseInsensitive,
    );

    bool sameNavEntry(DesktopNavEntry a, DesktopNavEntry b) {
      if (a.section != b.section || a.serverId != b.serverId) return false;
      if (a.section != DesktopContentSection.files) return true;
      final normA = normalizeBoundaryPath(a.path);
      final normB = normalizeBoundaryPath(b.path);
      if (caseInsensitive && a.serverId == serverId) {
        return normA.toLowerCase() == normB.toLowerCase();
      }
      return normA == normB;
    }

    bool rewriteNavStack(List<DesktopNavEntry> stack) {
      if (stack.isEmpty || (removedDirs.isEmpty && relocatedDirs.isEmpty)) {
        return false;
      }
      final next = <DesktopNavEntry>[];
      var mutated = false;
      for (final entry in stack) {
        if (entry.section != DesktopContentSection.files ||
            entry.serverId != serverId) {
          if (next.isEmpty || !sameNavEntry(next.last, entry)) {
            next.add(entry);
          } else {
            mutated = true;
          }
          continue;
        }
        if (matchingRemovedFor(entry.path) != null) {
          mutated = true;
          continue;
        }
        final relocated = relocatedPathFor(entry.path);
        final updated = relocated != null
            ? DesktopNavEntry(
                section: DesktopContentSection.files,
                serverId: entry.serverId,
                path: relocated,
              )
            : entry;
        if (relocated != null) {
          mutated = true;
        }
        if (next.isEmpty || !sameNavEntry(next.last, updated)) {
          next.add(updated);
        } else {
          mutated = true;
        }
      }
      if (!mutated) return false;
      stack
        ..clear()
        ..addAll(next);
      return true;
    }

    var changedUiState = false;
    for (var i = 0; i < _tabs.length; i += 1) {
      final tab = _tabs[i];
      if (rewriteNavStack(tab.navBackStack)) changedUiState = true;
      if (rewriteNavStack(tab.navForwardStack)) changedUiState = true;

      String? activeTabSyncTarget;
      final tracked = tab.trackedNavEntry;
      if (tracked != null &&
          tracked.section == DesktopContentSection.files &&
          tracked.serverId == serverId) {
        final removed = matchingRemovedFor(tracked.path);
        if (removed != null) {
          final fallbackParent = FileUndoNotifier.clampParentForRemovedDir(
            serverId: serverId,
            removedDir: removed,
            localRoots: localRoots,
            isAndroid: isAndroid,
          );
          tab.trackedNavEntry = DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: serverId,
            path: fallbackParent,
          );
          if (i == _activeTabIndex) {
            activeTabSyncTarget = fallbackParent;
          }
          changedUiState = true;
        } else {
          final relocated = relocatedPathFor(tracked.path);
          if (relocated != null) {
            tab.trackedNavEntry = DesktopNavEntry(
              section: DesktopContentSection.files,
              serverId: serverId,
              path: relocated,
            );
            if (i == _activeTabIndex) {
              activeTabSyncTarget = relocated;
            }
            changedUiState = true;
          }
        }
        final updatedTracked = tab.trackedNavEntry!;
        while (tab.navBackStack.isNotEmpty &&
            sameNavEntry(tab.navBackStack.last, updatedTracked)) {
          tab.navBackStack.removeLast();
          changedUiState = true;
        }
        while (tab.navForwardStack.isNotEmpty &&
            sameNavEntry(tab.navForwardStack.last, updatedTracked)) {
          tab.navForwardStack.removeLast();
          changedUiState = true;
        }
      }

      if (i == _activeTabIndex) {
        if (activeTabSyncTarget != null &&
            tab.section == DesktopContentSection.files &&
            tab.serverId == serverId) {
          tab.path = activeTabSyncTarget;
          tab.snapshot = null;
          tab.selectedPaths.clear();
          _lastPath = activeTabSyncTarget;
          final expectedTabId = tab.id;
          final targetToSync = activeTabSyncTarget;
          // During Undo/Redo, `_refreshAfterMutation` synchronously starts
          // `paneNotifier.load(path: targetToSync, refresh: true)` right after
          // state updates. For direct non-Undo mutations (e.g. Split View
          // secondary pane renaming/deleting the active primary tab's folder),
          // reload the active pane once the microtask drains so `browserProvider`
          // and `trackedNavEntry` never diverge or corrupt `navBackStack`.
          Future<void>.microtask(() {
            if (!mounted) return;
            if (_activeTab.id != expectedTabId ||
                _activeTab.section != DesktopContentSection.files) {
              return;
            }
            if (ref.read(activeServerIdProvider) != serverId) return;
            final livePath = normalizeBoundaryPath(
              ref.read(browserProvider).path,
            );
            final stillAffected =
                matchingRemovedFor(livePath) != null ||
                relocatedPathFor(livePath) != null;
            if (stillAffected && livePath != targetToSync) {
              unawaited(
                ref
                    .read(browserProvider.notifier)
                    .load(path: targetToSync, refresh: true),
              );
            }
          });
        }
        continue;
      }
      if (tab.section != DesktopContentSection.files ||
          tab.serverId != serverId) {
        continue;
      }
      final tabNorm = normalizeBoundaryPath(tab.path);
      final removed = matchingRemovedFor(tabNorm);
      if (removed != null) {
        tab.path = FileUndoNotifier.clampParentForRemovedDir(
          serverId: serverId,
          removedDir: removed,
          localRoots: localRoots,
          isAndroid: isAndroid,
        );
        tab.snapshot = null;
        tab.selectedPaths.clear();
        changedUiState = true;
        continue;
      }
      final relocated = relocatedPathFor(tabNorm);
      if (relocated != null) {
        tab.path = relocated;
        tab.snapshot = null;
        tab.selectedPaths.clear();
        changedUiState = true;
        continue;
      }
      if (tab.snapshot == null) continue;
      final stale =
          tab.snapshot!.isSearching ||
          affectedDirs.any((dir) {
            final normDir = normalizeBoundaryPath(dir);
            if (caseInsensitive) {
              if (normDir.toLowerCase() == tabNorm.toLowerCase()) return true;
            } else if (normDir == tabNorm) {
              return true;
            }
            return isSameOrInsideStrictDir(
              tabNorm,
              normDir,
              caseInsensitive: caseInsensitive,
            );
          });
      if (stale) {
        tab.snapshot = null;
      }
    }
    if (changedUiState && mounted) {
      _updateState(() {});
    }
  }

  void _toggleTransferDrawer() {
    final opening = !ref.read(transferDrawerProvider);
    ref.read(transferDrawerProvider.notifier).setOpen(opening);
    if (opening) {
      final width = MediaQuery.sizeOf(context).width;
      if (width < 1480 && _inspectorOpen) {
        _updateState(() => _inspectorOpen = false);
      }
      if (width < 1560 && _splitViewOpen) {
        _setSplitViewOpen(false);
      }
    }
  }

  void _captureActiveTabState() {
    final tab = _activeTab;
    if (tab.section != DesktopContentSection.files) return;
    final currentState = ref.read(browserProvider);
    tab.path = currentState.path;
    tab.serverId = ref.read(activeServerIdProvider);
    if (!currentState.isLoading &&
        currentState.hasLoaded &&
        currentState.errorMessage == null) {
      tab.snapshot = currentState;
    } else if (tab.snapshot != null &&
        (tab.snapshot!.path != currentState.path || !currentState.hasLoaded)) {
      tab.snapshot = null;
    }
    tab.searchText = _search.text;
    if (_scrollController.hasClients) {
      tab.scrollOffset = _scrollController.offset;
    }
  }

  String? _resolveValidServerId(String? candidate) {
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    if (candidate != null &&
        (candidate == kLocalServerId ||
            servers.any((s) => s.id == candidate))) {
      return candidate;
    }
    final active = ref.read(activeServerIdProvider);
    if (active != null &&
        (active == kLocalServerId || servers.any((s) => s.id == active))) {
      return active;
    }
    if (servers.isNotEmpty) return servers.first.id;
    return kLocalServerId;
  }

  void _restoreActiveTabState() {
    final target = _activeTab;
    _search.text = target.searchText;
    if (target.section != DesktopContentSection.files) {
      _lastPath = target.path;
      return;
    }

    final validSid = _resolveValidServerId(target.serverId);
    if (validSid != target.serverId) {
      // Evict deleted site from saved tab state cleanly instead of reviving a dead ID.
      final fallbackPath = validSid == null
          ? '/'
          : defaultRootPathForServer(
              serverId: validSid,
              localRoots: ref.read(localRootsProvider),
              isAndroid: ref.read(isAndroidHostProvider),
            );
      target
        ..serverId = validSid
        ..path = fallbackPath
        ..snapshot = null
        ..selectedPaths.clear();
    }
    _lastPath = target.path;

    final currentServerId = ref.read(activeServerIdProvider);
    if (validSid != null && validSid != currentServerId) {
      _restoringTabServer = true;
      try {
        ref.read(browserProvider.notifier).suppressNextServerAutoLoad();
        ref.read(activeServerIdProvider.notifier).select(validSid);
      } finally {
        _restoringTabServer = false;
      }
    }

    final savedSnapshot = target.snapshot;
    if (savedSnapshot != null && savedSnapshot.path == target.path) {
      _tabScrollRestoreGen += 1;
      ref.read(browserProvider.notifier).restoreSnapshot(savedSnapshot);
      final savedOffset = target.scrollOffset;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        final max = _scrollController.position.maxScrollExtent;
        _scrollController.jumpTo(savedOffset.clamp(0.0, max));
      });
    } else {
      unawaited(
        ref
            .read(browserProvider.notifier)
            .navigateTo(target.path, replaceCurrentListing: true),
      );
    }
  }

  void _syncActiveTab(BrowserState state) {
    final active = _activeTab;
    if (active.section != DesktopContentSection.files) return;
    if (!state.isLoading || !state.hasLoaded) {
      active.path = state.path;
      active.serverId = ref.read(activeServerIdProvider);
    }
    if (!state.isLoading && state.hasLoaded && state.errorMessage == null) {
      active.snapshot = state;
    } else if (active.snapshot != null &&
        (active.snapshot!.path != state.path || !state.hasLoaded)) {
      active.snapshot = null;
    }
  }

  void _openNewTab() {
    DesktopDragSession.cancelActiveDrag();
    _navGeneration += 1;
    _pendingHistoryNav = null;
    _captureActiveTabState();
    final preferredSid = _activeTab.section == DesktopContentSection.files
        ? (_activeTab.serverId ?? ref.read(activeServerIdProvider))
        : ref.read(activeServerIdProvider);
    final targetServerId = _resolveValidServerId(preferredSid);
    final targetPath = targetServerId == kLocalServerId
        ? defaultRootPathForServer(
            serverId: kLocalServerId,
            localRoots: ref.read(localRootsProvider),
            isAndroid: ref.read(isAndroidHostProvider),
          )
        : '/';
    final newTab =
        DesktopBrowserTab(
            id: _nextTabId++,
            serverId: targetServerId,
            path: targetPath,
          )
          ..trackedNavEntry = DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: targetServerId,
            path: targetPath,
          );
    _updateState(() {
      _tabs.add(newTab);
      _activeTabIndex = _tabs.length - 1;
      _search.clear();
      _lastPath = targetPath;
    });
    final currentSid = ref.read(activeServerIdProvider);
    if (targetServerId != null && targetServerId != currentSid) {
      _restoringTabServer = true;
      try {
        ref.read(browserProvider.notifier).suppressNextServerAutoLoad();
        ref.read(activeServerIdProvider.notifier).select(targetServerId);
      } finally {
        _restoringTabServer = false;
      }
    }
    unawaited(
      ref
          .read(browserProvider.notifier)
          .navigateTo(targetPath, replaceCurrentListing: true),
    );
  }

  void _openFolderInNewTab({required String serverId, required String path}) {
    DesktopDragSession.cancelActiveDrag();
    _navGeneration += 1;
    _pendingHistoryNav = null;
    _captureActiveTabState();
    final targetServerId = _resolveValidServerId(serverId);
    final targetPath = targetServerId == serverId
        ? normalizeBoundaryPath(path)
        : (targetServerId == null
              ? '/'
              : defaultRootPathForServer(
                  serverId: targetServerId,
                  localRoots: ref.read(localRootsProvider),
                  isAndroid: ref.read(isAndroidHostProvider),
                ));
    final newTab =
        DesktopBrowserTab(
            id: _nextTabId++,
            serverId: targetServerId,
            path: targetPath,
          )
          ..trackedNavEntry = DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: targetServerId,
            path: targetPath,
          );
    _updateState(() {
      _tabs.add(newTab);
      _activeTabIndex = _tabs.length - 1;
      _search.clear();
      _lastPath = targetPath;
    });
    final currentSid = ref.read(activeServerIdProvider);
    if (targetServerId != null && targetServerId != currentSid) {
      _restoringTabServer = true;
      try {
        ref.read(browserProvider.notifier).suppressNextServerAutoLoad();
        ref.read(activeServerIdProvider.notifier).select(targetServerId);
      } finally {
        _restoringTabServer = false;
      }
    }
    unawaited(
      ref
          .read(browserProvider.notifier)
          .navigateTo(targetPath, replaceCurrentListing: true),
    );
  }

  void _switchTab(int index) {
    if (index < 0 || index >= _tabs.length || index == _activeTabIndex) return;
    DesktopDragSession.cancelActiveDrag();
    _navGeneration += 1;
    _pendingHistoryNav = null;
    _captureActiveTabState();
    _updateState(() => _activeTabIndex = index);
    _restoreActiveTabState();
  }

  void _closeTab(int index) {
    if (_tabs.length <= 1 || index < 0 || index >= _tabs.length) return;
    DesktopDragSession.cancelActiveDrag();
    _navGeneration += 1;
    _pendingHistoryNav = null;
    final wasActive = index == _activeTabIndex;
    if (!wasActive) {
      _captureActiveTabState();
    }
    _updateState(() {
      _tabs.removeAt(index);
      if (_activeTabIndex >= _tabs.length) {
        _activeTabIndex = _tabs.length - 1;
      } else if (index < _activeTabIndex) {
        _activeTabIndex -= 1;
      }
    });
    if (wasActive) {
      _restoreActiveTabState();
    }
  }

  void _syncSelectionForState(BrowserState state) {
    if (state.path != _lastPath) {
      _lastPath = state.path;
      _activeTab.selectedPaths.clear();
      _activeTab.selectionAnchorPath = null;
      _activeTab.focusedIndex = null;
      return;
    }
    final visible = _visibleEntries(state);
    if (_activeTab.focusedIndex != null &&
        (_activeTab.focusedIndex! < 0 ||
            _activeTab.focusedIndex! >= visible.length)) {
      _activeTab.focusedIndex = visible.isEmpty ? null : visible.length - 1;
    }
    if (_activeTab.selectedPaths.isEmpty) return;
    final valid = visible.map((e) => e.path).toSet();
    _activeTab.selectedPaths.removeWhere((p) => !valid.contains(p));
    if (_activeTab.selectionAnchorPath != null &&
        !valid.contains(_activeTab.selectionAnchorPath)) {
      _activeTab.selectionAnchorPath = null;
    }
  }

  List<FileEntry> _selectedEntries(BrowserState state) {
    if (_selectedPaths.isEmpty) return const <FileEntry>[];
    return _visibleEntries(state)
        .where((entry) => _selectedPaths.contains(entry.path))
        .toList();
  }

  void _handleRowTap(BrowserState state, int index, FileEntry entry) {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    final ctrlOrMeta =
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight) ||
        keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight);
    final shift =
        keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);

    if (shift && _activeTab.selectionAnchorPath != null) {
      final visible = _visibleEntries(state);
      final anchorIdx = visible.indexWhere(
        (e) => e.path == _activeTab.selectionAnchorPath,
      );
      if (anchorIdx >= 0) {
        final start = anchorIdx < index ? anchorIdx : index;
        final end = anchorIdx > index ? anchorIdx : index;
        _updateState(() {
          if (!ctrlOrMeta) _selectedPaths.clear();
          for (var i = start; i <= end && i < visible.length; i++) {
            _selectedPaths.add(visible[i].path);
          }
          _activeTab.focusedIndex = index;
        });
        return;
      }
    }

    if (ctrlOrMeta) {
      _updateState(() {
        if (!_selectedPaths.add(entry.path)) {
          _selectedPaths.remove(entry.path);
        }
        _activeTab.selectionAnchorPath = entry.path;
        _activeTab.focusedIndex = index;
      });
      return;
    }

    final isKeyboardEnter =
        keys.contains(LogicalKeyboardKey.enter) ||
        keys.contains(LogicalKeyboardKey.numpadEnter);
    if (isKeyboardEnter) {
      _lastTappedPath = null;
      _lastTapAt = null;
      _open(entry);
      return;
    }

    final now = DateTime.now();
    final isDoubleClick =
        _lastTappedPath == entry.path &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!).inMilliseconds <= kDesktopDoubleClickMs;
    if (isDoubleClick) {
      _lastTappedPath = null;
      _lastTapAt = null;
      _open(entry);
      return;
    }
    _lastTappedPath = entry.path;
    _lastTapAt = now;
    _updateState(() {
      _selectedPaths
        ..clear()
        ..add(entry.path);
      _activeTab.selectionAnchorPath = entry.path;
      _activeTab.focusedIndex = index;
    });
  }

  void _selectAll(BrowserState state) {
    final visible = _visibleEntries(state);
    if (visible.isEmpty) return;
    _updateState(() {
      _selectedPaths
        ..clear()
        ..addAll(visible.map((e) => e.path));
      _activeTab.selectionAnchorPath = visible.first.path;
      _activeTab.focusedIndex ??= 0;
    });
  }

  void _clearSelection() {
    if (_selectedPaths.isEmpty && _activeTab.selectionAnchorPath == null) {
      return;
    }
    _updateState(() {
      _selectedPaths.clear();
      _activeTab.selectionAnchorPath = null;
    });
  }

  bool _sameDesktopNavEntry(DesktopNavEntry a, DesktopNavEntry b) {
    if (a.section != b.section) return false;
    if (a.section != DesktopContentSection.files) return true;
    return a.serverId == b.serverId &&
        normalizeBoundaryPath(a.path) == normalizeBoundaryPath(b.path);
  }

  void _syncNavHistory(BrowserState state) {
    if (_applyingNavEntry) return;
    final tab = _activeTab;
    if (tab.section == DesktopContentSection.files &&
        state.isLoading &&
        tab.trackedNavEntry != null) {
      return;
    }
    final current = tab.section == DesktopContentSection.files
        ? DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: ref.read(activeServerIdProvider),
            path: normalizeBoundaryPath(state.path),
          )
        : DesktopNavEntry(section: tab.section);
    final tracked = tab.trackedNavEntry;
    if (tracked == null) {
      tab.trackedNavEntry = current;
      return;
    }

    final pending = _pendingHistoryNav;
    if (pending != null) {
      if (pending.tabId == tab.id &&
          pending.gen == _navGeneration &&
          tab.section == DesktopContentSection.files &&
          state.hasLoaded &&
          !state.isLoading &&
          _sameDesktopNavEntry(pending.target, current)) {
        _pendingHistoryNav = null;
        if (pending.isBack) {
          if (tab.navBackStack.isNotEmpty &&
              _sameDesktopNavEntry(tab.navBackStack.last, pending.stackEntry)) {
            tab.navBackStack.removeLast();
          }
          tab.navForwardStack.add(pending.origin);
        } else {
          if (tab.navForwardStack.isNotEmpty &&
              _sameDesktopNavEntry(
                tab.navForwardStack.last,
                pending.stackEntry,
              )) {
            tab.navForwardStack.removeLast();
          }
          tab.navBackStack.add(pending.origin);
          if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
        }
        tab.trackedNavEntry = current;
        _clearFilterState(reloadIfSearching: false);
        return;
      }
      if (!_sameDesktopNavEntry(current, tracked)) {
        _pendingHistoryNav = null;
      }
    }

    if (!_sameDesktopNavEntry(current, tracked)) {
      tab.navBackStack.add(tracked);
      if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
      tab.navForwardStack.clear();
      tab.trackedNavEntry = current;
      if (tab.section == DesktopContentSection.files &&
          state.hasLoaded &&
          !state.isLoading) {
        _clearFilterState(reloadIfSearching: false);
      }
    }
  }

  void _applyNavEntry(
    DesktopNavEntry target, {
    required bool recordHistory,
    DesktopNavEntry? pendingHistoryStackEntry,
    bool? pendingHistoryIsBack,
  }) {
    final tab = _activeTab;
    var resolvedTarget = target;
    if (target.section == DesktopContentSection.files) {
      final requestedSid = target.serverId ?? ref.read(activeServerIdProvider);
      final validSid = _resolveValidServerId(requestedSid);
      if (validSid != requestedSid) {
        final fallbackPath = validSid == null
            ? '/'
            : defaultRootPathForServer(
                serverId: validSid,
                localRoots: ref.read(localRootsProvider),
                isAndroid: ref.read(isAndroidHostProvider),
              );
        resolvedTarget = DesktopNavEntry(
          section: DesktopContentSection.files,
          serverId: validSid,
          path: normalizeBoundaryPath(fallbackPath),
        );
      } else {
        resolvedTarget = DesktopNavEntry(
          section: DesktopContentSection.files,
          serverId: validSid,
          path: normalizeBoundaryPath(target.path),
        );
      }
    }
    final browserState = ref.read(browserProvider);
    final current =
        tab.trackedNavEntry ??
        (tab.section == DesktopContentSection.files
            ? DesktopNavEntry(
                section: DesktopContentSection.files,
                serverId: ref.read(activeServerIdProvider),
                path: normalizeBoundaryPath(browserState.path),
              )
            : DesktopNavEntry(section: tab.section));
    if (_sameDesktopNavEntry(resolvedTarget, current) &&
        !(resolvedTarget.section == DesktopContentSection.files &&
            browserState.isSearching)) {
      return;
    }

    final currentSid = ref.read(activeServerIdProvider);
    final targetSid = resolvedTarget.serverId ?? currentSid;
    final isSameServerFilesToFiles =
        tab.section == DesktopContentSection.files &&
        resolvedTarget.section == DesktopContentSection.files &&
        targetSid != null &&
        targetSid == currentSid &&
        browserState.hasLoaded;

    if (isSameServerFilesToFiles) {
      if (pendingHistoryIsBack != null && pendingHistoryStackEntry != null) {
        final activePending = _pendingHistoryNav;
        if (activePending != null &&
            activePending.tabId == tab.id &&
            activePending.gen == _navGeneration &&
            activePending.isBack == pendingHistoryIsBack &&
            _sameDesktopNavEntry(activePending.target, resolvedTarget)) {
          return;
        }
        final gen = ++_navGeneration;
        _pendingHistoryNav = (
          tabId: tab.id,
          gen: gen,
          target: resolvedTarget,
          stackEntry: pendingHistoryStackEntry,
          origin: current,
          isBack: pendingHistoryIsBack,
        );
        unawaited(
          ref
              .read(browserProvider.notifier)
              .navigateTo(resolvedTarget.path)
              .then((ok) {
                if (!ok && mounted && _pendingHistoryNav?.gen == gen) {
                  _pendingHistoryNav = null;
                }
              }),
        );
        return;
      }
      _navGeneration += 1;
      _pendingHistoryNav = null;
      unawaited(
        ref.read(browserProvider.notifier).navigateTo(resolvedTarget.path),
      );
      return;
    }

    _navGeneration += 1;
    _pendingHistoryNav = null;
    if (pendingHistoryIsBack != null && pendingHistoryStackEntry != null) {
      if (pendingHistoryIsBack) {
        if (tab.navBackStack.isNotEmpty &&
            _sameDesktopNavEntry(
              tab.navBackStack.last,
              pendingHistoryStackEntry,
            )) {
          tab.navBackStack.removeLast();
        }
        tab.navForwardStack.add(current);
      } else {
        if (tab.navForwardStack.isNotEmpty &&
            _sameDesktopNavEntry(
              tab.navForwardStack.last,
              pendingHistoryStackEntry,
            )) {
          tab.navForwardStack.removeLast();
        }
        tab.navBackStack.add(current);
        if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
      }
    } else if (recordHistory) {
      tab.navBackStack.add(current);
      if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
      tab.navForwardStack.clear();
    }
    _applyingNavEntry = true;
    try {
      tab.trackedNavEntry = resolvedTarget;
      _clearFilterState(
        reloadIfSearching:
            resolvedTarget.section != DesktopContentSection.files,
      );

      _updateState(() {
        tab.section = resolvedTarget.section;
        tab.selectedPaths.clear();
        tab.selectionAnchorPath = null;
        tab.focusedIndex = null;
        if (resolvedTarget.section == DesktopContentSection.files) {
          tab.path = resolvedTarget.path;
          if (resolvedTarget.serverId != null) {
            tab.serverId = resolvedTarget.serverId;
          }
        }
      });

      if (resolvedTarget.section == DesktopContentSection.files) {
        final serverChanged = targetSid != null && targetSid != currentSid;
        if (serverChanged) {
          _restoringTabServer = true;
          try {
            ref.read(browserProvider.notifier).suppressNextServerAutoLoad();
            ref.read(activeServerIdProvider.notifier).select(targetSid);
          } finally {
            _restoringTabServer = false;
          }
        }
        final currentPath = normalizeBoundaryPath(
          ref.read(browserProvider).path,
        );
        final needsReplace =
            serverChanged ||
            !browserState.hasLoaded ||
            current.section != DesktopContentSection.files;
        if (needsReplace || currentPath != resolvedTarget.path) {
          unawaited(
            ref
                .read(browserProvider.notifier)
                .navigateTo(
                  resolvedTarget.path,
                  replaceCurrentListing: needsReplace,
                ),
          );
        }
      }
    } finally {
      _applyingNavEntry = false;
    }
  }

  void _openSection(DesktopContentSection next) {
    DesktopDragSession.cancelActiveDrag();
    if (next == DesktopContentSection.files) {
      final sid = _activeTab.serverId ?? ref.read(activeServerIdProvider);
      final path = _activeTab.path.isNotEmpty ? _activeTab.path : '/';
      _applyNavEntry(
        DesktopNavEntry(
          section: DesktopContentSection.files,
          serverId: sid,
          path: path,
        ),
        recordHistory: true,
      );
      return;
    }
    _applyNavEntry(DesktopNavEntry(section: next), recordHistory: true);
  }

  void _openLocation(String serverId, String path) {
    _applyNavEntry(
      DesktopNavEntry(
        section: DesktopContentSection.files,
        serverId: serverId,
        path: path,
      ),
      recordHistory: true,
    );
  }

  void _clearFilterState({bool reloadIfSearching = true}) {
    if (_search.text.isNotEmpty || _activeTab.localFilter.isNotEmpty) {
      _search.clear();
      if (mounted) {
        _updateState(() {
          _activeTab.localFilter = '';
          _activeTab.searchText = '';
        });
      } else {
        _activeTab.localFilter = '';
        _activeTab.searchText = '';
      }
    }
    if (reloadIfSearching && ref.read(browserProvider).isSearching) {
      unawaited(ref.read(browserProvider.notifier).clearSearch());
    }
  }

  void _navigateBack() {
    final tab = _activeTab;
    if (tab.navBackStack.isEmpty) {
      if (tab.section != DesktopContentSection.files) {
        _openSection(DesktopContentSection.files);
      } else {
        final state = ref.read(browserProvider);
        final activeSid = ref.read(activeServerIdProvider);
        final atRoot = isAtEffectiveRootPath(
          serverId: activeSid,
          currentPath: state.path,
          localRoots: ref.read(localRootsProvider),
          isAndroid: ref.read(isAndroidHostProvider),
        );
        if (!atRoot) {
          unawaited(
            ref.read(browserProvider.notifier).goUp().then((ok) {
              if (ok && mounted) {
                _clearFilterState(reloadIfSearching: false);
              }
            }),
          );
        } else {
          _openSection(DesktopContentSection.hub);
        }
      }
      return;
    }
    final prev = tab.navBackStack.last;
    _applyNavEntry(
      prev,
      recordHistory: false,
      pendingHistoryStackEntry: prev,
      pendingHistoryIsBack: true,
    );
  }

  void _navigateForward() {
    final tab = _activeTab;
    if (tab.navForwardStack.isEmpty) return;
    final next = tab.navForwardStack.last;
    _applyNavEntry(
      next,
      recordHistory: false,
      pendingHistoryStackEntry: next,
      pendingHistoryIsBack: false,
    );
  }

  Future<void> _showContextMenu(
    BuildContext context,
    Offset globalPosition,
    FileEntry entry,
  ) async {
    _lastEntryMenuAt = DateTime.now();
    final strings = ref.read(appStringsProvider);
    final activeServerId = ref.read(activeServerIdProvider);
    final perms = ref.read(activeDirectoryPermissionsProvider);
    final splitServerId =
        ref.read(secondaryPaneServerIdProvider) ?? kLocalServerId;
    final splitPath = ref
        .read(directoryPaneProvider(BrowserPaneId.secondary))
        .path;
    final secondaryPerms = _splitViewOpen
        ? (ref
                  .read(
                    pathPermissionsProvider((
                      serverId: splitServerId,
                      path: splitPath,
                    )),
                  )
                  .value ??
              loadingReadOnlyPermissions)
        : loadingReadOnlyPermissions;
    final canCopyToSplit =
        _splitViewOpen &&
        activeServerId != null &&
        canAcceptTransferInto(
          srcServerId: activeServerId,
          dstServerId: splitServerId,
          isMove: false,
          dstPerms: secondaryPerms,
        );
    final canMoveToSplit =
        _splitViewOpen &&
        activeServerId != null &&
        perms.canMove &&
        canAcceptTransferInto(
          srcServerId: activeServerId,
          dstServerId: splitServerId,
          isMove: true,
          dstPerms: secondaryPerms,
        );
    final action = await showDesktopEntryContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      entry: entry,
      canCopyToOtherPane: canCopyToSplit,
      canMoveToOtherPane: canMoveToSplit,
      copyToOtherLabel: strings.l10n.copyToRightPane,
      moveToOtherLabel: strings.l10n.moveToRightPane,
    );
    if (!context.mounted || action == null) return;
    if (action == 'open') {
      _open(entry);
    } else if (action == 'pin') {
      final serverId = ref.read(activeServerIdProvider);
      if (serverId != null) {
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: serverId, entry: entry);
      }
    } else if (action == 'inspect') {
      _updateState(() {
        _selectedPaths
          ..clear()
          ..add(entry.path);
        _inspectorOpen = true;
      });
    } else {
      await _handleAction(context, ref, entry, action);
    }
  }

  Future<void> _showBlankContextMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    final last = _lastEntryMenuAt;
    if (last != null && DateTime.now().difference(last).inMilliseconds < 250) {
      return;
    }
    final settings = ref.read(appSettingsProvider);
    final supportsOfflineDl = ref.read(activeOfflineToolsProvider).isNotEmpty;
    final caps = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    );
    final isLocal = ref.read(isLocalStorageActiveProvider);
    final action = await showDesktopBlankContextMenu(
      context: context,
      ref: ref,
      globalPosition: globalPosition,
      viewMode: _viewMode,
      supportsOfflineDl: supportsOfflineDl,
      supportsUploadFolder: !isLocal && !caps.isTouchPrimary,
    );
    if (!context.mounted || action == null) return;
    final state = ref.read(browserProvider);
    switch (action) {
      case 'refresh':
        await ref.read(browserProvider.notifier).refresh();
      case 'remote_paste':
        await _pasteRemoteClipboard(context);
      case 'new_folder':
        await _promptNewFolder(context, ref);
      case 'upload':
        await _promptUpload(context, ref, state.path);
      case 'upload_folder':
        await BrowserEntryActions.promptUploadFolder(
          context,
          ref,
          currentDir: state.path,
          openTransferDrawer: true,
        );
      case 'offline_download':
        await showOfflineDownloadDialog(
          context: context,
          ref: ref,
          targetPath: state.path,
          serverId: ref.read(activeServerIdProvider),
        );
      case 'toggle_view':
        _toggleViewMode();
      case 'toggle_grid_preview':
        ref
            .read(appSettingsProvider.notifier)
            .setGridInlinePreview(!settings.gridInlinePreview);
      case 'select_all':
        _selectAll(state);
    }
  }
}
