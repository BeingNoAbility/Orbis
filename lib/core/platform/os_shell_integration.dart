import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

/// Pure-async OS shell integration (reveal in file manager, Android Share Sheet,
/// and SAF staged upload cleanup).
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
}
