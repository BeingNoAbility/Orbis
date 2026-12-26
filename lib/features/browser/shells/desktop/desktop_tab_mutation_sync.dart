import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/src/rust/models.dart';

/// Reconciles all primary [DesktopBrowserTab] snapshots, paths, and navigation
/// stacks after directory mutations, Undo, Redo, or Delete operations on [serverId].
///
/// Returns `(changedUiState, activeTabSyncTarget)` so [DesktopTabController] can
/// update `_lastPath` and notify listeners.
({bool changedUiState, String? activeTabSyncTarget})
reconcileDesktopTabsForMutations(
  WidgetRef ref, {
  required List<DesktopBrowserTab> tabs,
  required int activeTabIndex,
  required DesktopBrowserTab Function() currentActiveTab,
  required String serverId,
  required Set<String> affectedDirs,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required bool Function() isMounted,
}) {
  final caseInsensitive = FileUndoNotifier.isCaseInsensitiveLocalForServer(
    serverId,
  );
  final localRoots = ref.read(localRootsProvider);
  final isAndroid = ref.read(isAndroidHostProvider);

  var changedUiState = false;
  String? activeTabTarget;
  for (var i = 0; i < tabs.length; i += 1) {
    final tab = tabs[i];
    if (_rewriteNavStack(
      tab.navBackStack,
      serverId: serverId,
      removedDirs: removedDirs,
      relocatedDirs: relocatedDirs,
      caseInsensitive: caseInsensitive,
    )) {
      changedUiState = true;
    }
    if (_rewriteNavStack(
      tab.navForwardStack,
      serverId: serverId,
      removedDirs: removedDirs,
      relocatedDirs: relocatedDirs,
      caseInsensitive: caseInsensitive,
    )) {
      changedUiState = true;
    }

    final trackedSync = _syncTrackedEntryForTab(
      tab,
      isActiveTab: i == activeTabIndex,
      serverId: serverId,
      removedDirs: removedDirs,
      relocatedDirs: relocatedDirs,
      localRoots: localRoots,
      isAndroid: isAndroid,
      caseInsensitive: caseInsensitive,
    );
    if (trackedSync.changed) changedUiState = true;

    if (i == activeTabIndex) {
      final target = trackedSync.activeTabSyncTarget;
      if (target != null &&
          tab.section == DesktopContentSection.files &&
          tab.serverId == serverId) {
        activeTabTarget = target;
        _scheduleActiveTabMutationResync(
          ref,
          tab: tab,
          currentActiveTab: currentActiveTab,
          serverId: serverId,
          targetPath: target,
          removedDirs: removedDirs,
          relocatedDirs: relocatedDirs,
          caseInsensitive: caseInsensitive,
          isMounted: isMounted,
        );
      }
      continue;
    }
    if (_syncInactiveTabForMutation(
      tab,
      serverId: serverId,
      affectedDirs: affectedDirs,
      removedDirs: removedDirs,
      relocatedDirs: relocatedDirs,
      localRoots: localRoots,
      isAndroid: isAndroid,
      caseInsensitive: caseInsensitive,
    )) {
      changedUiState = true;
    }
  }
  return (changedUiState: changedUiState, activeTabSyncTarget: activeTabTarget);
}

void _scheduleActiveTabMutationResync(
  WidgetRef ref, {
  required DesktopBrowserTab tab,
  required DesktopBrowserTab Function() currentActiveTab,
  required String serverId,
  required String targetPath,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required bool caseInsensitive,
  required bool Function() isMounted,
}) {
  tab.path = targetPath;
  tab.snapshot = null;
  tab.selectedPaths.clear();
  final expectedTabId = tab.id;
  Future<void>.microtask(() {
    if (!isMounted()) return;
    final liveActive = currentActiveTab();
    if (liveActive.id != expectedTabId ||
        liveActive.section != DesktopContentSection.files) {
      return;
    }
    if (ref.read(activeServerIdProvider) != serverId) return;
    final livePath = normalizeBoundaryPath(ref.read(browserProvider).path);
    final stillAffected =
        _matchingRemovedFor(livePath, removedDirs, caseInsensitive) != null ||
        resolveRelocatedPath(
              livePath,
              relocatedDirs,
              caseInsensitive: caseInsensitive,
            ) !=
            null;
    if (stillAffected && livePath != targetPath) {
      unawaited(
        ref
            .read(browserProvider.notifier)
            .load(path: targetPath, refresh: true),
      );
    }
  });
}

String? _matchingRemovedFor(
  String path,
  Set<String> removedDirs,
  bool caseInsensitive,
) => findShallowestRemovedDir(
  path,
  removedDirs,
  caseInsensitive: caseInsensitive,
);

