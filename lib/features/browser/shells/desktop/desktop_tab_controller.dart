import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_mutation_sync.dart';
import 'package:orbis/src/rust/models.dart';

typedef _PendingHistoryNav = ({
  int tabId,
  int gen,
  DesktopNavEntry target,
  DesktopNavEntry stackEntry,
  DesktopNavEntry origin,
  bool isBack,
});

/// Standalone controller owning Primary Desktop multi-tab state, per-tab
/// navigation back/forward history, commit-on-success history tracking,
/// directory-mutation cache/path reconciliation, and row selection state.
class DesktopTabController {
  /// Creates a tab controller notifying [onStateChanged] when UI state changes.
  DesktopTabController({required this.onStateChanged});

  /// Callback invoked whenever tab or selection state mutates.
  final VoidCallback onStateChanged;
  final List<DesktopBrowserTab> _tabs = <DesktopBrowserTab>[
    DesktopBrowserTab(id: 1, path: '/'),
  ];

  int _nextTabId = 2;
  int _activeTabIndex = 0;
  String _lastPath = '/';
  bool _restoringTabServer = false;
  bool _applyingNavEntry = false;
  int _navGeneration = 0;
  int _tabScrollRestoreGen = 0;
  _PendingHistoryNav? _pendingHistoryNav;
  String? _lastTappedPath;
  DateTime? _lastTapAt;

  /// All open primary tabs.
  List<DesktopBrowserTab> get tabs => _tabs;

  /// Currently active tab index.
  int get activeTabIndex => _activeTabIndex;

  /// Currently active tab.
  DesktopBrowserTab get activeTab {
    if (_activeTabIndex >= _tabs.length) {
      _activeTabIndex = _tabs.length - 1;
    }
    return _tabs[_activeTabIndex];
  }

  /// Active section of the active tab.
  DesktopContentSection get section => activeTab.section;

  /// Active selection paths of the active tab.
  Set<String> get selectedPaths => activeTab.selectedPaths;

  /// True while switching active server ID due to tab restore.
  bool get isRestoringTabServer => _restoringTabServer;

  /// Monotonic counter incremented whenever a cached tab snapshot restores
  /// scroll offset.
  int get tabScrollRestoreGeneration => _tabScrollRestoreGen;

  /// Hydrates the initial tab from live browser state on mount.
  void initFromBrowser(WidgetRef ref) {
    final initialBrowser = ref.read(browserProvider);
    final initialServerId = ref.read(activeServerIdProvider);
    _tabs[0]
      ..serverId = initialServerId
      ..path = initialBrowser.path;
    _lastPath = initialBrowser.path;
  }

  /// Resets the active tab cleanly when the active site changes externally.
  void handleActiveServerChanged(
    WidgetRef ref,
    String? next, {
    required TextEditingController searchController,
  }) {
    if (_restoringTabServer) return;
    _navGeneration += 1;
    _pendingHistoryNav = null;
    final defaultPath = next == null
        ? '/'
        : defaultRootPathForServer(
            serverId: next,
            localRoots: ref.read(localRootsProvider),
            isAndroid: ref.read(isAndroidHostProvider),
          );
    activeTab
      ..serverId = next
      ..path = defaultPath
      ..snapshot = null
      ..selectedPaths.clear()
      ..selectionAnchorPath = null
      ..focusedIndex = null
      ..localFilter = ''
      ..searchText = '';
    _lastPath = defaultPath;
    searchController.clear();
    onStateChanged();
  }

