import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/src/rust/models.dart';

/// Progress events of the Rust transfer engine.
final transferProgressStreamProvider = StreamProvider<TransferProgressEvent>((
  ref,
) {
  return ref.watch(coreRepositoryProvider).subscribeTransferProgress();
});

/// The transfer queue, kept in sync with the engine's progress stream.
class TransferListNotifier extends AsyncNotifier<List<TransferTask>> {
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
    return repository.listTransfers();
  }

  /// Re-reads the queue.
  Future<void> reload() async {
    final repository = ref.read(coreRepositoryProvider);
    final tasks = await AsyncValue.guard(repository.listTransfers);
    if (!ref.mounted) return;
    state = tasks;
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
    state = AsyncValue<List<TransferTask>>.data(<TransferTask>[
      for (final task in current)
        if (task.id == taskId) updated else task,
    ]);
    return updated;
  }

  /// Configures the global transfer speed limit in bytes/sec (`0` = unlimited).
  Future<void> setSpeedLimit(int bytesPerSec) {
    return ref.read(coreRepositoryProvider).setTransferSpeedLimit(bytesPerSec);
  }

  /// Cancels a task.
  Future<void> cancel(String taskId) async {
    final repository = ref.read(coreRepositoryProvider);
    await repository.cancelTransfer(taskId);
    if (!ref.mounted) return;
    _replaceStatus(taskId, TransferStatus.cancelled);
  }

  /// Removes a single transfer record (cancelling it first if active).
  Future<void> remove(String taskId) async {
    final repository = ref.read(coreRepositoryProvider);
    await repository.removeTransfer(taskId);
    if (!ref.mounted) return;
    final current = state.value ?? const <TransferTask>[];
    state = AsyncValue<List<TransferTask>>.data(
      current.where((t) => t.id != taskId).toList(growable: false),
    );
  }

  /// Clears all completed, failed, and cancelled transfer records.
  Future<void> clearCompleted() async {
    final repository = ref.read(coreRepositoryProvider);
    await repository.clearTransfers();
    if (!ref.mounted) return;
    final current = state.value ?? const <TransferTask>[];
    state = AsyncValue<List<TransferTask>>.data(
      current.where((t) => !t.status.isTerminal).toList(growable: false),
    );
  }

  void _prependTask(TransferTask task) {
    final current = state.value ?? const <TransferTask>[];
    state = AsyncValue<List<TransferTask>>.data(<TransferTask>[
      task,
      ...current.where((existing) => existing.id != task.id),
    ]);
  }

  void _replaceStatus(String taskId, TransferStatus status) {
    final current = state.value ?? const <TransferTask>[];
    state = AsyncValue<List<TransferTask>>.data(<TransferTask>[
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
    ]);
  }

  void _applyEvent(TransferProgressEvent event) {
    final current = state.value;
    if (current == null) return;
    var matched = false;
    final next = <TransferTask>[
      for (final task in current)
        if (task.id == event.taskId)
          () {
            matched = true;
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
    state = AsyncValue<List<TransferTask>>.data(next);
  }
}

/// The transfer queue.
final transferListProvider =
    AsyncNotifierProvider<TransferListNotifier, List<TransferTask>>(
      TransferListNotifier.new,
    );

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
