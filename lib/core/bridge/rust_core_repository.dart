import 'dart:async';
import 'dart:typed_data';

import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/src/rust/api/core_api.dart' as rust;
import 'package:orbis/src/rust/models.dart';

/// Lifecycle-managed broadcast relay over an FRB `StreamSink` stream.
///
/// Subscribes lazily when the first Dart listener attaches, cancels the
/// underlying FRB subscription and releases the controller when the last
/// listener cancels (`onCancel`), and resubscribes cleanly on the next listen.
class _ManagedFrbBroadcastStream<T> {
  _ManagedFrbBroadcastStream(this._openUpstream);

  final Stream<T> Function() _openUpstream;
  StreamController<T>? _controller;
  StreamSubscription<T>? _subscription;

  Stream<T> get stream {
    final existing = _controller;
    if (existing != null && !existing.isClosed) {
      return existing.stream;
    }
    late final StreamController<T> controller;
    controller = StreamController<T>.broadcast(
      onCancel: () {
        if (identical(_controller, controller)) {
          _controller = null;
        }
        final cancelFuture = _subscription?.cancel();
        _subscription = null;
        if (cancelFuture != null) {
          unawaited(cancelFuture);
        }
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      },
    );
    _controller = controller;
    _subscription = _openUpstream().listen(
      (event) {
        if (!controller.isClosed) {
          controller.add(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      },
      onDone: () {
        if (identical(_controller, controller)) {
          _controller = null;
        }
        _subscription = null;
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      },
    );
    return controller.stream;
  }

  Future<void> reset() async {
    final controller = _controller;
    _controller = null;
    final cancelFuture = _subscription?.cancel();
    _subscription = null;
    if (cancelFuture != null) {
      await cancelFuture;
    }
    if (controller != null && !controller.isClosed) {
      await controller.close();
    }
  }
}

/// Production implementation: thin delegation to the generated FRB bindings.
class RustCoreRepository implements CoreRepository {
  /// Creates the repository. Stateless — safe to construct more than once.
  const RustCoreRepository();

  static final _ManagedFrbBroadcastStream<TransferProgressEvent>
  _transferStream = _ManagedFrbBroadcastStream<TransferProgressEvent>(
    rust.subscribeTransferProgress,
  );
  static final _ManagedFrbBroadcastStream<DirUpdatedEvent> _dirUpdatesStream =
      _ManagedFrbBroadcastStream<DirUpdatedEvent>(rust.subscribeDirUpdates);
  static final _ManagedFrbBroadcastStream<LocalOpenListStatus> _sidecarStream =
      _ManagedFrbBroadcastStream<LocalOpenListStatus>(
        rust.subscribeLocalOpenlistEvents,
      );

  @override
  Future<void> initCore(String dataDir) => rust.initCore(dataDir: dataDir);

  @override
  Future<void> shutdownCore() async {
    await rust.shutdownCore();
    await Future.wait(<Future<void>>[
      _transferStream.reset(),
      _dirUpdatesStream.reset(),
      _sidecarStream.reset(),
    ]);
  }

  @override
  Future<List<ServerConfig>> listServers() => rust.listServers();

  @override
  Future<ServerConfig> upsertServer(ServerConfig config) =>
      rust.upsertServer(config: config);

  @override
  Future<void> deleteServer(String serverId) =>
      rust.deleteServer(serverId: serverId);

  @override
  Future<void> reorderServers(List<String> orderedIds) =>
      rust.reorderServers(orderedIds: orderedIds);

  @override
  Future<void> setServerAuthToken({
    required String serverId,
    required String token,
  }) => rust.setServerAuthToken(serverId: serverId, token: token);

  @override
  Future<void> setServerTotpSecret({
    required String serverId,
    required String totpSecret,
  }) => rust.setServerTotpSecret(serverId: serverId, totpSecret: totpSecret);

  @override
  Future<String> submitServer2fa({
    required String serverId,
    required String otpCode,
  }) => rust.submitServer2Fa(serverId: serverId, otpCode: otpCode);

  @override
  Future<void> setServerSecret({
    required String serverId,
    required String password,
  }) => rust.setServerSecret(serverId: serverId, password: password);

  @override
  Future<void> setFolderVaultKey(String hexKey) =>
      rust.setFolderVaultKey(hexKey: hexKey);

  @override
  Future<void> clearServerSecret(String serverId) =>
      rust.clearServerSecret(serverId: serverId);

  @override
  Future<Capabilities> testServerConnection(ServerConfig config) =>
      rust.testServerConnection(config: config);

  @override
  Future<ServerConnectionTestResult> testServerConnectionWithOtp(
    ServerConfig config, {
    String? otpCode,
    String? totpSecret,
  }) => rust.testServerConnectionWithOtp(
    config: config,
    otpCode: otpCode,
    totpSecret: totpSecret,
  );

  @override
  Future<StorageSpaceInfo?> getStorageSpace(String serverId, {String? path}) =>
      rust.getStorageSpace(serverId: serverId, path: path);

  @override
  Future<AccountPermissions> getServerPermissions(
    String serverId, {
    String? path,
  }) => rust.getServerPermissions(serverId: serverId, path: path);

  @override
  Future<ShareLinkInfo> resolveShareLink({
    required String serverId,
    required String path,
    String? password,
  }) =>
      rust.resolveShareLink(serverId: serverId, path: path, password: password);

  @override
  Future<List<String>> listOfflineDownloadTools(String serverId) =>
      rust.listOfflineDownloadTools(serverId: serverId);

  @override
  Future<List<OfflineDownloadTask>> addOfflineDownload({
    required String serverId,
    required String path,
    required List<String> urls,
    required String tool,
    required String deletePolicy,
  }) => rust.addOfflineDownload(
    serverId: serverId,
    path: path,
    urls: urls,
    tool: tool,
    deletePolicy: deletePolicy,
  );

  @override
  Future<List<OfflineDownloadTask>> listOfflineTasks(String serverId) =>
      rust.listOfflineTasks(serverId: serverId);

  @override
  Future<void> cancelOfflineTask({
    required String serverId,
    required String tid,
  }) => rust.cancelOfflineTask(serverId: serverId, tid: tid);

  @override
  Future<void> deleteOfflineTask({
    required String serverId,
    required String tid,
  }) => rust.deleteOfflineTask(serverId: serverId, tid: tid);

  @override
  Future<void> retryOfflineTask({
    required String serverId,
    required String tid,
  }) => rust.retryOfflineTask(serverId: serverId, tid: tid);

  @override
  Future<void> clearDoneOfflineTasks(String serverId) =>
      rust.clearDoneOfflineTasks(serverId: serverId);

  @override
  Future<List<LocalRootEntry>> listLocalRoots() => rust.listLocalRoots();

  @override
  Future<List<TransferTask>> transferItems({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
    required bool isMove,
  }) => rust.transferItems(
    srcServerId: srcServerId,
    srcDir: srcDir,
    dstServerId: dstServerId,
    dstDir: dstDir,
    names: names,
    isMove: isMove,
  );

  @override
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  }) => rust.probeTransferConflicts(
    srcServerId: srcServerId,
    srcDir: srcDir,
    dstServerId: dstServerId,
    dstDir: dstDir,
    names: names,
  );

