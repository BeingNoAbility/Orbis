import 'package:orbis/src/rust/models.dart';

/// Protocol-agnostic façade over the Rust core.
///
/// The UI layer never imports `rust/api/core_api.dart` directly: every widget
/// goes through this interface, which is what lets the whole widget test suite
/// run headless against [FakeCoreRepository] with no native `.so` present.
abstract interface class CoreRepository {
  /// Initializes the native core with its data directory.
  Future<void> initCore(String dataDir);

  /// Lists configured sites.
  Future<List<ServerConfig>> listServers();

  /// Inserts or updates a site.
  Future<ServerConfig> upsertServer(ServerConfig config);

  /// Deletes a site and everything cascading from it.
  Future<void> deleteServer(String serverId);

  /// Verifies credentials/connectivity of a candidate configuration.
  Future<Capabilities> testServerConnection(ServerConfig config);

  /// Lists one directory page.
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  });

  /// Runs a server-side search.
  Future<DirPage> searchFiles({
    required String serverId,
    required String parent,
    required String keyword,
    required int page,
    required int perPage,
  });

  /// Creates a folder.
  Future<void> createFolder({required String serverId, required String path});

  /// Renames an item inside its parent directory.
  Future<void> renameItem({
    required String serverId,
    required String path,
    required String newName,
  });

  /// Deletes several items from one directory.
  Future<void> deleteItems({
    required String serverId,
    required String dirPath,
    required List<String> names,
  });

  /// Resolves a loopback URL that the player can consume.
  Future<String> resolvePlaybackUrl({
    required String serverId,
    required String path,
    String? password,
  });

  /// Queues a download.
  Future<TransferTask> enqueueDownload({
    required String serverId,
    required String remotePath,
    required String localPath,
  });

  /// Lists the transfer queue.
  Future<List<TransferTask>> listTransfers();

  /// Cancels a transfer.
  Future<void> cancelTransfer(String taskId);

  /// Progress events of running transfers.
  Stream<TransferProgressEvent> subscribeTransferProgress();

  /// Persists a resume position.
  Future<void> savePlaybackProgress(PlaybackProgress progress);

  /// Reads a resume position.
  Future<PlaybackProgress?> getPlaybackProgress({
    required String serverId,
    required String remotePath,
  });
}
