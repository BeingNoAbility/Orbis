import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/src/rust/models.dart';

/// Displays the Option A unified anchored frosted-glass context menu for a file
/// or folder row/card and returns the chosen action identifier.
Future<String?> showDesktopEntryContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required FileEntry entry,
}) {
  final strings = ref.read(appStringsProvider);
  final shortcuts = ref.read(appSettingsProvider).shortcuts;
  final activeServerId = ref.read(activeServerIdProvider);
  final perms = ref.read(activeDirectoryPermissionsProvider);
  final clip = ref.read(remoteClipboardProvider);
  final isStarred = ref
      .read(libraryProvider)
      .isFavorite(activeServerId, entry.path);
  final canPasteHere = canPasteRemoteClipboard(
    clip: clip,
    activeServerId: activeServerId,
    activePerms: perms,
  );
  String? hint(String id) => shortcuts[id];

  final entries = <OrbisMenuEntry>[
    OrbisMenuAction(
      OrbisMenuItem(
        id: entry.isDir ? 'open' : 'preview',
        label: entry.isDir ? strings.open : strings.preview,
        icon: entry.isDir
            ? Icons.folder_open_rounded
            : Icons.play_circle_outline_rounded,
        trailingHint: 'Enter',
      ),
    ),
    if (!entry.isDir)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'open_external',
          label: strings.openExternalApp,
          icon: Icons.open_in_new_rounded,
        ),
      ),
    const OrbisMenuDivider(),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'remote_copy',
        label: strings.isZh ? '复制' : 'Copy',
        icon: Icons.copy_rounded,
        trailingHint: hint('copy') ?? 'Ctrl+C',
      ),
    ),
    if (perms.canMove)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'remote_cut',
          label: strings.isZh ? '剪切' : 'Cut',
          icon: Icons.content_cut_rounded,
          trailingHint: hint('cut') ?? 'Ctrl+X',
        ),
      ),
    if (canPasteHere && clip != null)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'remote_paste',
          label: strings.isZh
              ? '粘贴到此（${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项）'
              : 'Paste Here (${clip.isCut ? 'Move' : 'Copy'} ${clip.names.length})',
          icon: Icons.content_paste_rounded,
          trailingHint: hint('paste') ?? 'Ctrl+V',
        ),
      ),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'remote_copy_to',
        label: strings.isZh ? '复制到…' : 'Copy to…',
        icon: Icons.file_copy_outlined,
      ),
    ),
    if (perms.canMove)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'remote_move',
          label: strings.isZh ? '移动到…' : 'Move to…',
          icon: Icons.drive_file_move_outlined,
        ),
      ),
    const OrbisMenuDivider(),
    if (!entry.isDir) ...[
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'download',
          label: strings.isZh ? '下载到…' : 'Download to…',
          icon: Icons.download_outlined,
        ),
      ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'share_link',
          label: strings.isZh ? '分享直链 / 二维码' : 'Share Link / QR',
          icon: Icons.share_outlined,
        ),
      ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'copy_link',
          label: strings.copyProxyLink,
          icon: Icons.link_rounded,
        ),
      ),
    ],
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'pin',
        label: entry.isDir
            ? (isStarred ? strings.unpinFromSidebar : strings.pinToQuickAccess)
            : (isStarred
                  ? (strings.isZh ? '取消收藏' : 'Remove from Favorites')
                  : (strings.isZh ? '加入收藏夹' : 'Add to Favorites')),
        icon: isStarred
            ? Icons.star_rounded
            : (entry.isDir
                  ? Icons.push_pin_outlined
                  : Icons.star_border_rounded),
      ),
    ),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'inspect',
        label: strings.inspect,
        icon: Icons.info_outline_rounded,
      ),
    ),
    if (perms.canRename)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'rename',
          label: strings.rename,
          icon: Icons.drive_file_rename_outline,
          trailingHint: hint('rename') ?? 'F2',
        ),
      ),
    if (perms.canDelete) ...[
      const OrbisMenuDivider(),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'delete',
          label: strings.delete,
          icon: Icons.delete_outline_rounded,
          trailingHint: hint('delete') ?? 'Del',
          destructive: true,
        ),
      ),
    ],
  ];

  return showOrbisFrostedMenu(
    context: context,
    anchorPosition: globalPosition,
    entries: entries,
    minWidth: 224,
    maxWidth: 280,
  );
}

