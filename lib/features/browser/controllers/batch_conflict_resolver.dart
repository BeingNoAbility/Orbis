import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/features/browser/widgets/orbis_conflict_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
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

/// Planned transfer items produced by [BatchConflictResolver.resolveBatchConflicts].
class BatchConflictResolutionPlan {
  /// Creates a resolution plan.
  const BatchConflictResolutionPlan({
    required this.cancelled,
    required this.skippedCount,
    required this.groups,
    this.preflightProbeFailed = false,
  });

  /// Whether the user cancelled the interactive conflict prompt.
  final bool cancelled;

  /// Number of colliding items skipped by user decision.
  final int skippedCount;

  /// Non-empty resolved source directory groups ready to execute.
  final List<({String srcDir, List<ResolvedTransferItem> items})> groups;

  /// True when any preflight probe threw an error.
  final bool preflightProbeFailed;
}

typedef _IntraBatchDuplicate = ({
  String srcDir,
  String name,
  String firstSrcDir,
  String firstName,
});

/// Interactive multi-group filename conflict resolver shared by cross-folder
/// transfers, clipboard pastes, and multi-file uploads.
abstract final class BatchConflictResolver {
  static final RegExp _trailingIndexPattern = RegExp(r'^(.*)\s\((\d+)\)$');

  static const List<String> _multiPartExts = <String>[
    '.tar.gz',
    '.tar.xz',
    '.tar.bz2',
    '.tar.zst',
    '.tar.lz4',
    '.tar.br',
  ];

  /// Resolves destination and intra-batch filename collisions interactively
  /// across all [nonEmptyGroups] before any transfer group executes.
  static Future<BatchConflictResolutionPlan> resolveBatchConflicts(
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
    final strings = ref.read(appLocalizationsProvider);
    String dstKey(String name) =>
        caseInsensitiveDst ? name.toLowerCase() : name;

    final probed = await _probeAllGroupConflicts(
      repo: repo,
      srcServerId: srcServerId,
      nonEmptyGroups: nonEmptyGroups,
      dstServerId: dstServerId,
      dstDir: dstDir,
    );
    final conflictByKey = probed.conflictByKey;
    final preflightProbeFailed = probed.preflightProbeFailed;

    final hasDuplicateNamesAcrossBatch = _hasDuplicateNamesAcrossBatch(
      nonEmptyGroups,
      dstKey,
    );
    final existingListing = await _loadExistingDestinationNames(
      repo: repo,
      dstServerId: dstServerId,
      dstDir: dstDir,
      shouldLoad:
          hasDuplicateNamesAcrossBatch ||
          (nonEmptyGroups.length > 1 && conflictByKey.isNotEmpty),
      dstKey: dstKey,
    );

    final occupiedDstNames = <String>{...existingListing.names};
    final intraBatchDups = _collectIntraBatchDuplicates(
      nonEmptyGroups: nonEmptyGroups,
      conflictByKey: conflictByKey,
      occupiedDstNames: occupiedDstNames,
      dstKey: dstKey,
    );

    final synthesizedConflictKeys = await _synthesizeIntraBatchConflicts(
      repo: repo,
      srcServerId: srcServerId,
      intraBatchDups: intraBatchDups,
      conflictByKey: conflictByKey,
      occupiedDstNames: occupiedDstNames,
      caseInsensitiveDst: caseInsensitiveDst,
      inspectSourceMetadata: inspectSourceMetadataForIntraBatchDups,
    );

    if (!context.mounted) {
      return const BatchConflictResolutionPlan(
        cancelled: true,
        skippedCount: 0,
        groups: <({String srcDir, List<ResolvedTransferItem> items})>[],
      );
    }

    return _resolveConflictsInteractively(
      context: context,
      repo: repo,
      strings: strings,
      srcServerId: srcServerId,
      nonEmptyGroups: nonEmptyGroups,
      dstServerId: dstServerId,
      dstDir: dstDir,
      conflictByKey: conflictByKey,
      synthesizedConflictKeys: synthesizedConflictKeys,
      occupiedDstNames: occupiedDstNames,
      dstListingComplete: existingListing.complete,
      caseInsensitiveDst: caseInsensitiveDst,
      initialPreflightProbeFailed: preflightProbeFailed,
    );
  }

