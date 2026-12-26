import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/path_normalizer.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/controllers/batch_conflict_resolver.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Resolved target directory for a direct-to-default download, indicating
/// whether a read-only or disconnected custom folder fell back to the OS default.
class ResolvedDownloadDirectory {
  /// Creates a resolved download directory result.
  const ResolvedDownloadDirectory({
    required this.dirPath,
    required this.usedFallback,
    this.configuredDir = '',
  });

  /// Effective writable host directory path.
  final String dirPath;

  /// True when [configuredDir] failed writability checks and fell back to [dirPath].
  final bool usedFallback;

  /// User-configured directory that failed validation (empty when not applicable).
  final String configuredDir;
}

/// Injectable host filesystem & path-provider adapter for download directory
/// resolution, enabling clean Riverpod DI without environment sniffing.
@immutable
class DownloadHostEnvironment {
  /// Creates a host environment adapter backed by real OS APIs.
  const DownloadHostEnvironment({
    this.getExternalStorageDir = _defaultGetExternalStorageDir,
    this.getApplicationDocumentsDir = _defaultGetApplicationDocumentsDir,
    this.ensureDirectoryExists = _defaultEnsureDirectoryExists,
    this.readHomeDirectory = _defaultReadHomeDirectory,
    this.readTempDirectoryPath = _defaultReadTempDirectoryPath,
    this.isIosOverride,
  });

  /// Creates a side-effect-free host environment adapter used when running
  /// against an in-memory repository (avoids platform channel & disk I/O).
  const DownloadHostEnvironment.memory({this.isIosOverride = false})
    : getExternalStorageDir = _memoryNullDir,
      getApplicationDocumentsDir = _memoryNullDir,
      ensureDirectoryExists = _memoryNoopEnsureDir,
      readHomeDirectory = _memoryEmptyHome,
      readTempDirectoryPath = _defaultReadTempDirectoryPath;

  /// Resolves Android external app-private storage directory.
  final Future<Directory?> Function() getExternalStorageDir;

  /// Resolves platform application documents directory.
  final Future<Directory?> Function() getApplicationDocumentsDir;

  /// Ensures [dirPath] exists on disk when writable.
  final Future<void> Function(String dirPath) ensureDirectoryExists;

  /// Reads the current user's home directory path (empty if unavailable).
  final String Function({required bool isWindows}) readHomeDirectory;

  /// Reads the OS temporary directory path.
  final String Function() readTempDirectoryPath;

  /// Optional test override for `Platform.isIOS`.
  final bool? isIosOverride;

  static Future<Directory?> _memoryNullDir() async => null;

  static Future<void> _memoryNoopEnsureDir(String _) async {}

  static String _memoryEmptyHome({required bool isWindows}) => '';

  static Future<Directory?> _defaultGetExternalStorageDir() async {
    try {
      return await getExternalStorageDirectory();
    } on MissingPluginException {
      return null;
    } on UnsupportedError {
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          'DownloadHostEnvironment: external storage dir unavailable: $error',
        );
      }
      return null;
    }
  }

  static Future<Directory?> _defaultGetApplicationDocumentsDir() async {
    try {
      return await getApplicationDocumentsDirectory();
    } on MissingPluginException {
      return null;
    } on UnsupportedError {
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          'DownloadHostEnvironment: app documents dir unavailable: $error',
        );
      }
      return null;
    }
  }

  static Future<void> _defaultEnsureDirectoryExists(String dirPath) async {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          'DownloadHostEnvironment: could not ensure directory $dirPath: $error',
        );
      }
    }
  }

  static String _defaultReadHomeDirectory({required bool isWindows}) {
    return isWindows
        ? (Platform.environment['USERPROFILE'] ?? '')
        : (Platform.environment['HOME'] ?? '');
  }

  static String _defaultReadTempDirectoryPath() => Directory.systemTemp.path;
}

/// Riverpod provider supplying [DownloadHostEnvironment] for download helpers.
final downloadHostEnvironmentProvider = Provider<DownloadHostEnvironment>((
  ref,
) {
  final repo = ref.watch(coreRepositoryProvider);
  if (repo is! RustCoreRepository) {
    return const DownloadHostEnvironment.memory();
  }
  return const DownloadHostEnvironment();
});

/// Callback signature executing a conflict-checked multi-directory transfer.
typedef GroupTransferRunner = Future<TransferConflictOutcome> Function(
  BuildContext context,
  WidgetRef ref, {
  required String srcServerId,
  required Map<String, List<String>> entriesByDir,
  required String dstServerId,
  required String dstDir,
  required bool isMove,
  bool openTransferDrawer,
  BrowserPaneId paneId,
});

