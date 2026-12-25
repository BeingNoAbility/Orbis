import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Disk usage breakdown inside the unified Orbis cache directory.
class CacheDiskUsage {
  /// Creates a snapshot.
  const CacheDiskUsage({
    this.externalFiles = 0,
    this.externalBytes = 0,
    this.thumbnailFiles = 0,
    this.thumbnailBytes = 0,
  });

  /// Number of external-open & preview temp files on disk.
  final int externalFiles;

  /// Total bytes used by external-open & preview temp files.
  final int externalBytes;

  /// Number of cached thumbnail/cover files on disk.
  final int thumbnailFiles;

  /// Total bytes used by cached thumbnail/cover files.
  final int thumbnailBytes;

  /// Combined file count across all cache subdirectories.
  int get totalFiles => externalFiles + thumbnailFiles;

  /// Combined disk bytes across all cache subdirectories.
  int get totalBytes => externalBytes + thumbnailBytes;
}

/// Async cache-directory operations exposed through [cacheDirectoryOpsProvider]
/// so widget tests can inject a deterministic in-memory fake without real disk
/// I/O inside `FakeAsync`.
abstract interface class CacheDirectoryOps {
  /// Measures live disk occupancy across all regenerable cache categories.
  Future<CacheDiskUsage> measureDiskUsage([String? customCacheDir]);

  /// Clears external-open and preview scratch files.
  Future<int> clearExternalOpen([String? customCacheDir]);

  /// Clears disk-cached thumbnails and folder covers.
  Future<int> clearThumbnails([String? customCacheDir]);
}

/// Production OS disk-backed [CacheDirectoryOps] delegating to
/// [CacheDirectoryService].
class DiskCacheDirectoryOps implements CacheDirectoryOps {
  /// Creates the disk-backed cache operations adapter.
  const DiskCacheDirectoryOps();

  @override
  Future<CacheDiskUsage> measureDiskUsage([String? customCacheDir]) =>
      CacheDirectoryService.measureCacheDiskUsage(customCacheDir);

  @override
  Future<int> clearExternalOpen([String? customCacheDir]) =>
      CacheDirectoryService.clearExternalOpenCache(customCacheDir);

  @override
  Future<int> clearThumbnails([String? customCacheDir]) =>
      CacheDirectoryService.clearThumbnailDiskCache(customCacheDir);
}

/// Pure in-memory [CacheDirectoryOps] for deterministic headless widget tests.
class MemoryCacheDirectoryOps implements CacheDirectoryOps {
  /// Creates an in-memory cache operations fake returning [usage].
  const MemoryCacheDirectoryOps({this.usage = const CacheDiskUsage()});

  /// Snapshot returned by [measureDiskUsage].
  final CacheDiskUsage usage;

  @override
  Future<CacheDiskUsage> measureDiskUsage([String? customCacheDir]) async =>
      usage;

  @override
  Future<int> clearExternalOpen([String? customCacheDir]) async => 0;

  @override
  Future<int> clearThumbnails([String? customCacheDir]) async => 0;
}

/// Global cache directory operations provider (overridable with
/// [MemoryCacheDirectoryOps] in headless widget tests).
final cacheDirectoryOpsProvider = Provider<CacheDirectoryOps>(
  (ref) => const DiskCacheDirectoryOps(),
);

/// Pure-async cache directory management and transfer-queue staging service.
///
/// Zero synchronous filesystem calls or `Process.runSync` invocations are
/// permitted here so the UI thread never blocks on disk I/O.
abstract final class CacheDirectoryService {
  static const String _kIsolatedCustomSubdir = 'orbis_cache';
  static const String _kCacheMarkerFile = '.orbis_cache_marker';
  static const String _kExternalOpenSubdir = 'external_open';
  static const String _kThumbnailsSubdir = 'thumbnails';
  static const String _kPreviewTempSubdir = 'preview_temp';

