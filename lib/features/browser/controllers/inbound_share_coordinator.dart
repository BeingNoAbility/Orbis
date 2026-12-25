import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/inbound_share_bridge.dart';
import 'package:orbis/core/platform/os_shell_integration.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/controllers/batch_conflict_resolver.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';

/// Coordinates Android inbound `ACTION_SEND` / `ACTION_SEND_MULTIPLE` share
/// batches inside [MobileShell]:
/// - Explicitly no-ops on Android TV hosts.
/// - Waits for `serverListProvider.future` (OS Keychain hydration) before
///   draining cold-start pending shares.
/// - Serializes warm-start batches so destination pickers never stack.
/// - Guarantees `cleanupStagedUploads` runs in `finally` for every path not
///   handed off to a background remote upload task.
class InboundShareCoordinator {
  /// Creates an inbound share coordinator.
  InboundShareCoordinator({
    required this.ref,
    required this.contextProvider,
    required this.isMounted,
    Future<void> Function(List<String> paths)? cleanupStagedUploads,
  }) : _cleanupStagedUploads =
           cleanupStagedUploads ?? OsShellIntegration.cleanupStagedUploads;

  /// Owning widget ref.
  final WidgetRef ref;

  /// Returns the currently mounted [BuildContext].
  final BuildContext Function() contextProvider;

  /// Returns whether the owning [State] is still mounted.
  final bool Function() isMounted;

  final Future<void> Function(List<String> paths) _cleanupStagedUploads;
  final Queue<List<String>> _pendingBatches = Queue<List<String>>();
  InboundShareBridge? _attachedBridge;
  bool _attached = false;
  bool _disposed = false;
  bool _processing = false;

  /// Attaches warm-start listener and triggers cold-start drain once Keychain
  /// hydration finishes.
  void attach() {
    if (_attached || _disposed) return;
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.read(nativeAndroidTvProvider) ||
        ref.read(formFactorOverrideProvider) == AppFormFactor.tv;
    if (isTv) return;
    _attached = true;
    final bridge = ref.read(inboundShareBridgeProvider);
    _attachedBridge = bridge;
    bridge.setSharedFilesListener(_enqueueBatch);
    bridge.setShareNoticeListener(_handleNotice);
    unawaited(_drainColdStartAfterHydration(bridge));
  }

  /// Detaches the warm-start listener and prevents further UI prompts.
  void dispose() {
    _disposed = true;
    if (_attached) {
      _attached = false;
      _attachedBridge?.setSharedFilesListener(null);
      _attachedBridge?.setShareNoticeListener(null);
      _attachedBridge = null;
    }
    _pendingBatches.clear();
  }