/// Host path conversion, download directory validation, and download
/// orchestration helpers shared across Desktop, Mobile, and Preview views.
abstract final class BrowserDownloadHelper {
  /// Canonical virtual prefix used by Rust `LocalStorage` to represent
  /// Windows UNC shares (`\\server\share\...`) without losing the leading
  /// double-backslash during POSIX virtual-path normalization.
  static const String kUncVirtualPrefix = '/__unc__/';

  /// Optional test hook overriding real filesystem writability probing in
  /// [verifyDirectoryWritable] so unit tests can deterministically exercise
  /// read-only / unplugged-drive fallback without touching host storage.
  static Future<bool> Function(String dirPath)? directoryWriteProbeOverride;

  static bool _isWindowsDriveSegment(String seg) {
    if (seg.length != 2 || seg.codeUnitAt(1) != 0x3A) return false;
    final c = seg.codeUnitAt(0);
    return (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
  }

  /// Converts a host OS local path into Orbis's canonical local virtual path
  /// via the shared 2-layer [normalizeLocalVirtualPath] normalizer.
  static String localOsPathToVirtual(String rawPath) {
    try {
      return normalizeLocalVirtualPath(rawPath, isAndroid: false);
    } on ArgumentError {
      return '/';
    }
  }

  /// Converts an Orbis canonical local virtual path (e.g. `/C:/Users/Alice/Downloads`
  /// or `/__unc__/nas01/share/Downloads`) back to a host OS filesystem path suitable
  /// for `dart:io` `Directory`/`File` probes and native OS file dialogs.
  static String localVirtualPathToOs(
    String rawPath, {
    bool? isWindowsOverride,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return '';
    final isWin = isWindowsOverride ?? (!kIsWeb && Platform.isWindows);
    final segments = trimmed
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) return trimmed;
    if (segments.first == '__unc__' && segments.length >= 3) {
      return isWin ? '\\\\${segments.sublist(1).join('\\')}' : trimmed;
    }
    if (_isWindowsDriveSegment(segments.first)) {
      if (isWin || trimmed.startsWith('/')) {
        if (segments.length == 1) {
          return isWin ? '${segments.first}\\' : '${segments.first}/';
        }
        return isWin
            ? '${segments.first}\\${segments.sublist(1).join('\\')}'
            : '${segments.first}/${segments.sublist(1).join('/')}';
      }
    }
    return trimmed;
  }

  /// Splits a host OS local file or folder path into `(srcDir, name)` in
  /// Orbis's canonical local virtual path space for `probeTransferConflicts`
  /// and `transferItemsResolved`.
  static ({String srcDir, String name})? splitLocalPathForUpload(
    String rawPath, {
    bool allowTrailingSeparator = false,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return null;
    if (!allowTrailingSeparator &&
        (trimmed.endsWith('/') || trimmed.endsWith('\\'))) {
      return null;
    }

    if (!trimmed.contains('/') && !trimmed.contains('\\')) {
      if (trimmed == '.' ||
          trimmed == '..' ||
          _isWindowsDriveSegment(trimmed)) {
        return null;
      }
      return (srcDir: '/', name: trimmed);
    }

    final rawParts = trimmed
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (rawParts.isEmpty || rawParts.last == '.' || rawParts.last == '..') {
      return null;
    }

    final virtual = localOsPathToVirtual(trimmed);
    if (virtual == '/') return null;

    if (virtual.startsWith(kUncVirtualPrefix)) {
      final uncSegments = virtual
          .substring(kUncVirtualPrefix.length)
          .split('/')
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (uncSegments.length < 3) return null;
      final name = uncSegments.last;
      if (name == '.' || name == '..') return null;
      final parent = uncSegments.sublist(0, uncSegments.length - 1);
      return (srcDir: '$kUncVirtualPrefix${parent.join('/')}', name: name);
    }

    final slash = virtual.lastIndexOf('/');
    final name = slash >= 0 ? virtual.substring(slash + 1) : virtual;
    if (name.isEmpty || name == '.' || name == '..') return null;
    if (slash == 0 && _isWindowsDriveSegment(name)) return null;
    final srcDir = slash <= 0 ? '/' : virtual.substring(0, slash);
    return (srcDir: srcDir, name: name);
  }

  /// Groups [entries] by their actual POSIX parent directory (falling back to
  /// [fallbackDir] if an entry has an empty path), so search-result copies,
  /// moves, and downloads operate on each item's real parent folder.
  static Map<String, List<String>> groupEntriesByParentDir(
    List<FileEntry> entries, {
    required String fallbackDir,
  }) {
    final grouped = <String, List<String>>{};
    for (final entry in entries) {
      final rawParent = entry.path.isNotEmpty
          ? p.posix.dirname(entry.path)
          : fallbackDir;
      final parentDir = (rawParent.isEmpty || rawParent == '.')
          ? '/'
          : rawParent;
      final list = grouped.putIfAbsent(parentDir, () => <String>[]);
      if (!list.contains(entry.name)) {
        list.add(entry.name);
      }
    }
    return grouped;
  }

  /// Resolves the platform-default host download directory (used when
  /// [AppSettingsState.defaultDownloadDir] is empty or fails writability check).
  static Future<String> resolvePlatformDefaultDownloadDir({
    required List<LocalRootEntry> localRoots,
    required bool isAndroid,
    required bool hasAllFilesPermission,
    bool? isWindowsOverride,
    DownloadHostEnvironment environment = const DownloadHostEnvironment(),
  }) async {
    if (isAndroid) {
      if (hasAllFilesPermission) {
        return '$kAndroidInternalStorageRoot/Download/Orbis';
      }
      final ext = await environment.getExternalStorageDir();
      if (ext != null) {
        return p.join(ext.path, 'Downloads');
      }
      final docs = await environment.getApplicationDocumentsDir();
      if (docs != null) {
        return docs.path;
      }
      return environment.readTempDirectoryPath();
    }
    final isIos = environment.isIosOverride ?? (!kIsWeb && Platform.isIOS);
    if (isIos) {
      final docs = await environment.getApplicationDocumentsDir();
      if (docs != null) {
        return docs.path;
      }
      return environment.readTempDirectoryPath();
    }
    for (final root in localRoots) {
      if (root.kind == 'downloads' && root.path.trim().isNotEmpty) {
        return localVirtualPathToOs(
          root.path.trim(),
          isWindowsOverride: isWindowsOverride,
        );
      }
    }
    final isWin = isWindowsOverride ?? Platform.isWindows;
    final home = environment.readHomeDirectory(isWindows: isWin);
    if (home.isNotEmpty) {
      return p.join(home, 'Downloads');
    }
    return environment.readTempDirectoryPath();
  }

  /// Performs a real-disk writability probe (creating the directory if missing
  /// and writing + deleting a temporary `.orbis_write_probe` sentinel file).
  static Future<bool> verifyDirectoryWritable(
    String dirPath, {
    required bool isAndroid,
    required bool hasAllFilesPermission,
  }) async {
    final trimmed = localVirtualPathToOs(dirPath.trim());
    if (trimmed.isEmpty) return false;
    final override = directoryWriteProbeOverride;
    if (override != null) {
      return override(trimmed);
    }
    if (isAndroid && !hasAllFilesPermission) {
      final norm = normalizeBoundaryPath(trimmed);
      final isAppPrivate = norm.contains('/Android/data/');
      if (!isAppPrivate &&
          (isPathWithinBoundary(norm, kAndroidInternalStorageRoot) ||
              norm.startsWith('/storage/'))) {
        return false;
      }
    }
    try {
      final dir = Directory(trimmed);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final probe = File(
        p.join(
          dir.path,
          '.orbis_write_probe_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await probe.writeAsBytes(const <int>[0x4f], flush: true);
      if (await probe.exists()) {
        await probe.delete();
      }
      return true;
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          'BrowserDownloadHelper: write probe failed for $trimmed: $error',
        );
      }
      return false;
    }
  }

  /// Resolves the effective writable download directory from user settings,
  /// transparently falling back to the platform default when a custom folder
  /// has been deleted, unmounted, or lost write permissions.
  static Future<ResolvedDownloadDirectory> resolveDownloadDirectory(
    WidgetRef ref, {
    bool? isAndroidOverride,
  }) async {
    final settings = ref.read(appSettingsProvider);
    final environment = ref.read(downloadHostEnvironmentProvider);
    final bool isAndroid = isAndroidOverride ?? ref.read(isAndroidHostProvider);
    final bool hasAllFiles =
        ref.read(allFilesPermissionProvider).value ?? !isAndroid;
    final localRoots = ref.read(localRootsProvider);
    final platformDefault = await resolvePlatformDefaultDownloadDir(
      localRoots: localRoots,
      isAndroid: isAndroid,
      hasAllFilesPermission: hasAllFiles,
      environment: environment,
    );
    final configured = localVirtualPathToOs(settings.defaultDownloadDir.trim());
    if (configured.isEmpty) {
      await environment.ensureDirectoryExists(platformDefault);
      return ResolvedDownloadDirectory(
        dirPath: platformDefault,
        usedFallback: false,
      );
    }
    final writable = await verifyDirectoryWritable(
      configured,
      isAndroid: isAndroid,
      hasAllFilesPermission: hasAllFiles,
    );
    if (writable) {
      return ResolvedDownloadDirectory(
        dirPath: configured,
        usedFallback: false,
        configuredDir: configured,
      );
    }
    await environment.ensureDirectoryExists(platformDefault);
    return ResolvedDownloadDirectory(
      dirPath: platformDefault,
      usedFallback: true,
      configuredDir: configured,
    );
  }

  /// Unified download orchestrator shared across Desktop Primary, Desktop Split
  /// Secondary, Mobile Files, and Image Preview.
  static Future<void> downloadEntries(
    BuildContext context,
    WidgetRef ref, {
    required List<FileEntry> entries,
    required GroupTransferRunner transferGroups,
    BrowserPaneId paneId = BrowserPaneId.primary,
    String? serverIdOverride,
    String? fallbackSrcDir,
    bool openTransferDrawer = false,
    bool? isMobileOverride,
  }) async {
    final serverId = serverIdOverride ?? ref.read(paneServerIdProvider(paneId));
    if (serverId == null || serverId == kLocalServerId || entries.isEmpty) {
      return;
    }
    final strings = ref.read(appLocalizationsProvider);
    final isAndroidHost = ref.read(isAndroidHostProvider);
    final isMobilePlatform =
        isMobileOverride ?? (isAndroidHost || (!kIsWeb && Platform.isIOS));
    final settings = ref.read(appSettingsProvider);
    final effectiveMode = settings.effectiveDownloadMode(
      isMobile: isMobilePlatform,
    );
    final srcFallback =
        fallbackSrcDir ?? ref.read(directoryPaneProvider(paneId)).path;

    if (effectiveMode == DownloadDestinationMode.defaultDirectory) {
      await _downloadToDefaultDirectory(
        context: context,
        ref: ref,
        strings: strings,
        serverId: serverId,
        entries: entries,
        srcFallback: srcFallback,
        isAndroidHost: isAndroidHost,
        openTransferDrawer: openTransferDrawer,
        transferGroups: transferGroups,
        paneId: paneId,
      );
      return;
    }

    if (isMobilePlatform) {
      final resolved = await resolveDownloadDirectory(
        ref,
        isAndroidOverride: isAndroidHost,
      );
      if (!context.mounted) return;
      final choice = await showOrbisDestinationPickerDialog(
        context: context,
        ref: ref,
        currentServerId: kLocalServerId,
        currentPath: resolved.dirPath,
        isMove: false,
        localOnly: true,
        titleOverride: strings.chooseDownloadFolder,
        confirmLabelOverride: strings.useThisFolder,
      );
      if (choice == null || !context.mounted) return;
      await _runFolderTransferDownload(
        context: context,
        ref: ref,
        strings: strings,
        serverId: serverId,
        entries: entries,
        srcFallback: srcFallback,
        targetOsDir: choice.dirPath,
        openTransferDrawer: openTransferDrawer,
        transferGroups: transferGroups,
        paneId: paneId,
      );
      return;
    }

    await _downloadAskEveryTimeDesktop(
      context: context,
      ref: ref,
      strings: strings,
      settings: settings,
      serverId: serverId,
      entries: entries,
      srcFallback: srcFallback,
      openTransferDrawer: openTransferDrawer,
      transferGroups: transferGroups,
      paneId: paneId,
    );
  }

  static Future<void> _downloadToDefaultDirectory({
    required BuildContext context,
    required WidgetRef ref,
    required AppLocalizations strings,
    required String serverId,
    required List<FileEntry> entries,
    required String srcFallback,
    required bool isAndroidHost,
    required bool openTransferDrawer,
    required GroupTransferRunner transferGroups,
    required BrowserPaneId paneId,
  }) async {
    final resolved = await resolveDownloadDirectory(
      ref,
      isAndroidOverride: isAndroidHost,
    );
    if (resolved.usedFallback && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.downloadDirFallbackNotice(
              resolved.configuredDir,
              resolved.dirPath,
            ),
          ),
        ),
      );
    }
    if (!context.mounted) return;
    await _runFolderTransferDownload(
      context: context,
      ref: ref,
      strings: strings,
      serverId: serverId,
      entries: entries,
      srcFallback: srcFallback,
      targetOsDir: resolved.dirPath,
      openTransferDrawer: openTransferDrawer,
      transferGroups: transferGroups,
      paneId: paneId,
    );
  }

  static Future<void> _downloadAskEveryTimeDesktop({
    required BuildContext context,
    required WidgetRef ref,
    required AppLocalizations strings,
    required AppSettingsState settings,
    required String serverId,
    required List<FileEntry> entries,
    required String srcFallback,
    required bool openTransferDrawer,
    required GroupTransferRunner transferGroups,
    required BrowserPaneId paneId,
  }) async {
    final dirs = entries.where((e) => e.isDir).toList(growable: false);
    final files = entries.where((e) => !e.isDir).toList(growable: false);
    final initDir = localVirtualPathToOs(settings.defaultDownloadDir.trim());
    if (dirs.isEmpty && files.length == 1) {
      final file = files.first;
      final defaultPath = initDir.isNotEmpty
          ? p.join(initDir, file.name)
          : '${Directory.systemTemp.path}${Platform.pathSeparator}${file.name}';
      final outcome = await NativeFileBridge.pickSaveFileOutcome(
        suggestedName: file.name,
        title: strings.saveFileAs,
        initialDirectory: initDir.isNotEmpty ? initDir : null,
      );
      if (outcome.status == NativePickerStatus.cancelled) return;
      var target = outcome.singlePath;
      if (outcome.status == NativePickerStatus.unavailable && context.mounted) {
        target = await showOrbisTextDialog(
          context: context,
          strings: strings,
          title: strings.saveFileTo,
          label: strings.destinationPath,
          initial: defaultPath,
        );
      }
      if (target == null || target.trim().isEmpty) return;
      await ref
          .read(transferListProvider.notifier)
          .enqueueDownload(
            serverId: serverId,
            remotePath: file.path,
            localPath: target,
          );
      if (openTransferDrawer) {
        ref.read(transferDrawerProvider.notifier).setOpen(true);
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.queuedDownload(file.name, target))),
      );
      return;
    }

    final dirPath = await NativeFileBridge.pickDirectoryPath(
      title: strings.chooseDownloadFolder,
      initialDirectory: initDir.isNotEmpty ? initDir : null,
    );
    if (dirPath == null || dirPath.trim().isEmpty || !context.mounted) return;
    await _runFolderTransferDownload(
      context: context,
      ref: ref,
      strings: strings,
      serverId: serverId,
      entries: entries,
      srcFallback: srcFallback,
      targetOsDir: dirPath,
      openTransferDrawer: openTransferDrawer,
      transferGroups: transferGroups,
      paneId: paneId,
    );
  }

  static Future<void> _runFolderTransferDownload({
    required BuildContext context,
    required WidgetRef ref,
    required AppLocalizations strings,
    required String serverId,
    required List<FileEntry> entries,
    required String srcFallback,
    required String targetOsDir,
    required bool openTransferDrawer,
    required GroupTransferRunner transferGroups,
    required BrowserPaneId paneId,
  }) async {
    if (!context.mounted) return;
    final grouped = groupEntriesByParentDir(entries, fallbackDir: srcFallback);
    final outcome = await transferGroups(
      context,
      ref,
      srcServerId: serverId,
      entriesByDir: grouped,
      dstServerId: kLocalServerId,
      dstDir: localOsPathToVirtual(targetOsDir),
      isMove: false,
      openTransferDrawer: openTransferDrawer,
      paneId: paneId,
    );
    if (outcome.cancelled || outcome.hasError || !context.mounted) return;
    if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(strings.conflictAllSkipped(outcome.skippedCount)),
        ),
      );
      return;
    }
    final count = outcome.queuedTasks > 0
        ? outcome.queuedTasks
        : outcome.executedCount;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          entries.length == 1 && !entries.first.isDir && count == 1
              ? strings.queuedDownload(
                  entries.first.name,
                  p.join(targetOsDir, entries.first.name),
                )
              : count > 0
              ? strings.queuedFileSForDownload(count)
              : strings.emptyFolder,
        ),
      ),
    );
  }
}
