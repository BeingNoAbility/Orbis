import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/platform/cache_directory_service.dart';
import 'package:orbis/core/platform/external_app_launcher.dart';
import 'package:orbis/core/platform/native_picker_service.dart';
import 'package:orbis/core/platform/os_shell_integration.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/src/rust/models.dart';

export 'package:orbis/core/platform/cache_directory_service.dart';
export 'package:orbis/core/platform/external_app_launcher.dart';
export 'package:orbis/core/platform/native_picker_service.dart';
export 'package:orbis/core/platform/os_shell_integration.dart';

/// Backward-compatible facade forwarding to the decomposed pure-async
/// [CacheDirectoryService], [NativePickerService], [ExternalAppLauncher], and
/// [OsShellIntegration] services.
abstract final class NativeFileBridge {
  /// Resolves the unified cache root path without performing filesystem I/O.
  static String effectiveCacheDirPath([String? customCacheDir]) =>
      CacheDirectoryService.effectiveCacheDirPath(customCacheDir);

  /// Asynchronously ensures the unified Orbis cache root exists.
  static Future<Directory> ensureCacheDir([String? customCacheDir]) =>
      CacheDirectoryService.ensureCacheDir(customCacheDir);

  /// Asynchronously ensures the external-open cache directory exists.
  static Future<Directory> ensureExternalOpenCacheDir([
    String? customCacheDir,
  ]) => CacheDirectoryService.ensureExternalOpenCacheDir(customCacheDir);

  /// Asynchronously ensures the thumbnail cache directory exists.
  static Future<Directory> ensureThumbnailCacheDir([String? customCacheDir]) =>
      CacheDirectoryService.ensureThumbnailCacheDir(customCacheDir);

  /// Asynchronously ensures the preview temp cache directory exists.
  static Future<Directory> ensurePreviewTempCacheDir([
    String? customCacheDir,
  ]) => CacheDirectoryService.ensurePreviewTempCacheDir(customCacheDir);

  /// Returns a deterministic local staging path without performing I/O.
  static String tempCachePathFor({
    required String serverId,
    required String remotePath,
    required String fileName,
    String? customCacheDir,
  }) => CacheDirectoryService.tempCachePathFor(
    serverId: serverId,
    remotePath: remotePath,
    fileName: fileName,
    customCacheDir: customCacheDir,
  );

  /// Measures live disk occupancy asynchronously.
  static Future<CacheDiskUsage> measureCacheDiskUsage([
    String? customCacheDir,
  ]) => CacheDirectoryService.measureCacheDiskUsage(customCacheDir);

  /// Clears external-open and preview scratch files asynchronously.
  static Future<int> clearExternalOpenCache([String? customCacheDir]) =>
      CacheDirectoryService.clearExternalOpenCache(customCacheDir);

  /// Clears disk-cached thumbnails asynchronously.
  static Future<int> clearThumbnailDiskCache([String? customCacheDir]) =>
      CacheDirectoryService.clearThumbnailDiskCache(customCacheDir);

  /// Clears all regenerable cache files asynchronously.
  static Future<int> clearTempCache([String? customCacheDir]) =>
      CacheDirectoryService.clearTempCache(customCacheDir);

  /// Asynchronously checks whether a staged file is fresh against [entry].
  static Future<bool> isStagedFileFresh(File file, FileEntry entry) =>
      CacheDirectoryService.isStagedFileFresh(file, entry);

  /// Downloads [entry] into the staging cache via the visible Transfer Queue.
  static Future<String> cacheViaTransferQueue({
    required WidgetRef ref,
    required String serverId,
    required FileEntry entry,
  }) => CacheDirectoryService.cacheViaTransferQueue(
    ref: ref,
    serverId: serverId,
    entry: entry,
  );

  @visibleForTesting
  static Future<bool> Function({
    required String url,
    required String mimeType,
    String? title,
    Map<String, String> headers,
    String? customPlayerPath,
  })?
  get debugExternalUrlLauncher => ExternalAppLauncher.debugExternalUrlLauncher;

  @visibleForTesting
  static set debugExternalUrlLauncher(
    Future<bool> Function({
      required String url,
      required String mimeType,
      String? title,
      Map<String, String> headers,
      String? customPlayerPath,
    })?
    value,
  ) => ExternalAppLauncher.debugExternalUrlLauncher = value;

  @visibleForTesting
  static Future<ExternalMediaLaunchResult> Function({
    required String url,
    required String mimeType,
    String? title,
    Map<String, String> headers,
    String? customPlayerPath,
    Duration? startPosition,
    required bool expectResult,
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
  })?
  get debugExternalMediaResultLauncher =>
      ExternalAppLauncher.debugExternalMediaResultLauncher;

