import 'dart:typed_data';

import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/src/rust/api/core_api.dart' as rust;
import 'package:orbis/src/rust/models.dart';

/// Production implementation: thin delegation to the generated FRB bindings.
class RustCoreRepository implements CoreRepository {
  /// Creates the repository. Stateless — safe to construct more than once.
  const RustCoreRepository();

  @override
  Future<void> initCore(String dataDir) => rust.initCore(dataDir: dataDir);

  @override
  Future<List<ServerConfig>> listServers() => rust.listServers();

  @override
  Future<ServerConfig> upsertServer(ServerConfig config) =>
      rust.upsertServer(config: config);

  @override
  Future<void> deleteServer(String serverId) =>
      rust.deleteServer(serverId: serverId);

  @override
  Future<void> setServerSecret({
    required String serverId,
    required String password,
  }) => rust.setServerSecret(serverId: serverId, password: password);

  @override
  Future<void> clearServerSecret(String serverId) =>
      rust.clearServerSecret(serverId: serverId);

  @override
  Future<Capabilities> testServerConnection(ServerConfig config) =>
      rust.testServerConnection(config: config);

  @override
  List<FileEntry> sortFileEntries({
    required List<FileEntry> entries,
    required String sortBy,
    required bool ascending,
    String? locale,
  }) => rust.sortFileEntries(
    entries: entries,
    sortBy: sortBy,
    ascending: ascending,
    locale: locale,
  );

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
  Stream<DirUpdatedEvent> subscribeDirUpdates() => rust.subscribeDirUpdates();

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
      rust.subscribeTransferProgress();

  @override
  Future<void> savePlaybackProgress(PlaybackProgress progress) =>
      rust.savePlaybackProgress(progress: progress);

  @override
  Future<PlaybackProgress?> getPlaybackProgress({
    required String serverId,
    required String remotePath,
  }) => rust.getPlaybackProgress(serverId: serverId, remotePath: remotePath);
}