  /// Invalidates stale snapshots and prunes/rewrites tab history after file
  /// mutations, Undo, Redo, or Delete operations on [serverId].
  void syncTabsForDirectoryMutations(
    WidgetRef ref,
    String serverId, {
    required Set<String> affectedDirs,
    required bool Function() isMounted,
    Set<String> removedDirs = const <String>{},
    List<UndoRelocatedDir> relocatedDirs = const <UndoRelocatedDir>[],
  }) {
    final result = reconcileDesktopTabsForMutations(
      ref,
      tabs: _tabs,
      activeTabIndex: _activeTabIndex,
      currentActiveTab: () => activeTab,
      serverId: serverId,
      affectedDirs: affectedDirs,
      removedDirs: removedDirs,
      relocatedDirs: relocatedDirs,
      isMounted: isMounted,
    );
    if (result.activeTabSyncTarget != null) {
      _lastPath = result.activeTabSyncTarget!;
    }
    if (result.changedUiState && isMounted()) {
      onStateChanged();
    }
  }

  /// Drops stale cached snapshots on inactive tabs when Rust broadcasts a
  /// background [DirUpdatedEvent] (e.g. completed upload, download, relay, or SWR).
  void handleDirUpdated(DirUpdatedEvent event) {
    invalidateInactiveTabsForDirUpdate(
      tabs: _tabs,
      activeTabIndex: _activeTabIndex,
      event: event,
    );
  }

  /// Drops stale cached snapshots on inactive tabs belonging to [serverId]
  /// (e.g. site edit, 2FA unlock, or Local OpenList sidecar stop).
  void invalidateSnapshotsForServer(String serverId) {
    invalidateInactiveTabsForServer(
      tabs: _tabs,
      activeTabIndex: _activeTabIndex,
      serverId: serverId,
    );
  }

  /// Live-prunes deleted sites from all tab history stacks and inactive tabs,
  /// falling back cleanly to Local Storage if the active site was deleted.
  void handleServerListChanged(
    WidgetRef ref,
    List<ServerConfig> servers, {
    List<ServerConfig>? previousServers,
    required TextEditingController searchController,
    required bool Function() isMounted,
  }) {
    final validIds = <String>{kLocalServerId, for (final s in servers) s.id};
    final visibleRoots = ref.read(visibleLocalRootsProvider);
    final localRoots = visibleRoots.isNotEmpty
        ? visibleRoots.map((e) => e.root).toList(growable: false)
        : ref.read(localRootsProvider);
    final fallbackPath = localRoots.isNotEmpty
        ? normalizeBoundaryPath(localRoots.first.path)
        : '/';
    final result = reconcileDesktopTabsForServerList(
      tabs: _tabs,
      activeTabIndex: _activeTabIndex,
      validServerIds: validIds,
      fallbackLocalPath: fallbackPath,
    );
    final activeSid = ref.read(activeServerIdProvider);
    final deletedLastSite =
        previousServers != null &&
        previousServers.isNotEmpty &&
        servers.isEmpty &&
        activeSid == null &&
        activeTab.section == DesktopContentSection.files;
    final activeServerMissing =
        (activeSid != null && !validIds.contains(activeSid)) || deletedLastSite;
    if (result.activeTabReset || activeServerMissing) {
      _navGeneration += 1;
      _pendingHistoryNav = null;
      searchController.clear();
      _lastPath = fallbackPath;
      activeTab
        ..serverId = kLocalServerId
        ..path = fallbackPath
        ..snapshot = null
        ..selectedPaths.clear()
        ..selectionAnchorPath = null
        ..focusedIndex = null
        ..localFilter = ''
        ..searchText = '';
      if (activeTab.section == DesktopContentSection.files) {
        activeTab.trackedNavEntry = DesktopNavEntry(
          section: DesktopContentSection.files,
          serverId: kLocalServerId,
          path: fallbackPath,
        );
        _restoringTabServer = true;
        try {
          ref.read(browserProvider.notifier).suppressNextServerAutoLoad();
          ref.read(activeServerIdProvider.notifier).select(kLocalServerId);
        } finally {
          _restoringTabServer = false;
        }
        unawaited(
          ref
              .read(browserProvider.notifier)
              .navigateTo(fallbackPath, replaceCurrentListing: true),
        );
      }
    }
    if ((result.changedUiState || activeServerMissing) && isMounted()) {
      onStateChanged();
    }
  }

