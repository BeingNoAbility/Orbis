import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';

/// Active tab index inside [TransfersPanel]: `0 = Local`, `1 = Cloud Offline`.
class TransfersPanelTabNotifier extends Notifier<int> {
  @override
  int build() => 0;

  /// Switches to tab [index] (`0` or `1`).
  void select(int index) => state = index.clamp(0, 1);
}

/// Selected Transfers panel segment (`0 = Local Transfers`, `1 = Cloud Offline`).
final transfersPanelTabProvider =
    NotifierProvider<TransfersPanelTabNotifier, int>(
      TransfersPanelTabNotifier.new,
    );

/// All saved OpenList sites eligible for Cloud Offline downloads (decoupled from
/// whichever site or local storage the user last opened in the Files browser).
final openListServersProvider = Provider<List<ServerConfig>>((ref) {
  final servers = ref.watch(serverListProvider).value ?? const <ServerConfig>[];
  return servers
      .where((s) => s.serverType == ServerType.openList)
      .toList(growable: false);
});

/// Optional explicit OpenList server ID selected inside the Cloud Offline tab.
class SelectedOfflineServerIdNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Explicitly selects an OpenList server for the Cloud Offline tab.
  void select(String? serverId) => state = serverId;
}

/// User-selected OpenList server ID for the Cloud Offline tab (`null` = auto).
final selectedOfflineServerIdProvider =
    NotifierProvider<SelectedOfflineServerIdNotifier, String?>(
      SelectedOfflineServerIdNotifier.new,
    );

/// Effective OpenList site backing the Cloud Offline tab, decoupled from Local
/// Storage / WebDAV browsing:
/// 1. Explicit selection in [selectedOfflineServerIdProvider] if still present;
/// 2. Currently active browser server if it is an OpenList site;
/// 3. First configured OpenList site (if any); otherwise `null`.
final effectiveOfflineServerProvider = Provider<ServerConfig?>((ref) {
  final openListSites = ref.watch(openListServersProvider);
  if (openListSites.isEmpty) return null;
  final explicitId = ref.watch(selectedOfflineServerIdProvider);
  if (explicitId != null) {
    final explicit = openListSites.where((s) => s.id == explicitId).firstOrNull;
    if (explicit != null) return explicit;
  }
  final active = ref.watch(activeServerProvider);
  if (active != null && active.serverType == ServerType.openList) {
    return active;
  }
  return openListSites.first;
});

/// Available server-side OpenList offline download tools for [serverId].
/// Auto-disposed and tied to [serverSessionEpochProvider] so 2FA unlocks or
/// transient offline failures never poison the tool list until app restart.
final offlineDownloadToolsProvider = FutureProvider.autoDispose
    .family<List<String>, String>((ref, serverId) async {
      ref.watch(serverSessionEpochProvider.select((m) => m[serverId] ?? 0));
      if (serverId != kLocalServerId) {
        await ref.watch(serverListProvider.future);
      }
      return ref
          .read(coreRepositoryProvider)
          .listOfflineDownloadTools(serverId);
    });

/// Synchronous tool list for the currently active site (empty on WebDAV/Local).
final activeOfflineToolsProvider = Provider<List<String>>((ref) {
  final active = ref.watch(activeServerProvider);
  if (active == null || active.serverType != ServerType.openList) {
    return const <String>[];
  }
  return ref.watch(offlineDownloadToolsProvider(active.id)).value ??
      const <String>[];
});

/// Synchronous tool list for [effectiveOfflineServerProvider] (decoupled from
/// active Files tab selection so Mobile Transfers always supports Cloud Offline).
final effectiveOfflineToolsProvider = Provider<List<String>>((ref) {
  final target = ref.watch(effectiveOfflineServerProvider);
  if (target == null) return const <String>[];
  return ref.watch(offlineDownloadToolsProvider(target.id)).value ??
      const <String>[];
});

/// Account permissions for [effectiveOfflineServerProvider].
final effectiveOfflinePermissionsProvider = Provider<AccountPermissions>((ref) {
  final target = ref.watch(effectiveOfflineServerProvider);
  if (target == null) return loadingReadOnlyPermissions;
  return ref.watch(serverPermissionsProvider(target.id)).value ??
      loadingReadOnlyPermissions;
});

/// True when OpenList offline task [state] represents an in-flight/undone job.
bool isOfflineTaskActive(int state) =>
    state == 0 || state == 1 || state == 3 || state == 8 || state == 9;

/// True when OpenList offline task [state] represents a completed job.
///
/// Note: when remote `total_bytes == -1`, OpenList legitimately sets
/// `state == 2` while `progress == 0.0`, so ALWAYS inspect `state`, not `progress`.
bool isOfflineTaskSucceeded(int state) => state == 2;

/// True when OpenList offline task [state] represents a failed/errored job.
bool isOfflineTaskFailed(int state) => state == 5 || state == 6 || state == 7;

/// Manages server-side OpenList offline download tasks for the effective
/// OpenList site with automatic 3-second polling while any task is still running.
class OfflineTasksNotifier extends AsyncNotifier<List<OfflineDownloadTask>> {
  static const int _maxSilentPollFailures = 3;

