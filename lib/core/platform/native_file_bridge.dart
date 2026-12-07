import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

/// Distinguishes a picked path, an explicit user cancel, and an unavailable OS dialog.
enum NativePickerStatus {
  /// User picked one or more paths.
  picked,

  /// Native dialog opened and the user cancelled it.
  cancelled,

  /// No native dialog utility was available on this host (safe to fall back).
  unavailable,
}

/// Outcome returned by native file/save pickers.
class NativePickerOutcome {
  /// Creates an outcome.
  const NativePickerOutcome({
    required this.status,
    this.paths = const <String>[],
  });

  /// Picked paths (1 for save, >= 1 for multi-select open).
  final List<String> paths;

  /// Resolution status.
  final NativePickerStatus status;

  /// Convenience accessor for single-file pickers.
  String? get singlePath => paths.isEmpty ? null : paths.first;
}

/// Native OS integration for File Explorer workflows:
/// - Caches remote files to a configurable local temp directory **through TransferManager**
///   so live progress is always visible in the Downloads / Transfers queue.
/// - Opens cached files using native Win32 `ShellExecuteW` (zero `cmd.exe` injection),
///   macOS `open`, Linux `xdg-open`, or OS URI launcher on Mobile.
/// - Reveals downloaded/cached files inside the OS file manager (`SHOpenFolderAndSelectItems`
///   on Windows, `open -R` on macOS, `xdg-open` on Linux).
/// - Opens native Open/Save/Directory-Picker dialogs (COM on Windows, AppleScript on macOS,
///   `zenity` on Linux, and Android SAF via `MainActivity`).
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

