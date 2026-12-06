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

/// Native OS integration for File Explorer workflows:
/// - Caches remote files to a configurable local temp directory **through TransferManager**
///   so live progress is always visible in the Downloads / Transfers queue.
/// - Opens cached files using native Win32 `ShellExecuteW` (zero `cmd.exe` injection),
///   macOS `open`, Linux `xdg-open`, or OS URI launcher on Mobile.
/// - Reveals downloaded/cached files inside the OS file manager (`SHOpenFolderAndSelectItems`
///   on Windows, `open -R` on macOS, `xdg-open` on Linux).
/// - Copies cached files into the OS native file clipboard (`CF_HDROP` via Win32 on Windows,
///   parameterized AppleScript on macOS, `text/uri-list` via `xclip` on Linux).
/// - Opens native Save-File / Directory-Picker dialogs (COM `IFileSaveDialog`/`IFileOpenDialog`
///   on Windows, parameterized AppleScript on macOS, `zenity` on Linux).
abstract final class NativeFileBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );

  /// Resolves the active local temp cache directory (user-configured or system temp).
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

  /// Returns a deterministic local temp path for caching [entry].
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
    final cacheDir = effectiveCacheDir(customCacheDir);
    return p.join(cacheDir.path, '${hash}_$safeName');
  }

  /// Clears all cached files inside the active temp cache directory.
  /// Returns the number of deleted files.
  static Future<int> clearTempCache([String? customCacheDir]) async {
    final dir = effectiveCacheDir(customCacheDir);
    if (!dir.existsSync()) return 0;
    var removed = 0;
    await for (final entity in dir.list(followLinks: false)) {
      try {
        await entity.delete(recursive: true);
        removed += 1;
      } catch (_) {}
    }
    return removed;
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
    final earlyEvents = <TransferProgressEvent>[];

    void handleEvent(TransferProgressEvent event) {
      if (completer.isCompleted) return;
      if (taskId == null) {
        earlyEvents.add(event);
        return;
      }
      if (event.taskId != taskId) return;
      switch (event.status) {
        case TransferStatus.completed:
          completer.complete(localPath);
        case TransferStatus.failed:
          completer.completeError(
            StateError(event.errorMessage ?? 'Download failed'),
          );
        case TransferStatus.cancelled:
          completer.completeError(StateError('Download cancelled'));
        case TransferStatus.pending:
        case TransferStatus.running:
        case TransferStatus.paused:
          break;
      }
    }

    final sub = repo.subscribeTransferProgress().listen(handleEvent);

    try {
      final task = await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: serverId,
            remotePath: entry.path,
            localPath: localPath,
          );
      taskId = task.id;
      for (final buffered in earlyEvents) {
        handleEvent(buffered);
      }
      earlyEvents.clear();

      if (!completer.isCompleted) {
        if (task.status == TransferStatus.completed) {
          completer.complete(localPath);
        } else if (task.status == TransferStatus.failed) {
          completer.completeError(
            StateError(task.errorMessage ?? 'Download failed'),
          );
        } else if (task.status == TransferStatus.cancelled) {
          completer.completeError(StateError('Download cancelled'));
        } else {
          // Double-check persisted task state in case completion landed between
          // Rust spawn and broadcast subscription delivery.
          final latest = await repo.listTransfers();
          final match = latest.where((t) => t.id == task.id).firstOrNull;
          if (match != null && !completer.isCompleted) {
            if (match.status == TransferStatus.completed) {
              completer.complete(localPath);
            } else if (match.status == TransferStatus.failed) {
              completer.completeError(
                StateError(match.errorMessage ?? 'Download failed'),
              );
            } else if (match.status == TransferStatus.cancelled) {
              completer.completeError(StateError('Download cancelled'));
            }
          }
        }
      }
      return await completer.future;
    } finally {
      await sub.cancel();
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
        await Process.start('open', <String>[
          localPath,
        ], mode: ProcessStartMode.detached);
        return true;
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
        await Process.start(
          'open',
          File(localPath).existsSync()
              ? <String>['-R', localPath]
              : <String>[parentDir],
          mode: ProcessStartMode.detached,
        );
        return true;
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

  /// Places [localPaths] onto the OS native file clipboard so Ctrl+V / Cmd+V
  /// in Windows Explorer / macOS Finder / Linux file managers pastes copies of
  /// the cached files into the target folder.
  static Future<bool> copyFilesToOsClipboard(List<String> localPaths) async {
    if (kIsWeb || localPaths.isEmpty) return false;
    try {
      if (Platform.isWindows) {
        final ok = await _channel.invokeMethod<bool>(
          'copyFilesToClipboard',
          <String, Object>{'paths': localPaths},
        );
        return ok == true;
      }
      if (Platform.isMacOS) {
        // Parameterized `on run argv` prevents any quote/AppleScript injection.
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'set the clipboard to POSIX file (item 1 of argv)',
          '-e',
          'end run',
          '--',
          localPaths.first,
        ]);
        return res.exitCode == 0;
      }
      if (Platform.isLinux) {
        final uriList = localPaths
            .map((path) => Uri.file(path).toString())
            .join('\n');
        final proc = await Process.start('xclip', <String>[
          '-selection',
          'clipboard',
          '-t',
          'text/uri-list',
        ]);
        proc.stdin.write(uriList);
        await proc.stdin.close();
        return await proc.exitCode == 0;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// Opens a native OS Save-File dialog on Windows/macOS/Linux.
  static Future<String?> pickSaveFilePath({
    required String suggestedName,
    String title = 'Save File As',
  }) async {
    if (kIsWeb) return null;
    try {
      if (Platform.isWindows) {
        final out = await _channel.invokeMethod<String>(
          'pickSaveFile',
          <String, Object>{'suggestedName': suggestedName, 'title': title},
        );
        return (out == null || out.trim().isEmpty) ? null : out.trim();
      }
      if (Platform.isMacOS) {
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
        if (res.exitCode != 0) return null;
        final out = (res.stdout as String).trim();
        return out.isEmpty ? null : out;
      }
      if (Platform.isLinux) {
        final res = await Process.run('zenity', <String>[
          '--file-selection',
          '--save',
          '--confirm-overwrite',
          '--title=$title',
          '--filename=$suggestedName',
        ]);
        if (res.exitCode != 0) return null;
        final out = (res.stdout as String).trim();
        return out.isEmpty ? null : out;
      }
    } catch (_) {}
    return null;
  }

  /// Opens a native OS Open-File dialog on Windows/macOS/Linux.
  static Future<String?> pickOpenFilePath({String title = 'Open File'}) async {
    if (kIsWeb) return null;
    try {
      if (Platform.isWindows) {
        final out = await _channel.invokeMethod<String>(
          'pickOpenFile',
          <String, Object>{'title': title},
        );
        return (out == null || out.trim().isEmpty) ? null : out.trim();
      }
      if (Platform.isMacOS) {
        final res = await Process.run('osascript', <String>[
          '-e',
          'on run argv',
          '-e',
          'POSIX path of (choose file with prompt (item 1 of argv))',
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
          '--title=$title',
        ]);
        if (res.exitCode != 0) return null;
        final out = (res.stdout as String).trim();
        return out.isEmpty ? null : out;
      }
    } catch (_) {}
    return null;
  }

  /// Opens a native OS Folder-Picker dialog on Windows/macOS/Linux.
  static Future<String?> pickDirectoryPath({
    String title = 'Choose Folder',
  }) async {
    if (kIsWeb) return null;
    try {
      if (Platform.isWindows) {
        final out = await _channel.invokeMethod<String>(
          'pickDirectory',
          <String, Object>{'title': title},
        );
        return (out == null || out.trim().isEmpty) ? null : out.trim();
      }
      if (Platform.isMacOS) {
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
