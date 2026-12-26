import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/os_shell_integration.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Async host filesystem existence predicate used to verify which paths were
/// actually removed after a partial or failed OS Trash attempt.
typedef OsPathExistsChecker = Future<bool> Function(String osPath);

Future<bool> _defaultOsPathExists(String osPath) async {
  try {
    final type = await FileSystemEntity.type(osPath, followLinks: false);
    return type != FileSystemEntityType.notFound;
  } catch (error) {
    if (kDebugMode) {
      debugPrint(
        'osPathExistsCheckerProvider: failed checking $osPath: $error',
      );
    }
    return true;
  }
}

/// Injectable Riverpod provider for checking whether a host OS path still exists.
/// Uses async `FileSystemEntity.type` against live [RustCoreRepository] and
/// probes the in-memory [CoreRepository] during headless tests.
final osPathExistsCheckerProvider = Provider<OsPathExistsChecker>((ref) {
  final repo = ref.watch(coreRepositoryProvider);
  if (repo is RustCoreRepository) {
    return _defaultOsPathExists;
  }
  return (String osPath) async {
    final virtualPath = normalizeBoundaryPath(
      BrowserEntryActions.localOsPathToVirtual(osPath),
    );
    if (virtualPath == '/') return true;
    final parent = p.posix.dirname(virtualPath);
    final name = p.posix.basename(virtualPath);
    final hits = await repo.probeTransferConflicts(
      srcServerId: kLocalServerId,
      srcDir: parent.isEmpty || parent == '.' ? '/' : parent,
      dstServerId: kLocalServerId,
      dstDir: parent.isEmpty || parent == '.' ? '/' : parent,
      names: <String>[name],
    );
    return hits.isNotEmpty;
  };
});

/// Result of handling a single/modifier/double click on a Desktop file item.
@immutable
class DesktopRowTapResult {
  /// Creates a row-tap result.
  const DesktopRowTapResult({
    required this.selectedPaths,
    required this.anchorPath,
    required this.focusedIndex,
    required this.lastTappedPath,
    required this.lastTapAt,
    this.shouldActivate = false,
  });

  /// Updated selected entry paths.
  final Set<String> selectedPaths;

  /// Updated Shift-range selection anchor path.
  final String? anchorPath;

  /// Updated keyboard cursor index.
  final int? focusedIndex;

  /// Updated double-click tracker path.
  final String? lastTappedPath;

  /// Updated double-click tracker timestamp.
  final DateTime? lastTapAt;

  /// True when the interaction activates/opens the tapped entry.
  final bool shouldActivate;
}

/// Unified action, clipboard, drag-drop, and selection coordinator shared by
/// both Primary [DesktopShell] and Secondary [DesktopSecondaryPane] so both
/// panes maintain identical conflict, undo, and error semantics with zero drift.
abstract final class DesktopPaneActionCoordinator {
  /// Filters [state.entries] by dotfile visibility and live local filter text.
  static List<FileEntry> filterVisibleEntries({
    required BrowserState state,
    required bool isLocal,
    required bool showHiddenFiles,
    required String localFilter,
  }) {
    Iterable<FileEntry> list = state.entries;
    if (isLocal && !showHiddenFiles && !state.isSearching) {
      list = list.where((e) => !e.name.startsWith('.'));
    }
    if (localFilter.isEmpty) {
      return list is List<FileEntry> ? list : list.toList(growable: false);
    }
    final needle = localFilter.toLowerCase();
    return list
        .where((e) => e.name.toLowerCase().contains(needle))
        .toList(growable: false);
  }