bool _sameNavEntryWithCase(
  DesktopNavEntry a,
  DesktopNavEntry b, {
  required String serverId,
  required bool caseInsensitive,
}) {
  if (a.section != b.section || a.serverId != b.serverId) return false;
  if (a.section != DesktopContentSection.files) return true;
  final normA = normalizeBoundaryPath(a.path);
  final normB = normalizeBoundaryPath(b.path);
  if (caseInsensitive && a.serverId == serverId) {
    return normA.toLowerCase() == normB.toLowerCase();
  }
  return normA == normB;
}

bool _rewriteNavStack(
  List<DesktopNavEntry> stack, {
  required String serverId,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required bool caseInsensitive,
}) {
  if (stack.isEmpty || (removedDirs.isEmpty && relocatedDirs.isEmpty)) {
    return false;
  }
  final next = <DesktopNavEntry>[];
  var mutated = false;
  for (final entry in stack) {
    if (entry.section != DesktopContentSection.files ||
        entry.serverId != serverId) {
      if (next.isEmpty ||
          !_sameNavEntryWithCase(
            next.last,
            entry,
            serverId: serverId,
            caseInsensitive: caseInsensitive,
          )) {
        next.add(entry);
      } else {
        mutated = true;
      }
      continue;
    }
    if (_matchingRemovedFor(entry.path, removedDirs, caseInsensitive) != null) {
      mutated = true;
      continue;
    }
    final relocated = resolveRelocatedPath(
      entry.path,
      relocatedDirs,
      caseInsensitive: caseInsensitive,
    );
    final updated = relocated != null
        ? DesktopNavEntry(
            section: DesktopContentSection.files,
            serverId: entry.serverId,
            path: relocated,
          )
        : entry;
    if (relocated != null) mutated = true;
    if (next.isEmpty ||
        !_sameNavEntryWithCase(
          next.last,
          updated,
          serverId: serverId,
          caseInsensitive: caseInsensitive,
        )) {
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

({bool changed, String? activeTabSyncTarget}) _syncTrackedEntryForTab(
  DesktopBrowserTab tab, {
  required bool isActiveTab,
  required String serverId,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
  required bool caseInsensitive,
}) {
  var changed = false;
  String? activeTabSyncTarget;
  var tracked = tab.trackedNavEntry;
  if (tracked == null &&
      isActiveTab &&
      tab.section == DesktopContentSection.files &&
      tab.serverId == serverId) {
    tracked = DesktopNavEntry(
      section: DesktopContentSection.files,
      serverId: serverId,
      path: normalizeBoundaryPath(tab.path),
    );
    tab.trackedNavEntry = tracked;
  }
  if (tracked == null ||
      tracked.section != DesktopContentSection.files ||
      tracked.serverId != serverId) {
    return (changed: false, activeTabSyncTarget: null);
  }

  final removed = _matchingRemovedFor(
    tracked.path,
    removedDirs,
    caseInsensitive,
  );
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
    if (isActiveTab) activeTabSyncTarget = fallbackParent;
    changed = true;
  } else {
    final relocated = resolveRelocatedPath(
      tracked.path,
      relocatedDirs,
      caseInsensitive: caseInsensitive,
    );
    if (relocated != null) {
      tab.trackedNavEntry = DesktopNavEntry(
        section: DesktopContentSection.files,
        serverId: serverId,
        path: relocated,
      );
      if (isActiveTab) activeTabSyncTarget = relocated;
      changed = true;
    }
  }

  final updatedTracked = tab.trackedNavEntry!;
  while (tab.navBackStack.isNotEmpty &&
      _sameNavEntryWithCase(
        tab.navBackStack.last,
        updatedTracked,
        serverId: serverId,
        caseInsensitive: caseInsensitive,
      )) {
    tab.navBackStack.removeLast();
    changed = true;
  }
  while (tab.navForwardStack.isNotEmpty &&
      _sameNavEntryWithCase(
        tab.navForwardStack.last,
        updatedTracked,
        serverId: serverId,
        caseInsensitive: caseInsensitive,
      )) {
    tab.navForwardStack.removeLast();
    changed = true;
  }
  return (changed: changed, activeTabSyncTarget: activeTabSyncTarget);
}

bool _syncInactiveTabForMutation(
  DesktopBrowserTab tab, {
  required String serverId,
  required Set<String> affectedDirs,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
  required bool caseInsensitive,
}) {
  if (tab.section != DesktopContentSection.files || tab.serverId != serverId) {
    return false;
  }
  final tabNorm = normalizeBoundaryPath(tab.path);
  final removed = _matchingRemovedFor(tabNorm, removedDirs, caseInsensitive);
  if (removed != null) {
    tab
      ..path = FileUndoNotifier.clampParentForRemovedDir(
        serverId: serverId,
        removedDir: removed,
        localRoots: localRoots,
        isAndroid: isAndroid,
      )
      ..snapshot = null
      ..selectedPaths.clear()
      ..selectionAnchorPath = null
      ..focusedIndex = null
      ..searchText = ''
      ..localFilter = '';
    return true;
  }
  final relocated = resolveRelocatedPath(
    tabNorm,
    relocatedDirs,
    caseInsensitive: caseInsensitive,
  );
  if (relocated != null) {
    tab
      ..path = relocated
      ..snapshot = null
      ..selectedPaths.clear()
      ..selectionAnchorPath = null
      ..focusedIndex = null
      ..searchText = ''
      ..localFilter = '';
    return true;
  }
  if (tab.snapshot == null) return false;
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
    if (tab.snapshot!.isSearching) {
      tab.searchText = '';
      tab.localFilter = '';
    }
    tab.snapshot = null;
  }
  return false;
}

/// Invalidates cached snapshots on inactive Primary tabs whose `(serverId, path)`
/// is affected by a background [DirUpdatedEvent] (SWR refresh or completed
/// background upload/download/relay transfer).
bool invalidateInactiveTabsForDirUpdate({
  required List<DesktopBrowserTab> tabs,
  required int activeTabIndex,
  required DirUpdatedEvent event,
}) {
  final caseInsensitive = FileUndoNotifier.isCaseInsensitiveLocalForServer(
    event.serverId,
  );
  final eventNorm = normalizeBoundaryPath(event.path);
  var invalidatedAny = false;
  for (var i = 0; i < tabs.length; i += 1) {
    if (i == activeTabIndex) continue;
    final tab = tabs[i];
    if (tab.section != DesktopContentSection.files ||
        tab.serverId != event.serverId ||
        tab.snapshot == null) {
      continue;
    }
    final tabNorm = normalizeBoundaryPath(tab.path);
    final matchesPath = caseInsensitive
        ? tabNorm.toLowerCase() == eventNorm.toLowerCase()
        : tabNorm == eventNorm;
    final affected =
        event.total < 0 ||
        tab.snapshot!.isSearching ||
        matchesPath ||
        isSameOrInsideStrictDir(
          tabNorm,
          eventNorm,
          caseInsensitive: caseInsensitive,
        );
    if (affected) {
      if (tab.snapshot!.isSearching) {
        tab.searchText = '';
        tab.localFilter = '';
      }
      tab.snapshot = null;
      invalidatedAny = true;
    }
  }
  return invalidatedAny;
}

/// Invalidates cached snapshots on all inactive Primary tabs targeting [serverId]
/// (e.g. after site edit, 2FA unlock, or Local OpenList sidecar stop).
bool invalidateInactiveTabsForServer({
  required List<DesktopBrowserTab> tabs,
  required int activeTabIndex,
  required String serverId,
}) {
  var invalidatedAny = false;
  for (var i = 0; i < tabs.length; i += 1) {
    if (i == activeTabIndex) continue;
    final tab = tabs[i];
    if (tab.section != DesktopContentSection.files ||
        tab.serverId != serverId ||
        tab.snapshot == null) {
      continue;
    }
    if (tab.snapshot!.isSearching) {
      tab.searchText = '';
      tab.localFilter = '';
    }
    tab.snapshot = null;
    invalidatedAny = true;
  }
  return invalidatedAny;
}

/// Prunes deleted server IDs from all Primary tab history stacks and resets any
/// tab targeting a removed server back to Local Storage [fallbackLocalPath].
({bool changedUiState, bool activeTabReset}) reconcileDesktopTabsForServerList({
  required List<DesktopBrowserTab> tabs,
  required int activeTabIndex,
  required Set<String> validServerIds,
  required String fallbackLocalPath,
}) {
  final normFallback = normalizeBoundaryPath(fallbackLocalPath);
  var changedUiState = false;
  var activeTabReset = false;

  bool pruneStack(List<DesktopNavEntry> stack) {
    if (stack.isEmpty) return false;
    final next = <DesktopNavEntry>[];
    var mutated = false;
    for (final entry in stack) {
      if (entry.section == DesktopContentSection.files &&
          entry.serverId != null &&
          !validServerIds.contains(entry.serverId)) {
        mutated = true;
        continue;
      }
      if (next.isEmpty ||
          next.last.section != entry.section ||
          next.last.serverId != entry.serverId ||
          normalizeBoundaryPath(next.last.path) !=
              normalizeBoundaryPath(entry.path)) {
        next.add(entry);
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

  for (var i = 0; i < tabs.length; i += 1) {
    final tab = tabs[i];
    if (pruneStack(tab.navBackStack)) changedUiState = true;
    if (pruneStack(tab.navForwardStack)) changedUiState = true;
    final deadTabServer =
        tab.serverId != null && !validServerIds.contains(tab.serverId);
    if (deadTabServer) {
      tab
        ..serverId = kLocalServerId
        ..path = normFallback
        ..snapshot = null
        ..selectedPaths.clear()
        ..selectionAnchorPath = null
        ..focusedIndex = null
        ..localFilter = ''
        ..searchText = '';
      if (tab.section == DesktopContentSection.files) {
        tab.trackedNavEntry = DesktopNavEntry(
          section: DesktopContentSection.files,
          serverId: kLocalServerId,
          path: normFallback,
        );
      }
      changedUiState = true;
      if (i == activeTabIndex) activeTabReset = true;
    } else if (tab.trackedNavEntry != null &&
        tab.trackedNavEntry!.section == DesktopContentSection.files &&
        tab.trackedNavEntry!.serverId != null &&
        !validServerIds.contains(tab.trackedNavEntry!.serverId)) {
      tab.trackedNavEntry = DesktopNavEntry(
        section: DesktopContentSection.files,
        serverId: kLocalServerId,
        path: normFallback,
      );
      changedUiState = true;
    }
  }
  return (changedUiState: changedUiState, activeTabReset: activeTabReset);
}

/// Location snapshot stored in `DesktopSecondaryPane`'s navigation stacks.
typedef SecondaryPaneLocation = ({String serverId, String path});

bool _sameSecondaryLocationWithCase(
  SecondaryPaneLocation a,
  SecondaryPaneLocation b, {
  required String serverId,
  required bool caseInsensitive,
}) {
  if (a.serverId != b.serverId) return false;
  final normA = normalizeBoundaryPath(a.path);
  final normB = normalizeBoundaryPath(b.path);
  if (caseInsensitive && a.serverId == serverId) {
    return normA.toLowerCase() == normB.toLowerCase();
  }
  return normA == normB;
}

bool _rewriteSecondaryNavStack(
  List<SecondaryPaneLocation> stack, {
  required String serverId,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required bool caseInsensitive,
}) {
  if (stack.isEmpty || (removedDirs.isEmpty && relocatedDirs.isEmpty)) {
    return false;
  }
  final next = <SecondaryPaneLocation>[];
  var mutated = false;
  for (final entry in stack) {
    if (entry.serverId != serverId) {
      if (next.isEmpty ||
          !_sameSecondaryLocationWithCase(
            next.last,
            entry,
            serverId: serverId,
            caseInsensitive: caseInsensitive,
          )) {
        next.add(entry);
      } else {
        mutated = true;
      }
      continue;
    }
    if (_matchingRemovedFor(entry.path, removedDirs, caseInsensitive) != null) {
      mutated = true;
      continue;
    }
    final relocated = resolveRelocatedPath(
      entry.path,
      relocatedDirs,
      caseInsensitive: caseInsensitive,
    );
    final updated = relocated != null
        ? (serverId: entry.serverId, path: relocated)
        : entry;
    if (relocated != null) mutated = true;
    if (next.isEmpty ||
        !_sameSecondaryLocationWithCase(
          next.last,
          updated,
          serverId: serverId,
          caseInsensitive: caseInsensitive,
        )) {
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

/// Pure reconciliation of `DesktopSecondaryPane` navigation stacks and tracked
/// active location against [removedDirs] and [relocatedDirs] on [mutationServerId].
({
  bool changedUiState,
  SecondaryPaneLocation? updatedTrackedLocation,
  String? targetPath,
})
reconcileSecondaryPaneState({
  required String currentServerId,
  required String livePanePath,
  required SecondaryPaneLocation? trackedLocation,
  required List<SecondaryPaneLocation> backStack,
  required List<SecondaryPaneLocation> forwardStack,
  required String mutationServerId,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
  required bool caseInsensitive,
}) {
  if (removedDirs.isEmpty && relocatedDirs.isEmpty) {
    return (
      changedUiState: false,
      updatedTrackedLocation: trackedLocation,
      targetPath: null,
    );
  }
  var changed = false;
  if (_rewriteSecondaryNavStack(
    backStack,
    serverId: mutationServerId,
    removedDirs: removedDirs,
    relocatedDirs: relocatedDirs,
    caseInsensitive: caseInsensitive,
  )) {
    changed = true;
  }
  if (_rewriteSecondaryNavStack(
    forwardStack,
    serverId: mutationServerId,
    removedDirs: removedDirs,
    relocatedDirs: relocatedDirs,
    caseInsensitive: caseInsensitive,
  )) {
    changed = true;
  }

  var updatedTracked = trackedLocation;
  String? targetPath;
  if (currentServerId == mutationServerId) {
    final normLive = normalizeBoundaryPath(livePanePath);
    final trackedOnServer =
        trackedLocation != null && trackedLocation.serverId == mutationServerId
        ? normalizeBoundaryPath(trackedLocation.path)
        : null;
    String? resolveTarget(String candidate) {
      final removed = _matchingRemovedFor(
        candidate,
        removedDirs,
        caseInsensitive,
      );
      if (removed != null) {
        return FileUndoNotifier.clampParentForRemovedDir(
          serverId: mutationServerId,
          removedDir: removed,
          localRoots: localRoots,
          isAndroid: isAndroid,
        );
      }
      return resolveRelocatedPath(
        candidate,
        relocatedDirs,
        caseInsensitive: caseInsensitive,
      );
    }

    final resolved =
        (trackedOnServer != null ? resolveTarget(trackedOnServer) : null) ??
        resolveTarget(normLive);
    if (resolved != null) {
      targetPath = resolved;
      updatedTracked = (serverId: mutationServerId, path: resolved);
      changed = true;
    } else {
      updatedTracked ??= (serverId: mutationServerId, path: normLive);
    }
  }

  if (updatedTracked != null) {
    while (backStack.isNotEmpty &&
        _sameSecondaryLocationWithCase(
          backStack.last,
          updatedTracked,
          serverId: mutationServerId,
          caseInsensitive: caseInsensitive,
        )) {
      backStack.removeLast();
      changed = true;
    }
    while (forwardStack.isNotEmpty &&
        _sameSecondaryLocationWithCase(
          forwardStack.last,
          updatedTracked,
          serverId: mutationServerId,
          caseInsensitive: caseInsensitive,
        )) {
      forwardStack.removeLast();
      changed = true;
    }
  }

  return (
    changedUiState: changed,
    updatedTrackedLocation: updatedTracked,
    targetPath: targetPath,
  );
}

/// Reconciles `DesktopSecondaryPane` stacks & active path against a
/// [DesktopFileUndoState] mutation epoch and schedules a microtask reload when
/// the secondary pane's live path still points inside a removed/relocated dir.
({
  bool changedUiState,
  SecondaryPaneLocation? updatedTrackedLocation,
  String? targetPath,
})
reconcileSecondaryPaneMutations(
  WidgetRef ref, {
  required String currentServerId,
  required SecondaryPaneLocation? trackedLocation,
  required List<SecondaryPaneLocation> backStack,
  required List<SecondaryPaneLocation> forwardStack,
  required String mutationServerId,
  required Set<String> removedDirs,
  required List<UndoRelocatedDir> relocatedDirs,
  required bool Function() isMounted,
}) {
  final caseInsensitive = FileUndoNotifier.isCaseInsensitiveLocalForServer(
    mutationServerId,
  );
  final secondaryProvider = directoryPaneProvider(BrowserPaneId.secondary);
  final result = reconcileSecondaryPaneState(
    currentServerId: currentServerId,
    livePanePath: ref.read(secondaryProvider).path,
    trackedLocation: trackedLocation,
    backStack: backStack,
    forwardStack: forwardStack,
    mutationServerId: mutationServerId,
    removedDirs: removedDirs,
    relocatedDirs: relocatedDirs,
    localRoots: ref.read(localRootsProvider),
    isAndroid: ref.read(isAndroidHostProvider),
    caseInsensitive: caseInsensitive,
  );
  final target = result.targetPath;
  if (target != null && currentServerId == mutationServerId) {
    Future<void>.microtask(() {
      if (!isMounted()) return;
      final liveSid = ref.read(secondaryPaneServerIdProvider) ?? kLocalServerId;
      if (liveSid != mutationServerId) return;
      final livePath = normalizeBoundaryPath(ref.read(secondaryProvider).path);
      final stillAffected =
          _matchingRemovedFor(livePath, removedDirs, caseInsensitive) != null ||
          resolveRelocatedPath(
                livePath,
                relocatedDirs,
                caseInsensitive: caseInsensitive,
              ) !=
              null;
      if (stillAffected && livePath != target) {
        unawaited(
          ref
              .read(secondaryProvider.notifier)
              .load(path: target, refresh: true),
        );
      }
    });
  }
  return result;
}
