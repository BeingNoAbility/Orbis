import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/smart_external_opener.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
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
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Result of a conflict-checked copy / move / paste / upload operation.
class TransferConflictOutcome {
  /// Creates an outcome.
  const TransferConflictOutcome({
    required this.cancelled,
    required this.executedCount,
    required this.skippedCount,
    required this.queuedTasks,
    required this.hasError,
    this.executedGroups =
        const <({String srcDir, List<ResolvedTransferItem> items})>[],
    this.preflightProbeFailed = false,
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

  /// Successfully executed `(srcDir, resolvedItems)` groups (never contains a
  /// failed group where `queued < 0`).
  final List<({String srcDir, List<ResolvedTransferItem> items})>
  executedGroups;

  /// True when any preflight `probeTransferConflicts` call threw an exception
  /// (used to keep potentially overwriting transfers out of the Undo stack).
  final bool preflightProbeFailed;
}

/// Resolved target directory for a direct-to-default download, indicating
/// whether a read-only or disconnected custom folder fell back to the OS default.
class ResolvedDownloadDirectory {
  /// Creates a resolved download directory result.
  const ResolvedDownloadDirectory({
    required this.dirPath,
    required this.usedFallback,
    this.configuredDir = '',
  });

  /// Effective writable host directory path.
  final String dirPath;

  /// True when [configuredDir] failed writability checks and fell back to [dirPath].
  final bool usedFallback;

  /// User-configured directory that failed validation (empty when not applicable).
  final String configuredDir;
}

class _BatchConflictResolutionPlan {
  const _BatchConflictResolutionPlan({
    required this.cancelled,
    required this.skippedCount,
    required this.groups,
    this.preflightProbeFailed = false,
  });

  final bool cancelled;
  final int skippedCount;
  final List<({String srcDir, List<ResolvedTransferItem> items})> groups;
  final bool preflightProbeFailed;
}

/// Shared browser file-action controller unifying Desktop, Mobile, and TV
/// folder/file operations, OpenList password-protected directory unlocking,
/// and entry preview dispatch (eliminating duplicated shell boilerplate and
/// preventing double `recordVisit` calls).
abstract final class BrowserEntryActions {
  static bool _passwordDialogOpen = false;
  static bool _twoFactorDialogOpen = false;

  /// Optional test hook overriding real filesystem writability probing in
  /// [verifyDirectoryWritable] so unit tests can deterministically exercise
  /// read-only / unplugged-drive fallback without touching host storage.
  @visibleForTesting
  static Future<bool> Function(String dirPath)? directoryWriteProbeOverride;

  /// True when [name] is a single non-empty path segment (no `/`, `\`, `.`, or `..`).
  static bool isSingleSegmentFolderName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') return false;
    return !trimmed.contains('/') && !trimmed.contains('\\');
  }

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
    bool checkExistenceBeforeCreate = false,
  }) async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.l10n.folderName,
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || !context.mounted) return null;
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return null;
    final parentDir = normalizeBoundaryPath(ref.read(browserProvider).path);
    final browserNotifier = ref.read(browserProvider.notifier);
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
      } catch (_) {
        // Fail closed so a probing failure never lets Ctrl+Z delete a pre-existing dir.
        existedBefore = true;
      }
    }
    final ok = await browserNotifier.createFolder(trimmed);
    if (!ok) return null;
    return (
      serverId: serverId,
      parentDir: parentDir,
      folderName: trimmed,
      existedBefore: existedBefore,
    );
  }

  /// Prompts to rename [entry] in the active directory.
  ///
  /// Returns `(serverId, parentDir, oldName, newName)` on success (`null` on cancel/error).
  static Future<
    ({String serverId, String parentDir, String oldName, String newName})?
  >
  promptRename(BuildContext context, WidgetRef ref, FileEntry entry) async {
    final strings = ref.read(appStringsProvider);
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.l10n.newName,
      initial: entry.name,
    );
    final trimmed = nextName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == entry.name || !context.mounted) {
      return null;
    }
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return null;
    final fallbackDir = ref.read(browserProvider).path;
    final rawParent = entry.path.isNotEmpty
        ? p.posix.dirname(entry.path)
        : fallbackDir;
    final parentDir = (rawParent.isEmpty || rawParent == '.')
        ? '/'
        : normalizeBoundaryPath(rawParent);
    final ok = await ref.read(browserProvider.notifier).rename(entry, trimmed);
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
    );
  }

  /// Shared 4-phase interactive conflict resolution pipeline used by both
  /// multi-group transfers ([transferGroupsWithConflictResolution]) and
  /// multi-file uploads ([promptUpload]).
  static Future<_BatchConflictResolutionPlan> _resolveBatchConflicts(
    BuildContext context,
    WidgetRef ref, {
    required String srcServerId,
    required List<MapEntry<String, List<String>>> nonEmptyGroups,
    required String dstServerId,
    required String dstDir,
    required bool caseInsensitiveDst,
    bool inspectSourceMetadataForIntraBatchDups = true,
  }) async {
    final repo = ref.read(coreRepositoryProvider);
    final strings = ref.read(appStringsProvider);
    String dstKey(String name) =>
        caseInsensitiveDst ? name.toLowerCase() : name;

    // Phase 1: Probe conflicts across ALL parent directory groups upfront.
    final conflictByKey = <(String, String), TransferConflictInfo>{};
    var preflightProbeFailed = false;
    for (final group in nonEmptyGroups) {
      try {
        final hits = await repo.probeTransferConflicts(
          srcServerId: srcServerId,
          srcDir: group.key,
          dstServerId: dstServerId,
          dstDir: dstDir,
          names: group.value,
        );
        for (final c in hits) {
          conflictByKey[(group.key, c.name)] = c;
        }
      } catch (_) {
        // Fall back cleanly if a restricted remote denies preflight stat/listing.
        preflightProbeFailed = true;
      }
    }

    final seenBatchKeys = <String>{};
    var hasDuplicateNamesAcrossBatch = false;
    for (final group in nonEmptyGroups) {
      for (final name in group.value) {
        if (!seenBatchKeys.add(dstKey(name))) {
          hasDuplicateNamesAcrossBatch = true;
        }
      }
    }

    // Load existing destination names when cross-group collisions or multi-group
    // Keep Both renames could collide with other existing files in `dstDir`.
    final existingDstNames = <String>{};
    var dstListingComplete = false;
    if (hasDuplicateNamesAcrossBatch ||
        (nonEmptyGroups.length > 1 && conflictByKey.isNotEmpty)) {
      try {
        final page = await repo.listDirectory(
          serverId: dstServerId,
          path: dstDir,
          page: 1,
          perPage: 500,
          refresh: true,
        );
        dstListingComplete = !page.hasMore;
        for (final entry in page.entries) {
          existingDstNames.add(dstKey(entry.name));
        }
      } catch (_) {
        // Fall back cleanly to on-demand probe verification when bumping names.
      }
    }

    // Detect intra-batch duplicate filenames across groups (when `dstDir` does
    // not yet contain that filename) AND reserve all non-conflicting batch
    // target names upfront so Keep Both renames never collide with a later group.
    final occupiedDstNames = <String>{...existingDstNames};
    final firstClaimByDstKey = <String, ({String srcDir, String name})>{};
    final intraBatchDups =
        <
          ({String srcDir, String name, String firstSrcDir, String firstName})
        >[];
    for (final group in nonEmptyGroups) {
      for (final name in group.value) {
        final key = dstKey(name);
        if (conflictByKey.containsKey((group.key, name))) {
          occupiedDstNames.add(key);
          continue;
        }
        final firstClaim = firstClaimByDstKey[key];
        if (firstClaim != null) {
          intraBatchDups.add((
            srcDir: group.key,
            name: name,
            firstSrcDir: firstClaim.srcDir,
            firstName: firstClaim.name,
          ));
        } else {
          firstClaimByDstKey[key] = (srcDir: group.key, name: name);
          occupiedDstNames.add(key);
        }
      }
    }

    final synthesizedConflictKeys = <(String, String)>{};
    if (intraBatchDups.isNotEmpty) {
      final srcEntriesByDir = <String, Map<String, FileEntry>>{};
      if (inspectSourceMetadataForIntraBatchDups) {
        final dirsToInspect = <String>{
          for (final dup in intraBatchDups) ...<String>[
            dup.srcDir,
            dup.firstSrcDir,
          ],
        };
        for (final dir in dirsToInspect) {
          try {
            final page = await repo.listDirectory(
              serverId: srcServerId,
              path: dir,
              page: 1,
              perPage: 500,
              refresh: false,
            );
            srcEntriesByDir[dir] = <String, FileEntry>{
              for (final e in page.entries) e.name: e,
            };
          } catch (_) {
            srcEntriesByDir[dir] = const <String, FileEntry>{};
          }
        }
      }
      for (final dup in intraBatchDups) {
        final srcEntry = srcEntriesByDir[dup.srcDir]?[dup.name];
        final prevEntry = srcEntriesByDir[dup.firstSrcDir]?[dup.firstName];
        final srcIsDir = srcEntry?.isDir ?? false;
        final suggested = _suggestUniqueName(
          dup.name,
          isDir: srcIsDir,
          occupied: occupiedDstNames,
          caseInsensitive: caseInsensitiveDst,
        );
        conflictByKey[(dup.srcDir, dup.name)] = TransferConflictInfo(
          name: dup.name,
          isSameLocation: false,
          srcIsDir: srcIsDir,
          srcSize: srcEntry?.size ?? 0,
          srcModifiedAt: srcEntry?.modifiedAt ?? 0,
          dstIsDir: prevEntry?.isDir ?? false,
          dstSize: prevEntry?.size ?? 0,
          dstModifiedAt: prevEntry?.modifiedAt ?? 0,
          suggestedRename: suggested,
        );
        synthesizedConflictKeys.add((dup.srcDir, dup.name));
      }
    }

    var totalConflicts = 0;
    for (final group in nonEmptyGroups) {
      for (final name in group.value) {
        if (conflictByKey.containsKey((group.key, name))) {
          totalConflicts += 1;
        }
      }
    }

    // Phase 2: Resolve ALL conflicts interactively before executing any group.
    final plannedByGroup =
        <({String srcDir, List<ResolvedTransferItem> items})>[];
    var skippedCount = 0;
    var conflictIndex = 0;
    ConflictAction? applyAllAction;

    for (final group in nonEmptyGroups) {
      final resolvedItems = <ResolvedTransferItem>[];
      for (final name in group.value) {
        final conflict = conflictByKey[(group.key, name)];
        if (conflict == null) {
          resolvedItems.add(
            ResolvedTransferItem(
              srcName: name,
              dstName: name,
              overwrite: false,
            ),
          );
          occupiedDstNames.add(dstKey(name));
          continue;
        }

        conflictIndex += 1;
        ConflictAction chosen;
        if (applyAllAction != null) {
          chosen = applyAllAction;
        } else {
          if (!context.mounted) {
            return const _BatchConflictResolutionPlan(
              cancelled: true,
              skippedCount: 0,
              groups: <({String srcDir, List<ResolvedTransferItem> items})>[],
            );
          }
          final decision = await showOrbisConflictDialog(
            context: context,
            strings: strings,
            conflict: conflict,
            currentIndex: conflictIndex,
            totalConflicts: totalConflicts,
          );
          if (decision == null) {
            return const _BatchConflictResolutionPlan(
              cancelled: true,
              skippedCount: 0,
              groups: <({String srcDir, List<ResolvedTransferItem> items})>[],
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
              ResolvedTransferItem(
                srcName: name,
                dstName: name,
                overwrite: true,
              ),
            );
            occupiedDstNames.add(dstKey(name));
          case ConflictAction.keepBoth:
            final dstName = await _resolveAvailableDstName(
              repo: repo,
              srcServerId: srcServerId,
              srcDir: group.key,
              dstServerId: dstServerId,
              dstDir: dstDir,
              suggested: conflict.suggestedRename,
              isDir: conflict.srcIsDir,
              occupied: occupiedDstNames,
              dstListingComplete: dstListingComplete,
              verifyInitialIfIncomplete: synthesizedConflictKeys.contains((
                group.key,
                name,
              )),
              caseInsensitive: caseInsensitiveDst,
              onProbeFailed: () => preflightProbeFailed = true,
            );
            occupiedDstNames.add(dstKey(dstName));
            resolvedItems.add(
              ResolvedTransferItem(
                srcName: name,
                dstName: dstName,
                overwrite: false,
              ),
            );
        }
      }
      if (resolvedItems.isNotEmpty) {
        plannedByGroup.add((srcDir: group.key, items: resolvedItems));
      }
    }

    return _BatchConflictResolutionPlan(
      cancelled: false,
      skippedCount: skippedCount,
      groups: plannedByGroup,
      preflightProbeFailed: preflightProbeFailed,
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

    final browserNotifier = ref.read(browserProvider.notifier);
    final transferDrawerNotifier = ref.read(transferDrawerProvider.notifier);

    final plan = await _resolveBatchConflicts(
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

    // Phase 3: Execute every planned group now that all conflicts are resolved.
    var executedCount = 0;
    var queuedTasks = 0;
    final executedGroups =
        <({String srcDir, List<ResolvedTransferItem> items})>[];
    for (final groupPlan in plan.groups) {
      final queued = await browserNotifier.transferResolvedItemsTo(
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
          executedGroups: List.unmodifiable(executedGroups),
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
      executedGroups: List.unmodifiable(executedGroups),
      preflightProbeFailed: plan.preflightProbeFailed,
    );
  }

  static final RegExp _trailingIndexPattern = RegExp(r'^(.*)\s\((\d+)\)$');

  static const List<String> _multiPartExts = <String>[
    '.tar.gz',
    '.tar.xz',
    '.tar.bz2',
    '.tar.zst',
    '.tar.lz4',
    '.tar.br',
  ];

  static ({String stem, String ext}) _splitName(
    String name, {
    required bool isDir,
  }) {
    if (isDir) return (stem: name, ext: '');
    final lower = name.toLowerCase();
    for (final mext in _multiPartExts) {
      if (lower.endsWith(mext) && name.length > mext.length) {
        final splitAt = name.length - mext.length;
        return (stem: name.substring(0, splitAt), ext: name.substring(splitAt));
      }
    }
    final dot = name.lastIndexOf('.');
    if (dot > 0) {
      return (stem: name.substring(0, dot), ext: name.substring(dot));
    }
    return (stem: name, ext: '');
  }

  static String _suggestUniqueName(
    String name, {
    required bool isDir,
    required Set<String> occupied,
    bool caseInsensitive = false,
  }) {
    String keyOf(String s) => caseInsensitive ? s.toLowerCase() : s;
    final parts = _splitName(name, isDir: isDir);
    var n = 1;
    while (true) {
      final candidate = '${parts.stem} ($n)${parts.ext}';
      if (!occupied.contains(keyOf(candidate))) return candidate;
      n += 1;
    }
  }

  static String _deduplicateSuggestedRename(
    String suggested, {
    required bool isDir,
    required Set<String> occupied,
    bool caseInsensitive = false,
  }) {
    String keyOf(String s) => caseInsensitive ? s.toLowerCase() : s;
    if (!occupied.contains(keyOf(suggested))) return suggested;
    final parts = _splitName(suggested, isDir: isDir);
    final match = _trailingIndexPattern.firstMatch(parts.stem);
    final base = match != null ? match.group(1)! : parts.stem;
    var n = match != null ? (int.tryParse(match.group(2)!) ?? 1) + 1 : 1;
    while (true) {
      final candidate = '$base ($n)${parts.ext}';
      if (!occupied.contains(keyOf(candidate))) return candidate;
      n += 1;
    }
  }

  static Future<String> _resolveAvailableDstName({
    required CoreRepository repo,
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required String suggested,
    required bool isDir,
    required Set<String> occupied,
    required bool dstListingComplete,
    bool verifyInitialIfIncomplete = false,
    bool caseInsensitive = false,
    VoidCallback? onProbeFailed,
  }) async {
    String keyOf(String s) => caseInsensitive ? s.toLowerCase() : s;
    var candidate = _deduplicateSuggestedRename(
      suggested,
      isDir: isDir,
      occupied: occupied,
      caseInsensitive: caseInsensitive,
    );
    final needsRemoteCheck =
        !dstListingComplete &&
        (verifyInitialIfIncomplete || candidate != suggested);
    if (!needsRemoteCheck) {
      return candidate;
    }
    for (var attempt = 0; attempt < 16; attempt += 1) {
      try {
        final hits = await repo.probeTransferConflicts(
          srcServerId: srcServerId,
          srcDir: srcDir,
          dstServerId: dstServerId,
          dstDir: dstDir,
          names: <String>[candidate],
        );
        if (hits.isEmpty) {
          return candidate;
        }
        occupied.add(keyOf(candidate));
        candidate = _deduplicateSuggestedRename(
          hits.first.suggestedRename,
          isDir: isDir,
          occupied: occupied,
          caseInsensitive: caseInsensitive,
        );
      } catch (_) {
        onProbeFailed?.call();
        return candidate;
      }
    }
    return candidate;
  }

  /// Canonical virtual prefix used by Rust `LocalStorage` to represent
  /// Windows UNC shares (`\\server\share\...`) without losing the leading
  /// double-backslash during POSIX virtual-path normalization.
  static const String kUncVirtualPrefix = '/__unc__/';

  static bool _isWindowsDriveSegment(String seg) {
    if (seg.length != 2 || seg.codeUnitAt(1) != 0x3A) return false;
    final c = seg.codeUnitAt(0);
    return (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
  }

  /// Converts a host OS local path (POSIX, Windows drive `C:\...`, extended
  /// `\\?\C:\...`, or Windows UNC `\\server\share\...` / `\\?\UNC\...`) into
  /// Orbis's canonical local virtual path expected by Rust `LocalStorage`,
  /// collapsing `.` and `..` segments while clamping traversal at the POSIX
  /// root, Windows drive root, or UNC `\\server\share` ceiling.
  static String localOsPathToVirtual(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return '/';

    var isUnc = false;
    var remainder = trimmed;

    final upper = trimmed.toUpperCase();
    if (upper.startsWith(r'\\?\UNC\')) {
      isUnc = true;
      remainder = trimmed.substring(r'\\?\UNC\'.length);
    } else if (trimmed.startsWith(r'\\?\')) {
      remainder = trimmed.substring(r'\\?\'.length);
    } else if (trimmed.startsWith(r'\\')) {
      isUnc = true;
      remainder = trimmed.substring(2);
    } else if (trimmed.startsWith('//') &&
        !trimmed.startsWith('///') &&
        !kIsWeb &&
        Platform.isWindows) {
      isUnc = true;
      remainder = trimmed.substring(2);
    }

    var rawSegments = remainder
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    if (!isUnc && rawSegments.isNotEmpty && rawSegments.first == '__unc__') {
      isUnc = true;
      rawSegments = rawSegments.sublist(1);
    }

    if (rawSegments.isEmpty) return '/';

    if (isUnc) {
      final server = rawSegments.first;
      if (server == '.' || server == '..') return '/';
      if (rawSegments.length == 1) return '$kUncVirtualPrefix$server';
      final share = rawSegments[1];
      if (share == '.' || share == '..') return '$kUncVirtualPrefix$server';
      final stack = <String>[];
      for (var i = 2; i < rawSegments.length; i++) {
        final seg = rawSegments[i];
        if (seg == '.') continue;
        if (seg == '..') {
          if (stack.isNotEmpty) stack.removeLast();
          continue;
        }
        stack.add(seg);
      }
      if (stack.isEmpty) return '$kUncVirtualPrefix$server/$share';
      return '$kUncVirtualPrefix$server/$share/${stack.join('/')}';
    }

    final hasDriveRoot = _isWindowsDriveSegment(rawSegments.first);
    final minDepth = hasDriveRoot ? 1 : 0;
    final stack = <String>[if (hasDriveRoot) rawSegments.first];
    for (var i = minDepth; i < rawSegments.length; i++) {
      final seg = rawSegments[i];
      if (seg == '.') continue;
      if (seg == '..') {
        if (stack.length > minDepth) stack.removeLast();
        continue;
      }
      stack.add(seg);
    }
    if (stack.isEmpty) return '/';
    return '/${stack.join('/')}';
  }

  /// Converts an Orbis canonical local virtual path (e.g. `/C:/Users/Alice/Downloads`
  /// or `/__unc__/nas01/share/Downloads`) back to a host OS filesystem path suitable
  /// for `dart:io` `Directory`/`File` probes and native OS file dialogs.
  ///
  /// POSIX paths (including Linux/macOS/Android `/storage/emulated/0/...`) are
  /// returned normalized unchanged.
  static String localVirtualPathToOs(
    String rawPath, {
    bool? isWindowsOverride,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return '';
    final isWin = isWindowsOverride ?? (!kIsWeb && Platform.isWindows);
    final segments = trimmed
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) return trimmed;
    if (segments.first == '__unc__' && segments.length >= 3) {
      return isWin ? '\\\\${segments.sublist(1).join('\\')}' : trimmed;
    }
    if (_isWindowsDriveSegment(segments.first)) {
      if (isWin || trimmed.startsWith('/')) {
        if (segments.length == 1) {
          return isWin ? '${segments.first}\\' : '${segments.first}/';
        }
        return isWin
            ? '${segments.first}\\${segments.sublist(1).join('\\')}'
            : '${segments.first}/${segments.sublist(1).join('/')}';
      }
    }
    return trimmed;
  }

  /// Splits a host OS local file or folder path into `(srcDir, name)` in
  /// Orbis's canonical local virtual path space for `probeTransferConflicts`
  /// and `transferItemsResolved`.
  ///
  /// Returns `null` when [rawPath] has no valid entry basename (for example,
  /// a filesystem root `/`, bare Windows drive root `C:` / `C:\`, bare UNC
  /// share root `\\server\share`, trailing `.` / `..` segment, or trailing
  /// directory separator when [allowTrailingSeparator] is false).
  static ({String srcDir, String name})? splitLocalPathForUpload(
    String rawPath, {
    bool allowTrailingSeparator = false,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return null;
    if (!allowTrailingSeparator &&
        (trimmed.endsWith('/') || trimmed.endsWith('\\'))) {
      return null;
    }

    // Preserve bare relative filenames without any path separator.
    if (!trimmed.contains('/') && !trimmed.contains('\\')) {
      if (trimmed == '.' ||
          trimmed == '..' ||
          _isWindowsDriveSegment(trimmed)) {
        return null;
      }
      return (srcDir: '/', name: trimmed);
    }

    final rawParts = trimmed
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (rawParts.isEmpty || rawParts.last == '.' || rawParts.last == '..') {
      return null;
    }

    final virtual = localOsPathToVirtual(trimmed);
    if (virtual == '/') return null;

    if (virtual.startsWith(kUncVirtualPrefix)) {
      final uncSegments = virtual
          .substring(kUncVirtualPrefix.length)
          .split('/')
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      // A UNC entry inside a share requires `server`, `share`, and `name`.
      if (uncSegments.length < 3) return null;
      final name = uncSegments.last;
      if (name == '.' || name == '..') return null;
      final parent = uncSegments.sublist(0, uncSegments.length - 1);
      return (srcDir: '$kUncVirtualPrefix${parent.join('/')}', name: name);
    }

    final slash = virtual.lastIndexOf('/');
    final name = slash >= 0 ? virtual.substring(slash + 1) : virtual;
    if (name.isEmpty || name == '.' || name == '..') return null;
    // Reject bare Windows drive roots like `C:\` -> virtual `/C:`.
    if (slash == 0 && _isWindowsDriveSegment(name)) return null;
    final srcDir = slash <= 0 ? '/' : virtual.substring(0, slash);
    return (srcDir: srcDir, name: name);
  }

  /// Groups [entries] by their actual POSIX parent directory (falling back to
  /// [fallbackDir] if an entry has an empty path), so search-result copies,
  /// moves, and downloads operate on each item's real parent folder.
  static Map<String, List<String>> groupEntriesByParentDir(
    List<FileEntry> entries, {
    required String fallbackDir,
  }) {
    final grouped = <String, List<String>>{};
    for (final entry in entries) {
      final rawParent = entry.path.isNotEmpty
          ? p.posix.dirname(entry.path)
          : fallbackDir;
      final parentDir = (rawParent.isEmpty || rawParent == '.')
          ? '/'
          : rawParent;
      final list = grouped.putIfAbsent(parentDir, () => <String>[]);
      if (!list.contains(entry.name)) {
        list.add(entry.name);
      }
    }
    return grouped;
  }

  /// Pastes items from [remoteClipboardProvider] into `[dstServerId]/[dstDir]`
  /// with interactive conflict resolution across Desktop, Split Pane & Mobile.
  static Future<bool> pasteClipboardWithConflictResolution(
    BuildContext context,
    WidgetRef ref, {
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
    final dstServerId = dstServerIdOverride ?? ref.read(activeServerIdProvider);
    final dstDir = dstDirOverride ?? ref.read(browserProvider).path;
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
    final strings = ref.read(appStringsProvider);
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
          SnackBar(
            content: Text(strings.l10n.conflictAllSkipped(skippedCount)),
          ),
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
                ? strings.l10n.queuedItemSForTransfer(executedCount)
                : clip.isCut
                ? strings.l10n.movedItemSHere(executedCount)
                : strings.l10n.copiedItemSHere(executedCount),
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
          SnackBar(
            content: Text(strings.l10n.conflictAllSkipped(skippedCount)),
          ),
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
                ? (strings.l10n.queuedTransferS(queuedTasks, choice.serverName))
                : isCopy
                ? (strings.l10n.copiedItemSTo(
                    executedCount,
                    choice.serverName,
                    choice.dirPath,
                  ))
                : (strings.l10n.movedItemSTo(
                    executedCount,
                    choice.serverName,
                    choice.dirPath,
                  )),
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
        .toSet()
        .toList(growable: false);
    if (cleanPaths.isEmpty || !context.mounted) return;

    // Group selected files by local parent directory (preserving Windows UNC
    // `\\server\share` & `\\?\UNC\` shares via Orbis's `/__unc__/` virtual prefix)
    // so `probeTransferConflicts` compares real source metadata against destination.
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

    final plan = await _resolveBatchConflicts(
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
        SnackBar(
          content: Text(strings.l10n.conflictAllSkipped(plan.skippedCount)),
        ),
      );
      return;
    }
    if (queuedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.queuedFileSForUpload(queuedCount))),
      );
    }
  }

  /// Resolves the platform-default host download directory (used when
  /// [AppSettingsState.defaultDownloadDir] is empty or fails writability check).
  static Future<String> resolvePlatformDefaultDownloadDir({
    required List<LocalRootEntry> localRoots,
    required bool isAndroid,
    required bool hasAllFilesPermission,
    bool? isWindowsOverride,
  }) async {
    final inFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
    if (isAndroid) {
      if (hasAllFilesPermission) {
        return '$kAndroidInternalStorageRoot/Download/Orbis';
      }
      if (!inFlutterTest) {
        try {
          final ext = await getExternalStorageDirectory();
          if (ext != null) {
            return p.join(ext.path, 'Downloads');
          }
        } catch (_) {}
        try {
          final docs = await getApplicationDocumentsDirectory();
          return docs.path;
        } catch (_) {
          return Directory.systemTemp.path;
        }
      }
      return Directory.systemTemp.path;
    }
    if (!inFlutterTest && Platform.isIOS) {
      try {
        final docs = await getApplicationDocumentsDirectory();
        return docs.path;
      } catch (_) {
        return Directory.systemTemp.path;
      }
    }
    for (final root in localRoots) {
      if (root.kind == 'downloads' && root.path.trim().isNotEmpty) {
        return localVirtualPathToOs(
          root.path.trim(),
          isWindowsOverride: isWindowsOverride,
        );
      }
    }
    if (inFlutterTest) {
      return Directory.systemTemp.path;
    }
    final isWin = isWindowsOverride ?? Platform.isWindows;
    final home = isWin
        ? (Platform.environment['USERPROFILE'] ?? '')
        : (Platform.environment['HOME'] ?? '');
    if (home.isNotEmpty) {
      return p.join(home, 'Downloads');
    }
    return Directory.systemTemp.path;
  }

  /// Performs a real-disk writability probe (creating the directory if missing
  /// and writing + deleting a temporary `.orbis_write_probe` sentinel file).
  static Future<bool> verifyDirectoryWritable(
    String dirPath, {
    required bool isAndroid,
    required bool hasAllFilesPermission,
  }) async {
    final trimmed = localVirtualPathToOs(dirPath.trim());
    if (trimmed.isEmpty) return false;
    final override = directoryWriteProbeOverride;
    if (override != null) {
      return override(trimmed);
    }
    if (isAndroid && !hasAllFilesPermission) {
      final norm = normalizeBoundaryPath(trimmed);
      final isAppPrivate = norm.contains('/Android/data/');
      if (!isAppPrivate &&
          (isPathWithinBoundary(norm, kAndroidInternalStorageRoot) ||
              norm.startsWith('/storage/'))) {
        return false;
      }
    }
    try {
      final dir = Directory(trimmed);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final probe = File(
        p.join(
          dir.path,
          '.orbis_write_probe_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await probe.writeAsBytes(const <int>[0x4f], flush: true);
      if (await probe.exists()) {
        await probe.delete();
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Resolves the effective writable download directory from user settings,
  /// transparently falling back to the platform default when a custom folder
  /// has been deleted, unmounted, or lost write permissions.
  static Future<ResolvedDownloadDirectory> resolveDownloadDirectory(
    WidgetRef ref, {
    bool? isAndroidOverride,
  }) async {
    final settings = ref.read(appSettingsProvider);
    final bool isAndroid = isAndroidOverride ?? ref.read(isAndroidHostProvider);
    final bool hasAllFiles =
        ref.read(allFilesPermissionProvider).value ?? !isAndroid;
    final localRoots = ref.read(localRootsProvider);
    final platformDefault = await resolvePlatformDefaultDownloadDir(
      localRoots: localRoots,
      isAndroid: isAndroid,
      hasAllFilesPermission: hasAllFiles,
    );
    final configured = localVirtualPathToOs(settings.defaultDownloadDir.trim());
    if (configured.isEmpty) {
      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        try {
          await Directory(platformDefault).create(recursive: true);
        } catch (_) {}
      }
      return ResolvedDownloadDirectory(
        dirPath: platformDefault,
        usedFallback: false,
      );
    }
    final writable = await verifyDirectoryWritable(
      configured,
      isAndroid: isAndroid,
      hasAllFilesPermission: hasAllFiles,
    );
    if (writable) {
      return ResolvedDownloadDirectory(
        dirPath: configured,
        usedFallback: false,
        configuredDir: configured,
      );
    }
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      try {
        await Directory(platformDefault).create(recursive: true);
      } catch (_) {}
    }
    return ResolvedDownloadDirectory(
      dirPath: platformDefault,
      usedFallback: true,
      configuredDir: configured,
    );
  }

  /// Unified download orchestrator shared across Desktop Primary, Desktop Split
  /// Secondary, Mobile Files, and Image Preview:
  /// - Respects [AppSettingsState.downloadDestinationMode] (`auto` / `askEveryTime` / `defaultDirectory`)
  ///   and [AppSettingsState.defaultDownloadDir] with automatic writability fallback.
  /// - Protects Windows drive & UNC paths via [localOsPathToVirtual].
  /// - Runs interactive conflict resolution (Overwrite / Skip / Keep both) before queueing.
  static Future<void> downloadEntries(
    BuildContext context,
    WidgetRef ref, {
    required List<FileEntry> entries,
    String? serverIdOverride,
    String? fallbackSrcDir,
    bool openTransferDrawer = false,
    bool? isMobileOverride,
  }) async {
    final serverId = serverIdOverride ?? ref.read(activeServerIdProvider);
    if (serverId == null || serverId == kLocalServerId || entries.isEmpty) {
      return;
    }
    final strings = ref.read(appStringsProvider);
    final isAndroidHost = ref.read(isAndroidHostProvider);
    final isMobilePlatform =
        isMobileOverride ?? (isAndroidHost || (!kIsWeb && Platform.isIOS));
    final settings = ref.read(appSettingsProvider);
    final effectiveMode = settings.effectiveDownloadMode(
      isMobile: isMobilePlatform,
    );
    final srcFallback = fallbackSrcDir ?? ref.read(browserProvider).path;

    Future<void> runFolderTransferDownload(String targetOsDir) async {
      if (!context.mounted) return;
      final grouped = groupEntriesByParentDir(
        entries,
        fallbackDir: srcFallback,
      );
      final outcome = await transferGroupsWithConflictResolution(
        context,
        ref,
        srcServerId: serverId,
        entriesByDir: grouped,
        dstServerId: kLocalServerId,
        dstDir: localOsPathToVirtual(targetOsDir),
        isMove: false,
        openTransferDrawer: openTransferDrawer,
      );
      if (outcome.cancelled || outcome.hasError || !context.mounted) return;
      if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.l10n.conflictAllSkipped(outcome.skippedCount),
            ),
          ),
        );
        return;
      }
      final count = outcome.queuedTasks > 0
          ? outcome.queuedTasks
          : outcome.executedCount;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            entries.length == 1 && !entries.first.isDir && count == 1
                ? strings.l10n.queuedDownload(
                    entries.first.name,
                    p.join(targetOsDir, entries.first.name),
                  )
                : count > 0
                ? strings.l10n.queuedFileSForDownload(count)
                : strings.emptyFolder,
          ),
        ),
      );
    }

    if (effectiveMode == DownloadDestinationMode.defaultDirectory) {
      final resolved = await resolveDownloadDirectory(
        ref,
        isAndroidOverride: isAndroidHost,
      );
      if (resolved.usedFallback && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.l10n.downloadDirFallbackNotice(
                resolved.configuredDir,
                resolved.dirPath,
              ),
            ),
          ),
        );
      }
      await runFolderTransferDownload(resolved.dirPath);
      return;
    }

    // askEveryTime mode
    if (isMobilePlatform) {
      final resolved = await resolveDownloadDirectory(
        ref,
        isAndroidOverride: isAndroidHost,
      );
      if (!context.mounted) return;
      final choice = await showOrbisDestinationPickerDialog(
        context: context,
        ref: ref,
        currentServerId: kLocalServerId,
        currentPath: resolved.dirPath,
        isMove: false,
        localOnly: true,
        titleOverride: strings.l10n.chooseDownloadFolder,
        confirmLabelOverride: strings.l10n.useThisFolder,
      );
      if (choice == null || !context.mounted) return;
      await runFolderTransferDownload(choice.dirPath);
      return;
    }

    final dirs = entries.where((e) => e.isDir).toList(growable: false);
    final files = entries.where((e) => !e.isDir).toList(growable: false);
    if (dirs.isEmpty && files.length == 1) {
      final file = files.first;
      final initDir = localVirtualPathToOs(settings.defaultDownloadDir.trim());
      final defaultPath = initDir.isNotEmpty
          ? p.join(initDir, file.name)
          : '${Directory.systemTemp.path}${Platform.pathSeparator}${file.name}';
      final outcome = await NativeFileBridge.pickSaveFileOutcome(
        suggestedName: file.name,
        title: strings.l10n.saveFileAs,
        initialDirectory: initDir.isNotEmpty ? initDir : null,
      );
      if (outcome.status == NativePickerStatus.cancelled) return;
      var target = outcome.singlePath;
      if (outcome.status == NativePickerStatus.unavailable && context.mounted) {
        target = await showOrbisTextDialog(
          context: context,
          strings: strings,
          title: strings.l10n.saveFileTo,
          label: strings.l10n.destinationPath,
          initial: defaultPath,
        );
      }
      if (target == null || target.trim().isEmpty) return;
      await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: serverId,
            remotePath: file.path,
            localPath: target,
          );
      if (openTransferDrawer) {
        ref.read(transferDrawerProvider.notifier).setOpen(true);
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.l10n.queuedDownload(file.name, target))),
      );
      return;
    }

    final initDir = localVirtualPathToOs(settings.defaultDownloadDir.trim());
    final dirPath = await NativeFileBridge.pickDirectoryPath(
      title: strings.l10n.chooseDownloadFolder,
      initialDirectory: initDir.isNotEmpty ? initDir : null,
    );
    if (dirPath == null || dirPath.trim().isEmpty || !context.mounted) return;
    await runFolderTransferDownload(dirPath);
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
  ///
  /// [onEnteredDir] (and legacy alias [beforeEnterDir]) runs only after
  /// [DirectoryPaneNotifier.enterDirectory] succeeds while [context] is still
  /// mounted, so failing to open a protected folder never clears active
  /// selection, local filter, or search state.
  static void openEntry(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry, {
    String? serverIdOverride,
    void Function(FileEntry entry)? onOpenEntry,
    VoidCallback? beforeEnterDir,
    VoidCallback? onEnteredDir,
  }) {
    if (entry.isDir) {
      final onEntered = onEnteredDir ?? beforeEnterDir;
      unawaited(
        ref.read(browserProvider.notifier).enterDirectory(entry).then((ok) {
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
  /// Deduplicated so rapid state emissions never stack multiple dialogs, while
  /// releasing the modal lock immediately upon dismissal so wrong-password
  /// retries can re-prompt without blocking.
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
      final strings = ref.read(appStringsProvider);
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
  /// retries the interrupted target directory in [paneId]. Deduplicated against
  /// rapid events, releasing the modal lock immediately upon dismissal.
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
    final paneProvider = directoryPaneProvider(paneId);
    if (verified) {
      await ref.read(paneProvider.notifier).retryLastFailedTarget();
    } else if (dismissOnCancel &&
        ref.read(paneProvider).pendingTargetPath != null) {
      ref.read(paneProvider.notifier).dismissError();
    }
  }
}

/// Unified browser error, password-unlock & 2FA banner shared across Desktop
/// Primary, Desktop Split Secondary, and Mobile shells.
class BrowserErrorBanner extends ConsumerWidget {
  /// Creates the banner.
  const BrowserErrorBanner({
    required this.rawError,
    required this.requiresPassword,
    required this.currentPath,
    this.requires2fa = false,
    this.rounded = false,
    this.paneId = BrowserPaneId.primary,
    this.failedTargetPath,
    super.key,
  });

  /// Raw error string from [BrowserState.errorMessage].
  final String rawError;

  /// True when the directory answered `[PASSWORD_REQUIRED]`.
  final bool requiresPassword;

  /// True when the OpenList site answered `[TWO_FACTOR_REQUIRED]`.
  final bool requires2fa;

  /// Current directory virtual path (displayed in the address bar).
  final String currentPath;

  /// Adds rounded margins (Mobile style) when true; full-bleed bar on Desktop.
  final bool rounded;

  /// Owning browser pane (`primary` or `secondary`).
  final BrowserPaneId paneId;

  /// Optional failed navigation target path distinct from [currentPath].
  final String? failedTargetPath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final paneServerId = ref.watch(paneServerIdProvider(paneId));
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    ServerConfig? paneServer;
    if (paneServerId != null && paneServerId != kLocalServerId) {
      for (final s in servers) {
        if (s.id == paneServerId) {
          paneServer = s;
          break;
        }
      }
    }
    final scheme = Theme.of(context).colorScheme;
    final needs2fa = requires2fa || rawError.contains('[TWO_FACTOR_REQUIRED]');
    final hasDistinctFailedTarget =
        failedTargetPath != null &&
        failedTargetPath!.isNotEmpty &&
        normalizeBoundaryPath(failedTargetPath!) !=
            normalizeBoundaryPath(currentPath);
    final baseMessage = formatCoreError(
      rawError,
      strings,
      serverType: paneServer?.serverType,
    );
    final message = hasDistinctFailedTarget
        ? '${formatFailedTargetLabel(failedTargetPath!)}: $baseMessage'
        : baseMessage;
    final unlockPath = hasDistinctFailedTarget
        ? failedTargetPath!
        : currentPath;
    final paneNotifier = ref.read(directoryPaneProvider(paneId).notifier);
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
          if (needs2fa && paneServer != null)
            TextButton(
              onPressed: () => unawaited(
                BrowserEntryActions.promptOpenList2fa(
                  context,
                  ref,
                  serverId: paneServer!.id,
                  siteName: paneServer.name,
                  paneId: paneId,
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
                  path: unlockPath,
                  paneId: paneId,
                ),
              ),
              child: Text(
                strings.l10n.unlock2,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            )
          else
            TextButton(
              onPressed: () => unawaited(paneNotifier.retryLastFailedTarget()),
              child: Text(
                hasDistinctFailedTarget ? strings.l10n.retry : strings.refresh,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          IconButton(
            tooltip: strings.cancel,
            visualDensity: VisualDensity.compact,
            onPressed: paneNotifier.dismissError,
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
