import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/path_normalizer.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/controllers/batch_conflict_resolver.dart';
import 'package:orbis/features/browser/controllers/browser_download_helper.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/browser/widgets/openlist_2fa_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Shared browser file-action controller unifying Desktop, Mobile, and TV
/// folder/file operations, OpenList password-protected directory unlocking,
/// and entry preview dispatch (eliminating duplicated shell boilerplate and
/// preventing double `recordVisit` calls).
abstract final class BrowserEntryActions {
  static bool _passwordDialogOpen = false;
  static bool _twoFactorDialogOpen = false;

  /// Canonical virtual prefix for Windows UNC shares.
  static const String kUncVirtualPrefix =
      BrowserDownloadHelper.kUncVirtualPrefix;

  /// Optional test hook overriding real filesystem writability probing in
  /// [verifyDirectoryWritable].
  @visibleForTesting
  static Future<bool> Function(String dirPath)?
  get directoryWriteProbeOverride =>
      BrowserDownloadHelper.directoryWriteProbeOverride;

  /// Sets the test override for [verifyDirectoryWritable].
  @visibleForTesting
  static set directoryWriteProbeOverride(
    Future<bool> Function(String dirPath)? value,
  ) {
    BrowserDownloadHelper.directoryWriteProbeOverride = value;
  }

