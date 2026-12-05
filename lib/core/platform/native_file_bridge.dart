import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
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
/// - Opens cached files using the OS's real registered application (never
///   opening a `127.0.0.1` URL in a web browser).
/// - Reveals downloaded/cached files inside the OS file manager (`explorer /select`,
///   `open -R`, `xdg-open`).
/// - Copies cached files into the OS native file clipboard (`CF_HDROP` on
///   Windows, Finder POSIX file on macOS, `text/uri-list` on Linux) so users
///   can press Ctrl+V / Cmd+V directly into their OS File Explorer (creating a
///   local copy from the cached file).
abstract final class NativeFileBridge {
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

    final sub = repo.subscribeTransferProgress().listen((event) {
      if (taskId == null || event.taskId != taskId) return;
      if (completer.isCompleted) return;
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
    });

    try {
      final task = await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: serverId,
            remotePath: entry.path,
            localPath: localPath,
          );
      taskId = task.id;
      if (task.status == TransferStatus.completed && !completer.isCompleted) {
        completer.complete(localPath);
      } else if (task.status == TransferStatus.failed &&
          !completer.isCompleted) {
        completer.completeError(
          StateError(task.errorMessage ?? 'Download failed'),
        );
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
        await Process.start(
          'cmd',
          <String>['/c', 'start', '', localPath],
          runInShell: false,
          mode: ProcessStartMode.detached,
        );
        return true;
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
        if (File(localPath).existsSync()) {
          await Process.start('explorer.exe', <String>[
            '/select,',
            localPath,
          ], mode: ProcessStartMode.detached);
        } else {
          await Process.start('explorer.exe', <String>[
            parentDir,
          ], mode: ProcessStartMode.detached);
        }
        return true;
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
        final escaped = localPaths
            .map((path) => "'${path.replaceAll("'", "''")}'")
            .join(',');
        final script =
            'Add-Type -AssemblyName System.Windows.Forms; '
            r'$c = New-Object System.Collections.Specialized.StringCollection; '
            'foreach (\$p in @($escaped)) { [void]\$c.Add(\$p) }; '
            '[System.Windows.Forms.Clipboard]::SetFileDropList(\$c)';
        final res = await Process.run('powershell', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-STA',
          '-Command',
          script,
        ]);
        return res.exitCode == 0;
      }
      if (Platform.isMacOS) {
        final first = localPaths.first.replaceAll('"', r'"');
        final res = await Process.run('osascript', <String>[
          '-e',
          'set the clipboard to POSIX file "$first"',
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
        final safeName = suggestedName.replaceAll("'", "''");
        final safeTitle = title.replaceAll("'", "''");
        final script =
            'Add-Type -AssemblyName System.Windows.Forms; '
            r'$d = New-Object System.Windows.Forms.SaveFileDialog; '
            "\$d.Title = '$safeTitle'; "
            "\$d.FileName = '$safeName'; "
            'if (\$d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output \$d.FileName }';
        final res = await Process.run('powershell', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-STA',
          '-Command',
          script,
        ]);
        final out = (res.stdout as String).trim();
        return out.isEmpty ? null : out;
      }
      if (Platform.isMacOS) {
        final safeName = suggestedName.replaceAll('"', r'"');
        final safeTitle = title.replaceAll('"', r'"');
        final res = await Process.run('osascript', <String>[
          '-e',
          'POSIX path of (choose file name with prompt "$safeTitle" default name "$safeName")',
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

  /// Opens a native OS Folder-Picker dialog on Windows/macOS/Linux.
  static Future<String?> pickDirectoryPath({
    String title = 'Choose Folder',
  }) async {
    if (kIsWeb) return null;
    try {
      if (Platform.isWindows) {
        final safeTitle = title.replaceAll("'", "''");
        final script =
            'Add-Type -AssemblyName System.Windows.Forms; '
            r'$d = New-Object System.Windows.Forms.FolderBrowserDialog; '
            "\$d.Description = '$safeTitle'; "
            'if (\$d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output \$d.SelectedPath }';
        final res = await Process.run('powershell', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-STA',
          '-Command',
          script,
        ]);
        final out = (res.stdout as String).trim();
        return out.isEmpty ? null : out;
      }
      if (Platform.isMacOS) {
        final safeTitle = title.replaceAll('"', r'"');
        final res = await Process.run('osascript', <String>[
          '-e',
          'POSIX path of (choose folder with prompt "$safeTitle")',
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
