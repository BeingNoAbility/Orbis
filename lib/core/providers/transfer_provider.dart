import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/src/rust/models.dart';

/// Progress events of the Rust transfer engine.
final transferProgressStreamProvider = StreamProvider<TransferProgressEvent>((
  ref,
) {
  return ref.watch(coreRepositoryProvider).subscribeTransferProgress();
});

/// Live per-task transfer speed (bytes/sec) populated from [TransferProgressEvent].
class TransferSpeedsNotifier extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() => const <String, int>{};

  /// Updates the live speed for [taskId], clearing it when inactive/terminal.
  void update(String taskId, int speedBps, TransferStatus status) {
    if (status != TransferStatus.running || speedBps <= 0) {
      if (!state.containsKey(taskId)) return;
      final next = Map<String, int>.from(state)..remove(taskId);
      state = Map<String, int>.unmodifiable(next);
      return;
    }
    if (state[taskId] == speedBps) return;
    final next = Map<String, int>.from(state)..[taskId] = speedBps;
    state = Map<String, int>.unmodifiable(next);
  }
}

/// Live speed map (`taskId -> bytesPerSec`).
final transferSpeedsProvider =
    NotifierProvider<TransferSpeedsNotifier, Map<String, int>>(
      TransferSpeedsNotifier.new,
    );

/// The transfer queue, kept in sync with the engine's progress stream.
class TransferListNotifier extends AsyncNotifier<List<TransferTask>> {
  bool _fgsActive = false;
  DateTime _lastFgsUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastFgsActiveCount = 0;

  @override
  Future<List<TransferTask>> build() async {
    final repository = ref.read(coreRepositoryProvider);
    ref.listen<AsyncValue<TransferProgressEvent>>(
      transferProgressStreamProvider,
      (previous, next) {
        final event = next.value;
        if (event != null) _applyEvent(event);
      },
    );
    final tasks = await repository.listTransfers();
    _syncForegroundService(tasks);
    return tasks;
  }

  /// Re-reads the queue.
  Future<void> reload() async {
    final repository = ref.read(coreRepositoryProvider);
    final tasks = await AsyncValue.guard(repository.listTransfers);
    if (!ref.mounted) return;
    state = tasks;
    final list = tasks.value;
    if (list != null) _syncForegroundService(list);
  }

  /// Queues a download and prepends it to the list.
  Future<TransferTask> enqueueDownload({
    required String serverId,
    required String remotePath,
    required String localPath,
  }) async {
    final repository = ref.read(coreRepositoryProvider);
    final task = await repository.enqueueDownload(
      serverId: serverId,
      remotePath: remotePath,
      localPath: localPath,
    );
    if (!ref.mounted) return task;
    _prependTask(task);
    return task;
  }

  /// Queues a zero-copy streaming upload and prepends it to the list.
  Future<TransferTask> enqueueUpload({
    required String serverId,
    required String localPath,
    required String remotePath,
  }) async {
    final repository = ref.read(coreRepositoryProvider);
    final task = await repository.enqueueUpload(
      serverId: serverId,
      localPath: localPath,
      remotePath: remotePath,
    );
    if (!ref.mounted) return task;
    _prependTask(task);
    return task;
  }

  /// Pauses a running or pending transfer while preserving `.part` checkpoints.
  Future<void> pause(String taskId) async {
    final repository = ref.read(coreRepositoryProvider);
    await repository.pauseTransfer(taskId);
    if (!ref.mounted) return;
    _replaceStatus(taskId, TransferStatus.paused);
  }

  /// Resumes a paused or failed download from its verified checkpoints.
  Future<TransferTask> resume(String taskId) async {
    final repository = ref.read(coreRepositoryProvider);
    final updated = await repository.resumeTransfer(taskId);
    if (!ref.mounted) return updated;
    final current = state.value ?? const <TransferTask>[];
    final next = <TransferTask>[
      for (final task in current)
        if (task.id == taskId) updated else task,
    ];
    state = AsyncValue<List<TransferTask>>.data(next);
    _syncForegroundService(next);
    return updated;
  }

  /// Configures the global transfer speed limit in bytes/sec (`0` = unlimited).
  Future<void> setSpeedLimit(int bytesPerSec) {
    return ref.read(coreRepositoryProvider).setTransferSpeedLimit(bytesPerSec);
  }

  /// Cancels a task.
  Future<void> cancel(String taskId) async {
    final existing = state.value?.where((t) => t.id == taskId).firstOrNull;
    final repository = ref.read(coreRepositoryProvider);
    await repository.cancelTransfer(taskId);
    if (existing != null && existing.direction == TransferDirection.upload) {
      unawaited(
        NativeFileBridge.cleanupStagedUploads(<String>[existing.localPath]),
      );
    }
    if (!ref.mounted) return;
    _replaceStatus(taskId, TransferStatus.cancelled);
  }

  /// Removes a single transfer record (cancelling it first if active).
  Future<void> remove(String taskId) async {
    final existing = state.value?.where((t) => t.id == taskId).firstOrNull;
    final repository = ref.read(coreRepositoryProvider);
    await repository.removeTransfer(taskId);
    if (existing != null && existing.direction == TransferDirection.upload) {
      unawaited(
        NativeFileBridge.cleanupStagedUploads(<String>[existing.localPath]),
      );
    }
    if (!ref.mounted) return;
    final current = state.value ?? const <TransferTask>[];
    final next = current.where((t) => t.id != taskId).toList(growable: false);
    state = AsyncValue<List<TransferTask>>.data(next);
    _syncForegroundService(next);
  }

