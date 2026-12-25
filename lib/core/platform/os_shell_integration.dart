import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

/// Thrown when the target host volume does not support moving files to OS Trash
/// / Recycle Bin (e.g. FAT32/exFAT removable drives or unsupported mounts).
///
/// Callers must fail closed and ask the user explicitly before performing a
/// permanent delete.
class TrashUnavailableException implements Exception {
  /// Creates a trash-unavailable exception.
  const TrashUnavailableException(this.message);

  /// Diagnostic detail returned by the native OS runner.
  final String message;

  @override
  String toString() => 'TrashUnavailableException($message)';
}

/// Thrown when moving items to OS Trash fails for a non-capability reason.
class TrashOperationException implements Exception {
  /// Creates a trash-operation exception.
  const TrashOperationException(this.message);

  /// Diagnostic detail returned by the native OS runner.
  final String message;

  @override
  String toString() => 'TrashOperationException($message)';
}

/// Injectable desktop OS Trash handler provider (overridable in widget and
/// contract tests without touching host Recycle Bin / Trash).
final osTrashHandlerProvider =
    Provider<Future<void> Function(List<String> paths)>(
      (ref) => OsShellIntegration.moveToTrash,
    );

/// Pure-async OS shell integration (reveal in file manager, OS Trash, Android
/// Share Sheet, and SAF staged upload cleanup).
abstract final class OsShellIntegration {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );
  static const MethodChannel _androidFileChannel = MethodChannel(
    'com.orbis.orbis/native_file',
  );

  /// Reveals [localPath] inside the OS file manager (selecting the file on
  /// Windows/macOS or opening its parent folder on Linux/Mobile).
  static Future<bool> revealInFileManager(String localPath) async {
    if (kIsWeb || localPath.trim().isEmpty) return false;
    try {
      final parentDir = p.dirname(localPath);
      if (Platform.isWindows) {
        final exists = await File(localPath).exists();
        final target = exists ? localPath : parentDir;
        try {
          final ok = await _channel.invokeMethod<bool>(
            'revealInFileManager',
            <String, Object>{'path': target},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start(
            'explorer.exe',
            exists ? <String>['/select,', localPath] : <String>[parentDir],
            mode: ProcessStartMode.detached,
          );
          return true;
        }
        return false;
      }
      if (Platform.isMacOS) {
        final exists = await File(localPath).exists();
        final target = exists ? localPath : parentDir;
        try {
          final ok = await _channel.invokeMethod<bool>(
            'revealInFileManager',
            <String, Object>{'path': target},
          );
          if (ok == true) return true;
        } on MissingPluginException {
          await Process.start(
            'open',
            exists ? <String>['-R', localPath] : <String>[parentDir],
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
      if (Platform.isAndroid) {
        return false;
      }
      return await launchUrl(
        Uri.directory(parentDir),
        mode: LaunchMode.externalApplication,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('OsShellIntegration.revealInFileManager: $error');
      }
      return false;
    }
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
    } catch (error) {
      if (kDebugMode) {
        debugPrint('OsShellIntegration.shareText: $error');
      }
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
    } catch (error) {
      if (kDebugMode) {
        debugPrint('OsShellIntegration.shareFile: $error');
      }
      return false;
    }
  }

  /// Cleans up temporary Android SAF upload staging files under
  /// `cacheDir/orbis_uploads/` once the upload task finishes or is cancelled.
  static Future<void> cleanupStagedUploads(List<String> paths) async {
    if (kIsWeb || !Platform.isAndroid) return;
    final staged = paths
        .where((path) => path.contains('orbis_uploads'))
        .toList(growable: false);
    if (staged.isEmpty) return;
    try {
      await _androidFileChannel.invokeMethod<int>(
        'cleanupStagedUploads',
        <String, Object>{'paths': staged},
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('OsShellIntegration.cleanupStagedUploads: $error');
      }
    }
  }

  /// Moves local host filesystem [paths] to the desktop OS Trash / Recycle Bin
  /// via the fail-closed native runner (`IFileOperation` + `FOFX_RECYCLEONDELETE`
  /// on Windows, `FileManager.trashItem` on macOS, GIO `g_file_trash` on Linux).
  ///
  /// Throws [TrashUnavailableException] when the volume does not support Trash
  /// (never silently falling back to permanent deletion).
  static Future<void> moveToTrash(List<String> paths) async {
    final cleaned = paths
        .map((path) => path.trim())
        .where((path) => path.isNotEmpty)
        .toList(growable: false);
    if (cleaned.isEmpty) return;
    if (kIsWeb ||
        !(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      throw const TrashUnavailableException(
        'OS Trash is only supported on Desktop hosts.',
      );
    }
    try {
      await _channel.invokeMethod<void>('moveToTrash', <String, Object>{
        'paths': cleaned,
      });
    } on MissingPluginException {
      throw const TrashUnavailableException(
        'Native OS Trash channel is not available.',
      );
    } on PlatformException catch (error) {
      final msg = (error.message ?? '').trim().isNotEmpty
          ? error.message!.trim()
          : error.code;
      if (error.code == 'TRASH_UNAVAILABLE') {
        throw TrashUnavailableException(msg);
      }
      throw TrashOperationException(msg);
    }
  }
}
