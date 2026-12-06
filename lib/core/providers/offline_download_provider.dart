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

/// Available server-side OpenList offline download tools for [serverId].
final offlineDownloadToolsProvider =
    FutureProvider.family<List<String>, String>((ref, serverId) async {
      try {
        return await ref
            .read(coreRepositoryProvider)
            .listOfflineDownloadTools(serverId);
      } catch (_) {
        return const <String>[];
      }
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

/// Manages server-side OpenList offline download tasks for the active site with
/// automatic 3-second polling while any task is still running.
class OfflineTasksNotifier extends AsyncNotifier<List<OfflineDownloadTask>> {
  Timer? _pollTimer;

  @override
  Future<List<OfflineDownloadTask>> build() async {
    ref.onDispose(_stopPolling);
    final active = ref.watch(activeServerProvider);
    if (active == null || active.serverType != ServerType.openList) {
      _stopPolling();
      return const <OfflineDownloadTask>[];
    }
    final tasks = await ref
        .read(coreRepositoryProvider)
        .listOfflineTasks(active.id);
    _syncPolling(tasks);
    return tasks;
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _syncPolling(List<OfflineDownloadTask> tasks) {
    final hasActive = tasks.any((t) => isOfflineTaskActive(t.state));
    if (!hasActive) {
      _stopPolling();
      return;
    }
    _pollTimer ??= Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(reload(silent: true)),
    );
  }

  /// Refreshes the task list from OpenList.
  Future<void> reload({bool silent = false}) async {
    final active = ref.read(activeServerProvider);
    if (active == null || active.serverType != ServerType.openList) {
      _stopPolling();
      state = const AsyncValue.data(<OfflineDownloadTask>[]);
      return;
    }
    if (!silent) {
      state = const AsyncValue.loading();
    }
    final result = await AsyncValue.guard(
      () => ref.read(coreRepositoryProvider).listOfflineTasks(active.id),
    );
    if (!ref.mounted) return;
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
  }) async {
    final active = ref.read(activeServerProvider);
    if (active == null) return const <OfflineDownloadTask>[];
    final created = await ref
        .read(coreRepositoryProvider)
        .addOfflineDownload(
          serverId: active.id,
          path: path,
          urls: urls,
          tool: tool,
          deletePolicy: deletePolicy,
        );
    await reload(silent: true);
    return created;
  }

  /// Cancels an active task.
  Future<void> cancel(String tid) async {
    final active = ref.read(activeServerProvider);
    if (active == null) return;
    await ref
        .read(coreRepositoryProvider)
        .cancelOfflineTask(serverId: active.id, tid: tid);
    await reload(silent: true);
  }

  /// Deletes a finished task record.
  Future<void> delete(String tid) async {
    final active = ref.read(activeServerProvider);
    if (active == null) return;
    await ref
        .read(coreRepositoryProvider)
        .deleteOfflineTask(serverId: active.id, tid: tid);
    await reload(silent: true);
  }

  /// Retries a failed task.
  Future<void> retry(String tid) async {
    final active = ref.read(activeServerProvider);
    if (active == null) return;
    await ref
        .read(coreRepositoryProvider)
        .retryOfflineTask(serverId: active.id, tid: tid);
    await reload(silent: true);
  }

  /// Clears all completed offline tasks.
  Future<void> clearDone() async {
    final active = ref.read(activeServerProvider);
    if (active == null) return;
    await ref.read(coreRepositoryProvider).clearDoneOfflineTasks(active.id);
    await reload(silent: true);
  }
}

/// Server-side OpenList offline download task queue.
final offlineTasksProvider =
    AsyncNotifierProvider<OfflineTasksNotifier, List<OfflineDownloadTask>>(
      OfflineTasksNotifier.new,
    );