  /// Subdirectory under the unified cache root storing bounded TV poster art.
  static const String kTvPostersSubdir = 'tv_posters';

  static String _cacheRootPath([String? customCacheDir]) {
    final trimmed = (customCacheDir ?? '').trim();
    if (trimmed.isNotEmpty) {
      // Isolate custom cache inside a dedicated `orbis_cache` subdirectory so
      // selecting an existing non-empty user folder (e.g. `~/Downloads`) can
      // never mix user files with regenerable Orbis caches.
      final cleaned = p.normalize(trimmed);
      if (p.basename(cleaned).toLowerCase() == _kIsolatedCustomSubdir) {
        return cleaned;
      }
      return p.join(cleaned, _kIsolatedCustomSubdir);
    }
    if (!kIsWeb && Platform.isLinux) {
      // Prefer XDG_CACHE_HOME/orbis or $HOME/.cache/orbis over world-writable /tmp.
      final xdgCache = (Platform.environment['XDG_CACHE_HOME'] ?? '').trim();
      if (xdgCache.isNotEmpty) {
        return p.join(xdgCache, 'orbis');
      }
      final home = (Platform.environment['HOME'] ?? '').trim();
      if (home.isNotEmpty) {
        return p.join(home, '.cache', 'orbis');
      }
    }
    return p.join(Directory.systemTemp.path, 'orbis_cache');
  }

  /// Resolves the display path of the unified Orbis cache root without
  /// performing any filesystem I/O (safe inside `build()`).
  static String effectiveCacheDirPath([String? customCacheDir]) =>
      _cacheRootPath(customCacheDir);