/// Displays the Option A unified anchored frosted-glass context menu for blank
/// whitespace inside the Desktop file pane.
Future<String?> showDesktopBlankContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required DesktopViewMode viewMode,
  bool supportsOfflineDl = false,
}) {
  final strings = ref.read(appStringsProvider);
  final settings = ref.read(appSettingsProvider);
  final shortcuts = settings.shortcuts;
  final perms = ref.read(activeDirectoryPermissionsProvider);
  final clip = ref.read(remoteClipboardProvider);
  final activeServerId = ref.read(activeServerIdProvider);
  final canPasteHere = canPasteRemoteClipboard(
    clip: clip,
    activeServerId: activeServerId,
    activePerms: perms,
  );

  final entries = <OrbisMenuEntry>[
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'refresh',
        label: strings.refresh,
        icon: Icons.refresh_rounded,
        trailingHint: shortcuts['refresh'] ?? 'F5',
      ),
    ),
    if (canPasteHere && clip != null)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'remote_paste',
          label: strings.isZh
              ? '粘贴到此（${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项）'
              : 'Paste Here (${clip.isCut ? 'Move' : 'Copy'} ${clip.names.length})',
          icon: Icons.content_paste_rounded,
          trailingHint: shortcuts['paste'] ?? 'Ctrl+V',
        ),
      ),
    if (perms.canWrite) ...[
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'new_folder',
          label: strings.newFolder,
          icon: Icons.create_new_folder_outlined,
          trailingHint: shortcuts['newFolder'],
        ),
      ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'upload',
          label: strings.uploadFile,
          icon: Icons.upload_file_outlined,
        ),
      ),
    ],
    if (supportsOfflineDl && perms.canOfflineDl)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'offline_download',
          label: strings.isZh ? '添加云端离线下载' : 'Add Cloud Offline Download',
          icon: Icons.cloud_download_outlined,
        ),
      ),
    const OrbisMenuDivider(),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'toggle_view',
        label: viewMode == DesktopViewMode.details
            ? strings.switchToGrid
            : strings.switchToList,
        icon: viewMode == DesktopViewMode.details
            ? Icons.grid_view_outlined
            : Icons.view_list_outlined,
        trailingHint: shortcuts['toggleViewMode'],
      ),
    ),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'toggle_grid_preview',
        label: strings.toggleGridPreview,
        icon: settings.gridInlinePreview
            ? Icons.check_box_outlined
            : Icons.check_box_outline_blank,
        checked: settings.gridInlinePreview,
      ),
    ),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'select_all',
        label: strings.selectAll,
        icon: Icons.select_all_rounded,
        trailingHint: shortcuts['selectAll'] ?? 'Ctrl+A',
      ),
    ),
  ];

  return showOrbisFrostedMenu(
    context: context,
    anchorPosition: globalPosition,
    entries: entries,
    minWidth: 224,
    maxWidth: 280,
  );
}

/// Lifecycle-safe bilingual single-line text input dialog for Rename / New Folder /
/// Move / Speed Limit.
Future<String?> promptDesktopTextDialog(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  AppStrings? strings,
}) {
  final effectiveStrings =
      strings ??
      AppStrings(
        Localizations.maybeLocaleOf(context)?.languageCode == 'en'
            ? AppLanguage.en
            : AppLanguage.zh,
      );
  return showOrbisTextDialog(
    context: context,
    strings: effectiveStrings,
    title: title,
    label: label,
    initial: initial,
  );
}