  Timer? _pollTimer;
  int _silentPollFailures = 0;

  @override
  Future<List<OfflineDownloadTask>> build() async {
    ref.onDispose(_stopPolling);
    _silentPollFailures = 0;
    final target = ref.watch(effectiveOfflineServerProvider);
    if (target == null) {
      _stopPolling();
      return const <OfflineDownloadTask>[];
    }
    ref.watch(serverSessionEpochProvider.select((m) => m[target.id] ?? 0));
    final tasks = await ref
        .read(coreRepositoryProvider)
        .listOfflineTasks(target.id);
    if (!ref.mounted) return tasks;
    _syncPolling(tasks);
    return tasks;
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _syncPolling(List<OfflineDownloadTask> tasks) {
    if (!ref.mounted) {
      _stopPolling();
      return;
    }
    final hasActive = tasks.any((t) => isOfflineTaskActive(t.state));
    if (!hasActive) {
      _stopPolling();
      return;
    }
    _pollTimer ??= Timer.periodic(const Duration(seconds: 3), (_) {
      if (!ref.mounted) {
        _stopPolling();
        return;
      }
      unawaited(reload(silent: true));
    });
  }

  /// Refreshes the task list from OpenList.
  Future<void> reload({bool silent = false}) async {
    if (!ref.mounted) return;
    final target = ref.read(effectiveOfflineServerProvider);
    if (target == null) {
      _stopPolling();
      state = const AsyncValue.data(<OfflineDownloadTask>[]);
      return;
    }
    if (!silent) {
      state = const AsyncValue.loading();
    }
    final result = await AsyncValue.guard(
      () => ref.read(coreRepositoryProvider).listOfflineTasks(target.id),
    );
    if (!ref.mounted) return;
    if (result.hasError) {
      if (silent && state.hasValue) {
        // Keep the last visible list intact during transient silent poll blips
        // and halt polling after repeated failures instead of hammering forever.
        _silentPollFailures += 1;
        if (_silentPollFailures >= _maxSilentPollFailures) {
          _stopPolling();
        }
        return;
      }
      _stopPolling();
      state = result;
      return;
    }
    _silentPollFailures = 0;
    state = result;
    final list = result.value;
    if (list != null) {
      _syncPolling(list);
    }
  }

  /// Submits one or more URLs to OpenList offline download and starts polling.
  Future<List<OfflineDownloadTask>> submit({
    required String path,
    required List<String> urls,
    required String tool,
    required String deletePolicy,
    String? serverId,
  }) async {
    final prevTargetId = ref.read(effectiveOfflineServerProvider)?.id;
    final targetId = serverId ?? prevTargetId;
    if (targetId == null) return const <OfflineDownloadTask>[];
    final created = await ref
        .read(coreRepositoryProvider)
        .addOfflineDownload(
          serverId: targetId,
          path: path,
          urls: urls,
          tool: tool,
          deletePolicy: deletePolicy,
        );
    if (!ref.mounted) return created;
    if (serverId != null && serverId != prevTargetId) {
      // Switching selected offline server triggers a clean rebuild for `serverId`;
      // do not invoke `reload()` on this about-to-be-invalidated notifier instance.
      ref.read(selectedOfflineServerIdProvider.notifier).select(serverId);
      return created;
    }
    await reload(silent: true);
    return created;
  }

  /// Cancels an active task.
  Future<void> cancel(String tid) async {
    final target = ref.read(effectiveOfflineServerProvider);
    if (target == null) return;
    await ref
        .read(coreRepositoryProvider)
        .cancelOfflineTask(serverId: target.id, tid: tid);
    if (!ref.mounted) return;
    await reload(silent: true);
  }

  /// Deletes a finished task record.
  Future<void> delete(String tid) async {
    final target = ref.read(effectiveOfflineServerProvider);
    if (target == null) return;
    await ref
        .read(coreRepositoryProvider)
        .deleteOfflineTask(serverId: target.id, tid: tid);
    if (!ref.mounted) return;
    await reload(silent: true);
  }

  /// Retries a failed task.
  Future<void> retry(String tid) async {
    final target = ref.read(effectiveOfflineServerProvider);
    if (target == null) return;
    await ref
        .read(coreRepositoryProvider)
        .retryOfflineTask(serverId: target.id, tid: tid);
    if (!ref.mounted) return;
    await reload(silent: true);
  }

  /// Clears all completed offline tasks.
  Future<void> clearDone() async {
    final target = ref.read(effectiveOfflineServerProvider);
    if (target == null) return;
    await ref.read(coreRepositoryProvider).clearDoneOfflineTasks(target.id);
    if (!ref.mounted) return;
    await reload(silent: true);
  }
}

/// Server-side OpenList offline download task queue.
final offlineTasksProvider =
    AsyncNotifierProvider<OfflineTasksNotifier, List<OfflineDownloadTask>>(
      OfflineTasksNotifier.new,
    );
