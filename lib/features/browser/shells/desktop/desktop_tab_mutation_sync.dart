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
) {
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
  final tracked = tab.trackedNavEntry;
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
    tab.path = FileUndoNotifier.clampParentForRemovedDir(
      serverId: serverId,
      removedDir: removed,
      localRoots: localRoots,
      isAndroid: isAndroid,
    );
    tab.snapshot = null;
    tab.selectedPaths.clear();
    return true;
  }
  final relocated = resolveRelocatedPath(
    tabNorm,
    relocatedDirs,
    caseInsensitive: caseInsensitive,
  );
  if (relocated != null) {
    tab.path = relocated;
    tab.snapshot = null;
    tab.selectedPaths.clear();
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
    tab.snapshot = null;
  }
  return false;
}
