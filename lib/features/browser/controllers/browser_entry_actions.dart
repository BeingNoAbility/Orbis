import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/smart_external_opener.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/src/rust/models.dart';

/// Shared browser file-action controller unifying Desktop, Mobile, and TV
/// folder/file operations, OpenList password-protected directory unlocking,
/// and entry preview dispatch (eliminating duplicated shell boilerplate and
/// preventing double `recordVisit` calls).
abstract final class BrowserEntryActions {
  static bool _passwordDialogOpen = false;

  /// Prompts for a new folder name and creates it in the active directory.
  static Future<void> promptNewFolder(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.l10n.folderName,
    );
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).createFolder(name);
  }

  /// Prompts to rename [entry] in the active directory.
  static Future<void> promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final strings = ref.read(appStringsProvider);
    final nextName = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.rename,
      label: strings.l10n.newName,
      initial: entry.name,
    );
    if (nextName == null || nextName.isEmpty || nextName == entry.name) return;
    await ref.read(browserProvider.notifier).rename(entry, nextName);
  }

  /// Prompts for a destination folder across Local Storage / current site /
  /// other sites and moves or copies [targets] there.
  static Future<void> promptMoveOrCopy(
    BuildContext context,
    WidgetRef ref, {
    required List<FileEntry> targets,
    required bool isCopy,
    bool openTransferDrawer = false,
    VoidCallback? onCompleted,
  }) async {
    final srcServerId = ref.read(activeServerIdProvider);
    if (srcServerId == null || targets.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    final currentPath = ref.read(browserProvider).path;
    final choice = await showOrbisDestinationPickerDialog(
      context: context,
      ref: ref,
      currentServerId: srcServerId,
      currentPath: currentPath,
      isMove: !isCopy,
    );
    if (choice == null) return;
    if (choice.serverId == srcServerId &&
        choice.dirPath == currentPath &&
        !isCopy) {
      return;
    }
    final names = targets.map((e) => e.name).toList(growable: false);
    final queued = await ref
        .read(browserProvider.notifier)
        .transferItemsTo(
          srcServerId: srcServerId,
          srcDir: currentPath,
          dstServerId: choice.serverId,
          dstDir: choice.dirPath,
          names: names,
          isMove: !isCopy,
        );
    onCompleted?.call();
    if (openTransferDrawer && queued > 0) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    if (!context.mounted || queued < 0) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          queued > 0
              ? (strings.l10n.queuedTransferS(queued, choice.serverName))
              : isCopy
              ? (strings.l10n.copiedItemSTo(
                  names.length,
                  choice.serverName,
                  choice.dirPath,
                ))
              : (strings.l10n.movedItemSTo(
                  names.length,
                  choice.serverName,
                  choice.dirPath,
                )),
        ),
      ),
    );
  }

  /// Opens the native multi-file picker and queues selected files for upload.
  static Future<void> promptUpload(
    BuildContext context,
    WidgetRef ref, {
    required String currentDir,
    bool allowManualPathFallback = false,
    bool openTransferDrawer = false,
  }) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final outcome = await NativeFileBridge.pickOpenFilePaths(
      title: strings.l10n.selectFilesToUpload,
    );
    if (outcome.status == NativePickerStatus.insufficientStorage) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings.l10n.uploadInsufficientSpace)),
        );
      }
      return;
    }
    if (outcome.status == NativePickerStatus.cancelled) return;
    var localPaths = outcome.paths;
    if (allowManualPathFallback &&
        outcome.status == NativePickerStatus.unavailable &&
        context.mounted) {
      final manual = await showOrbisTextDialog(
        context: context,
        strings: strings,
        title: strings.uploadFile,
        label: strings.l10n.localFilePath,
      );
      if (manual == null || manual.trim().isEmpty) return;
      localPaths = <String>[manual.trim()];
    }
    if (localPaths.isEmpty) return;
    for (final raw in localPaths) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final name = trimmed.split(RegExp(r'[/\\]')).last;
      final remotePath = currentDir == '/' ? '/$name' : '$currentDir/$name';
      await ref
          .read(transferListProvider.notifier)
          .enqueueUpload(
            serverId: serverId,
            localPath: trimmed,
            remotePath: remotePath,
          );
    }
    if (openTransferDrawer) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(strings.l10n.queuedFileSForUpload(localPaths.length)),
      ),
    );
  }

  /// Opens the native directory picker on Desktop and queues a local folder
  /// for recursive upload into [currentDir] via the shared Rust transfer engine.
  static Future<void> promptUploadFolder(
    BuildContext context,
    WidgetRef ref, {
    required String currentDir,
    bool openTransferDrawer = false,
  }) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null || serverId == kLocalServerId) return;
    final strings = ref.read(appStringsProvider);
    final picked = await NativeFileBridge.pickDirectoryPath(
      title: strings.l10n.selectFolderToUpload,
    );
    if (picked == null || picked.trim().isEmpty || !context.mounted) return;
    final normalized = picked.trim().replaceAll('\\', '/');
    final stripped = normalized.endsWith('/') && normalized.length > 1
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
    final slash = stripped.lastIndexOf('/');
    final srcDir = slash <= 0 ? '/' : stripped.substring(0, slash);
    final folderName = slash >= 0 ? stripped.substring(slash + 1) : stripped;
    if (folderName.isEmpty) return;

    final queued = await ref
        .read(browserProvider.notifier)
        .transferItemsTo(
          srcServerId: kLocalServerId,
          srcDir: srcDir,
          dstServerId: serverId,
          dstDir: currentDir,
          names: <String>[folderName],
          isMove: false,
        );
    if (!context.mounted || queued < 0) return;
    if (openTransferDrawer) {
      ref.read(transferDrawerProvider.notifier).setOpen(true);
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.l10n.queuedFolderForUpload(folderName))),
    );
  }

  /// Launches [entry] externally using [SmartExternalOpener].
  static Future<void> openExternally(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry, {
    bool openTransferDrawerOnDownload = false,
  }) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null || !context.mounted) return;
    await SmartExternalOpener.open(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: entry,
      openTransferDrawerOnDownload: openTransferDrawerOnDownload,
    );
  }

  /// Opens a folder (via [BrowserNotifier]) or dispatches a file to its
  /// preview route without duplicating `recordVisit` when [onOpenEntry] is
  /// supplied by [AdaptiveBrowserPage].
  static void openEntry(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry, {
    void Function(FileEntry entry)? onOpenEntry,
    VoidCallback? beforeEnterDir,
  }) {
    if (entry.isDir) {
      beforeEnterDir?.call();
      unawaited(ref.read(browserProvider.notifier).enterDirectory(entry));
      return;
    }
    if (onOpenEntry != null) {
      onOpenEntry(entry);
      return;
    }
    final serverId = ref.read(activeServerIdProvider);
    if (serverId != null) {
      ref
          .read(libraryProvider.notifier)
          .recordVisit(serverId: serverId, entry: entry);
    }
    final route = switch (entry.fileType) {
      FileType.video || FileType.audio => 'media',
      FileType.image => 'image',
      FileType.pdf => 'pdf',
      FileType.epub => 'epub',
      FileType.text => 'text',
      FileType.archive =>
        (entry.name.toLowerCase().endsWith('.zip') ||
                entry.name.toLowerCase().endsWith('.cbz'))
            ? 'archive'
            : 'info',
      _ => 'info',
    };
    final uri = Uri(
      path: '/preview/$route',
      queryParameters: <String, String>{
        'path': entry.path,
        'name': entry.name,
        if (route == 'archive' || route == 'info')
          'size': entry.size.toString(),
        if (route == 'info') 'type': entry.fileType.name,
      },
    );
    unawaited(context.push(uri.toString()));
  }

  /// Prompts for an OpenList protected-directory password and submits it to
  /// [BrowserNotifier.submitFolderPassword]. Deduplicated so rapid state
  /// emissions never stack multiple dialogs.
  static Future<void> promptFolderPassword(
    BuildContext context,
    WidgetRef ref, {
    required String path,
  }) async {
    if (_passwordDialogOpen || !context.mounted) return;
    _passwordDialogOpen = true;
    try {
      final strings = ref.read(appStringsProvider);
      final password = await FolderPasswordDialog.show(
        context,
        path: path,
        strings: strings,
      );
      if (password == null || password.isEmpty || !context.mounted) return;
      await ref.read(browserProvider.notifier).submitFolderPassword(password);
    } finally {
      _passwordDialogOpen = false;
    }
  }
}