  /// True when [name] is a single non-empty path segment (no `/`, `\`, `.`, or `..`).
  static bool isSingleSegmentFolderName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') return false;
    return !trimmed.contains('/') && !trimmed.contains('\\');
  }

  /// Converts a host OS local path into Orbis's canonical local virtual path.
  static String localOsPathToVirtual(String rawPath) =>
      BrowserDownloadHelper.localOsPathToVirtual(rawPath);

  /// Converts an Orbis canonical local virtual path back to a host OS path.
  static String localVirtualPathToOs(
    String rawPath, {
    bool? isWindowsOverride,
  }) => BrowserDownloadHelper.localVirtualPathToOs(
    rawPath,
    isWindowsOverride: isWindowsOverride,
  );

  /// Splits a host OS local file or folder path into `(srcDir, name)`.
  static ({String srcDir, String name})? splitLocalPathForUpload(
    String rawPath, {
    bool allowTrailingSeparator = false,
  }) => BrowserDownloadHelper.splitLocalPathForUpload(
    rawPath,
    allowTrailingSeparator: allowTrailingSeparator,
  );

  /// Groups [entries] by their actual POSIX parent directory.
  static Map<String, List<String>> groupEntriesByParentDir(
    List<FileEntry> entries, {
    required String fallbackDir,
  }) => BrowserDownloadHelper.groupEntriesByParentDir(
    entries,
    fallbackDir: fallbackDir,
  );

  /// Resolves the platform-default host download directory.
  static Future<String> resolvePlatformDefaultDownloadDir({
    required List<LocalRootEntry> localRoots,
    required bool isAndroid,
    required bool hasAllFilesPermission,
    bool? isWindowsOverride,
    DownloadHostEnvironment environment = const DownloadHostEnvironment(),
  }) => BrowserDownloadHelper.resolvePlatformDefaultDownloadDir(
    localRoots: localRoots,
    isAndroid: isAndroid,
    hasAllFilesPermission: hasAllFilesPermission,
    isWindowsOverride: isWindowsOverride,
    environment: environment,
  );

  /// Performs a real-disk writability probe for [dirPath].
  static Future<bool> verifyDirectoryWritable(
    String dirPath, {
    required bool isAndroid,
    required bool hasAllFilesPermission,
  }) => BrowserDownloadHelper.verifyDirectoryWritable(
    dirPath,
    isAndroid: isAndroid,
    hasAllFilesPermission: hasAllFilesPermission,
  );

  /// Resolves the effective writable download directory from user settings.
  static Future<ResolvedDownloadDirectory> resolveDownloadDirectory(
    WidgetRef ref, {
    bool? isAndroidOverride,
  }) => BrowserDownloadHelper.resolveDownloadDirectory(
    ref,
    isAndroidOverride: isAndroidOverride,
  );

  /// Unified download orchestrator shared across Desktop, Mobile, and Preview.
  static Future<void> downloadEntries(
    BuildContext context,
    WidgetRef ref, {
    required List<FileEntry> entries,
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? serverIdOverride,
    String? fallbackSrcDir,
    bool openTransferDrawer = false,
    bool? isMobileOverride,
  }) => BrowserDownloadHelper.downloadEntries(
    context,
    ref,
    entries: entries,
    transferGroups: transferGroupsWithConflictResolution,
    paneId: paneId,
    serverIdOverride: serverIdOverride,
    fallbackSrcDir: fallbackSrcDir,
    openTransferDrawer: openTransferDrawer,
    isMobileOverride: isMobileOverride,
  );

  /// Prompts for a new folder name and creates it in the active directory.
  ///
  /// Returns structured metadata when creation succeeds (`null` on cancel/error).
  static Future<
    ({
      String serverId,
      String parentDir,
      String folderName,
      bool existedBefore,
    })?
  >
  promptNewFolder(
    BuildContext context,
    WidgetRef ref, {
    BrowserPaneId paneId = BrowserPaneId.primary,
    bool checkExistenceBeforeCreate = false,
  }) async {
    final strings = ref.read(appLocalizationsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.folderName,
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || !context.mounted) return null;
    final serverId = ref.read(paneServerIdProvider(paneId));
    if (serverId == null) return null;
    final paneProvider = directoryPaneProvider(paneId);
    final parentDir = normalizeBoundaryPath(ref.read(paneProvider).path);
    final paneNotifier = ref.read(paneProvider.notifier);
    final repo = ref.read(coreRepositoryProvider);
    var existedBefore = false;
    if (checkExistenceBeforeCreate && isSingleSegmentFolderName(trimmed)) {
      try {
        final hits = await repo.probeTransferConflicts(
          srcServerId: serverId,
          srcDir: parentDir,
          dstServerId: serverId,
          dstDir: parentDir,
          names: <String>[trimmed],
        );
        existedBefore = hits.isNotEmpty;
      } catch (error) {
        if (kDebugMode) {
          debugPrint('BrowserEntryActions: folder precheck failed: $error');
        }
        // Fail closed so a probing failure never lets Ctrl+Z delete a pre-existing dir.
        existedBefore = true;
      }
    }
    final ok = await paneNotifier.createFolder(trimmed);
    if (!ok) return null;
    return (
      serverId: serverId,
      parentDir: parentDir,
      folderName: trimmed,
      existedBefore: existedBefore,
    );
  }

  /// Prompts to rename [entry] in the active directory.
  static Future<
    ({String serverId, String parentDir, String oldName, String newName})?
  >
  promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry, {
    BrowserPaneId paneId = BrowserPaneId.primary,
  }) async {
    final strings = ref.read(appLocalizationsProvider);
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.newName,
      initial: entry.name,
    );
    final trimmed = nextName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == entry.name || !context.mounted) {
      return null;
    }
    final serverId = ref.read(paneServerIdProvider(paneId));
    if (serverId == null) return null;
    final paneProvider = directoryPaneProvider(paneId);
    final fallbackDir = ref.read(paneProvider).path;
    final rawParent = entry.path.isNotEmpty
        ? p.posix.dirname(entry.path)
        : fallbackDir;
    final parentDir = (rawParent.isEmpty || rawParent == '.')
        ? '/'
        : normalizeBoundaryPath(rawParent);
    final ok = await ref.read(paneProvider.notifier).rename(entry, trimmed);
    if (!ok) return null;
    return (
      serverId: serverId,
      parentDir: parentDir,
      oldName: entry.name,
      newName: trimmed,
    );
  }

  /// Resolves any destination filename collisions interactively (Overwrite /
  /// Skip / Keep Both + Apply to remaining) and executes the transfer.
  static Future<TransferConflictOutcome> transferWithConflictResolution(
    BuildContext context,
    WidgetRef ref, {
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
    required bool isMove,
    bool openTransferDrawer = false,
    BrowserPaneId paneId = BrowserPaneId.primary,
  }) {
    return transferGroupsWithConflictResolution(
      context,
      ref,
      srcServerId: srcServerId,
      entriesByDir: <String, List<String>>{srcDir: names},
      dstServerId: dstServerId,
      dstDir: dstDir,
      isMove: isMove,
      openTransferDrawer: openTransferDrawer,
      paneId: paneId,
    );
  }

  /// Resolves destination filename collisions interactively across ALL parent
  /// directory groups in [entriesByDir] BEFORE executing any group's transfer,
  /// so clicking Cancel mid-conflict leaves zero directories moved/copied.
  static Future<TransferConflictOutcome> transferGroupsWithConflictResolution(
    BuildContext context,
    WidgetRef ref, {
    required String srcServerId,
    required Map<String, List<String>> entriesByDir,
    required String dstServerId,
    required String dstDir,
    required bool isMove,
    bool openTransferDrawer = false,
    BrowserPaneId paneId = BrowserPaneId.primary,
  }) async {
    final nonEmptyGroups = entriesByDir.entries
        .map((e) => MapEntry(e.key, e.value.toSet().toList(growable: false)))
        .where((e) => e.value.isNotEmpty)
        .toList(growable: false);
    if (nonEmptyGroups.isEmpty) {
      return const TransferConflictOutcome(
        cancelled: false,
        executedCount: 0,
        skippedCount: 0,
        queuedTasks: 0,
        hasError: false,
      );
    }
    final normDstDir = normalizeBoundaryPath(dstDir);
    final isAndroidHost = ref.read(isAndroidHostProvider);
    final caseInsensitiveDst =
        dstServerId == kLocalServerId &&
        !kIsWeb &&
        (Platform.isWindows ||
            Platform.isMacOS ||
            Platform.isIOS ||
            (isAndroidHost && normDstDir.startsWith('/storage/')));

    final paneNotifier = ref.read(directoryPaneProvider(paneId).notifier);
    final transferDrawerNotifier = ref.read(transferDrawerProvider.notifier);

    final plan = await BatchConflictResolver.resolveBatchConflicts(
      context,
      ref,
      srcServerId: srcServerId,
      nonEmptyGroups: nonEmptyGroups,
      dstServerId: dstServerId,
      dstDir: dstDir,
      caseInsensitiveDst: caseInsensitiveDst,
    );
    if (plan.cancelled) {
      return const TransferConflictOutcome(
        cancelled: true,
        executedCount: 0,
        skippedCount: 0,
        queuedTasks: 0,
        hasError: false,
      );
    }
    if (plan.groups.isEmpty) {
      return TransferConflictOutcome(
        cancelled: false,
        executedCount: 0,
        skippedCount: plan.skippedCount,
        queuedTasks: 0,
        hasError: false,
        preflightProbeFailed: plan.preflightProbeFailed,
      );
    }

    var executedCount = 0;
    var queuedTasks = 0;
    final executedGroups =
        <({String srcDir, List<ResolvedTransferItem> items})>[];
    for (final groupPlan in plan.groups) {
      final queued = await paneNotifier.transferResolvedItemsTo(
        srcServerId: srcServerId,
        srcDir: groupPlan.srcDir,
        dstServerId: dstServerId,
        dstDir: dstDir,
        items: groupPlan.items,
        isMove: isMove,
      );
      if (queued < 0) {
        if (openTransferDrawer && queuedTasks > 0) {
          transferDrawerNotifier.setOpen(true);
        }
        return TransferConflictOutcome(
          cancelled: false,
          executedCount: executedCount,
          skippedCount: plan.skippedCount,
          queuedTasks: queuedTasks,
          hasError: true,
          executedGroups:
              List<
                ({String srcDir, List<ResolvedTransferItem> items})
              >.unmodifiable(executedGroups),
          preflightProbeFailed: plan.preflightProbeFailed,
        );
      }
      executedGroups.add((
        srcDir: groupPlan.srcDir,
        items: List<ResolvedTransferItem>.unmodifiable(groupPlan.items),
      ));
      executedCount += groupPlan.items.length;
      queuedTasks += queued;
    }
    if (openTransferDrawer && queuedTasks > 0) {
      transferDrawerNotifier.setOpen(true);
    }
    return TransferConflictOutcome(
      cancelled: false,
      executedCount: executedCount,
      skippedCount: plan.skippedCount,
      queuedTasks: queuedTasks,
      hasError: false,
      executedGroups:
          List<
            ({String srcDir, List<ResolvedTransferItem> items})
          >.unmodifiable(executedGroups),
      preflightProbeFailed: plan.preflightProbeFailed,
    );
  }

  /// Pastes items from [remoteClipboardProvider] into `[dstServerId]/[dstDir]`
  /// with interactive conflict resolution across Desktop, Split Pane & Mobile.
  static Future<bool> pasteClipboardWithConflictResolution(
    BuildContext context,
    WidgetRef ref, {
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? dstServerIdOverride,
    String? dstDirOverride,
    bool openTransferDrawer = true,
    bool suppressSuccessToast = false,
    FutureOr<void> Function({
      required String srcServerId,
      required String dstServerId,
      required String dstDir,
      required bool isMove,
      required TransferConflictOutcome outcome,
    })?
    onTransferSucceeded,
  }) async {
    final clip = ref.read(remoteClipboardProvider);
    final dstServerId =
        dstServerIdOverride ?? ref.read(paneServerIdProvider(paneId));
    final dstDir =
        dstDirOverride ?? ref.read(directoryPaneProvider(paneId)).path;
    if (clip == null || dstServerId == null) return false;

    final entriesByDir = clip.entriesByDir;
    final actionableEntries = <String, List<String>>{
      for (final g in entriesByDir.entries)
        if (!(clip.serverId == dstServerId && clip.isCut && g.key == dstDir))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty) {
      if (clip.isCut) {
        ref.read(remoteClipboardProvider.notifier).clear();
      }
      return true;
    }

    final crossSite = clip.serverId != dstServerId;
    if (!context.mounted) return false;
    final strings = ref.read(appLocalizationsProvider);
    final clipboardNotifier = ref.read(remoteClipboardProvider.notifier);
    final outcome = await transferGroupsWithConflictResolution(
      context,
      ref,
      srcServerId: clip.serverId,
      entriesByDir: actionableEntries,
      dstServerId: dstServerId,
      dstDir: dstDir,
      isMove: clip.isCut,
      openTransferDrawer: openTransferDrawer,
      paneId: paneId,
    );
    if (outcome.cancelled) {
      return false;
    }
    if (outcome.hasError) {
      if (outcome.executedCount > 0 && onTransferSucceeded != null) {
        await onTransferSucceeded(
          srcServerId: clip.serverId,
          dstServerId: dstServerId,
          dstDir: dstDir,
          isMove: clip.isCut,
          outcome: outcome,
        );
      }
      return false;
    }
    final executedCount = outcome.executedCount;
    final skippedCount = outcome.skippedCount;
    final queuedTasks = outcome.queuedTasks;

    if (executedCount == 0 && skippedCount > 0) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.conflictAllSkipped(skippedCount))),
        );
      }
      return true;
    }

    if (clip.isCut) {
      clipboardNotifier.clear();
    }
    if (onTransferSucceeded != null) {
      await onTransferSucceeded(
        srcServerId: clip.serverId,
        dstServerId: dstServerId,
        dstDir: dstDir,
        isMove: clip.isCut,
        outcome: outcome,
      );
    }
    if (!suppressSuccessToast && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            crossSite || queuedTasks > 0
                ? strings.queuedItemSForTransfer(executedCount)
                : clip.isCut
                ? strings.movedItemSHere(executedCount)
                : strings.copiedItemSHere(executedCount),
          ),
        ),
      );
    }
    return true;
  }

  /// Prompts for a destination folder across Local Storage / current site /
  /// other sites and moves or copies [targets] there with conflict resolution.
  static Future<void> promptMoveOrCopy(
    BuildContext context,
    WidgetRef ref, {
    required List<FileEntry> targets,
    required bool isCopy,
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? srcServerIdOverride,
    String? srcDirOverride,
    bool openTransferDrawer = false,
    VoidCallback? onCompleted,
    bool suppressSuccessToast = false,
    FutureOr<void> Function({
      required String srcServerId,
      required String dstServerId,
      required String dstServerName,
      required String dstDir,
      required bool isMove,
      required TransferConflictOutcome outcome,
    })?
    onTransferSucceeded,
  }) async {
    final srcServerId =
        srcServerIdOverride ?? ref.read(paneServerIdProvider(paneId));
    if (srcServerId == null || targets.isEmpty) return;
    final strings = ref.read(appLocalizationsProvider);
    final currentPath =
        srcDirOverride ?? ref.read(directoryPaneProvider(paneId)).path;
    final choice = await showOrbisDestinationPickerDialog(
      context: context,
      ref: ref,
      currentServerId: srcServerId,
      currentPath: currentPath,
      isMove: !isCopy,
    );
    if (choice == null || !context.mounted) return;
    final grouped = groupEntriesByParentDir(targets, fallbackDir: currentPath);
    final actionableEntries = <String, List<String>>{
      for (final g in grouped.entries)
        if (!(choice.serverId == srcServerId &&
            choice.dirPath == g.key &&
            !isCopy))
          g.key: g.value,
    };
    if (actionableEntries.isEmpty) {
      return;
    }
    final outcome = await transferGroupsWithConflictResolution(
      context,
      ref,
      srcServerId: srcServerId,
      entriesByDir: actionableEntries,
      dstServerId: choice.serverId,
      dstDir: choice.dirPath,
      isMove: !isCopy,
      openTransferDrawer: openTransferDrawer,
      paneId: paneId,
    );
    if (outcome.cancelled) {
      return;
    }
    if (outcome.hasError) {
      if (outcome.executedCount > 0) {
        onCompleted?.call();
        if (onTransferSucceeded != null) {
          await onTransferSucceeded(
            srcServerId: srcServerId,
            dstServerId: choice.serverId,
            dstServerName: choice.serverName,
            dstDir: choice.dirPath,
            isMove: !isCopy,
            outcome: outcome,
          );
        }
      }
      return;
    }
    final executedCount = outcome.executedCount;
    final skippedCount = outcome.skippedCount;
    final queuedTasks = outcome.queuedTasks;
    onCompleted?.call();
    if (executedCount == 0 && skippedCount > 0) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.conflictAllSkipped(skippedCount))),
        );
      }
      return;
    }
    if (onTransferSucceeded != null) {
      await onTransferSucceeded(
        srcServerId: srcServerId,
        dstServerId: choice.serverId,
        dstServerName: choice.serverName,
        dstDir: choice.dirPath,
        isMove: !isCopy,
        outcome: outcome,
      );
    }
    if (!suppressSuccessToast && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            queuedTasks > 0
                ? strings.queuedTransferS(queuedTasks, choice.serverName)
                : isCopy
                ? strings.copiedItemSTo(
                    executedCount,
                    choice.serverName,
                    choice.dirPath,
                  )
                : strings.movedItemSTo(
                    executedCount,
                    choice.serverName,
                    choice.dirPath,
                  ),
          ),
        ),
      );
    }
  }

  /// Opens the native multi-file picker and queues selected files for upload,
  /// checking for destination name conflicts first.
  static Future<void> promptUpload(
    BuildContext context,
    WidgetRef ref, {
    required String currentDir,
    String? serverIdOverride,
    bool allowManualPathFallback = false,
    bool openTransferDrawer = false,
  }) async {
    final serverId = serverIdOverride ?? ref.read(activeServerIdProvider);
    if (serverId == null || serverId == kLocalServerId) return;
    final strings = ref.read(appLocalizationsProvider);
    final outcome = await NativeFileBridge.pickOpenFilePaths(
      title: strings.selectFilesToUpload,
    );
    if (outcome.status == NativePickerStatus.insufficientStorage) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.uploadInsufficientSpace)),
        );
      }
      return;
    }
    if (outcome.status == NativePickerStatus.cancelled) return;
    var localPaths = outcome.paths;
    if (allowManualPathFallback &&
        outcome.status == NativePickerStatus.unavailable &&
        context.mounted) {
      final manual = await showOrbisTextDialog(
        context: context,
        strings: strings,
        title: strings.uploadFile,
        label: strings.localFilePath,
      );
      if (manual == null || manual.trim().isEmpty) return;
      localPaths = <String>[manual.trim()];
    }
    final cleanPaths = localPaths
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (cleanPaths.isEmpty || !context.mounted) return;

    final groupedNames = <String, List<String>>{};
    final localPathByKey = <(String, String), String>{};
    for (final raw in cleanPaths) {
      final split = splitLocalPathForUpload(raw);
      if (split == null) continue;
      final list = groupedNames.putIfAbsent(split.srcDir, () => <String>[]);
      if (!list.contains(split.name)) {
        list.add(split.name);
        localPathByKey[(split.srcDir, split.name)] = raw;
      }
    }
    if (groupedNames.isEmpty) return;

    final plan = await BatchConflictResolver.resolveBatchConflicts(
      context,
      ref,
      srcServerId: kLocalServerId,
      nonEmptyGroups: groupedNames.entries.toList(growable: false),
      dstServerId: serverId,
      dstDir: currentDir,
      caseInsensitiveDst: false,
      inspectSourceMetadataForIntraBatchDups: false,
    );
    if (plan.cancelled) return;

    var queuedCount = 0;
    for (final group in plan.groups) {
      for (final item in group.items) {
        final localPath = localPathByKey[(group.srcDir, item.srcName)];
        if (localPath == null) continue;
        final remotePath = currentDir == '/'
            ? '/${item.dstName}'
            : '$currentDir/${item.dstName}';
        await ref
            .read(transferListProvider.notifier)
            .enqueueUpload(
              serverId: serverId,
              localPath: localPath,
              remotePath: remotePath,
            );
        queuedCount += 1;
      }
    }

    if (queuedCount > 0 && openTransferDrawer) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    if (!context.mounted) return;
    if (queuedCount == 0 && plan.skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.conflictAllSkipped(plan.skippedCount))),
      );
      return;
    }
    if (queuedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.queuedFileSForUpload(queuedCount))),
      );
    }
  }

  /// Opens the native directory picker on Desktop and queues a local folder
  /// for recursive upload into [currentDir] via the shared Rust transfer engine.
  static Future<void> promptUploadFolder(
    BuildContext context,
    WidgetRef ref, {
    required String currentDir,
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? serverIdOverride,
    bool openTransferDrawer = false,
  }) async {
    final serverId = serverIdOverride ?? ref.read(paneServerIdProvider(paneId));
    if (serverId == null || serverId == kLocalServerId) return;
    final strings = ref.read(appLocalizationsProvider);
    final picked = await NativeFileBridge.pickDirectoryPath(
      title: strings.selectFolderToUpload,
    );
    if (picked == null || picked.trim().isEmpty || !context.mounted) return;
    final split = splitLocalPathForUpload(picked, allowTrailingSeparator: true);
    if (split == null) return;
    final srcDir = split.srcDir;
    final folderName = split.name;

    final outcome = await transferWithConflictResolution(
      context,
      ref,
      srcServerId: kLocalServerId,
      srcDir: srcDir,
      dstServerId: serverId,
      dstDir: currentDir,
      names: <String>[folderName],
      isMove: false,
      openTransferDrawer: openTransferDrawer,
      paneId: paneId,
    );
    if (!context.mounted || outcome.cancelled || outcome.hasError) return;
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(strings.conflictAllSkipped(outcome.skippedCount)),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.queuedFolderForUpload(folderName))),
    );
  }

  /// Launches [entry] externally using [SmartExternalOpener].
  static Future<void> openExternally(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry, {
    String? serverIdOverride,
    bool openTransferDrawerOnDownload = false,
  }) async {
    final serverId = serverIdOverride ?? ref.read(activeServerIdProvider);
    if (serverId == null || !context.mounted) return;
    await SmartExternalOpener.open(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: entry,
      openTransferDrawerOnDownload: openTransferDrawerOnDownload,
    );
  }

  /// Opens a folder (via [BrowserNotifier]) or dispatches a file to its
  /// preview route without duplicating `recordVisit` when [onOpenEntry] is
  /// supplied by the shell.
  static void openEntry(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry, {
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? serverIdOverride,
    void Function(FileEntry entry)? onOpenEntry,
    VoidCallback? beforeEnterDir,
    VoidCallback? onEnteredDir,
  }) {
    if (entry.isDir) {
      final onEntered = onEnteredDir ?? beforeEnterDir;
      unawaited(
        ref
            .read(directoryPaneProvider(paneId).notifier)
            .enterDirectory(entry)
            .then((ok) {
              if (ok && context.mounted) {
                onEntered?.call();
              }
            }),
      );
      return;
    }
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    if (onOpenEntry != null && serverIdOverride == null) {
      onOpenEntry(entry);
      return;
    }
    final serverId = serverIdOverride ?? ref.read(activeServerIdProvider);
    if (serverId != null) {
      ref
          .read(libraryProvider.notifier)
          .recordVisit(serverId: serverId, entry: entry);
    }
    final route = switch (entry.fileType) {
      FileType.video || FileType.audio => 'media',
      FileType.image => 'image',
      FileType.pdf => 'pdf',
      FileType.epub => 'epub',
      FileType.text => 'text',
      FileType.archive =>
        (entry.name.toLowerCase().endsWith('.zip') ||
                entry.name.toLowerCase().endsWith('.cbz'))
            ? 'archive'
            : 'info',
      _ => 'info',
    };
    final uri = Uri(
      path: '/preview/$route',
      queryParameters: <String, String>{
        'path': entry.path,
        'name': entry.name,
        'serverId': ?serverId,
        if (route == 'archive' || route == 'info')
          'size': entry.size.toString(),
        if (route == 'info') 'type': entry.fileType.name,
      },
    );
    unawaited(context.push(uri.toString()));
  }

  /// Prompts for an OpenList protected-directory password and submits it to
  /// `directoryPaneProvider(paneId).notifier.submitFolderPassword`.
  static Future<void> promptFolderPassword(
    BuildContext context,
    WidgetRef ref, {
    required String path,
    BrowserPaneId paneId = BrowserPaneId.primary,
  }) async {
    if (_passwordDialogOpen || !context.mounted) return;
    _passwordDialogOpen = true;
    String? password;
    try {
      final strings = ref.read(appLocalizationsProvider);
      password = await FolderPasswordDialog.show(
        context,
        path: path,
        strings: strings,
      );
    } finally {
      _passwordDialogOpen = false;
    }
    if (!context.mounted) return;
    final paneProvider = directoryPaneProvider(paneId);
    if (password == null || password.isEmpty) {
      if (ref.read(paneProvider).pendingTargetPath != null) {
        ref.read(paneProvider.notifier).dismissError();
      }
      return;
    }
    await ref.read(paneProvider.notifier).submitFolderPassword(password);
  }

  /// Prompts for an OpenList 6-digit 2FA verification code when a site answers
  /// `[TWO_FACTOR_REQUIRED]`, persists the resulting JWT into OS Keychain, and
  /// retries the interrupted target directory in [paneId].
  static Future<void> promptOpenList2fa(
    BuildContext context,
    WidgetRef ref, {
    required String serverId,
    required String siteName,
    BrowserPaneId paneId = BrowserPaneId.primary,
    bool dismissOnCancel = false,
  }) async {
    if (_twoFactorDialogOpen || !context.mounted) return;
    _twoFactorDialogOpen = true;
    var verified = false;
    try {
      verified = await OpenList2faDialog.show(
        context,
        serverId: serverId,
        siteName: siteName,
      );
    } finally {
      _twoFactorDialogOpen = false;
    }
    if (!context.mounted) return;
    if (verified) {
      for (final id in BrowserPaneId.values) {
        final shouldRetry =
            id == paneId ||
            (ref.read(paneServerIdProvider(id)) == serverId &&
                ref.read(directoryPaneProvider(id)).requires2fa);
        if (shouldRetry) {
          await ref
              .read(directoryPaneProvider(id).notifier)
              .retryLastFailedTarget();
        }
      }
    } else if (dismissOnCancel) {
      for (final id in BrowserPaneId.values) {
        final isAffected =
            id == paneId ||
            (ref.read(paneServerIdProvider(id)) == serverId &&
                ref.read(directoryPaneProvider(id)).requires2fa);
        if (isAffected &&
            ref.read(directoryPaneProvider(id)).pendingTargetPath != null) {
          ref.read(directoryPaneProvider(id).notifier).dismissError();
        }
      }
    }
  }
}
