import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Distinguishes a picked path, an explicit user cancel, and an unavailable OS dialog.
enum NativePickerStatus {
  /// User picked one or more paths.
  picked,

  /// Native dialog opened and the user cancelled it.
  cancelled,

  /// No native dialog utility was available on this host (safe to fall back).
  unavailable,

  /// Selected file could not be staged because local cache lacks free space.
  insufficientStorage,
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

/// Pure-async native OS file/save/directory picker dialogs across
/// Windows (COM), macOS (NSOpenPanel / AppleScript), Linux (GTK / zenity),
/// and Android (SAF via `MainActivity`).
abstract final class NativePickerService {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );
  static const MethodChannel _androidFileChannel = MethodChannel(
    'com.orbis.orbis/native_file',
  );

  /// Test-only hook overriding [pickDirectoryOutcome] so widget tests can
  /// deterministically simulate picked / cancelled / unavailable outcomes.
  static Future<NativePickerOutcome> Function({
    required String title,
    String? initialDirectory,
  })?
  debugDirectoryPickerOutcome;

  static NativePickerOutcome _singleResult(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return NativePickerOutcome(
      status: NativePickerStatus.picked,
      paths: <String>[trimmed],
    );
  }

  static NativePickerOutcome _multiResult(Iterable<String>? raw) {
    if (raw == null) {
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    final cleaned = raw
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (cleaned.isEmpty) {
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return NativePickerOutcome(
      status: NativePickerStatus.picked,
      paths: cleaned,
    );
  }

  static Future<NativePickerOutcome> _pickSaveOnAppleOrWindows({
    required String suggestedName,
    required String title,
    String? initialDirectory,
  }) async {
    try {
      final out = await _channel.invokeMethod<String>(
        'pickSaveFile',
        <String, Object>{
          'suggestedName': suggestedName,
          'title': title,
          'initialDirectory': ?initialDirectory,
        },
      );
      return _singleResult(out);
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
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return _singleResult(res.stdout as String?);
  }

  static Future<NativePickerOutcome> _pickSaveOnLinux({
    required String suggestedName,
    required String title,
    String? initialDirectory,
  }) async {
    try {
      final out = await _channel.invokeMethod<String>(
        'pickSaveFile',
        <String, Object>{
          'suggestedName': suggestedName,
          'title': title,
          'initialDirectory': ?initialDirectory,
        },
      );
      return _singleResult(out);
    } on MissingPluginException {
      // Fall back to zenity in headless/test environments.
    }
    final zenityFilename = initialDirectory != null
        ? p.join(initialDirectory, suggestedName)
        : suggestedName;
    final res = await Process.run('zenity', <String>[
      '--file-selection',
      '--save',
      '--confirm-overwrite',
      '--title=$title',
      '--filename=$zenityFilename',
    ]);
    if (res.exitCode != 0) {
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return _singleResult(res.stdout as String?);
  }

  /// Opens a native OS Save-File dialog distinguishing user cancel from
  /// missing OS dialog support so cancelling never triggers a redundant prompt.
  static Future<NativePickerOutcome> pickSaveFileOutcome({
    required String suggestedName,
    String title = 'Save File As',
    String? initialDirectory,
  }) async {
    if (kIsWeb) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    final cleanInit = initialDirectory?.trim();
    final initDir = (cleanInit != null && cleanInit.isNotEmpty)
        ? cleanInit
        : null;
    try {
      if (Platform.isWindows || Platform.isMacOS) {
        return await _pickSaveOnAppleOrWindows(
          suggestedName: suggestedName,
          title: title,
          initialDirectory: initDir,
        );
      }
      if (Platform.isLinux) {
        return await _pickSaveOnLinux(
          suggestedName: suggestedName,
          title: title,
          initialDirectory: initDir,
        );
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('NativePickerService.pickSaveFileOutcome: $error');
      }
    }
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Opens a native OS Save-File dialog on Windows/macOS/Linux.
  static Future<String?> pickSaveFilePath({
    required String suggestedName,
    String title = 'Save File As',
    String? initialDirectory,
  }) async {
    final outcome = await pickSaveFileOutcome(
      suggestedName: suggestedName,
      title: title,
      initialDirectory: initialDirectory,
    );
    return outcome.singlePath;
  }

  static Future<NativePickerOutcome> _pickOpenOnAndroid(String title) async {
    try {
      final picked = await _androidFileChannel.invokeListMethod<String>(
        'pickFiles',
        <String, Object>{'title': title, 'allowMultiple': true},
      );
      return _multiResult(picked);
    } on PlatformException catch (e) {
      if (e.code == 'INSUFFICIENT_STORAGE') {
        return const NativePickerOutcome(
          status: NativePickerStatus.insufficientStorage,
        );
      }
      rethrow;
    }
  }

  static Future<NativePickerOutcome> _pickOpenOnAppleOrWindows(
    String title,
  ) async {
    try {
      final picked = await _channel.invokeListMethod<String>(
        'pickOpenFiles',
        <String, Object>{'title': title, 'allowMultiple': true},
      );
      return _multiResult(picked);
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
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return _multiResult((res.stdout as String? ?? '').split('\n'));
  }

  static Future<NativePickerOutcome> _pickOpenOnLinux(String title) async {
    try {
      final picked = await _channel.invokeListMethod<String>(
        'pickOpenFiles',
        <String, Object>{'title': title, 'allowMultiple': true},
      );
      return _multiResult(picked);
    } on MissingPluginException {
      // Fall back to zenity in headless/test environments.
    }
    final res = await Process.run('zenity', <String>[
      '--file-selection',
      '--multiple',
      '--separator=\n',
      '--title=$title',
    ]);
    if (res.exitCode != 0) {
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return _multiResult((res.stdout as String? ?? '').split('\n'));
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
        return await _pickOpenOnAndroid(title);
      }
      if (Platform.isWindows || Platform.isMacOS) {
        return await _pickOpenOnAppleOrWindows(title);
      }
      if (Platform.isLinux) {
        return await _pickOpenOnLinux(title);
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('NativePickerService.pickOpenFilePaths: $error');
      }
    }
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Opens a native OS Open-File dialog on Windows/macOS/Linux.
  static Future<String?> pickOpenFilePath({String title = 'Open File'}) async {
    final outcome = await pickOpenFilePaths(title: title);
    return outcome.singlePath;
  }

  static Future<NativePickerOutcome> _pickDirectoryOnAppleOrWindows({
    required String title,
    String? initialDirectory,
  }) async {
    try {
      final out = await _channel.invokeMethod<String>(
        'pickDirectory',
        <String, Object>{'title': title, 'initialDirectory': ?initialDirectory},
      );
      return _singleResult(out);
    } on MissingPluginException {
      if (!Platform.isMacOS) {
        return const NativePickerOutcome(
          status: NativePickerStatus.unavailable,
        );
      }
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
    if (res.exitCode != 0) {
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return _singleResult(res.stdout as String?);
  }

  static Future<NativePickerOutcome> _pickDirectoryOnLinux({
    required String title,
    String? initialDirectory,
  }) async {
    try {
      final out = await _channel.invokeMethod<String>(
        'pickDirectory',
        <String, Object>{'title': title, 'initialDirectory': ?initialDirectory},
      );
      return _singleResult(out);
    } on MissingPluginException {
      // Fall back to zenity in headless/test environments.
    }
    final zenityArgs = <String>[
      '--file-selection',
      '--directory',
      '--title=$title',
      if (initialDirectory != null) '--filename=$initialDirectory/',
    ];
    final res = await Process.run('zenity', zenityArgs);
    if (res.exitCode != 0) {
      return const NativePickerOutcome(status: NativePickerStatus.cancelled);
    }
    return _singleResult(res.stdout as String?);
  }

  /// Opens a native OS Folder-Picker dialog on Windows/macOS/Linux, returning
  /// a structured [NativePickerOutcome] so callers can distinguish user Cancel
  /// from an unavailable picker in headless environments.
  static Future<NativePickerOutcome> pickDirectoryOutcome({
    String title = 'Choose Folder',
    String? initialDirectory,
  }) async {
    final testHook = debugDirectoryPickerOutcome;
    if (testHook != null) {
      return testHook(title: title, initialDirectory: initialDirectory);
    }
    if (kIsWeb) {
      return const NativePickerOutcome(status: NativePickerStatus.unavailable);
    }
    final cleanInit = initialDirectory?.trim();
    final initDir = (cleanInit != null && cleanInit.isNotEmpty)
        ? cleanInit
        : null;
    try {
      if (Platform.isWindows || Platform.isMacOS) {
        return await _pickDirectoryOnAppleOrWindows(
          title: title,
          initialDirectory: initDir,
        );
      }
      if (Platform.isLinux) {
        return await _pickDirectoryOnLinux(
          title: title,
          initialDirectory: initDir,
        );
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('NativePickerService.pickDirectoryOutcome: $error');
      }
    }
    return const NativePickerOutcome(status: NativePickerStatus.unavailable);
  }

  /// Opens a native OS Folder-Picker dialog on Windows/macOS/Linux.
  static Future<String?> pickDirectoryPath({
    String title = 'Choose Folder',
    String? initialDirectory,
  }) async {
    final outcome = await pickDirectoryOutcome(
      title: title,
      initialDirectory: initialDirectory,
    );
    return outcome.singlePath;
  }
}