  /// Resolves a valid configured server ID (or local storage fallback).
  String? resolveValidServerId(WidgetRef ref, String? candidate) {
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

  /// Captures the active tab's live listing snapshot, search text, and scroll offset.
  void captureActiveTabState(
    WidgetRef ref, {
    required String searchText,
    required ScrollController scrollController,
  }) {
    final tab = activeTab;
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
    tab.searchText = searchText;
    if (scrollController.hasClients) {
      tab.scrollOffset = scrollController.offset;
    }
  }

  /// Restores the active tab's server, listing snapshot, search text, and scroll offset.
  void restoreActiveTabState(
    WidgetRef ref, {
    required TextEditingController searchController,
    required ScrollController scrollController,
    required bool Function() isMounted,
  }) {
    final target = activeTab;
    searchController.text = target.searchText;
    if (target.section != DesktopContentSection.files) {
      _lastPath = target.path;
      return;
    }

    final validSid = resolveValidServerId(ref, target.serverId);
    if (validSid != target.serverId) {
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
        if (!isMounted() || !scrollController.hasClients) return;
        final max = scrollController.position.maxScrollExtent;
        scrollController.jumpTo(savedOffset.clamp(0.0, max));
      });
    } else {
      unawaited(
        ref
            .read(browserProvider.notifier)
            .navigateTo(target.path, replaceCurrentListing: true),
      );
    }
  }

  /// Updates the active tab's path and snapshot whenever `browserProvider` emits.
  void syncActiveTab(WidgetRef ref, BrowserState state) {
    final active = activeTab;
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

  /// Opens a new tab at the current site's default root.
  void openNewTab(
    WidgetRef ref, {
    required TextEditingController searchController,
    required ScrollController scrollController,
  }) {
    final preferredSid = activeTab.section == DesktopContentSection.files
        ? (activeTab.serverId ?? ref.read(activeServerIdProvider))
        : ref.read(activeServerIdProvider);
    final targetServerId = resolveValidServerId(ref, preferredSid);
    final targetPath = targetServerId == kLocalServerId
        ? defaultRootPathForServer(
            serverId: kLocalServerId,
            localRoots: ref.read(localRootsProvider),
            isAndroid: ref.read(isAndroidHostProvider),
          )
        : '/';
    _createAndActivateTab(
      ref,
      targetServerId: targetServerId,
      targetPath: targetPath,
      searchController: searchController,
      scrollController: scrollController,
    );
  }

  /// Opens `(serverId, path)` in a freshly created primary tab.
  void openFolderInNewTab(
    WidgetRef ref, {
    required String serverId,
    required String path,
    required TextEditingController searchController,
    required ScrollController scrollController,
  }) {
    final targetServerId = resolveValidServerId(ref, serverId);
    final targetPath = targetServerId == serverId
        ? normalizeBoundaryPath(path)
        : (targetServerId == null
              ? '/'
              : defaultRootPathForServer(
                  serverId: targetServerId,
                  localRoots: ref.read(localRootsProvider),
                  isAndroid: ref.read(isAndroidHostProvider),
                ));
    _createAndActivateTab(
      ref,
      targetServerId: targetServerId,
      targetPath: targetPath,
      searchController: searchController,
      scrollController: scrollController,
    );
  }

  void _createAndActivateTab(
    WidgetRef ref, {
    required String? targetServerId,
    required String targetPath,
    required TextEditingController searchController,
    required ScrollController scrollController,
  }) {
    DesktopDragSession.cancelActiveDrag();
    _navGeneration += 1;
    _pendingHistoryNav = null;
    captureActiveTabState(
      ref,
      searchText: searchController.text,
      scrollController: scrollController,
    );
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
    _tabs.add(newTab);
    _activeTabIndex = _tabs.length - 1;
    searchController.clear();
    _lastPath = targetPath;
    onStateChanged();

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

  /// Switches to tab at [index].
  void switchTab(
    WidgetRef ref,
    int index, {
    required TextEditingController searchController,
    required ScrollController scrollController,
    required bool Function() isMounted,
  }) {
    if (index < 0 || index >= _tabs.length || index == _activeTabIndex) return;
    DesktopDragSession.cancelActiveDrag();
    _navGeneration += 1;
    _pendingHistoryNav = null;
    captureActiveTabState(
      ref,
      searchText: searchController.text,
      scrollController: scrollController,
    );
    _activeTabIndex = index;
    onStateChanged();
    restoreActiveTabState(
      ref,
      searchController: searchController,
      scrollController: scrollController,
      isMounted: isMounted,
    );
  }

  /// Closes the tab at [index] when more than one tab is open.
  void closeTab(
    WidgetRef ref,
    int index, {
    required TextEditingController searchController,
    required ScrollController scrollController,
    required bool Function() isMounted,
  }) {
    if (_tabs.length <= 1 || index < 0 || index >= _tabs.length) return;
    DesktopDragSession.cancelActiveDrag();
    _navGeneration += 1;
    _pendingHistoryNav = null;
    final wasActive = index == _activeTabIndex;
    if (!wasActive) {
      captureActiveTabState(
        ref,
        searchText: searchController.text,
        scrollController: scrollController,
      );
    }
    _tabs.removeAt(index);
    if (_activeTabIndex >= _tabs.length) {
      _activeTabIndex = _tabs.length - 1;
    } else if (index < _activeTabIndex) {
      _activeTabIndex -= 1;
    }
    onStateChanged();
    if (wasActive) {
      restoreActiveTabState(
        ref,
        searchController: searchController,
        scrollController: scrollController,
        isMounted: isMounted,
      );
    }
  }

  /// Prunes selection and focus cursor to match [state]'s visible entries.
  void syncSelectionForState(
    BrowserState state, {
    required bool isLocal,
    required bool showHiddenFiles,
  }) {
    if (state.path != _lastPath) {
      _lastPath = state.path;
      activeTab.selectedPaths.clear();
      activeTab.selectionAnchorPath = null;
      activeTab.focusedIndex = null;
      return;
    }
    final visible = DesktopPaneActionCoordinator.filterVisibleEntries(
      state: state,
      isLocal: isLocal,
      showHiddenFiles: showHiddenFiles,
      localFilter: activeTab.localFilter,
    );
    if (activeTab.focusedIndex != null &&
        (activeTab.focusedIndex! < 0 ||
            activeTab.focusedIndex! >= visible.length)) {
      activeTab.focusedIndex = visible.isEmpty ? null : visible.length - 1;
    }
    if (activeTab.selectedPaths.isEmpty) return;
    final valid = visible.map((e) => e.path).toSet();
    activeTab.selectedPaths.removeWhere((p) => !valid.contains(p));
    if (activeTab.selectionAnchorPath != null &&
        !valid.contains(activeTab.selectionAnchorPath)) {
      activeTab.selectionAnchorPath = null;
    }
  }

  /// Prunes selection and focus cursor against current visible entries after
  /// toggling dotfiles or editing the live local filter.
  void pruneSelectionToVisible(
    BrowserState state, {
    required bool isLocal,
    required bool showHiddenFiles,
  }) {
    final visible = DesktopPaneActionCoordinator.filterVisibleEntries(
      state: state,
      isLocal: isLocal,
      showHiddenFiles: showHiddenFiles,
      localFilter: activeTab.localFilter,
    );
    if (activeTab.focusedIndex != null &&
        (activeTab.focusedIndex! < 0 ||
            activeTab.focusedIndex! >= visible.length)) {
      activeTab.focusedIndex = visible.isEmpty ? null : visible.length - 1;
    }
    if (activeTab.selectedPaths.isEmpty) return;
    final valid = visible.map((e) => e.path).toSet();
    activeTab.selectedPaths.removeWhere((p) => !valid.contains(p));
    if (activeTab.selectionAnchorPath != null &&
        !valid.contains(activeTab.selectionAnchorPath)) {
      activeTab.selectionAnchorPath = null;
    }
  }

  /// Returns currently selected entries in visible display order.
  List<FileEntry> selectedEntries(
    BrowserState state, {
    required bool isLocal,
    required bool showHiddenFiles,
  }) {
    if (selectedPaths.isEmpty) return const <FileEntry>[];
    return DesktopPaneActionCoordinator.filterVisibleEntries(
      state: state,
      isLocal: isLocal,
      showHiddenFiles: showHiddenFiles,
      localFilter: activeTab.localFilter,
    ).where((entry) => selectedPaths.contains(entry.path)).toList();
  }

  /// Handles single, Ctrl-toggle, Shift-range, double-click, or Enter row tap.
  void handleRowTap(
    BrowserState state,
    int index,
    FileEntry entry, {
    required bool isLocal,
    required bool showHiddenFiles,
    required ValueChanged<FileEntry> onActivate,
  }) {
    final visible = DesktopPaneActionCoordinator.filterVisibleEntries(
      state: state,
      isLocal: isLocal,
      showHiddenFiles: showHiddenFiles,
      localFilter: activeTab.localFilter,
    );
    final result = DesktopPaneActionCoordinator.computeRowTapSelection(
      visibleEntries: visible,
      currentSelectedPaths: selectedPaths,
      currentAnchorPath: activeTab.selectionAnchorPath,
      currentFocusedIndex: activeTab.focusedIndex,
      lastTappedPath: _lastTappedPath,
      lastTapAt: _lastTapAt,
      index: index,
      entry: entry,
      allowKeyboardEnterActivation: true,
    );
    _lastTappedPath = result.lastTappedPath;
    _lastTapAt = result.lastTapAt;
    if (result.shouldActivate) {
      onActivate(entry);
      return;
    }
    selectedPaths
      ..clear()
      ..addAll(result.selectedPaths);
    activeTab.selectionAnchorPath = result.anchorPath;
    activeTab.focusedIndex = result.focusedIndex;
    onStateChanged();
  }

  /// Selects all visible entries in the active tab.
  void selectAll(
    BrowserState state, {
    required bool isLocal,
    required bool showHiddenFiles,
  }) {
    final visible = DesktopPaneActionCoordinator.filterVisibleEntries(
      state: state,
      isLocal: isLocal,
      showHiddenFiles: showHiddenFiles,
      localFilter: activeTab.localFilter,
    );
    if (visible.isEmpty) return;
    selectedPaths
      ..clear()
      ..addAll(visible.map((e) => e.path));
    activeTab.selectionAnchorPath = visible.first.path;
    activeTab.focusedIndex ??= 0;
    onStateChanged();
  }

  /// Clears selection in the active tab.
  void clearSelection() {
    if (selectedPaths.isEmpty && activeTab.selectionAnchorPath == null) return;
    selectedPaths.clear();
    activeTab.selectionAnchorPath = null;
    onStateChanged();
  }

  bool _sameDesktopNavEntry(DesktopNavEntry a, DesktopNavEntry b) {
    if (a.section != b.section) return false;
    if (a.section != DesktopContentSection.files) return true;
    return a.serverId == b.serverId &&
        normalizeBoundaryPath(a.path) == normalizeBoundaryPath(b.path);
  }

  /// Synchronizes per-tab navigation history when `browserProvider` updates.
  void syncNavHistory(
    WidgetRef ref,
    BrowserState state, {
    required VoidCallback onClearFilter,
  }) {
    if (_applyingNavEntry) return;
    final tab = activeTab;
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
        _commitHistoryStep(
          tab,
          isBack: pending.isBack,
          stackEntry: pending.stackEntry,
          origin: pending.origin,
        );
        tab.trackedNavEntry = current;
        onClearFilter();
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
        onClearFilter();
      }
    }
  }

  void _commitHistoryStep(
    DesktopBrowserTab tab, {
    required bool isBack,
    required DesktopNavEntry stackEntry,
    required DesktopNavEntry origin,
  }) {
    if (isBack) {
      if (tab.navBackStack.isNotEmpty &&
          _sameDesktopNavEntry(tab.navBackStack.last, stackEntry)) {
        tab.navBackStack.removeLast();
      }
      tab.navForwardStack.add(origin);
    } else {
      if (tab.navForwardStack.isNotEmpty &&
          _sameDesktopNavEntry(tab.navForwardStack.last, stackEntry)) {
        tab.navForwardStack.removeLast();
      }
      tab.navBackStack.add(origin);
      if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
    }
  }

  DesktopNavEntry _resolveTargetNavEntry(
    WidgetRef ref,
    DesktopNavEntry target,
  ) {
    if (target.section != DesktopContentSection.files) return target;
    final requestedSid = target.serverId ?? ref.read(activeServerIdProvider);
    final validSid = resolveValidServerId(ref, requestedSid);
    if (validSid != requestedSid) {
      final fallbackPath = validSid == null
          ? '/'
          : defaultRootPathForServer(
              serverId: validSid,
              localRoots: ref.read(localRootsProvider),
              isAndroid: ref.read(isAndroidHostProvider),
            );
      return DesktopNavEntry(
        section: DesktopContentSection.files,
        serverId: validSid,
        path: normalizeBoundaryPath(fallbackPath),
      );
    }
    return DesktopNavEntry(
      section: DesktopContentSection.files,
      serverId: validSid,
      path: normalizeBoundaryPath(target.path),
    );
  }

  /// Navigates the active tab to [target], committing same-server history on
  /// load success so failed navigations never corrupt Back/Forward stacks.
  void applyNavEntry(
    WidgetRef ref,
    DesktopNavEntry target, {
    required bool recordHistory,
    required void Function({required bool reloadIfSearching}) onClearFilter,
    required bool Function() isMounted,
    DesktopNavEntry? pendingHistoryStackEntry,
    bool? pendingHistoryIsBack,
  }) {
    final tab = activeTab;
    final resolvedTarget = _resolveTargetNavEntry(ref, target);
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
      _applySameServerFilesNav(
        ref,
        tab: tab,
        resolvedTarget: resolvedTarget,
        current: current,
        pendingHistoryStackEntry: pendingHistoryStackEntry,
        pendingHistoryIsBack: pendingHistoryIsBack,
        isMounted: isMounted,
      );
      return;
    }

    _navGeneration += 1;
    _pendingHistoryNav = null;
    if (pendingHistoryIsBack != null && pendingHistoryStackEntry != null) {
      _commitHistoryStep(
        tab,
        isBack: pendingHistoryIsBack,
        stackEntry: pendingHistoryStackEntry,
        origin: current,
      );
    } else if (recordHistory) {
      tab.navBackStack.add(current);
      if (tab.navBackStack.length > 40) tab.navBackStack.removeAt(0);
      tab.navForwardStack.clear();
    }

    _applyCrossSectionOrServerNav(
      ref,
      tab: tab,
      resolvedTarget: resolvedTarget,
      current: current,
      currentSid: currentSid,
      targetSid: targetSid,
      browserState: browserState,
      onClearFilter: onClearFilter,
    );
  }

  void _applySameServerFilesNav(
    WidgetRef ref, {
    required DesktopBrowserTab tab,
    required DesktopNavEntry resolvedTarget,
    required DesktopNavEntry current,
    required DesktopNavEntry? pendingHistoryStackEntry,
    required bool? pendingHistoryIsBack,
    required bool Function() isMounted,
  }) {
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
        ref.read(browserProvider.notifier).navigateTo(resolvedTarget.path).then(
          (ok) {
            if (!ok && isMounted() && _pendingHistoryNav?.gen == gen) {
              _pendingHistoryNav = null;
            }
          },
        ),
      );
      return;
    }
    _navGeneration += 1;
    _pendingHistoryNav = null;
    unawaited(
      ref.read(browserProvider.notifier).navigateTo(resolvedTarget.path),
    );
  }

  void _applyCrossSectionOrServerNav(
    WidgetRef ref, {
    required DesktopBrowserTab tab,
    required DesktopNavEntry resolvedTarget,
    required DesktopNavEntry current,
    required String? currentSid,
    required String? targetSid,
    required BrowserState browserState,
    required void Function({required bool reloadIfSearching}) onClearFilter,
  }) {
    _applyingNavEntry = true;
    try {
      tab.trackedNavEntry = resolvedTarget;
      onClearFilter(
        reloadIfSearching:
            resolvedTarget.section != DesktopContentSection.files,
      );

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
      onStateChanged();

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

  /// Switches the active tab to [next] section (Hub, Favorites, History, Files).
  void openSection(
    WidgetRef ref,
    DesktopContentSection next, {
    required void Function({required bool reloadIfSearching}) onClearFilter,
    required bool Function() isMounted,
  }) {
    DesktopDragSession.cancelActiveDrag();
    if (next == DesktopContentSection.files) {
      final sid = activeTab.serverId ?? ref.read(activeServerIdProvider);
      final path = activeTab.path.isNotEmpty ? activeTab.path : '/';
      applyNavEntry(
        ref,
        DesktopNavEntry(
          section: DesktopContentSection.files,
          serverId: sid,
          path: path,
        ),
        recordHistory: true,
        onClearFilter: onClearFilter,
        isMounted: isMounted,
      );
      return;
    }
    applyNavEntry(
      ref,
      DesktopNavEntry(section: next),
      recordHistory: true,
      onClearFilter: onClearFilter,
      isMounted: isMounted,
    );
  }

  /// Opens `(serverId, path)` in Files mode and pushes history.
  void openLocation(
    WidgetRef ref,
    String serverId,
    String path, {
    required void Function({required bool reloadIfSearching}) onClearFilter,
    required bool Function() isMounted,
  }) {
    applyNavEntry(
      ref,
      DesktopNavEntry(
        section: DesktopContentSection.files,
        serverId: serverId,
        path: path,
      ),
      recordHistory: true,
      onClearFilter: onClearFilter,
      isMounted: isMounted,
    );
  }

  /// Steps back in the active tab's history, or up / to Hub when stack is empty.
  void navigateBack(
    WidgetRef ref, {
    required void Function({required bool reloadIfSearching}) onClearFilter,
    required bool Function() isMounted,
  }) {
    final tab = activeTab;
    if (tab.navBackStack.isEmpty) {
      if (tab.section != DesktopContentSection.files) {
        openSection(
          ref,
          DesktopContentSection.files,
          onClearFilter: onClearFilter,
          isMounted: isMounted,
        );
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
              if (ok && isMounted()) {
                onClearFilter(reloadIfSearching: false);
              }
            }),
          );
        } else {
          openSection(
            ref,
            DesktopContentSection.hub,
            onClearFilter: onClearFilter,
            isMounted: isMounted,
          );
        }
      }
      return;
    }
    final prev = tab.navBackStack.last;
    applyNavEntry(
      ref,
      prev,
      recordHistory: false,
      pendingHistoryStackEntry: prev,
      pendingHistoryIsBack: true,
      onClearFilter: onClearFilter,
      isMounted: isMounted,
    );
  }

  /// Steps forward in the active tab's history stack.
  void navigateForward(
    WidgetRef ref, {
    required void Function({required bool reloadIfSearching}) onClearFilter,
    required bool Function() isMounted,
  }) {
    final tab = activeTab;
    if (tab.navForwardStack.isEmpty) return;
    final next = tab.navForwardStack.last;
    applyNavEntry(
      ref,
      next,
      recordHistory: false,
      pendingHistoryStackEntry: next,
      pendingHistoryIsBack: false,
      onClearFilter: onClearFilter,
      isMounted: isMounted,
    );
  }
}