  static Future<
    ({
      Map<(String, String), TransferConflictInfo> conflictByKey,
      bool preflightProbeFailed,
    })
  >
  _probeAllGroupConflicts({
    required CoreRepository repo,
    required String srcServerId,
    required List<MapEntry<String, List<String>>> nonEmptyGroups,
    required String dstServerId,
    required String dstDir,
  }) async {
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
      } catch (error) {
        if (kDebugMode) {
          debugPrint('BatchConflictResolver: preflight probe failed: $error');
        }
        preflightProbeFailed = true;
      }
    }
    return (
      conflictByKey: conflictByKey,
      preflightProbeFailed: preflightProbeFailed,
    );
  }

  static bool _hasDuplicateNamesAcrossBatch(
    List<MapEntry<String, List<String>>> nonEmptyGroups,
    String Function(String) dstKey,
  ) {
    final seenBatchKeys = <String>{};
    for (final group in nonEmptyGroups) {
      for (final name in group.value) {
        if (!seenBatchKeys.add(dstKey(name))) {
          return true;
        }
      }
    }
    return false;
  }

  static Future<({Set<String> names, bool complete})>
  _loadExistingDestinationNames({
    required CoreRepository repo,
    required String dstServerId,
    required String dstDir,
    required bool shouldLoad,
    required String Function(String) dstKey,
  }) async {
    final existingDstNames = <String>{};
    var dstListingComplete = false;
    if (!shouldLoad) {
      return (names: existingDstNames, complete: dstListingComplete);
    }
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
    } catch (error) {
      if (kDebugMode) {
        debugPrint('BatchConflictResolver: destination listing failed: $error');
      }
    }
    return (names: existingDstNames, complete: dstListingComplete);
  }

  static List<_IntraBatchDuplicate> _collectIntraBatchDuplicates({
    required List<MapEntry<String, List<String>>> nonEmptyGroups,
    required Map<(String, String), TransferConflictInfo> conflictByKey,
    required Set<String> occupiedDstNames,
    required String Function(String) dstKey,
  }) {
    final firstClaimByDstKey = <String, ({String srcDir, String name})>{};
    final intraBatchDups = <_IntraBatchDuplicate>[];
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
    return intraBatchDups;
  }

  static Future<Set<(String, String)>> _synthesizeIntraBatchConflicts({
    required CoreRepository repo,
    required String srcServerId,
    required List<_IntraBatchDuplicate> intraBatchDups,
    required Map<(String, String), TransferConflictInfo> conflictByKey,
    required Set<String> occupiedDstNames,
    required bool caseInsensitiveDst,
    required bool inspectSourceMetadata,
  }) async {
    final synthesizedKeys = <(String, String)>{};
    if (intraBatchDups.isEmpty) return synthesizedKeys;

    final srcEntriesByDir = <String, Map<String, FileEntry>>{};
    if (inspectSourceMetadata) {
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
        } catch (error) {
          if (kDebugMode) {
            debugPrint(
              'BatchConflictResolver: source metadata lookup failed: $error',
            );
          }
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
      synthesizedKeys.add((dup.srcDir, dup.name));
    }
    return synthesizedKeys;
  }

  static Future<BatchConflictResolutionPlan> _resolveConflictsInteractively({
    required BuildContext context,
    required CoreRepository repo,
    required AppLocalizations strings,
    required String srcServerId,
    required List<MapEntry<String, List<String>>> nonEmptyGroups,
    required String dstServerId,
    required String dstDir,
    required Map<(String, String), TransferConflictInfo> conflictByKey,
    required Set<(String, String)> synthesizedConflictKeys,
    required Set<String> occupiedDstNames,
    required bool dstListingComplete,
    required bool caseInsensitiveDst,
    required bool initialPreflightProbeFailed,
  }) async {
    String dstKey(String name) =>
        caseInsensitiveDst ? name.toLowerCase() : name;

    var totalConflicts = 0;
    for (final group in nonEmptyGroups) {
      for (final name in group.value) {
        if (conflictByKey.containsKey((group.key, name))) {
          totalConflicts += 1;
        }
      }
    }

    final plannedByGroup =
        <({String srcDir, List<ResolvedTransferItem> items})>[];
    var skippedCount = 0;
    var conflictIndex = 0;
    var preflightProbeFailed = initialPreflightProbeFailed;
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
            return const BatchConflictResolutionPlan(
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
            return const BatchConflictResolutionPlan(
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

    return BatchConflictResolutionPlan(
      cancelled: false,
      skippedCount: skippedCount,
      groups: plannedByGroup,
      preflightProbeFailed: preflightProbeFailed,
    );
  }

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
      } catch (error) {
        if (kDebugMode) {
          debugPrint('BatchConflictResolver: rename probe failed: $error');
        }
        onProbeFailed?.call();
        return candidate;
      }
    }
    return candidate;
  }
}
