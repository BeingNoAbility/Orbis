import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/smart_external_opener.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/browser/widgets/openlist_2fa_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_conflict_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/src/rust/models.dart';

/// Result of a conflict-checked copy / move / paste / upload operation.
class TransferConflictOutcome {
  /// Creates an outcome.
  const TransferConflictOutcome({
    required this.cancelled,
    required this.executedCount,
    required this.skippedCount,
    required this.queuedTasks,
    required this.hasError,
  });

  /// True when the user aborted from the conflict dialog.
  final bool cancelled;

  /// Number of items actually transferred or queued.
  final int executedCount;

  /// Number of colliding items skipped by user choice.
  final int skippedCount;

  /// Number of background transfer tasks queued (`0` for instant same-site ops).
  final int queuedTasks;

  /// True if the underlying Rust core call reported an error.
  final bool hasError;
}

/// Shared browser file-action controller unifying Desktop, Mobile, and TV
/// folder/file operations, OpenList password-protected directory unlocking,
/// and entry preview dispatch (eliminating duplicated shell boilerplate and
/// preventing double `recordVisit` calls).
abstract final class BrowserEntryActions {
  static bool _passwordDialogOpen = false;
  static bool _twoFactorDialogOpen = false;

  /// Prompts for a new folder name and creates it in the active directory.
  static Future<void> promptNewFolder(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.l10n.folderName,
    );
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).createFolder(name);
  }

  /// Prompts to rename [entry] in the active directory.
  static Future<void> promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final strings = ref.read(appStringsProvider);
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.l10n.newName,
      initial: entry.name,
    );
    if (nextName == null || nextName.isEmpty || nextName == entry.name) return;
    await ref.read(browserProvider.notifier).rename(entry, nextName);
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
  }) async {
    if (names.isEmpty) {
      return const TransferConflictOutcome(
        cancelled: false,
        executedCount: 0,
        skippedCount: 0,
        queuedTasks: 0,
        hasError: false,
      );
    }
    final repo = ref.read(coreRepositoryProvider);
    final strings = ref.read(appStringsProvider);

    List<TransferConflictInfo> conflicts = const <TransferConflictInfo>[];
    try {
      conflicts = await repo.probeTransferConflicts(
        srcServerId: srcServerId,
        srcDir: srcDir,
        dstServerId: dstServerId,
        dstDir: dstDir,
        names: names,
      );
    } catch (_) {
      // Fall back cleanly if a restricted remote denies preflight stat/listing.
      conflicts = const <TransferConflictInfo>[];
    }

    final conflictByName = <String, TransferConflictInfo>{
      for (final c in conflicts) c.name: c,
    };
    final resolvedItems = <ResolvedTransferItem>[];
    var skippedCount = 0;
    var conflictIndex = 0;
    ConflictAction? applyAllAction;

    for (final name in names) {
      final conflict = conflictByName[name];
      if (conflict == null) {
        resolvedItems.add(
          ResolvedTransferItem(srcName: name, dstName: name, overwrite: false),
        );
        continue;
      }

      conflictIndex += 1;
      ConflictAction chosen;
      if (applyAllAction != null) {
        chosen = applyAllAction;
      } else {
        if (!context.mounted) {
          return const TransferConflictOutcome(
            cancelled: true,
            executedCount: 0,
            skippedCount: 0,
            queuedTasks: 0,
            hasError: false,
          );
        }
        final decision = await showOrbisConflictDialog(
          context: context,
          strings: strings,
          conflict: conflict,
          currentIndex: conflictIndex,
          totalConflicts: conflicts.length,
        );
        if (decision == null) {
          return const TransferConflictOutcome(
            cancelled: true,
            executedCount: 0,
            skippedCount: 0,
            queuedTasks: 0,
            hasError: false,
          );
        }
        chosen = decision.action;
        if (decision.applyToAll) {
          applyAllAction = chosen;
        }
      }

      // Guard against self-overwrite even if "apply to all" carried overwrite.
      if (chosen == ConflictAction.overwrite && conflict.isSameLocation) {
        chosen = ConflictAction.skip;
      }

      switch (chosen) {
        case ConflictAction.skip:
          skippedCount += 1;
        case ConflictAction.overwrite:
          resolvedItems.add(
            ResolvedTransferItem(srcName: name, dstName: name, overwrite: true),
          );
        case ConflictAction.keepBoth:
          resolvedItems.add(
            ResolvedTransferItem(
              srcName: name,
              dstName: conflict.suggestedRename,
              overwrite: false,
            ),
          );
      }
    }

    if (resolvedItems.isEmpty) {
      return TransferConflictOutcome(
        cancelled: false,
        executedCount: 0,
        skippedCount: skippedCount,
        queuedTasks: 0,
        hasError: false,
      );
    }

    final queued = await ref
        .read(browserProvider.notifier)
        .transferResolvedItemsTo(
          srcServerId: srcServerId,
          srcDir: srcDir,
          dstServerId: dstServerId,
          dstDir: dstDir,
          items: resolvedItems,
          isMove: isMove,
        );
    if (openTransferDrawer && queued > 0) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    return TransferConflictOutcome(
      cancelled: false,
      executedCount: resolvedItems.length,
      skippedCount: skippedCount,
      queuedTasks: queued < 0 ? 0 : queued,
      hasError: queued < 0,
    );
  }

  /// Pastes items from [remoteClipboardProvider] into `[dstServerId]/[dstDir]`
  /// with interactive conflict resolution across Desktop, Split Pane & Mobile.
  static Future<bool> pasteClipboardWithConflictResolution(
    BuildContext context,
    WidgetRef ref, {
    String? dstServerIdOverride,
    String? dstDirOverride,
    bool openTransferDrawer = true,
  }) async {
    final clip = ref.read(remoteClipboardProvider);
    final dstServerId = dstServerIdOverride ?? ref.read(activeServerIdProvider);
    final dstDir = dstDirOverride ?? ref.read(browserProvider).path;
    if (clip == null || dstServerId == null) return false;

    if (clip.serverId == dstServerId && clip.isCut && clip.srcDir == dstDir) {
      ref.read(remoteClipboardProvider.notifier).clear();
      return true;
    }

    final crossSite = clip.serverId != dstServerId;
    final outcome = await transferWithConflictResolution(
      context,
      ref,
      srcServerId: clip.serverId,
      srcDir: clip.srcDir,
      dstServerId: dstServerId,
      dstDir: dstDir,
      names: clip.names,
      isMove: clip.isCut,
      openTransferDrawer: openTransferDrawer,
    );
    if (outcome.cancelled || outcome.hasError) return false;

    final strings = ref.read(appStringsProvider);
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.l10n.conflictAllSkipped(outcome.skippedCount),
            ),
          ),
        );
      }
      return true;
    }

    if (clip.isCut) {
      ref.read(remoteClipboardProvider.notifier).clear();
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            crossSite || outcome.queuedTasks > 0
                ? strings.l10n.queuedItemSForTransfer(outcome.executedCount)
                : clip.isCut
                ? strings.l10n.movedItemSHere(outcome.executedCount)
                : strings.l10n.copiedItemSHere(outcome.executedCount),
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
    String? srcServerIdOverride,
    String? srcDirOverride,
    bool openTransferDrawer = false,
    VoidCallback? onCompleted,
  }) async {
    final srcServerId = srcServerIdOverride ?? ref.read(activeServerIdProvider);
    if (srcServerId == null || targets.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    final currentPath = srcDirOverride ?? ref.read(browserProvider).path;
    final choice = await showOrbisDestinationPickerDialog(
      context: context,
      ref: ref,
      currentServerId: srcServerId,
      currentPath: currentPath,
      isMove: !isCopy,
    );
    if (choice == null || !context.mounted) return;
    if (choice.serverId == srcServerId &&
        choice.dirPath == currentPath &&
        !isCopy) {
      return;
    }
    final names = targets.map((e) => e.name).toList(growable: false);
    final outcome = await transferWithConflictResolution(
      context,
      ref,
      srcServerId: srcServerId,
      srcDir: currentPath,
      dstServerId: choice.serverId,
      dstDir: choice.dirPath,
      names: names,
      isMove: !isCopy,
      openTransferDrawer: openTransferDrawer,
    );
    if (outcome.cancelled) return;
    onCompleted?.call();
    if (!context.mounted || outcome.hasError) return;
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(strings.l10n.conflictAllSkipped(outcome.skippedCount)),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          outcome.queuedTasks > 0
              ? (strings.l10n.queuedTransferS(
                  outcome.queuedTasks,
                  choice.serverName,
                ))
              : isCopy
              ? (strings.l10n.copiedItemSTo(
                  outcome.executedCount,
                  choice.serverName,
                  choice.dirPath,
                ))
              : (strings.l10n.movedItemSTo(
                  outcome.executedCount,
                  choice.serverName,
                  choice.dirPath,
                )),
        ),
      ),
    );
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
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final outcome = await NativeFileBridge.pickOpenFilePaths(
      title: strings.l10n.selectFilesToUpload,
    );
    if (outcome.status == NativePickerStatus.insufficientStorage) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.l10n.uploadInsufficientSpace)),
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
        label: strings.l10n.localFilePath,
      );
      if (manual == null || manual.trim().isEmpty) return;
      localPaths = <String>[manual.trim()];
    }
    final cleanPaths = localPaths
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (cleanPaths.isEmpty || !context.mounted) return;

    // Group selected files by local parent directory so `probeTransferConflicts`
    // can compare real source sizes/timestamps against destination entries.
    final grouped = <String, List<({String localPath, String name})>>{};
    for (final raw in cleanPaths) {
      final normalized = raw.replaceAll('\\', '/');
      final slash = normalized.lastIndexOf('/');
      final srcDir = slash <= 0 ? '/' : normalized.substring(0, slash);
      final name = slash >= 0 ? normalized.substring(slash + 1) : normalized;
      if (name.isEmpty) continue;
      grouped
          .putIfAbsent(srcDir, () => <({String localPath, String name})>[])
          .add((localPath: raw, name: name));
    }
    final allNames = <String>[
      for (final g in grouped.values)
        for (final f in g) f.name,
    ];
    final repo = ref.read(coreRepositoryProvider);
    final conflictByName = <String, TransferConflictInfo>{};
    for (final entry in grouped.entries) {
      try {
        final hits = await repo.probeTransferConflicts(
          srcServerId: kLocalServerId,
          srcDir: entry.key,
          dstServerId: serverId,
          dstDir: currentDir,
          names: entry.value.map((e) => e.name).toList(growable: false),
        );
        for (final hit in hits) {
          conflictByName[hit.name] = hit;
        }
      } catch (_) {
        // Non-fatal preflight probe failure: proceed with upload.
      }
    }

    var conflictIdx = 0;
    final totalConflicts = conflictByName.length;
    ConflictAction? applyAllAction;
    var queuedCount = 0;
    var skippedCount = 0;

    for (final entry in grouped.entries) {
      for (final file in entry.value) {
        final conflict = conflictByName[file.name];
        var targetName = file.name;
        if (conflict != null) {
          conflictIdx += 1;
          ConflictAction chosen;
          if (applyAllAction != null) {
            chosen = applyAllAction;
          } else {
            if (!context.mounted) return;
            final decision = await showOrbisConflictDialog(
              context: context,
              strings: strings,
              conflict: conflict,
              currentIndex: conflictIdx,
              totalConflicts: totalConflicts,
            );
            if (decision == null) return;
            chosen = decision.action;
            if (decision.applyToAll) {
              applyAllAction = chosen;
            }
          }
          if (chosen == ConflictAction.skip) {
            skippedCount += 1;
            continue;
          }
          if (chosen == ConflictAction.keepBoth) {
            targetName = conflict.suggestedRename;
          }
        }
        final remotePath = currentDir == '/'
            ? '/$targetName'
            : '$currentDir/$targetName';
        await ref
            .read(transferListProvider.notifier)
            .enqueueUpload(
              serverId: serverId,
              localPath: file.localPath,
              remotePath: remotePath,
            );
        queuedCount += 1;
      }
    }

    if (queuedCount > 0 && openTransferDrawer) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    if (!context.mounted) return;
    if (queuedCount == 0 && skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.conflictAllSkipped(skippedCount))),
      );
      return;
    }
    if (allNames.isNotEmpty && queuedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.queuedFileSForUpload(queuedCount))),
      );
    }
  }

  /// Opens the native directory picker on Desktop and queues a local folder
  /// for recursive upload into [currentDir] via the shared Rust transfer engine.
  static Future<void> promptUploadFolder(
    BuildContext context,
    WidgetRef ref, {
    required String currentDir,
    String? serverIdOverride,
    bool openTransferDrawer = false,
  }) async {
    final serverId = serverIdOverride ?? ref.read(activeServerIdProvider);
    if (serverId == null || serverId == kLocalServerId) return;
    final strings = ref.read(appStringsProvider);
    final picked = await NativeFileBridge.pickDirectoryPath(
      title: strings.l10n.selectFolderToUpload,
    );
    if (picked == null || picked.trim().isEmpty || !context.mounted) return;
    final normalized = picked.trim().replaceAll('\\', '/');
    final stripped = normalized.endsWith('/') && normalized.length > 1
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
    final slash = stripped.lastIndexOf('/');
    final srcDir = slash <= 0 ? '/' : stripped.substring(0, slash);
    final folderName = slash >= 0 ? stripped.substring(slash + 1) : stripped;
    if (folderName.isEmpty) return;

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
    );
    if (!context.mounted || outcome.cancelled || outcome.hasError) return;
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(strings.l10n.conflictAllSkipped(outcome.skippedCount)),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.l10n.queuedFolderForUpload(folderName))),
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
  /// supplied by [AdaptiveBrowserPage].
  static void openEntry(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry, {
    String? serverIdOverride,
    void Function(FileEntry entry)? onOpenEntry,
    VoidCallback? beforeEnterDir,
  }) {
    if (entry.isDir) {
      beforeEnterDir?.call();
      unawaited(ref.read(browserProvider.notifier).enterDirectory(entry));
      return;
    }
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
  /// [BrowserNotifier.submitFolderPassword]. Deduplicated so rapid state
  /// emissions never stack multiple dialogs.
  static Future<void> promptFolderPassword(
    BuildContext context,
    WidgetRef ref, {
    required String path,
  }) async {
    if (_passwordDialogOpen || !context.mounted) return;
    _passwordDialogOpen = true;
    try {
      final strings = ref.read(appStringsProvider);
      final password = await FolderPasswordDialog.show(
        context,
        path: path,
        strings: strings,
      );
      if (password == null || password.isEmpty || !context.mounted) return;
      await ref.read(browserProvider.notifier).submitFolderPassword(password);
    } finally {
      _passwordDialogOpen = false;
    }
  }

  /// Prompts for an OpenList 6-digit 2FA verification code when a site answers
  /// `[TWO_FACTOR_REQUIRED]`, persists the resulting JWT into OS Keychain, and
  /// reloads the interrupted directory listing. Deduplicated against rapid events.
  static Future<void> promptOpenList2fa(
    BuildContext context,
    WidgetRef ref, {
    required String serverId,
    required String siteName,
  }) async {
    if (_twoFactorDialogOpen || !context.mounted) return;
    _twoFactorDialogOpen = true;
    try {
      final verified = await OpenList2faDialog.show(
        context,
        serverId: serverId,
        siteName: siteName,
      );
      if (verified && context.mounted) {
        await ref.read(browserProvider.notifier).refresh();
      }
    } finally {
      _twoFactorDialogOpen = false;
    }
  }
}