  @override
  Future<List<TransferTask>> transferItemsResolved({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  }) => rust.transferItemsResolved(
    srcServerId: srcServerId,
    srcDir: srcDir,
    dstServerId: dstServerId,
    dstDir: dstDir,
    items: items,
    isMove: isMove,
  );

  @override
  Future<List<FileEntry>> sortFileEntriesAsync({
    required List<FileEntry> entries,
    required String sortBy,
    required bool ascending,
    String? locale,
  }) => rust.sortFileEntriesAsync(
    entries: entries,
    sortBy: sortBy,
    ascending: ascending,
    locale: locale,
  );

  @override
  Future<List<String>> classifyEntryBucketsAsync(List<String> names) =>
      rust.classifyEntryBucketsAsync(names: names);

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) => rust.listDirectory(
    serverId: serverId,
    path: path,
    page: page,
    perPage: perPage,
    refresh: refresh,
    password: password,
  );

  @override
  Stream<DirUpdatedEvent> subscribeDirUpdates() => _dirUpdatesStream.stream;

  @override
  Future<DirPage> searchFiles({
    required String serverId,
    required String parent,
    required String keyword,
    required int page,
    required int perPage,
  }) => rust.searchFiles(
    serverId: serverId,
    parent: parent,
    keyword: keyword,
    page: page,
    perPage: perPage,
  );

  @override
  Future<void> createFolder({required String serverId, required String path}) =>
      rust.createFolder(serverId: serverId, path: path);

  @override
  Future<void> renameItem({
    required String serverId,
    required String path,
    required String newName,
  }) => rust.renameItem(serverId: serverId, path: path, newName: newName);

  @override
  Future<void> deleteItems({
    required String serverId,
    required String dirPath,
    required List<String> names,
  }) => rust.deleteItems(serverId: serverId, dirPath: dirPath, names: names);

  @override
  Future<void> copyItems({
    required String serverId,
    required String srcDir,
    required String dstDir,
    required List<String> names,
  }) => rust.copyItems(
    serverId: serverId,
    srcDir: srcDir,
    dstDir: dstDir,
    names: names,
  );

  @override
  Future<void> moveItems({
    required String serverId,
    required String srcDir,
    required String dstDir,
    required List<String> names,
  }) => rust.moveItems(
    serverId: serverId,
    srcDir: srcDir,
    dstDir: dstDir,
    names: names,
  );

  @override
  Future<String> resolvePlaybackUrl({
    required String serverId,
    required String path,
    String? password,
  }) => rust.resolvePlaybackUrl(
    serverId: serverId,
    path: path,
    password: password,
  );

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) => rust.resolvePassthroughUrl(
    serverId: serverId,
    path: path,
    password: password,
  );

  @override
  Future<String?> resolveFolderCover({
    required String serverId,
    required String dirPath,
  }) => rust.resolveFolderCover(serverId: serverId, dirPath: dirPath);

  @override
  Future<void> setProxyMemoryCap(int maxCacheBytes) =>
      rust.setProxyMemoryCap(maxCacheBytes: maxCacheBytes);

  @override
  Future<List<ArchiveEntryInfo>> peekArchive({
    required String serverId,
    required String remotePath,
    String? password,
  }) => rust.peekArchive(
    serverId: serverId,
    remotePath: remotePath,
    password: password,
  );

  @override
  Future<Uint8List> extractArchiveEntry({
    required String serverId,
    required String remotePath,
    required String entryName,
    String? password,
  }) => rust.extractArchiveEntry(
    serverId: serverId,
    remotePath: remotePath,
    entryName: entryName,
    password: password,
  );

  @override
  Future<PairingSessionInfo> startTvPairing() => rust.startTvPairing();

  @override
  Future<void> stopTvPairing() => rust.stopTvPairing();

  @override
  Future<ServerConfig?> takePairedTvServer() => rust.takePairedTvServer();

  @override
  Future<TransferTask> enqueueDownload({
    required String serverId,
    required String remotePath,
    required String localPath,
  }) => rust.enqueueDownload(
    serverId: serverId,
    remotePath: remotePath,
    localPath: localPath,
  );

  @override
  Future<TransferTask> enqueueUpload({
    required String serverId,
    required String localPath,
    required String remotePath,
  }) => rust.enqueueUpload(
    serverId: serverId,
    localPath: localPath,
    remotePath: remotePath,
  );

  @override
  Future<void> pauseTransfer(String taskId) =>
      rust.pauseTransfer(taskId: taskId);

  @override
  Future<TransferTask> resumeTransfer(String taskId) =>
      rust.resumeTransfer(taskId: taskId);

  @override
  Future<void> setTransferSpeedLimit(int bytesPerSec) =>
      rust.setTransferSpeedLimit(bytesPerSec: bytesPerSec);

  @override
  Future<List<TransferTask>> listTransfers() => rust.listTransfers();

  @override
  Future<void> cancelTransfer(String taskId) =>
      rust.cancelTransfer(taskId: taskId);

  @override
  Future<void> removeTransfer(String taskId) =>
      rust.removeTransfer(taskId: taskId);

  @override
  Future<void> clearTransfers() => rust.clearTransfers();

  @override
  Stream<TransferProgressEvent> subscribeTransferProgress() =>
      _transferStream.stream;

  @override
  Future<void> savePlaybackProgress(PlaybackProgress progress) =>
      rust.savePlaybackProgress(progress: progress);

  @override
  Future<PlaybackProgress?> getPlaybackProgress({
    required String serverId,
    required String remotePath,
  }) => rust.getPlaybackProgress(serverId: serverId, remotePath: remotePath);

  @override
  Future<List<PlaybackProgress>> listRecentPlaybackProgress({
    required String serverId,
    int limit = 12,
  }) => rust.listRecentPlaybackProgress(serverId: serverId, limit: limit);

  @override
  Future<CacheStats> getCacheStats() => rust.getCacheStats();

  @override
  Future<int> clearDirCache() => rust.clearDirCache();

  @override
  Future<int> clearArchiveCache() => rust.clearArchiveCache();

  @override
  Future<ExternalLaunchTarget> resolveExternalLaunchTarget({
    required String serverId,
    required String path,
    String? password,
  }) => rust.resolveExternalLaunchTarget(
    serverId: serverId,
    path: path,
    password: password,
  );

  @override
  Future<LocalOpenListStatus> getLocalOpenListStatus() =>
      rust.getLocalOpenlistStatus();

  @override
  Future<LocalOpenListStatus> installLocalOpenList({String? mirrorPrefix}) =>
      rust.installLocalOpenlist(mirrorPrefix: mirrorPrefix);

  @override
  Future<LocalOpenListStatus> importLocalOpenListBinary(String sourcePath) =>
      rust.importLocalOpenlistBinary(sourcePath: sourcePath);

  @override
  Future<LocalOpenListStartResult> startLocalOpenList() =>
      rust.startLocalOpenlist();

  @override
  Future<LocalOpenListStatus> stopLocalOpenList() => rust.stopLocalOpenlist();

  @override
  Future<LocalOpenListStatus> updateLocalOpenListConfig(
    LocalOpenListConfigPatch patch,
  ) => rust.updateLocalOpenlistConfig(patch: patch);

  @override
  Future<String> resetLocalOpenListAdminPassword() =>
      rust.resetLocalOpenlistAdminPassword();

  @override
  Future<LocalOpenListStatus> uninstallLocalOpenList({
    bool removeData = false,
  }) => rust.uninstallLocalOpenlist(removeData: removeData);

  @override
  Stream<LocalOpenListStatus> subscribeLocalOpenListEvents() =>
      _sidecarStream.stream;
}
