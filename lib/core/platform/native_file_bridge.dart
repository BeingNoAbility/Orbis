import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:url_launcher/url_launcher.dart';

/// Native OS integration for File Explorer workflows:
/// - Caches remote files to a local temp directory **through TransferManager**
///   so live progress is always visible in the Downloads / Transfers queue.
/// - Opens cached files using the OS's real registered application (never
///   opening a `127.0.0.1` URL in a web browser).
/// - Copies cached files into the OS native file clipboard (`CF_HDROP` on
///   Windows, Finder POSIX file on macOS, `text/uri-list` on Linux) so users
///   can press Ctrl+V / Cmd+V directly into their OS File Explorer.
abstract final class NativeFileBridge {
  /// Returns a deterministic local temp path for caching [entry].
  static String tempCachePathFor({
    required String serverId,
    required String remotePath,
    required String fileName,
  }) {
    final safeName = fileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final hash = (serverId.hashCode ^ remotePath.hashCode)
        .toUnsigned(32)
        .toRadixString(16);
    final cacheDir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}orbis_cache',
    );
    if (!cacheDir.existsSync()) {
      cacheDir.createSync(recursive: true);
    }
    return '${cacheDir.path}${Platform.pathSeparator}${hash}_$safeName';
  }

  /// Downloads [entry] into the local temp cache **tracked inside the visible
  /// Transfer Queue**, returning the ready local file path on completion.
  ///
  /// Throws if the transfer fails or is cancelled by the user.
  static Future<String> cacheViaTransferQueue({
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
  }) async {
    final localPath = tempCachePathFor(
      serverId: serverId,
      remotePath: entry.path,
      fileName: entry.name,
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
    if (kIsWeb) return false;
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

  /// Places [localPaths] onto the OS native file clipboard so Ctrl+V / Cmd+V
  /// in Windows Explorer / macOS Finder / Linux file managers pastes real files.
  static Future<bool> copyFilesToOsClipboard(List<String> localPaths) async {
    if (kIsWeb || localPaths.isEmpty) return false;
    try {
      if (Platform.isWindows) {
        final escaped = localPaths
            .map((p) => "'${p.replaceAll("'", "''")}'")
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
        final first = localPaths.first.replaceAll('"', r'\"');
        final res = await Process.run('osascript', <String>[
          '-e',
          'set the clipboard to POSIX file "$first"',
        ]);
        return res.exitCode == 0;
      }
      if (Platform.isLinux) {
        final uriList = localPaths
            .map((p) => Uri.file(p).toString())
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
}