abstract final class NativeFileBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );
  static const MethodChannel _androidFileChannel = MethodChannel(
    'com.orbis.orbis/native_file',
  );

  static const String _kExternalOpenSubdir = 'external_open';
  static const String _kThumbnailsSubdir = 'thumbnails';
  static const String _kPreviewTempSubdir = 'preview_temp';

  /// Resolves the unified Orbis cache root directory (user-configured or system temp).
  ///
  /// All regenerable disk caches live inside structured subdirectories here
  /// (`external_open/`, `thumbnails/`, `preview_temp/`), while durable user
  /// data (`orbis.sqlite3`, settings, Keychain secrets) remains safely in
  /// platform application-support storage.
  static Directory effectiveCacheDir([String? customCacheDir]) {
    final trimmed = (customCacheDir ?? '').trim();
    final dir = trimmed.isNotEmpty
        ? Directory(trimmed)
        : Directory(p.join(Directory.systemTemp.path, 'orbis_cache'));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  /// Subdirectory for external-app staged files.
  static Directory externalOpenCacheDir([String? customCacheDir]) {
    final dir = Directory(
      p.join(effectiveCacheDir(customCacheDir).path, _kExternalOpenSubdir),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Subdirectory for disk-cached image/cover thumbnails.
  static Directory thumbnailCacheDir([String? customCacheDir]) {
    final dir = Directory(
      p.join(effectiveCacheDir(customCacheDir).path, _kThumbnailsSubdir),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Subdirectory for temporary preview/extraction scratch files.
  static Directory previewTempCacheDir([String? customCacheDir]) {
    final dir = Directory(
      p.join(effectiveCacheDir(customCacheDir).path, _kPreviewTempSubdir),
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Returns a deterministic local cache path for staging [entry] for external open.
  static String tempCachePathFor({
    required String serverId,
    required String remotePath,
    required String fileName,
    String? customCacheDir,
  }) {
    final safeName = fileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final hash = (serverId.hashCode ^ remotePath.hashCode)
        .toUnsigned(32)
        .toRadixString(16);
    final cacheDir = externalOpenCacheDir(customCacheDir);
    return p.join(cacheDir.path, '${hash}_$safeName');
  }

  static (int, int) _measureDirSync(Directory dir) {
    if (!dir.existsSync()) return (0, 0);
    var files = 0;
    var bytes = 0;
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File) {
        files += 1;
        try {
          bytes += entity.lengthSync();
        } catch (_) {}
      }
    }
    return (files, bytes);
  }

  /// Measures live disk occupancy across all regenerable cache categories.
  static Future<CacheDiskUsage> measureCacheDiskUsage([
    String? customCacheDir,
  ]) async {
    final root = effectiveCacheDir(customCacheDir);
    if (!root.existsSync()) return const CacheDiskUsage();
    var extFiles = 0;
    var extBytes = 0;
    var thumbFiles = 0;
    var thumbBytes = 0;
    for (final entity in root.listSync(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory && name == _kThumbnailsSubdir) {
        final (c, b) = _measureDirSync(entity);
        thumbFiles += c;
        thumbBytes += b;
      } else if (entity is Directory) {
        final (c, b) = _measureDirSync(entity);
        extFiles += c;
        extBytes += b;
      } else if (entity is File) {
        // Legacy top-level cached files count as external/preview temp.
        extFiles += 1;
        try {
          extBytes += entity.lengthSync();
        } catch (_) {}
      }
    }
    return CacheDiskUsage(
      externalFiles: extFiles,
      externalBytes: extBytes,
      thumbnailFiles: thumbFiles,
      thumbnailBytes: thumbBytes,
    );
  }

  /// Clears external-open & preview temp files (including legacy top-level files)
  /// without touching the `thumbnails/` cache.
  static Future<int> clearExternalOpenCache([String? customCacheDir]) async {
    final root = effectiveCacheDir(customCacheDir);
    if (!root.existsSync()) return 0;
    var removed = 0;
    for (final entity in root.listSync(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory && name == _kThumbnailsSubdir) continue;
      if (entity is Directory &&
          (name == _kExternalOpenSubdir || name == _kPreviewTempSubdir)) {
        for (final child in entity.listSync(followLinks: false)) {
          try {
            child.deleteSync(recursive: true);
            removed += 1;
          } catch (_) {}
        }
      } else {
        try {
          entity.deleteSync(recursive: true);
          removed += 1;
        } catch (_) {}
      }
    }
    return removed;
  }

  /// Clears disk-cached thumbnails/covers inside `thumbnails/`.
  static Future<int> clearThumbnailDiskCache([String? customCacheDir]) async {
    final dir = Directory(
      p.join(effectiveCacheDir(customCacheDir).path, _kThumbnailsSubdir),
    );
    if (!dir.existsSync()) return 0;
    var removed = 0;
    for (final entity in dir.listSync(followLinks: false)) {
      try {
        entity.deleteSync(recursive: true);
        removed += 1;
      } catch (_) {}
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

  /// Downloads [entry] into the local temp cache **tracked inside the visible
  /// Transfer Queue**, returning the ready local file path on completion.
  ///
  /// Buffers early progress events emitted before [enqueueDownload] returns so
  /// tiny fast-completing files never hang waiting for an already-fired event.
  static Future<String> cacheViaTransferQueue({
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
  }) async {
    final customDir = ref.read(appSettingsProvider).tempCacheDir;
    final localPath = tempCachePathFor(
      serverId: serverId,
      remotePath: entry.path,
      fileName: entry.name,
      customCacheDir: customDir,
    );
    final existing = File(localPath);
    if (existing.existsSync() &&
        entry.size > 0 &&
        existing.lengthSync() == entry.size) {
      return localPath;
    }

    final repo = ref.read(coreRepositoryProvider);
    final completer = Completer<String>();
    String? taskId;

    void inspectTasks(List<TransferTask> tasks) {
      if (completer.isCompleted || taskId == null) return;
      final match = tasks.where((t) => t.id == taskId).firstOrNull;
      if (match == null) return;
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

    // Reuse the existing global transfer queue provider instead of opening an
    // ad-hoc FRB StreamSink subscription whose cancel() can block on idle streams.
    final subscription = ref.listenManual<AsyncValue<List<TransferTask>>>(
      transferListProvider,
      (_, next) {
        final tasks = next.value;
        if (tasks != null) inspectTasks(tasks);
      },
    );

    try {
      final task = await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: serverId,
            remotePath: entry.path,
            localPath: localPath,
          );
      taskId = task.id;
      inspectTasks(<TransferTask>[task]);
      if (!completer.isCompleted) {
        final current = ref.read(transferListProvider).value;
        if (current != null) inspectTasks(current);
      }
      if (!completer.isCompleted) {
        final latest = await repo.listTransfers();
        inspectTasks(latest);
      }
      return await completer.future;
    } finally {
      subscription.close();
    }
  }

  /// Opens [localPath] with the operating system's default registered app.
  static Future<bool> openWithNativeApp(String localPath) async {
    if (kIsWeb || localPath.trim().isEmpty) return false;
    try {
      if (Platform.isWindows) {
        try {
          final ok = await _channel.invokeMethod<bool>(
            'openWithNativeApp',
            <String, Object>{'path': localPath},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          // Fallback without invoking cmd.exe shell parsing: explorer.exe takes a literal arg.
          await Process.start('explorer.exe', <String>[
            localPath,
          ], mode: ProcessStartMode.detached);
          return true;
        }
        return false;
      }
      if (Platform.isMacOS) {
        try {
          final ok = await _channel.invokeMethod<bool>(
            'openWithNativeApp',
            <String, Object>{'path': localPath},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start('open', <String>[
            localPath,
          ], mode: ProcessStartMode.detached);
          return true;
        }
        return false;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[
          localPath,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      return await launchUrl(
        Uri.file(localPath),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  /// Reveals [localPath] inside the OS file manager (selecting the file on
  /// Windows/macOS or opening its parent folder on Linux/Mobile).
  static Future<bool> revealInFileManager(String localPath) async {
    if (kIsWeb || localPath.trim().isEmpty) return false;
    try {
      final parentDir = p.dirname(localPath);
      if (Platform.isWindows) {
        final target = File(localPath).existsSync() ? localPath : parentDir;
        try {
          final ok = await _channel.invokeMethod<bool>(
            'revealInFileManager',
            <String, Object>{'path': target},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start(
            'explorer.exe',
            File(localPath).existsSync()
                ? <String>['/select,', localPath]
                : <String>[parentDir],
            mode: ProcessStartMode.detached,
          );
          return true;
        }
        return false;
      }
      if (Platform.isMacOS) {
        final target = File(localPath).existsSync() ? localPath : parentDir;
        try {
          final ok = await _channel.invokeMethod<bool>(
            'revealInFileManager',
            <String, Object>{'path': target},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start(
            'open',
            File(localPath).existsSync()
                ? <String>['-R', localPath]
                : <String>[parentDir],
            mode: ProcessStartMode.detached,
          );
          return true;
        }
        return false;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', <String>[
          parentDir,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      return await launchUrl(
        Uri.directory(parentDir),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  /// Opens a native OS Save-File dialog distinguishing user cancel from
  /// missing OS dialog support so cancelling never triggers a redundant prompt.
  static Future<NativePickerOutcome> pickSaveFileOutcome({
    required String suggestedName,
    String title = 'Save File As',
  }) async {
    if (kIsWeb) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    try {
      if (Platform.isWindows || Platform.isMacOS) {
        try {
          final out = await _channel.invokeMethod<String>(
            'pickSaveFile',
            <String, Object>{'suggestedName': suggestedName, 'title': title},
          );
          if (out == null || out.trim().isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: <String>[out.trim()],
          );
        } on MissingPluginException {
          if (!Platform.isMacOS) rethrow;
        }
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'POSIX path of (choose file name with prompt (item 1 of argv) default name (item 2 of argv))',
          '-e',
          'end run',
          '--',
          title,
          suggestedName,
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final out = (res.stdout as String).trim();
        return out.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: <String>[out],
              );
      }
      if (Platform.isLinux) {
        final res = await Process.run('zenity', <String>[
          '--file-selection',
          '--save',
          '--confirm-overwrite',
          '--title=$title',
          '--filename=$suggestedName',
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final out = (res.stdout as String).trim();
        return out.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: <String>[out],
              );
      }
    } catch (_) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Opens a native OS Save-File dialog on Windows/macOS/Linux.
  static Future<String?> pickSaveFilePath({
    required String suggestedName,
    String title = 'Save File As',
  }) async {
    final outcome = await pickSaveFileOutcome(
      suggestedName: suggestedName,
      title: title,
    );
    return outcome.singlePath;
  }

  /// Opens a native multi-file Open-File dialog on Desktop & Android.
  static Future<NativePickerOutcome> pickOpenFilePaths({
    String title = 'Select Files to Upload',
  }) async {
    if (kIsWeb) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    try {
      if (Platform.isAndroid) {
        final picked = await _androidFileChannel.invokeListMethod<String>(
          'pickFiles',
          <String, Object>{'title': title, 'allowMultiple': true},
        );
        if (picked == null || picked.isEmpty) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        return NativePickerOutcome(
          status: NativePickerStatus.picked,
          paths: picked
              .where((e) => e.trim().isNotEmpty)
              .toList(growable: false),
        );
      }
      if (Platform.isWindows || Platform.isMacOS) {
        try {
          final picked = await _channel.invokeListMethod<String>(
            'pickOpenFiles',
            <String, Object>{'title': title, 'allowMultiple': true},
          );
          if (picked == null || picked.isEmpty) {
            return const NativePickerOutcome(
              status: NativePickerStatus.cancelled,
            );
          }
          return NativePickerOutcome(
            status: NativePickerStatus.picked,
            paths: picked
                .where((e) => e.trim().isNotEmpty)
                .toList(growable: false),
          );
        } on MissingPluginException {
          if (!Platform.isMacOS) rethrow;
        }
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'set picked to choose file with prompt (item 1 of argv) with multiple selections allowed',
          '-e',
          'set out to ""',
          '-e',
          'repeat with f in picked',
          '-e',
          'set out to out & (POSIX path of f) & linefeed',
          '-e',
          'end repeat',
          '-e',
          'return out',
          '-e',
          'end run',
          '--',
          title,
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final lines = (res.stdout as String)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        return lines.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: lines,
              );
      }
      if (Platform.isLinux) {
        final res = await Process.run('zenity', <String>[
          '--file-selection',
          '--multiple',
          '--separator=\n',
          '--title=$title',
        ]);
        if (res.exitCode != 0) {
          return const NativePickerOutcome(
            status: NativePickerStatus.cancelled,
          );
        }
        final lines = (res.stdout as String)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        return lines.isEmpty
            ? const NativePickerOutcome(status: NativePickerStatus.cancelled)
            : NativePickerOutcome(
                status: NativePickerStatus.picked,
                paths: lines,
              );
      }
    } catch (_) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Shares a plain text link through Android's native Share Sheet (`ACTION_SEND`).
  static Future<bool> shareText({required String text, String? subject}) async {
    if (kIsWeb || !Platform.isAndroid || text.trim().isEmpty) return false;
    try {
      final ok = await _androidFileChannel.invokeMethod<bool>(
        'shareText',
        <String, Object>{'text': text, 'subject': ?subject},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Shares a local file via Android's `FileProvider` + native `ACTION_SEND` chooser.
  static Future<bool> shareFile({
    required String localPath,
    String? mimeType,
  }) async {
    if (kIsWeb || !Platform.isAndroid || localPath.trim().isEmpty) return false;
    try {
      final ok = await _androidFileChannel.invokeMethod<bool>(
        'shareFile',
        <String, Object>{'path': localPath, 'mimeType': ?mimeType},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Opens a native OS Open-File dialog on Windows/macOS/Linux.
  static Future<String?> pickOpenFilePath({String title = 'Open File'}) async {
    final outcome = await pickOpenFilePaths(title: title);
    return outcome.singlePath;
  }

  /// Opens a native OS Folder-Picker dialog on Windows/macOS/Linux.
  static Future<String?> pickDirectoryPath({
    String title = 'Choose Folder',
  }) async {
    if (kIsWeb) return null;
    try {
      if (Platform.isWindows || Platform.isMacOS) {
        try {
          final out = await _channel.invokeMethod<String>(
            'pickDirectory',
            <String, Object>{'title': title},
          );
          return (out == null || out.trim().isEmpty) ? null : out.trim();
        } on MissingPluginException {
          if (!Platform.isMacOS) rethrow;
        }
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'POSIX path of (choose folder with prompt (item 1 of argv))',
          '-e',
          'end run',
          '--',
          title,
        ]);
        if (res.exitCode != 0) return null;
        final out = (res.stdout as String).trim();
        return out.isEmpty ? null : out;
      }
      if (Platform.isLinux) {
        final res = await Process.run('zenity', <String>[
          '--file-selection',
          '--directory',
          '--title=$title',
        ]);
        if (res.exitCode != 0) return null;
        final out = (res.stdout as String).trim();
        return out.isEmpty ? null : out;
      }
    } catch (_) {}
    return null;
  }
}
