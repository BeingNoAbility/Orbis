import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Displays the unified anchored frosted-glass context menu for a file or
/// folder row/card and returns the chosen action identifier.
Future<String?> showDesktopEntryContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required FileEntry entry,
  String? serverIdOverride,
  AccountPermissions? permissionsOverride,
  bool showInspect = true,
  bool canCopyToOtherPane = false,
  bool canMoveToOtherPane = false,
  String? copyToOtherLabel,
  String? moveToOtherLabel,
}) {
  final strings = ref.read(appLocalizationsProvider);
  final shortcuts = ref.read(appSettingsProvider).shortcuts;
  final activeServerId = serverIdOverride ?? ref.read(activeServerIdProvider);
  final AccountPermissions perms =
      permissionsOverride ?? ref.read(activeDirectoryPermissionsProvider);
  final clip = ref.read(remoteClipboardProvider);
  final isStarred = ref
      .read(libraryProvider)
      .isFavorite(activeServerId, entry.path);
  final canPasteHere = canPasteRemoteClipboard(
    clip: clip,
    activeServerId: activeServerId,
    activePerms: perms,
  );

  final entries = <OrbisMenuEntry>[
    ..._buildEntryTransferMenuItems(
      strings: strings,
      shortcuts: shortcuts,
      entry: entry,
      perms: perms,
      clip: clip,
      canPasteHere: canPasteHere,
      canCopyToOtherPane: canCopyToOtherPane,
      canMoveToOtherPane: canMoveToOtherPane,
      copyToOtherLabel: copyToOtherLabel,
      moveToOtherLabel: moveToOtherLabel,
    ),
    const OrbisMenuDivider(),
    ..._buildEntryMetadataMenuItems(
      strings: strings,
      shortcuts: shortcuts,
      entry: entry,
      activeServerId: activeServerId,
      perms: perms,
      isStarred: isStarred,
      showInspect: showInspect,
      supportsDesktopTrash:
          activeServerId == kLocalServerId &&
          !kIsWeb &&
          !ref.read(isAndroidHostProvider) &&
          (Platform.isWindows || Platform.isMacOS || Platform.isLinux),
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

List<OrbisMenuEntry> _buildEntryTransferMenuItems({
  required AppLocalizations strings,
  required Map<String, String> shortcuts,
  required FileEntry entry,
  required AccountPermissions perms,
  required RemoteClipboardState? clip,
  required bool canPasteHere,
  required bool canCopyToOtherPane,
  required bool canMoveToOtherPane,
  required String? copyToOtherLabel,
  required String? moveToOtherLabel,
}) {
  String? hint(String id) => shortcuts[id];
  return <OrbisMenuEntry>[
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
        label: strings.copy,
        icon: Icons.copy_rounded,
        trailingHint: hint('copy') ?? 'Ctrl+C',
      ),
    ),
    if (perms.canMove)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'remote_cut',
          label: strings.cut,
          icon: Icons.content_cut_rounded,
          trailingHint: hint('cut') ?? 'Ctrl+X',
        ),
      ),
    if (canPasteHere && clip != null)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'remote_paste',
          label: clip.isCut
              ? strings.pasteHereMove(clip.names.length)
              : strings.pasteHereCopy(clip.names.length),
          icon: Icons.content_paste_rounded,
          trailingHint: hint('paste') ?? 'Ctrl+V',
        ),
      ),
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'remote_copy_to',
        label: strings.copyTo,
        icon: Icons.file_copy_outlined,
      ),
    ),
    if (perms.canMove)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'remote_move',
          label: strings.moveTo,
          icon: Icons.drive_file_move_outlined,
        ),
      ),
    if (canCopyToOtherPane)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'copy_to_other_pane',
          label: copyToOtherLabel ?? strings.copyToRightPane,
          icon: Icons.compare_arrows_rounded,
        ),
      ),
    if (canMoveToOtherPane)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'move_to_other_pane',
          label: moveToOtherLabel ?? strings.moveToRightPane,
          icon: Icons.drive_file_move_rounded,
        ),
      ),
  ];
}

List<OrbisMenuEntry> _buildEntryMetadataMenuItems({
  required AppLocalizations strings,
  required Map<String, String> shortcuts,
  required FileEntry entry,
  required String? activeServerId,
  required AccountPermissions perms,
  required bool isStarred,
  required bool showInspect,
  required bool supportsDesktopTrash,
}) {
  String? hint(String id) => shortcuts[id];
  return <OrbisMenuEntry>[
    if (activeServerId != null && activeServerId != kLocalServerId)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'download',
          label: strings.downloadTo,
          icon: Icons.download_outlined,
        ),
      ),
    if (!entry.isDir) ...[
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'share_link',
          label: strings.shareLinkQr,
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
        label: isStarred ? strings.removeFromFavorites : strings.addToFavorites,
        icon: isStarred ? Icons.star_rounded : Icons.star_border_rounded,
      ),
    ),
    if (showInspect)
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
      if (supportsDesktopTrash) ...[
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'delete',
            label: strings.moveToTrash,
            icon: Icons.delete_outline_rounded,
            trailingHint: hint('delete') ?? 'Del',
          ),
        ),
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'delete_permanent',
            label: strings.deletePermanently,
            icon: Icons.delete_forever_outlined,
            trailingHint: 'Shift+Del',
            destructive: true,
          ),
        ),
      ] else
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
}

/// Displays the unified anchored frosted-glass context menu for blank
/// whitespace inside the Desktop file pane.
Future<String?> showDesktopBlankContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required DesktopViewMode viewMode,
  bool supportsOfflineDl = false,
  bool supportsUploadFolder = false,
  String? serverIdOverride,
  AccountPermissions? permissionsOverride,
}) {
  final strings = ref.read(appLocalizationsProvider);
  final settings = ref.read(appSettingsProvider);
  final shortcuts = settings.shortcuts;
  final AccountPermissions perms =
      permissionsOverride ?? ref.read(activeDirectoryPermissionsProvider);
  final clip = ref.read(remoteClipboardProvider);
  final activeServerId = serverIdOverride ?? ref.read(activeServerIdProvider);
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
          label: clip.isCut
              ? strings.pasteHereMove(clip.names.length)
              : strings.pasteHereCopy(clip.names.length),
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
      if (activeServerId != kLocalServerId)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'upload',
            label: strings.uploadFile,
            icon: Icons.upload_file_outlined,
          ),
        ),
      if (supportsUploadFolder)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'upload_folder',
            label: strings.uploadFolder,
            icon: Icons.drive_folder_upload_outlined,
          ),
        ),
    ],
    if (supportsOfflineDl && perms.canOfflineDl)
      OrbisMenuAction(
        OrbisMenuItem(
          id: 'offline_download',
          label: strings.addCloudOfflineDownload,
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