  @visibleForTesting
  static set debugExternalMediaResultLauncher(
    Future<ExternalMediaLaunchResult> Function({
      required String url,
      required String mimeType,
      String? title,
      Map<String, String> headers,
      String? customPlayerPath,
      Duration? startPosition,
      required bool expectResult,
      required List<ExternalCompanionTrack> subtitleTracks,
      required List<ExternalCompanionTrack> audioTracks,
    })?
    value,
  ) => ExternalAppLauncher.debugExternalMediaResultLauncher = value;

  @visibleForTesting
  static Future<bool> Function(String localPath, {String? mimeType})?
  get debugNativeFileOpener => ExternalAppLauncher.debugNativeFileOpener;

  @visibleForTesting
  static set debugNativeFileOpener(
    Future<bool> Function(String localPath, {String? mimeType})? value,
  ) => ExternalAppLauncher.debugNativeFileOpener = value;

  @visibleForTesting
  static Future<ExternalMediaLaunchResult> Function(
    String localPath, {
    String? mimeType,
    Duration? startPosition,
    required bool expectResult,
  })?
  get debugLocalMediaResultOpener =>
      ExternalAppLauncher.debugLocalMediaResultOpener;

  @visibleForTesting
  static set debugLocalMediaResultOpener(
    Future<ExternalMediaLaunchResult> Function(
      String localPath, {
      String? mimeType,
      Duration? startPosition,
      required bool expectResult,
    })?
    value,
  ) => ExternalAppLauncher.debugLocalMediaResultOpener = value;

  @visibleForTesting
  static void Function({
    required List<ExternalCompanionTrack> subtitleTracks,
    required List<ExternalCompanionTrack> audioTracks,
  })?
  get debugExternalCompanionsObserver =>
      ExternalAppLauncher.debugExternalCompanionsObserver;

  @visibleForTesting
  static set debugExternalCompanionsObserver(
    void Function({
      required List<ExternalCompanionTrack> subtitleTracks,
      required List<ExternalCompanionTrack> audioTracks,
    })?
    value,
  ) => ExternalAppLauncher.debugExternalCompanionsObserver = value;

  @visibleForTesting
  static Future<List<ExternalPlayerPreference>> Function({
    required bool isAudio,
  })?
  get debugListAndroidExternalPlayers =>
      ExternalAppLauncher.debugListAndroidExternalPlayers;

  @visibleForTesting
  static set debugListAndroidExternalPlayers(
    Future<List<ExternalPlayerPreference>> Function({required bool isAudio})?
    value,
  ) => ExternalAppLauncher.debugListAndroidExternalPlayers = value;

  @visibleForTesting
  static Future<NativePickerOutcome> Function({
    required String title,
    String? initialDirectory,
  })?
  get debugDirectoryPickerOutcome =>
      NativePickerService.debugDirectoryPickerOutcome;

  @visibleForTesting
  static set debugDirectoryPickerOutcome(
    Future<NativePickerOutcome> Function({
      required String title,
      String? initialDirectory,
    })?
    value,
  ) => NativePickerService.debugDirectoryPickerOutcome = value;

  @visibleForTesting
  static void Function({String? preferredPackage, String? preferredActivity})?
  get debugExternalTargetObserver =>
      ExternalAppLauncher.debugExternalTargetObserver;

  @visibleForTesting
  static set debugExternalTargetObserver(
    void Function({String? preferredPackage, String? preferredActivity})? value,
  ) => ExternalAppLauncher.debugExternalTargetObserver = value;

  /// Detects an installed desktop external media player asynchronously.
  static Future<String?> detectDesktopExternalPlayer() =>
      ExternalAppLauncher.detectDesktopExternalPlayer();

  /// Lists compatible installed external media players on Android.
  static Future<List<ExternalPlayerPreference>> listAndroidExternalPlayers({
    required bool isAudio,
  }) => ExternalAppLauncher.listAndroidExternalPlayers(isAudio: isAudio);

  /// Launches a streaming media URL in an external player.
  static Future<bool> openExternalMediaUrl(
    String url, {
    required String mimeType,
    String? title,
    Map<String, String> headers = const <String, String>{},
    String? customPlayerPath,
    List<ExternalCompanionTrack> subtitleTracks =
        const <ExternalCompanionTrack>[],
    List<ExternalCompanionTrack> audioTracks = const <ExternalCompanionTrack>[],
    Duration? startPosition,
    String? preferredPackage,
    String? preferredActivity,
  }) => ExternalAppLauncher.openExternalMediaUrl(
    url,
    mimeType: mimeType,
    title: title,
    headers: headers,
    customPlayerPath: customPlayerPath,
    subtitleTracks: subtitleTracks,
    audioTracks: audioTracks,
    startPosition: startPosition,
    preferredPackage: preferredPackage,
    preferredActivity: preferredActivity,
  );