/// Unified browser error & password-unlock banner shared across Desktop & Mobile.
class BrowserErrorBanner extends ConsumerWidget {
  /// Creates the banner.
  const BrowserErrorBanner({
    required this.rawError,
    required this.requiresPassword,
    required this.currentPath,
    this.rounded = false,
    super.key,
  });

  /// Raw error string from [BrowserState.errorMessage].
  final String rawError;

  /// True when the directory answered `[PASSWORD_REQUIRED]`.
  final bool requiresPassword;

  /// Current directory virtual path (for password unlock prompt).
  final String currentPath;

  /// Adds rounded margins (Mobile style) when true; full-bleed bar on Desktop.
  final bool rounded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final activeServer = ref.watch(activeServerProvider);
    final scheme = Theme.of(context).colorScheme;
    final message = formatCoreError(
      rawError,
      strings,
      serverType: activeServer?.serverType,
    );
    return Container(
      margin: rounded ? const EdgeInsets.fromLTRB(12, 6, 12, 4) : null,
      padding: EdgeInsets.symmetric(horizontal: rounded ? 12 : 14, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: rounded ? BorderRadius.circular(AppTheme.radiusMd) : null,
      ),
      child: Row(
        children: [
          Icon(
            requiresPassword
                ? Icons.lock_outline_rounded
                : Icons.error_outline_rounded,
            size: 18,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (requiresPassword)
            TextButton(
              onPressed: () => unawaited(
                BrowserEntryActions.promptFolderPassword(
                  context,
                  ref,
                  path: currentPath,
                ),
              ),
              child: Text(
                strings.l10n.unlock2,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            )
          else
            TextButton(
              onPressed: () =>
                  unawaited(ref.read(browserProvider.notifier).refresh()),
              child: Text(
                strings.refresh,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          IconButton(
            tooltip: strings.cancel,
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(browserProvider.notifier).dismissError(),
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: scheme.onErrorContainer,
            ),
          ),
        ],
      ),
    );
  }
}