  /// Computes next selection state and activation flag for a mouse/keyboard tap
  /// on [entry] at [index] inside [visibleEntries].
  static DesktopRowTapResult computeRowTapSelection({
    required List<FileEntry> visibleEntries,
    required Set<String> currentSelectedPaths,
    required String? currentAnchorPath,
    required int? currentFocusedIndex,
    required String? lastTappedPath,
    required DateTime? lastTapAt,
    required int index,
    required FileEntry entry,
    required bool allowKeyboardEnterActivation,
  }) {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    final ctrlOrMeta =
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight) ||
        keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight);
    final shift =
        keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);

    if (shift && currentAnchorPath != null) {
      final anchorIdx = visibleEntries.indexWhere(
        (e) => e.path == currentAnchorPath,
      );
      if (anchorIdx >= 0) {
        final start = anchorIdx < index ? anchorIdx : index;
        final end = anchorIdx > index ? anchorIdx : index;
        final next = ctrlOrMeta
            ? Set<String>.of(currentSelectedPaths)
            : <String>{};
        for (var i = start; i <= end && i < visibleEntries.length; i += 1) {
          next.add(visibleEntries[i].path);
        }
        return DesktopRowTapResult(
          selectedPaths: next,
          anchorPath: currentAnchorPath,
          focusedIndex: index,
          lastTappedPath: lastTappedPath,
          lastTapAt: lastTapAt,
        );
      }
    }

    if (ctrlOrMeta) {
      final next = Set<String>.of(currentSelectedPaths);
      if (!next.add(entry.path)) {
        next.remove(entry.path);
      }
      return DesktopRowTapResult(
        selectedPaths: next,
        anchorPath: entry.path,
        focusedIndex: index,
        lastTappedPath: lastTappedPath,
        lastTapAt: lastTapAt,
      );
    }

    if (allowKeyboardEnterActivation &&
        (keys.contains(LogicalKeyboardKey.enter) ||
            keys.contains(LogicalKeyboardKey.numpadEnter))) {
      return DesktopRowTapResult(
        selectedPaths: Set<String>.of(currentSelectedPaths),
        anchorPath: currentAnchorPath,
        focusedIndex: currentFocusedIndex,
        lastTappedPath: null,
        lastTapAt: null,
        shouldActivate: true,
      );
    }

    final now = DateTime.now();
    final isDoubleClick =
        lastTappedPath == entry.path &&
        lastTapAt != null &&
        now.difference(lastTapAt).inMilliseconds <= kDesktopDoubleClickMs;
    if (isDoubleClick) {
      return DesktopRowTapResult(
        selectedPaths: Set<String>.of(currentSelectedPaths),
        anchorPath: currentAnchorPath,
        focusedIndex: currentFocusedIndex,
        lastTappedPath: null,
        lastTapAt: null,
        shouldActivate: true,
      );
    }

    return DesktopRowTapResult(
      selectedPaths: <String>{entry.path},
      anchorPath: entry.path,
      focusedIndex: index,
      lastTappedPath: entry.path,
      lastTapAt: now,
    );
  }

  /// Displays a transfer or file-mutation outcome toast, attaching an
  /// action-guarded `[Undo]` button whenever [undoAction] is non-null.
  static void showTransferOutcomeSnackBar(
    BuildContext context,
    WidgetRef ref, {
    required String message,
    UndoableFileAction? undoAction,
  }) {
    if (!context.mounted) return;
    if (undoAction != null) {
      showUndoableActionSnackBar(
        context: context,
        ref: ref,
        message: message,
        action: undoAction,
      );
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Stages [targets] into the shared remote clipboard for Copy or Cut.
  static void stageEntriesToClipboard(
    BuildContext context,
    WidgetRef ref, {
    required String? serverId,
    required String fallbackDir,
    required List<FileEntry> targets,
    required bool isCut,
  }) {
    if (serverId == null || targets.isEmpty) return;
    ref
        .read(remoteClipboardProvider.notifier)
        .setEntries(
          serverId: serverId,
          fallbackDir: fallbackDir,
          entries: targets,
          isCut: isCut,
        );
    final strings = ref.read(appLocalizationsProvider);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isCut
              ? strings.cutItemSPressCtrl(targets.length)
              : strings.copiedItemSPressCtrl(targets.length),
        ),
      ),
    );
  }

  /// Pastes items from [remoteClipboardProvider] into the specified pane
  /// directory with conflict resolution and Undo recording.
  static Future<bool> pasteRemoteClipboard(
    BuildContext context,
    WidgetRef ref, {
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? dstServerIdOverride,
    String? dstDirOverride,
  }) async {
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    return BrowserEntryActions.pasteClipboardWithConflictResolution(
      context,
      ref,
      paneId: paneId,
      dstServerIdOverride: dstServerIdOverride,
      dstDirOverride: dstDirOverride,
      openTransferDrawer: true,
      suppressSuccessToast: true,
      onTransferSucceeded:
          ({
            required srcServerId,
            required dstServerId,
            required dstDir,
            required isMove,
            required outcome,
          }) async {
            final undoAction = await recordUndoableDesktopTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError || !context.mounted) return;
            final strings = ref.read(appLocalizationsProvider);
            final crossSite = srcServerId != dstServerId;
            showTransferOutcomeSnackBar(
              context,
              ref,
              message: crossSite || outcome.queuedTasks > 0
                  ? strings.queuedItemSForTransfer(outcome.executedCount)
                  : isMove
                  ? strings.movedItemSHere(outcome.executedCount)
                  : strings.copiedItemSHere(outcome.executedCount),
              undoAction: undoAction,
            );
          },
    );
  }

  /// Prompts for a destination folder and moves or copies [targets] there with
  /// interactive conflict resolution and Undo recording.
  static Future<void> promptMoveOrCopy(
    BuildContext context,
    WidgetRef ref, {
    required List<FileEntry> targets,
    required bool isCopy,
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? srcServerIdOverride,
    String? srcDirOverride,
    VoidCallback? onCompleted,
  }) async {
    if (targets.isEmpty) return;
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    await BrowserEntryActions.promptMoveOrCopy(
      context,
      ref,
      targets: targets,
      isCopy: isCopy,
      paneId: paneId,
      srcServerIdOverride: srcServerIdOverride,
      srcDirOverride: srcDirOverride,
      openTransferDrawer: true,
      onCompleted: onCompleted,
      suppressSuccessToast: true,
      onTransferSucceeded:
          ({
            required srcServerId,
            required dstServerId,
            required dstServerName,
            required dstDir,
            required isMove,
            required outcome,
          }) async {
            final undoAction = await recordUndoableDesktopTransferWith(
              undoNotifier: undoNotifier,
              repo: repo,
              srcServerId: srcServerId,
              dstServerId: dstServerId,
              dstDir: dstDir,
              isMove: isMove,
              outcome: outcome,
            );
            if (outcome.hasError || !context.mounted) return;
            final strings = ref.read(appLocalizationsProvider);
            showTransferOutcomeSnackBar(
              context,
              ref,
              message: outcome.queuedTasks > 0
                  ? strings.queuedTransferS(outcome.queuedTasks, dstServerName)
                  : isMove
                  ? strings.movedItemSTo(
                      outcome.executedCount,
                      dstServerName,
                      dstDir,
                    )
                  : strings.copiedItemSTo(
                      outcome.executedCount,
                      dstServerName,
                      dstDir,
                    ),
              undoAction: undoAction,
            );
          },
    );
  }

  /// Prompts for a new folder name in [paneId], creates it, and records an
  /// UndoableCreateFolderAction when newly created.
  static Future<void> promptNewFolder(
    BuildContext context,
    WidgetRef ref, {
    required BrowserPaneId paneId,
    String? serverIdOverride,
  }) async {
    final strings = ref.read(appLocalizationsProvider);
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.folderName,
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || !context.mounted) return;
    final sid = serverIdOverride ?? ref.read(paneServerIdProvider(paneId));
    if (sid == null) return;
    final paneProvider = directoryPaneProvider(paneId);
    final parentDir = normalizeBoundaryPath(ref.read(paneProvider).path);
    final paneNotifier = ref.read(paneProvider.notifier);
    var existedBefore = false;
    if (BrowserEntryActions.isSingleSegmentFolderName(trimmed)) {
      try {
        final hits = await repo.probeTransferConflicts(
          srcServerId: sid,
          srcDir: parentDir,
          dstServerId: sid,
          dstDir: parentDir,
          names: <String>[trimmed],
        );
        existedBefore = hits.isNotEmpty;
      } catch (error) {
        if (kDebugMode) {
          debugPrint(
            'DesktopPaneActionCoordinator: folder precheck failed: $error',
          );
        }
        existedBefore = true;
      }
    }
    if (!context.mounted) return;
    final ok = await paneNotifier.createFolder(trimmed);
    if (!ok) return;
    if (!existedBefore &&
        BrowserEntryActions.isSingleSegmentFolderName(trimmed)) {
      final action = undoNotifier.recordCreateFolder(
        serverId: sid,
        parentDir: parentDir,
        folderName: trimmed,
      );
      if (context.mounted) {
        showTransferOutcomeSnackBar(
          context,
          ref,
          message: strings.createdFolderToast(trimmed),
          undoAction: action,
        );
      }
    } else {
      undoNotifier.notifyDirectoryMutation(
        serverId: sid,
        affectedDirs: <String>[parentDir],
      );
    }
  }

  /// Prompts to rename [entry] in [paneId] and records an UndoableRenameAction.
  static Future<void> promptRename(
    BuildContext context,
    WidgetRef ref, {
    required BrowserPaneId paneId,
    required FileEntry entry,
    String? serverIdOverride,
  }) async {
    final strings = ref.read(appLocalizationsProvider);
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.newName,
      initial: entry.name,
    );
    final trimmed = nextName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == entry.name || !context.mounted) return;
    final sid = serverIdOverride ?? ref.read(paneServerIdProvider(paneId));
    if (sid == null) return;
    final paneProvider = directoryPaneProvider(paneId);
    final fallbackDir = ref.read(paneProvider).path;
    final rawParent = entry.path.isNotEmpty
        ? p.posix.dirname(entry.path)
        : fallbackDir;
    final parentDir = (rawParent.isEmpty || rawParent == '.')
        ? '/'
        : normalizeBoundaryPath(rawParent);
    final ok = await ref.read(paneProvider.notifier).rename(entry, trimmed);
    if (!ok) return;
    final action = undoNotifier.recordRename(
      serverId: sid,
      parentDir: parentDir,
      oldName: entry.name,
      newName: trimmed,
    );
    if (context.mounted) {
      showTransferOutcomeSnackBar(
        context,
        ref,
        message: strings.renamedItemToast(trimmed),
        undoAction: action,
      );
    }
  }

  static bool _supportsDesktopTrash(WidgetRef ref) {
    if (kIsWeb || ref.read(isAndroidHostProvider)) return false;
    return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  }

  /// Moves Desktop local [entries] to the OS Trash / Recycle Bin unless
  /// [forcePermanent] is `true`, or runs destructive confirm + permanent delete
  /// for remote sites, mobile local storage, or `Shift+Delete`.
  static Future<void> confirmAndDelete(
    BuildContext context,
    WidgetRef ref, {
    required BrowserPaneId paneId,
    required List<FileEntry> entries,
    required String? serverId,
    bool forcePermanent = false,
    VoidCallback? onDeleted,
  }) async {
    if (entries.isEmpty) return;
    if (serverId == kLocalServerId &&
        !forcePermanent &&
        _supportsDesktopTrash(ref)) {
      await _trashLocalEntries(
        context,
        ref,
        paneId: paneId,
        entries: entries,
        onDeleted: onDeleted,
      );
      return;
    }
    await _permanentlyDeleteEntries(
      context,
      ref,
      paneId: paneId,
      entries: entries,
      serverId: serverId,
      requireConfirm: true,
      onDeleted: onDeleted,
    );
  }

  static Future<void> _refreshLocalPanesAfterTrash({
    required DirectoryPaneNotifier primaryNotifier,
    required String? otherPaneServerId,
    required DirectoryPaneNotifier otherPaneNotifier,
    required BrowserState otherPaneState,
    required List<FileEntry> entries,
    required List<LocalRootEntry> localRoots,
    required bool isAndroid,
    required ArtworkCacheEpochNotifier artworkEpoch,
    required StorageSpaceEpochNotifier storageSpaceEpoch,
  }) async {
    if (entries.isEmpty) return;
    final removedDirs = entries
        .where((e) => e.isDir)
        .map((e) => normalizeBoundaryPath(e.path))
        .toSet();
    final affectedParents = <String>{
      for (final e in entries)
        normalizeBoundaryPath(
          e.path.isNotEmpty ? p.posix.dirname(e.path) : '/',
        ),
    };
    final caseInsensitive = FileUndoNotifier.isCaseInsensitiveLocalForServer(
      kLocalServerId,
    );
    for (final dir in removedDirs) {
      artworkEpoch.invalidate(serverId: kLocalServerId, dirPrefix: dir);
    }
    storageSpaceEpoch.bump(kLocalServerId);
    await primaryNotifier.refresh();
    if (otherPaneServerId != kLocalServerId) return;
    final normOtherPath = normalizeBoundaryPath(otherPaneState.path);
    final matchingRemoved = findShallowestRemovedDir(
      normOtherPath,
      removedDirs,
      caseInsensitive: caseInsensitive,
    );
    if (matchingRemoved != null) {
      final parent = FileUndoNotifier.clampParentForRemovedDir(
        serverId: kLocalServerId,
        removedDir: matchingRemoved,
        localRoots: localRoots,
        isAndroid: isAndroid,
      );
      await otherPaneNotifier.load(path: parent, refresh: true);
      return;
    }
    if (otherPaneState.isSearching) {
      final inScope = affectedParents.any((dir) {
        return normOtherPath == '/' ||
            isSameOrInsideStrictDir(
              dir,
              normOtherPath,
              caseInsensitive: caseInsensitive,
            );
      });
      if (inScope) {
        await otherPaneNotifier.search(otherPaneState.searchKeyword);
      }
      return;
    }
    final touchesOther = affectedParents.any((dir) {
      return caseInsensitive
          ? dir.toLowerCase() == normOtherPath.toLowerCase()
          : dir == normOtherPath;
    });
    if (touchesOther) {
      await otherPaneNotifier.refresh();
    }
  }

  static Future<List<FileEntry>> _filterMissingOnDisk(
    List<FileEntry> entries,
    OsPathExistsChecker pathExists,
  ) async {
    final removed = <FileEntry>[];
    for (final entry in entries) {
      final osPath = BrowserEntryActions.localVirtualPathToOs(entry.path);
      if (osPath.trim().isEmpty) continue;
      if (!await pathExists(osPath)) {
        removed.add(entry);
      }
    }
    return removed;
  }

  static Future<void> _trashLocalEntries(
    BuildContext context,
    WidgetRef ref, {
    required BrowserPaneId paneId,
    required List<FileEntry> entries,
    VoidCallback? onDeleted,
  }) async {
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final paneNotifier = ref.read(directoryPaneProvider(paneId).notifier);
    final otherPane = paneId == BrowserPaneId.primary
        ? BrowserPaneId.secondary
        : BrowserPaneId.primary;
    final otherPaneServerId = ref.read(paneServerIdProvider(otherPane));
    final otherPaneNotifier = ref.read(
      directoryPaneProvider(otherPane).notifier,
    );
    final initialOtherState = ref.read(directoryPaneProvider(otherPane));
    final localRoots = ref.read(localRootsProvider);
    final isAndroid = ref.read(isAndroidHostProvider);
    final artworkEpoch = ref.read(artworkCacheEpochProvider.notifier);
    final storageSpaceEpoch = ref.read(storageSpaceEpochProvider.notifier);
    final trashHandler = ref.read(osTrashHandlerProvider);
    final pathExists = ref.read(osPathExistsCheckerProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final strings = ref.read(appLocalizationsProvider);
    final deletedPaths = entries.map((e) => e.path).toList(growable: false);
    final osPaths = entries
        .map((e) => BrowserEntryActions.localVirtualPathToOs(e.path))
        .where((path) => path.trim().isNotEmpty)
        .toList(growable: false);
    if (osPaths.isEmpty) return;

    Future<void> refreshPanes(List<FileEntry> removedEntries) {
      final currentOtherState = context.mounted
          ? ref.read(directoryPaneProvider(otherPane))
          : initialOtherState;
      return _refreshLocalPanesAfterTrash(
        primaryNotifier: paneNotifier,
        otherPaneServerId: otherPaneServerId,
        otherPaneNotifier: otherPaneNotifier,
        otherPaneState: currentOtherState,
        entries: removedEntries,
        localRoots: localRoots,
        isAndroid: isAndroid,
        artworkEpoch: artworkEpoch,
        storageSpaceEpoch: storageSpaceEpoch,
      );
    }

    Future<void> reconcilePartialRemoval() async {
      final missing = await _filterMissingOnDisk(entries, pathExists);
      if (missing.isEmpty) return;
      await refreshPanes(missing);
      undoNotifier.invalidateDeletedPaths(
        kLocalServerId,
        missing.map((e) => e.path).toList(growable: false),
      );
    }

    try {
      await trashHandler(osPaths);
      await refreshPanes(entries);
      undoNotifier.invalidateDeletedPaths(kLocalServerId, deletedPaths);
      if (context.mounted) {
        onDeleted?.call();
      }
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(content: Text(strings.movedItemsToTrash(entries.length))),
        );
      }
    } on TrashUnavailableException {
      if (!context.mounted) {
        await reconcilePartialRemoval();
        return;
      }
      final confirmedPermanent =
          await confirmPermanentDeleteAfterTrashUnavailable(
            context: context,
            strings: strings,
            count: entries.length,
          );
      if (!confirmedPermanent || !context.mounted) {
        await reconcilePartialRemoval();
        return;
      }
      await _permanentlyDeleteEntries(
        context,
        ref,
        paneId: paneId,
        entries: entries,
        serverId: kLocalServerId,
        requireConfirm: false,
        onDeleted: onDeleted,
      );
    } on TrashOperationException catch (error) {
      await reconcilePartialRemoval();
      if (messenger != null && messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(strings.trashFailedMessage(error.message))),
        );
      }
    } catch (error) {
      await reconcilePartialRemoval();
      if (messenger != null && messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              strings.trashFailedMessage(formatCoreError(error, strings)),
            ),
          ),
        );
      }
    }
  }

  static Future<void> _permanentlyDeleteEntries(
    BuildContext context,
    WidgetRef ref, {
    required BrowserPaneId paneId,
    required List<FileEntry> entries,
    required String? serverId,
    required bool requireConfirm,
    VoidCallback? onDeleted,
  }) async {
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final paneNotifier = ref.read(directoryPaneProvider(paneId).notifier);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final strings = ref.read(appLocalizationsProvider);
    if (requireConfirm) {
      final confirmed = await confirmDeleteEntries(
        context: context,
        strings: strings,
        entries: entries,
        isLocal: serverId == kLocalServerId,
      );
      if (!confirmed || !context.mounted) return;
    }
    final ok = await paneNotifier.delete(entries);
    if (ok) {
      if (serverId != null) {
        undoNotifier.invalidateDeletedPaths(
          serverId,
          entries.map((e) => e.path).toList(growable: false),
        );
      }
      if (messenger != null && messenger.mounted) {
        messenger.hideCurrentSnackBar();
      }
    }
    if (context.mounted && ok) {
      onDeleted?.call();
    }
  }

  /// Resolves and copies the local proxy playback URL for [entry] to clipboard.
  static Future<void> copyStreamLink(
    BuildContext context,
    WidgetRef ref, {
    required String? serverId,
    required FileEntry entry,
  }) async {
    if (serverId == null) return;
    final strings = ref.read(appLocalizationsProvider);
    final url = await ref
        .read(coreRepositoryProvider)
        .resolvePlaybackUrl(serverId: serverId, path: entry.path);
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.copiedLocalProxyStreamUrl(entry.name))),
    );
  }

  /// Opens the direct/proxy share dialog for [entry].
  static Future<void> openShareDialog(
    BuildContext context,
    WidgetRef ref, {
    required String? serverId,
    required FileEntry entry,
  }) async {
    if (serverId == null) return;
    await showOrbisShareDialog(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: entry,
    );
  }

  /// Evaluates a drop onto [dstDir] inside [paneId] (used by breadcrumb bars).
  static DesktopDropDecision evaluatePaneDrop(
    BuildContext context,
    WidgetRef ref, {
    required BrowserPaneId paneId,
    required String? dstServerId,
    required String dstDir,
    required DesktopDragPayload payload,
  }) {
    if (dstServerId == null) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
    if (dstServerId == kLocalOpenListServerId &&
        !ref.read(localOpenListProvider).isRunning) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'offline',
      );
    }
    if (isWindowsVirtualLocalRoot(serverId: dstServerId, path: dstDir)) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
    final srcPerms = ref.read(
      paneDirectoryPermissionsProvider(payload.sourcePane),
    );
    final panePerms = ref.read(paneDirectoryPermissionsProvider(paneId));
    final AccountPermissions dstPerms = dstServerId == kLocalServerId
        ? (ref
                  .read(
                    pathPermissionsProvider((
                      serverId: kLocalServerId,
                      path: dstDir,
                    )),
                  )
                  .value ??
              panePerms)
        : panePerms;
    return evaluateDesktopDrop(
      payload: payload,
      dstServerId: dstServerId,
      dstDir: dstDir,
      srcPerms: srcPerms,
      dstPerms: dstPerms,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
      copyModifierPressed: isDesktopCopyModifierPressed(
        platform: Theme.of(context).platform,
      ),
    );
  }

  /// Unified drop executor shared by Primary pane, Secondary pane, and Sidebar
  /// drop targets.
  static Future<void> handlePaneDrop(
    BuildContext context,
    WidgetRef ref, {
    required DesktopDragPayload payload,
    required String? dstServerId,
    required String dstDir,
    required bool isMove,
    required BrowserPaneId targetPane,
    bool isSidebarTarget = false,
    VoidCallback? onClearSelection,
  }) async {
    if (dstServerId == null || payload.entries.isEmpty) return;
    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      payload.entries,
      fallbackDir: payload.fallbackSrcDir,
    );
    final actionableEntries = <String, List<String>>{
      for (final g in grouped.entries)
        if (!(payload.srcServerId == dstServerId &&
            isMove &&
            normalizeBoundaryPath(g.key) == normalizeBoundaryPath(dstDir)))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty || !context.mounted) return;

    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: payload.srcServerId,
          entriesByDir: actionableEntries,
          dstServerId: dstServerId,
          dstDir: dstDir,
          isMove: isMove,
          openTransferDrawer: true,
          paneId: isSidebarTarget ? payload.sourcePane : targetPane,
        );
    if (outcome.cancelled) return;
    final undoAction = await recordUndoableDesktopTransferWith(
      undoNotifier: undoNotifier,
      repo: repo,
      srcServerId: payload.srcServerId,
      dstServerId: dstServerId,
      dstDir: dstDir,
      isMove: isMove,
      outcome: outcome,
    );
    if (outcome.hasError) {
      if (outcome.executedCount > 0 && context.mounted) {
        onClearSelection?.call();
      }
      return;
    }
    if (context.mounted) {
      onClearSelection?.call();
    }
    if (!context.mounted) return;
    final strings = ref.read(appLocalizationsProvider);
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      showTransferOutcomeSnackBar(
        context,
        ref,
        message: strings.conflictAllSkipped(outcome.skippedCount),
      );
      return;
    }
    if (outcome.executedCount <= 0) return;

    final String message;
    if (isSidebarTarget) {
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      final dstName = dstServerId == kLocalServerId
          ? strings.localStorage
          : servers
                    .where((s) => s.id == dstServerId)
                    .map((s) => s.name)
                    .firstOrNull ??
                dstServerId;
      message = outcome.queuedTasks > 0
          ? strings.queuedTransferS(outcome.queuedTasks, dstName)
          : isMove
          ? strings.movedItemSTo(outcome.executedCount, dstName, dstDir)
          : strings.copiedItemSTo(outcome.executedCount, dstName, dstDir);
    } else if (targetPane == BrowserPaneId.secondary) {
      final fromSelf = payload.sourcePane == BrowserPaneId.secondary;
      message = outcome.queuedTasks > 0
          ? strings.queuedFileSForTransfer(outcome.queuedTasks)
          : isMove
          ? (fromSelf
                ? strings.movedItemSHere(outcome.executedCount)
                : strings.movedItemSToRight(outcome.executedCount))
          : (fromSelf
                ? strings.copiedItemSHere(outcome.executedCount)
                : strings.copiedItemSToRight(outcome.executedCount));
    } else {
      message = outcome.queuedTasks > 0
          ? strings.queuedFileSForTransfer(outcome.queuedTasks)
          : isMove
          ? strings.movedItemSHere(outcome.executedCount)
          : strings.copiedItemSHere(outcome.executedCount);
    }
    showTransferOutcomeSnackBar(
      context,
      ref,
      message: message,
      undoAction: undoAction,
    );
  }

  /// Executes a direct left-to-right or right-to-left Split View transfer with
  /// interactive conflict resolution and Undo recording.
  static Future<bool> transferBetweenPanes(
    BuildContext context,
    WidgetRef ref, {
    required String srcServerId,
    required Map<String, List<String>> entriesByDir,
    required String dstServerId,
    required String dstDir,
    required bool isMove,
    required bool targetIsRightPane,
    VoidCallback? onCompleted,
  }) async {
    final actionableEntries = <String, List<String>>{
      for (final g in entriesByDir.entries)
        if (!(srcServerId == dstServerId && isMove && g.key == dstDir))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty || !context.mounted) return false;
    final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: srcServerId,
          entriesByDir: actionableEntries,
          dstServerId: dstServerId,
          dstDir: dstDir,
          isMove: isMove,
          openTransferDrawer: true,
          paneId: targetIsRightPane
              ? BrowserPaneId.primary
              : BrowserPaneId.secondary,
        );
    if (outcome.cancelled) return false;
    final undoAction = await recordUndoableDesktopTransferWith(
      undoNotifier: undoNotifier,
      repo: repo,
      srcServerId: srcServerId,
      dstServerId: dstServerId,
      dstDir: dstDir,
      isMove: isMove,
      outcome: outcome,
    );
    if (outcome.hasError) {
      if (outcome.executedCount > 0 && context.mounted) {
        onCompleted?.call();
      }
      return false;
    }
    if (context.mounted) {
      onCompleted?.call();
    }
    if (!context.mounted) return outcome.executedCount > 0;
    final strings = ref.read(appLocalizationsProvider);
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      showTransferOutcomeSnackBar(
        context,
        ref,
        message: strings.conflictAllSkipped(outcome.skippedCount),
      );
    } else if (outcome.executedCount > 0) {
      final message = outcome.queuedTasks > 0
          ? strings.queuedFileSForTransfer(outcome.queuedTasks)
          : targetIsRightPane
          ? (isMove
                ? strings.movedItemSToRight(outcome.executedCount)
                : strings.copiedItemSToRight(outcome.executedCount))
          : (isMove
                ? strings.movedItemSHere(outcome.executedCount)
                : strings.copiedItemSHere(outcome.executedCount));
      showTransferOutcomeSnackBar(
        context,
        ref,
        message: message,
        undoAction: undoAction,
      );
    }
    return outcome.executedCount > 0;
  }

  /// Displays the shared frosted sort-order popover anchored to [buttonContext].
  static Future<void> showSortFieldMenu(
    BuildContext context, {
    required BuildContext buttonContext,
    required AppLocalizations strings,
    required BrowserState state,
    required ValueChanged<SortField> onSort,
  }) async {
    final box = buttonContext.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? const Offset(900, 92)
        : box.localToGlobal(Offset(box.size.width, box.size.height));
    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      minWidth: 184,
      maxWidth: 232,
      alignRight: true,
      entries: <OrbisMenuEntry>[
        for (final (field, label, icon) in <(SortField, String, IconData)>[
          (SortField.name, strings.sortName, Icons.sort_by_alpha_rounded),
          (SortField.size, strings.sortSize, Icons.data_usage_rounded),
          (SortField.modifiedAt, strings.sortModified, Icons.schedule_rounded),
        ])
          OrbisMenuAction(
            OrbisMenuItem(
              id: field.name,
              label: label,
              icon: icon,
              checked: state.sortField == field,
              trailingHint: state.sortField == field
                  ? (state.ascending ? '↑' : '↓')
                  : null,
            ),
          ),
      ],
    );
    if (picked == null) return;
    for (final field in SortField.values) {
      if (field.name == picked) {
        onSort(field);
        break;
      }
    }
  }
}