  /// Launches a streaming media URL in an external player and awaits result.
  static Future<ExternalMediaLaunchResult> openExternalMediaUrlForResult(
    String url, {
    required String mimeType,
    String? title,
    Map<String, String> headers = const <String, String>{},
    String? customPlayerPath,
    List<ExternalCompanionTrack> subtitleTracks =
        const <ExternalCompanionTrack>[],
    List<ExternalCompanionTrack> audioTracks = const <ExternalCompanionTrack>[],
    Duration? startPosition,
    bool expectResult = false,
    String? preferredPackage,
    String? preferredActivity,
  }) => ExternalAppLauncher.openExternalMediaUrlForResult(
    url,
    mimeType: mimeType,
    title: title,
    headers: headers,
    customPlayerPath: customPlayerPath,
    subtitleTracks: subtitleTracks,
    audioTracks: audioTracks,
    startPosition: startPosition,
    expectResult: expectResult,
    preferredPackage: preferredPackage,
    preferredActivity: preferredActivity,
  );

  /// Opens a local file with an external app and awaits optional result.
  static Future<ExternalMediaLaunchResult> openLocalFileForResult(
    String localPath, {
    String? mimeType,
    Duration? startPosition,
    bool expectResult = false,
    String? preferredPackage,
    String? preferredActivity,
  }) => ExternalAppLauncher.openLocalFileForResult(
    localPath,
    mimeType: mimeType,
    startPosition: startPosition,
    expectResult: expectResult,
    preferredPackage: preferredPackage,
    preferredActivity: preferredActivity,
  );

  /// Opens [localPath] with the OS default registered app.
  static Future<bool> openWithNativeApp(
    String localPath, {
    String? mimeType,
    String? preferredPackage,
    String? preferredActivity,
  }) => ExternalAppLauncher.openWithNativeApp(
    localPath,
    mimeType: mimeType,
    preferredPackage: preferredPackage,
    preferredActivity: preferredActivity,
  );

  /// Reveals [localPath] inside the OS file manager.
  static Future<bool> revealInFileManager(String localPath) =>
      OsShellIntegration.revealInFileManager(localPath);

  /// Shares plain text via Android's native Share Sheet.
  static Future<bool> shareText({required String text, String? subject}) =>
      OsShellIntegration.shareText(text: text, subject: subject);

  /// Shares a local file via Android's `FileProvider` + `ACTION_SEND`.
  static Future<bool> shareFile({
    required String localPath,
    String? mimeType,
  }) => OsShellIntegration.shareFile(localPath: localPath, mimeType: mimeType);

  /// Cleans up temporary Android SAF upload staging files.
  static Future<void> cleanupStagedUploads(List<String> paths) =>
      OsShellIntegration.cleanupStagedUploads(paths);

  /// Opens a native OS Save-File dialog.
  static Future<NativePickerOutcome> pickSaveFileOutcome({
    required String suggestedName,
    String title = 'Save File As',
    String? initialDirectory,
  }) => NativePickerService.pickSaveFileOutcome(
    suggestedName: suggestedName,
    title: title,
    initialDirectory: initialDirectory,
  );

  /// Opens a native OS Save-File dialog returning the picked path.
  static Future<String?> pickSaveFilePath({
    required String suggestedName,
    String title = 'Save File As',
    String? initialDirectory,
  }) => NativePickerService.pickSaveFilePath(
    suggestedName: suggestedName,
    title: title,
    initialDirectory: initialDirectory,
  );

  /// Opens a native multi-file Open-File dialog.
  static Future<NativePickerOutcome> pickOpenFilePaths({
    String title = 'Select Files to Upload',
  }) => NativePickerService.pickOpenFilePaths(title: title);

  /// Opens a native single-file Open-File dialog.
  static Future<String?> pickOpenFilePath({String title = 'Open File'}) =>
      NativePickerService.pickOpenFilePath(title: title);

  /// Opens a native OS Folder-Picker dialog.
  static Future<NativePickerOutcome> pickDirectoryOutcome({
    String title = 'Choose Folder',
    String? initialDirectory,
  }) => NativePickerService.pickDirectoryOutcome(
    title: title,
    initialDirectory: initialDirectory,
  );

  /// Opens a native OS Folder-Picker dialog returning the picked path.
  static Future<String?> pickDirectoryPath({
    String title = 'Choose Folder',
    String? initialDirectory,
  }) => NativePickerService.pickDirectoryPath(
    title: title,
    initialDirectory: initialDirectory,
  );
}