  /// Asynchronously ensures the unified Orbis cache root directory exists with
  /// owner-only POSIX permissions and a marker file.
  static Future<Directory> ensureCacheDir([String? customCacheDir]) async {
    final dir = Directory(_cacheRootPath(customCacheDir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
      if (!kIsWeb && (Platform.isLinux || Platform.isMacOS)) {
        try {
          await Process.run('chmod', <String>['700', dir.path]);
        } catch (error) {
          if (kDebugMode) {
            debugPrint('CacheDirectoryService.ensureCacheDir chmod: $error');
          }
        }
      }
    }
    try {
      final marker = File(p.join(dir.path, _kCacheMarkerFile));
      if (!await marker.exists()) {
        await marker.writeAsString('orbis_cache_v1\n', flush: true);
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('CacheDirectoryService.ensureCacheDir marker: $error');
      }
    }
    return dir;
  }

  /// Ensures and returns the subdirectory for external-app staged files.
  static Future<Directory> ensureExternalOpenCacheDir([
    String? customCacheDir,
  ]) async {
    final root = await ensureCacheDir(customCacheDir);
    final dir = Directory(p.join(root.path, _kExternalOpenSubdir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Ensures and returns the subdirectory for disk-cached thumbnails.
  static Future<Directory> ensureThumbnailCacheDir([
    String? customCacheDir,
  ]) async {
    final root = await ensureCacheDir(customCacheDir);
    final dir = Directory(p.join(root.path, _kThumbnailsSubdir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Ensures and returns the subdirectory for Android TV Continue Watching
  /// poster artwork (`tv_posters/`).
  static Future<Directory> ensureTvPostersCacheDir([
    String? customCacheDir,
  ]) async {
    final root = await ensureCacheDir(customCacheDir);
    final dir = Directory(p.join(root.path, kTvPostersSubdir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Ensures and returns the subdirectory for preview scratch files.
  static Future<Directory> ensurePreviewTempCacheDir([
    String? customCacheDir,
  ]) async {
    final root = await ensureCacheDir(customCacheDir);
    final dir = Directory(p.join(root.path, _kPreviewTempSubdir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Deterministic 64-bit FNV-1a hex digest stable across process restarts.
  static String _stableHashHex(String input) {
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final unit in input.codeUnits) {
      h1 ^= unit & 0xff;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 ^= (unit >> 8) ^ (unit & 0xff);
      h2 = ((h2 * 0x85ebca6b) ^ (h1 >> 7)) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  /// Returns a deterministic local cache path for staging an entry for
  /// external open without performing any filesystem I/O.
  static String tempCachePathFor({
    required String serverId,
    required String remotePath,
    required String fileName,
    String? customCacheDir,
  }) {
    final safeName = fileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final hash = _stableHashHex('$serverId\u0000$remotePath');
    return p.join(
      _cacheRootPath(customCacheDir),
      _kExternalOpenSubdir,
      '${hash}_$safeName',
    );
  }

  static Future<(int, int)> _measureDirAsync(Directory dir) async {
    if (!await dir.exists()) return (0, 0);
    var files = 0;
    var bytes = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        files += 1;
        try {
          bytes += await entity.length();
        } catch (error) {
          if (kDebugMode) {
            debugPrint('CacheDirectoryService._measureDirAsync: $error');
          }
        }
      }
    }
    return (files, bytes);
  }

  /// Measures live disk occupancy across all regenerable cache categories
  /// asynchronously on Dart's native I/O worker pool.
  static Future<CacheDiskUsage> measureCacheDiskUsage([
    String? customCacheDir,
  ]) async {
    final root = Directory(_cacheRootPath(customCacheDir));
    if (!await root.exists()) return const CacheDiskUsage();
    var extFiles = 0;
    var extBytes = 0;
    var thumbFiles = 0;
    var thumbBytes = 0;
    await for (final entity in root.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory &&
          (name == _kThumbnailsSubdir || name == kTvPostersSubdir)) {
        final (c, b) = await _measureDirAsync(entity);
        thumbFiles += c;
        thumbBytes += b;
      } else if (entity is Directory &&
          (name == _kExternalOpenSubdir || name == _kPreviewTempSubdir)) {
        final (c, b) = await _measureDirAsync(entity);
        extFiles += c;
        extBytes += b;
      }
    }
    return CacheDiskUsage(
      externalFiles: extFiles,
      externalBytes: extBytes,
      thumbnailFiles: thumbFiles,
      thumbnailBytes: thumbBytes,
    );
  }

  /// Clears external-open & preview temp files strictly inside `external_open/`
  /// and `preview_temp/` without touching `thumbnails/` or unrelated files.
  static Future<int> clearExternalOpenCache([String? customCacheDir]) async {
    final root = Directory(_cacheRootPath(customCacheDir));
    if (!await root.exists()) return 0;
    var removed = 0;
    for (final subdirName in const <String>[
      _kExternalOpenSubdir,
      _kPreviewTempSubdir,
    ]) {
      final subdir = Directory(p.join(root.path, subdirName));
      if (!await subdir.exists()) continue;
      await for (final child in subdir.list(followLinks: false)) {
        try {
          await child.delete(recursive: true);
          removed += 1;
        } catch (error) {
          if (kDebugMode) {
            debugPrint('CacheDirectoryService.clearExternalOpenCache: $error');
          }
        }
      }
    }
    return removed;
  }

  /// Clears disk-cached thumbnails/covers inside `thumbnails/` and `tv_posters/`
  /// asynchronously.
  static Future<int> clearThumbnailDiskCache([String? customCacheDir]) async {
    final rootPath = _cacheRootPath(customCacheDir);
    var removed = 0;
    for (final subdirName in const <String>[
      _kThumbnailsSubdir,
      kTvPostersSubdir,
    ]) {
      final dir = Directory(p.join(rootPath, subdirName));
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
          removed += 1;
        } catch (error) {
          if (kDebugMode) {
            debugPrint('CacheDirectoryService.clearThumbnailDiskCache: $error');
          }
        }
      }
    }
    return removed;
  }

  /// Clears all cached files inside the unified cache directory.
  /// Returns the number of deleted entries.
  static Future<int> clearTempCache([String? customCacheDir]) async {
    final ext = await clearExternalOpenCache(customCacheDir);
    final thumbs = await clearThumbnailDiskCache(customCacheDir);
    return ext + thumbs;
  }

  /// Returns `true` when [file] matches [entry]'s expected byte length and is
  /// at least as new as [entry.modifiedAt] (preventing stale cache hits when a
  /// remote file is overwritten with the exact same byte count).
  static Future<bool> isStagedFileFresh(File file, FileEntry entry) async {
    if (entry.size <= 0 || !await file.exists()) return false;
    try {
      final stat = await file.stat();
      if (stat.size != entry.size) return false;
      if (entry.modifiedAt > 0 &&
          stat.modified.millisecondsSinceEpoch < entry.modifiedAt * 1000) {
        return false;
      }
      return true;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('CacheDirectoryService.isStagedFileFresh: $error');
      }
      return false;
    }
  }

  static Future<void> _resolveMissingTask({
    required Completer<String> completer,
    required File existing,
    required FileEntry entry,
    required String localPath,
  }) async {
    if (completer.isCompleted) return;
    final exists = await existing.exists();
    final ready =
        exists && (entry.size <= 0 || await isStagedFileFresh(existing, entry));
    if (completer.isCompleted) return;
    if (ready) {
      completer.complete(localPath);
    } else {
      completer.completeError(
        StateError('Download removed from transfer queue'),
      );
    }
  }

  /// Downloads [entry] into the local temp cache **tracked inside the visible
  /// Transfer Queue**, returning the ready local file path on completion.
  static Future<String> cacheViaTransferQueue({
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
  }) async {
    final container = ProviderScope.containerOf(ref.context, listen: false);
    final customDir = container.read(appSettingsProvider).tempCacheDir;
    await ensureExternalOpenCacheDir(customDir);
    final localPath = tempCachePathFor(
      serverId: serverId,
      remotePath: entry.path,
      fileName: entry.name,
      customCacheDir: customDir,
    );
    final existing = File(localPath);
    if (await isStagedFileFresh(existing, entry)) {
      return localPath;
    }

    final repo = container.read(coreRepositoryProvider);
    final transferNotifier = container.read(transferListProvider.notifier);
    final completer = Completer<String>();
    String? taskId;
    var observedTask = false;

    void inspectTasks(List<TransferTask> tasks, {bool failIfMissing = false}) {
      if (completer.isCompleted || taskId == null) return;
      final match = tasks.where((t) => t.id == taskId).firstOrNull;
      if (match == null) {
        if (observedTask || failIfMissing) {
          unawaited(
            _resolveMissingTask(
              completer: completer,
              existing: existing,
              entry: entry,
              localPath: localPath,
            ),
          );
        }
        return;
      }
      observedTask = true;
      switch (match.status) {
        case TransferStatus.completed:
          completer.complete(localPath);
        case TransferStatus.failed:
          completer.completeError(
            StateError(match.errorMessage ?? 'Download failed'),
          );
        case TransferStatus.cancelled:
          completer.completeError(StateError('Download cancelled'));
        case TransferStatus.pending:
        case TransferStatus.running:
        case TransferStatus.paused:
          break;
      }
    }

    final subscription = container.listen<AsyncValue<List<TransferTask>>>(
      transferListProvider,
      (_, next) {
        final tasks = next.value;
        if (tasks != null) inspectTasks(tasks);
      },
    );

    try {
      final task = await transferNotifier.enqueueDownload(
        serverId: serverId,
        remotePath: entry.path,
        localPath: localPath,
      );
      taskId = task.id;
      inspectTasks(<TransferTask>[task]);
      if (!completer.isCompleted) {
        final current = container.read(transferListProvider).value;
        if (current != null) inspectTasks(current);
      }
      if (!completer.isCompleted) {
        final latest = await repo.listTransfers();
        inspectTasks(latest, failIfMissing: true);
      }
      return await completer.future;
    } finally {
      subscription.close();
    }
  }
}
