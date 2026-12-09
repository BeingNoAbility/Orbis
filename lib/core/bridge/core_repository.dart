import 'dart:typed_data';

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

  /// Persists a user-defined display ordering for configured sites.
  Future<void> reorderServers(List<String> orderedIds);

  /// Hydrates an OpenList JWT session token into Rust's in-memory vault.
  Future<void> setServerAuthToken({
    required String serverId,
    required String token,
  });

  /// Hydrates an optional Base32 / `otpauth://` TOTP secret into Rust's in-memory vault.
  Future<void> setServerTotpSecret({
    required String serverId,
    required String totpSecret,
  });

  /// Submits an explicit 6-digit OpenList 2FA OTP code and returns the freshly minted JWT.
  Future<String> submitServer2fa({
    required String serverId,
    required String otpCode,
  });

  /// Hydrates a site's password into Rust's in-memory secret vault (never stored in SQLite).
  Future<void> setServerSecret({
    required String serverId,
    required String password,
  });

  /// Hydrates the 64-hex (32-byte) OS-Keychain encryption key for folder passwords.
  Future<void> setFolderVaultKey(String hexKey);

  /// Removes a site's password from Rust's in-memory secret vault.
  Future<void> clearServerSecret(String serverId);

  /// Verifies credentials/connectivity of a candidate configuration.
  Future<Capabilities> testServerConnection(ServerConfig config);

  /// Verifies credentials/connectivity with optional 2FA OTP code or TOTP secret,
  /// returning protocol capabilities plus any newly minted OpenList JWT.
  Future<ServerConnectionTestResult> testServerConnectionWithOtp(
    ServerConfig config, {
    String? otpCode,
    String? totpSecret,
  });

  /// Queries total/used/free storage capacity for a local volume, OpenList site,
  /// or RFC 4331 WebDAV quota endpoint (`null` when unsupported).
  Future<StorageSpaceInfo?> getStorageSpace(String serverId, {String? path});

  /// Resolves effective permissions for a configured site (or local directory [path]).
  Future<AccountPermissions> getServerPermissions(
    String serverId, {
    String? path,
  });

  /// Resolves a shareable remote link (OpenList signed direct URL or WebDAV URL).
  Future<ShareLinkInfo> resolveShareLink({
    required String serverId,
    required String path,
    String? password,
  });

  /// Lists server-side offline download tools available on an OpenList site.
  Future<List<String>> listOfflineDownloadTools(String serverId);

  /// Submits one or more URLs to server-side OpenList offline download.
  Future<List<OfflineDownloadTask>> addOfflineDownload({
    required String serverId,
    required String path,
    required List<String> urls,
    required String tool,
    required String deletePolicy,
  });

  /// Lists active and completed OpenList offline download tasks.
  Future<List<OfflineDownloadTask>> listOfflineTasks(String serverId);

  /// Cancels an active OpenList offline download task.
  Future<void> cancelOfflineTask({
    required String serverId,
    required String tid,
  });

  /// Deletes a completed/failed OpenList offline download task record.
  Future<void> deleteOfflineTask({
    required String serverId,
    required String tid,
  });

  /// Retries a failed OpenList offline download task.
  Future<void> retryOfflineTask({
    required String serverId,
    required String tid,
  });

  /// Clears all completed OpenList offline download task records.
  Future<void> clearDoneOfflineTasks(String serverId);

  /// Discovers quick-access local folders and mounted drives on the host OS.
  List<LocalRootEntry> listLocalRoots();

  /// Unified 4-way Copy / Move router across Local, Same-Site, and Cross-Site storage.
  Future<List<TransferTask>> transferItems({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
    required bool isMove,
  });

  /// Probes destination collisions before executing a copy, move, paste,
  /// split-pane transfer, or upload.
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  });

  /// Executes a unified 4-way Copy / Move with per-item conflict resolutions.
  Future<List<TransferTask>> transferItemsResolved({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  });

  /// Sorts entries off the UI thread using Windows Explorer-style natural +
  /// locale-aware rules (ICU4X numeric ordering + Chinese Pinyin / native collation).
  Future<List<FileEntry>> sortFileEntriesAsync({
    required List<FileEntry> entries,
    required String sortBy,
    required bool ascending,
    String? locale,
  });

  /// Batch-classifies entry names off the UI thread into natural `'A'`..`'Z'`
  /// (Latin, Pinyin, Japanese Kana Romaji) or `'#'` buckets via Rust ICU4X.
  Future<List<String>> classifyEntryBucketsAsync(List<String> names);

  /// Sorts entries using Windows Explorer-style natural + locale-aware rules
  /// (ICU4X numeric ordering + Chinese Pinyin / native locale collation).
  List<FileEntry> sortFileEntries({
    required List<FileEntry> entries,
    required String sortBy,
    required bool ascending,
    String? locale,
  });

  /// Batch-classifies entry names into natural `'A'`..`'Z'` (Latin, Pinyin,
  /// Japanese Kana Romaji) or `'#'` buckets via Rust ICU4X.
  List<String> classifyEntryBuckets(List<String> names);

  /// Lists one directory page.
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  });

  /// Streams SWR background directory refresh events from the Rust core.
  Stream<DirUpdatedEvent> subscribeDirUpdates();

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

  /// Copies one or more items (files or folders) server-side into [dstDir].
  Future<void> copyItems({
    required String serverId,
    required String srcDir,
    required String dstDir,
    required List<String> names,
  });

  /// Moves one or more items (files or folders) server-side into [dstDir].
  Future<void> moveItems({
    required String serverId,
    required String srcDir,
    required String dstDir,
    required List<String> names,
  });

  /// Resolves a loopback URL that the player can consume.
  Future<String> resolvePlaybackUrl({
    required String serverId,
    required String path,
    String? password,
  });

  /// Resolves a lightweight zero-cache loopback URL for thumbnails, inline gallery
  /// previews, PDF Range access, or sidecar subtitles (isolated from Media cache).
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  });

  /// Resolves a lightweight local cover image (`folder.jpg`, `poster.jpg`,
  /// `cover.png`, `backdrop.jpg`, `fanart.jpg`) inside [dirPath] with zero scraping.
  Future<String?> resolveFolderCover({
    required String serverId,
    required String dirPath,
  });

  /// Configures the local proxy's per-session memory cap (e.g. 16 MiB on TV).
  Future<void> setProxyMemoryCap(int maxCacheBytes);

  /// Peeks a remote ZIP/CBZ archive's entries over HTTP Range.
  Future<List<ArchiveEntryInfo>> peekArchive({
    required String serverId,
    required String remotePath,
    String? password,
  });

  /// Extracts one entry from a remote ZIP/CBZ archive over HTTP Range.
  Future<Uint8List> extractArchiveEntry({
    required String serverId,
    required String remotePath,
    required String entryName,
    String? password,
  });

  /// Starts an ephemeral LAN QR pairing server for Android TV.
  Future<PairingSessionInfo> startTvPairing();

  /// Immediately shuts down any active TV LAN QR pairing HTTP listener.
  Future<void> stopTvPairing();

  /// Atomically takes a newly paired TV site from Rust RAM so Flutter can store
  /// its password in the OS Keychain.
  Future<ServerConfig?> takePairedTvServer();

  /// Queues a download.
  Future<TransferTask> enqueueDownload({
    required String serverId,
    required String remotePath,
    required String localPath,
  });

  /// Queues a zero-copy streaming upload.
  Future<TransferTask> enqueueUpload({
    required String serverId,
    required String localPath,
    required String remotePath,
  });

  /// Pauses an active transfer while preserving `.part` checkpoints.
  Future<void> pauseTransfer(String taskId);

  /// Resumes a paused or failed download from its verified checkpoints.
  Future<TransferTask> resumeTransfer(String taskId);

  /// Sets a global transfer speed limit in bytes/second (`0` = unlimited).
  Future<void> setTransferSpeedLimit(int bytesPerSec);

  /// Lists the transfer queue.
  Future<List<TransferTask>> listTransfers();

  /// Cancels a transfer.
  Future<void> cancelTransfer(String taskId);

  /// Deletes a single transfer task record from the queue/history.
  Future<void> removeTransfer(String taskId);

  /// Clears all completed, failed, and cancelled transfer records.
  Future<void> clearTransfers();

  /// Progress events of running transfers.
  Stream<TransferProgressEvent> subscribeTransferProgress();

  /// Persists a resume position.
  Future<void> savePlaybackProgress(PlaybackProgress progress);

  /// Reads a resume position.
  Future<PlaybackProgress?> getPlaybackProgress({
    required String serverId,
    required String remotePath,
  });

  /// Lists recently played items for Continue Watching surfaces.
  Future<List<PlaybackProgress>> listRecentPlaybackProgress({
    required String serverId,
    int limit = 12,
  });

  /// Returns SQLite directory cache and in-memory archive cache statistics.
  Future<CacheStats> getCacheStats();

  /// Clears all SQLite `dir_cache` rows without touching sites, history, or transfers.
  Future<int> clearDirCache();

  /// Clears all cached remote archive central directories from RAM.
  Future<int> clearArchiveCache();

  /// Resolves smart external-app launch metadata (direct URL passthrough vs
  /// desktop proxy fallback vs local file path).
  Future<ExternalLaunchTarget> resolveExternalLaunchTarget({
    required String serverId,
    required String path,
    String? password,
  });

  /// Returns the live status of the Desktop Local OpenList sidecar engine.
  Future<LocalOpenListStatus> getLocalOpenListStatus();

  /// Downloads, verifies (MD5), and installs the official OpenList binary.
  Future<LocalOpenListStatus> installLocalOpenList({String? mirrorPrefix});

  /// Imports a user-supplied local `openlist` executable or release archive.
  Future<LocalOpenListStatus> importLocalOpenListBinary(String sourcePath);

  /// Starts the managed Local OpenList sidecar (bootstrapping admin password on first run).
  Future<LocalOpenListStartResult> startLocalOpenList();

  /// Gracefully stops the running Local OpenList sidecar process.
  Future<LocalOpenListStatus> stopLocalOpenList();

  /// Updates sidecar settings (port, LAN bind, auto-start, mirror prefix).
  Future<LocalOpenListStatus> updateLocalOpenListConfig(
    LocalOpenListConfigPatch patch,
  );

  /// Resets the managed Local OpenList admin password and returns the new secret.
  Future<String> resetLocalOpenListAdminPassword();

  /// Stops and removes the managed Local OpenList binary (optionally clearing `data/`).
  Future<LocalOpenListStatus> uninstallLocalOpenList({bool removeData = false});

  /// Streams real-time sidecar lifecycle & download progress updates.
  Stream<LocalOpenListStatus> subscribeLocalOpenListEvents();
}