  Future<void> _drainColdStartAfterHydration(InboundShareBridge bridge) async {
    try {
      await ref.read(serverListProvider.future);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('InboundShareCoordinator hydration wait: $error');
      }
    }
    if (_disposed || !isMounted()) return;
    final initial = await bridge.takePendingSharedFiles();
    if (_disposed || !isMounted()) return;
    if (initial.isNotEmpty) {
      _enqueueBatch(initial);
    }
    final notice = await bridge.takePendingShareNotice();
    if (_disposed || !isMounted() || notice == null) return;
    _handleNotice(notice);
  }

  void _handleNotice(String code) {
    if (_disposed || !isMounted()) return;
    final context = contextProvider();
    if (!context.mounted) return;
    final strings = ref.read(appLocalizationsProvider);
    final message = switch (code) {
      'INSUFFICIENT_STORAGE' => strings.inboundShareInsufficientStorage,
      'UNSUPPORTED_TEXT_ONLY' => strings.inboundShareTextNotSupported,
      _ => null,
    };
    if (message == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _enqueueBatch(List<String> paths) {
    if (_disposed || paths.isEmpty) return;
    _pendingBatches.addLast(List<String>.unmodifiable(paths));
    if (!_processing) {
      unawaited(_processQueue());
    }
  }

  Future<void> _processQueue() async {
    if (_processing) return;
    _processing = true;
    try {
      while (!_disposed && isMounted() && _pendingBatches.isNotEmpty) {
        final batch = _pendingBatches.removeFirst();
        await _handleBatch(batch);
      }
    } finally {
      _processing = false;
    }
  }

  Future<void> _handleBatch(List<String> stagedPaths) async {
    final ownedByTransferQueue = <String>{};
    try {
      try {
        await ref.read(serverListProvider.future);
      } catch (error) {
        if (kDebugMode) {
          debugPrint('InboundShareCoordinator batch hydration wait: $error');
        }
      }
      if (_disposed || !isMounted()) return;
      final context = contextProvider();
      if (!context.mounted) return;
      final activeServerId = ref.read(activeServerIdProvider) ?? kLocalServerId;
      final currentPath = ref.read(browserProvider).path;
      final choice = await showOrbisDestinationPickerDialog(
        context: context,
        ref: ref,
        currentServerId: activeServerId,
        currentPath: currentPath,
        isMove: false,
        pickAnyLocation: true,
      );
      if (choice == null || _disposed || !isMounted() || !context.mounted) {
        return;
      }

      if (choice.serverId == kLocalServerId) {
        await _copySharedBatchToLocal(
          context,
          stagedPaths: stagedPaths,
          dstDir: choice.dirPath,
          dstName: choice.serverName,
        );
        return;
      }

      await _uploadSharedBatchToRemote(
        context,
        stagedPaths: stagedPaths,
        dstServerId: choice.serverId,
        dstDir: choice.dirPath,
        ownedByTransferQueue: ownedByTransferQueue,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('InboundShareCoordinator._handleBatch: $error');
      }
    } finally {
      final toClean = stagedPaths
          .where((path) => !ownedByTransferQueue.contains(path))
          .toList(growable: false);
      if (toClean.isNotEmpty) {
        await _cleanupStagedUploads(toClean);
      }
    }
  }

  Future<void> _copySharedBatchToLocal(
    BuildContext context, {
    required List<String> stagedPaths,
    required String dstDir,
    required String dstName,
  }) async {
    final entriesByDir = <String, List<String>>{};
    for (final raw in stagedPaths) {
      final split = BrowserEntryActions.splitLocalPathForUpload(raw);
      if (split == null) continue;
      final list = entriesByDir.putIfAbsent(split.srcDir, () => <String>[]);
      if (!list.contains(split.name)) {
        list.add(split.name);
      }
    }
    if (entriesByDir.isEmpty) return;
    final outcome =
        await BrowserEntryActions.transferGroupsWithConflictResolution(
          context,
          ref,
          srcServerId: kLocalServerId,
          entriesByDir: entriesByDir,
          dstServerId: kLocalServerId,
          dstDir: dstDir,
          isMove: false,
        );
    if (!context.mounted || outcome.cancelled || outcome.hasError) return;
    final strings = ref.read(appLocalizationsProvider);
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(strings.conflictAllSkipped(outcome.skippedCount)),
        ),
      );
      return;
    }
    if (outcome.executedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.inboundShareLocalCopied(outcome.executedCount, dstName),
          ),
        ),
      );
    }
  }

  Future<void> _uploadSharedBatchToRemote(
    BuildContext context, {
    required List<String> stagedPaths,
    required String dstServerId,
    required String dstDir,
    required Set<String> ownedByTransferQueue,
  }) async {
    final groupedNames = <String, List<String>>{};
    final localPathByKey = <(String, String), String>{};
    for (final raw in stagedPaths) {
      final split = BrowserEntryActions.splitLocalPathForUpload(raw);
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
      dstServerId: dstServerId,
      dstDir: dstDir,
      caseInsensitiveDst: false,
      inspectSourceMetadataForIntraBatchDups: false,
    );
    if (plan.cancelled) return;

    var queuedCount = 0;
    for (final group in plan.groups) {
      for (final item in group.items) {
        final localPath = localPathByKey[(group.srcDir, item.srcName)];
        if (localPath == null) continue;
        final remotePath = dstDir == '/'
            ? '/${item.dstName}'
            : '$dstDir/${item.dstName}';
        await ref
            .read(transferListProvider.notifier)
            .enqueueUpload(
              serverId: dstServerId,
              localPath: localPath,
              remotePath: remotePath,
            );
        ownedByTransferQueue.add(localPath);
        queuedCount += 1;
      }
    }

    if (!context.mounted) return;
    final strings = ref.read(appLocalizationsProvider);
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
}