  /// Clears all completed, failed, and cancelled transfer records.
  Future<void> clearCompleted() async {
    final repository = ref.read(coreRepositoryProvider);
    await repository.clearTransfers();
    if (!ref.mounted) return;
    final current = state.value ?? const <TransferTask>[];
    final next = current
        .where((t) => !t.status.isTerminal)
        .toList(growable: false);
    state = AsyncValue<List<TransferTask>>.data(next);
    _syncForegroundService(next);
  }

  void _prependTask(TransferTask task) {
    final current = state.value ?? const <TransferTask>[];
    final next = <TransferTask>[
      task,
      ...current.where((existing) => existing.id != task.id),
    ];
    state = AsyncValue<List<TransferTask>>.data(next);
    _syncForegroundService(next);
  }

  void _replaceStatus(String taskId, TransferStatus status) {
    final current = state.value ?? const <TransferTask>[];
    final next = <TransferTask>[
      for (final task in current)
        if (task.id == taskId)
          TransferTask(
            id: task.id,
            serverId: task.serverId,
            direction: task.direction,
            remotePath: task.remotePath,
            localPath: task.localPath,
            fileName: task.fileName,
            totalBytes: task.totalBytes,
            transferredBytes: task.transferredBytes,
            status: status,
            errorMessage: task.errorMessage,
            etag: task.etag,
            createdAt: task.createdAt,
            updatedAt: task.updatedAt,
          )
        else
          task,
    ];
    state = AsyncValue<List<TransferTask>>.data(next);
    _syncForegroundService(next);
  }

  void _applyEvent(TransferProgressEvent event) {
    final current = state.value;
    if (current == null) return;
    var matched = false;
    String? completedUploadLocalPath;
    final next = <TransferTask>[
      for (final task in current)
        if (task.id == event.taskId)
          () {
            matched = true;
            if (task.direction == TransferDirection.upload &&
                !task.status.isTerminal &&
                event.status.isTerminal) {
              completedUploadLocalPath = task.localPath;
            }
            return TransferTask(
              id: task.id,
              serverId: task.serverId,
              direction: task.direction,
              remotePath: task.remotePath,
              localPath: task.localPath,
              fileName: task.fileName,
              totalBytes: event.totalBytes > 0
                  ? event.totalBytes
                  : task.totalBytes,
              transferredBytes: event.transferredBytes,
              status: event.status,
              errorMessage: event.errorMessage ?? task.errorMessage,
              etag: task.etag,
              createdAt: task.createdAt,
              updatedAt: task.updatedAt,
            );
          }()
        else
          task,
    ];
    if (!matched) return;
    if (completedUploadLocalPath != null) {
      unawaited(
        NativeFileBridge.cleanupStagedUploads(<String>[
          completedUploadLocalPath!,
        ]),
      );
    }
    ref
        .read(transferSpeedsProvider.notifier)
        .update(event.taskId, event.speedBytesPerSec, event.status);
    state = AsyncValue<List<TransferTask>>.data(next);
    _syncForegroundService(next);
  }

  void _syncForegroundService(List<TransferTask> tasks) {
    final active = tasks
        .where(
          (t) =>
              t.status == TransferStatus.running ||
              t.status == TransferStatus.pending,
        )
        .toList(growable: false);
    if (active.isEmpty) {
      if (_fgsActive) {
        _fgsActive = false;
        _lastFgsActiveCount = 0;
        unawaited(AndroidPlatformBridge.stopTransferNotification());
      }
      return;
    }

    final now = DateTime.now();
    if (_fgsActive &&
        active.length == _lastFgsActiveCount &&
        now.difference(_lastFgsUpdate).inMilliseconds < 500) {
      return;
    }

    var totalBytes = 0;
    var transferredBytes = 0;
    for (final task in active) {
      if (task.totalBytes > 0) {
        totalBytes += task.totalBytes;
        transferredBytes += task.transferredBytes.clamp(0, task.totalBytes);
      }
    }
    final progress = totalBytes > 0
        ? ((transferredBytes * 100) ~/ totalBytes).clamp(0, 100)
        : -1;
    final title = active.length == 1
        ? active.first.fileName
        : 'Orbis · ${active.length} active transfers';

    _fgsActive = true;
    _lastFgsActiveCount = active.length;
    _lastFgsUpdate = now;
    unawaited(
      AndroidPlatformBridge.updateTransferNotification(
        title: title,
        activeCount: active.length,
        progress: progress,
      ),
    );
  }
}

/// The transfer queue.
final transferListProvider =
    AsyncNotifierProvider<TransferListNotifier, List<TransferTask>>(
      TransferListNotifier.new,
    );

/// Derived active transfer count (`running` + `pending`) so shell chrome
/// (navigation badges, status bar, sidebar) never rebuilds on progress ticks.
final runningTransferCountProvider = Provider<int>((ref) {
  return ref.watch(
    transferListProvider.select((value) {
      final tasks = value.value;
      if (tasks == null) return 0;
      var count = 0;
      for (final task in tasks) {
        if (task.status == TransferStatus.running ||
            task.status == TransferStatus.pending) {
          count += 1;
        }
      }
      return count;
    }),
  );
});

/// Terminal-state helper shared by the queue and the transfer panel.
extension TransferStatusX on TransferStatus {
  bool get isTerminal =>
      this == TransferStatus.completed ||
      this == TransferStatus.failed ||
      this == TransferStatus.cancelled;
}

/// Whether the desktop transfer drawer is open.
class TransferDrawerNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  /// Toggles the drawer.
  void toggle() => state = !state;

  /// Sets the drawer state explicitly.
  void setOpen(bool open) => state = open;
}

/// Desktop transfer drawer visibility.
final transferDrawerProvider = NotifierProvider<TransferDrawerNotifier, bool>(
  TransferDrawerNotifier.new,
);