/// Unified browser error, password-unlock & 2FA banner shared across Desktop & Mobile.
class BrowserErrorBanner extends ConsumerWidget {
  /// Creates the banner.
  const BrowserErrorBanner({
    required this.rawError,
    required this.requiresPassword,
    required this.currentPath,
    this.requires2fa = false,
    this.rounded = false,
    super.key,
  });

  /// Raw error string from [BrowserState.errorMessage].
  final String rawError;

  /// True when the directory answered `[PASSWORD_REQUIRED]`.
  final bool requiresPassword;

  /// True when the OpenList site answered `[TWO_FACTOR_REQUIRED]`.
  final bool requires2fa;

  /// Current directory virtual path (for password unlock prompt).
  final String currentPath;

  /// Adds rounded margins (Mobile style) when true; full-bleed bar on Desktop.
  final bool rounded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final activeServer = ref.watch(activeServerProvider);
    final scheme = Theme.of(context).colorScheme;
    final needs2fa = requires2fa || rawError.contains('[TWO_FACTOR_REQUIRED]');
    final message = formatCoreError(
      rawError,
      strings,
      serverType: activeServer?.serverType,
    );
    return Container(
      margin: rounded ? const EdgeInsets.fromLTRB(12, 6, 12, 4) : null,
      padding: EdgeInsets.symmetric(horizontal: rounded ? 12 : 14, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: rounded ? BorderRadius.circular(AppTheme.radiusMd) : null,
      ),
      child: Row(
        children: [
          Icon(
            needs2fa
                ? Icons.verified_user_outlined
                : requiresPassword
                ? Icons.lock_outline_rounded
                : Icons.error_outline_rounded,
            size: 18,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (needs2fa && activeServer != null)
            TextButton(
              onPressed: () => unawaited(
                BrowserEntryActions.promptOpenList2fa(
                  context,
                  ref,
                  serverId: activeServer.id,
                  siteName: activeServer.name,
                ),
              ),
              child: Text(
                strings.l10n.twoFactorVerify,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            )
          else if (requiresPassword)
            TextButton(
              onPressed: () => unawaited(
                BrowserEntryActions.promptFolderPassword(
                  context,
                  ref,
                  path: currentPath,
                ),
              ),
              child: Text(
                strings.l10n.unlock2,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            )
          else
            TextButton(
              onPressed: () =>
                  unawaited(ref.read(browserProvider.notifier).refresh()),
              child: Text(
                strings.refresh,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          IconButton(
            tooltip: strings.cancel,
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(browserProvider.notifier).dismissError(),
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: scheme.onErrorContainer,
            ),
          ),
        ],
      ),
    );
  }
}
