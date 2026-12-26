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

/// Exhaustive action identifiers for the Desktop file/folder entry context menu.
enum DesktopEntryMenuAction {
  open,
  preview,
  openExternal,
  remoteCopy,
  remoteCut,
  remotePaste,
  remoteCopyTo,
  remoteMove,
  copyToOtherPane,
  moveToOtherPane,
  download,
  shareLink,
  copyLink,
  pin,
  inspect,
  rename,
  delete,
  deletePermanent,
}

/// Exhaustive action identifiers for the Desktop blank-area context menu.
enum DesktopBlankMenuAction {
  refresh,
  remotePaste,
  newFolder,
  upload,
  uploadFolder,
  offlineDownload,
  toggleView,
  toggleGridPreview,
  selectAll,
}

/// Displays the unified anchored frosted-glass context menu for a file or
/// folder row/card and returns the chosen typed [DesktopEntryMenuAction].
Future<DesktopEntryMenuAction?> showDesktopEntryContextMenu({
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
}) async {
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

  final picked = await showOrbisFrostedMenu(
    context: context,
    anchorPosition: globalPosition,
    entries: entries,
    minWidth: 224,
    maxWidth: 280,
  );
  if (picked == null) return null;
  for (final action in DesktopEntryMenuAction.values) {
    if (action.name == picked) return action;
  }
  return null;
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
        id: entry.isDir
            ? DesktopEntryMenuAction.open.name
            : DesktopEntryMenuAction.preview.name,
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
          id: DesktopEntryMenuAction.openExternal.name,
          label: strings.openExternalApp,
          icon: Icons.open_in_new_rounded,
        ),
      ),
    const OrbisMenuDivider(),
    OrbisMenuAction(
      OrbisMenuItem(
        id: DesktopEntryMenuAction.remoteCopy.name,
        label: strings.copy,
        icon: Icons.copy_rounded,
        trailingHint: hint('copy') ?? 'Ctrl+C',
      ),
    ),
    if (perms.canMove)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.remoteCut.name,
          label: strings.cut,
          icon: Icons.content_cut_rounded,
          trailingHint: hint('cut') ?? 'Ctrl+X',
        ),
      ),
    if (canPasteHere && clip != null)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.remotePaste.name,
          label: clip.isCut
              ? strings.pasteHereMove(clip.names.length)
              : strings.pasteHereCopy(clip.names.length),
          icon: Icons.content_paste_rounded,
          trailingHint: hint('paste') ?? 'Ctrl+V',
        ),
      ),
    OrbisMenuAction(
      OrbisMenuItem(
        id: DesktopEntryMenuAction.remoteCopyTo.name,
        label: strings.copyTo,
        icon: Icons.file_copy_outlined,
      ),
    ),
    if (perms.canMove)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.remoteMove.name,
          label: strings.moveTo,
          icon: Icons.drive_file_move_outlined,
        ),
      ),
    if (canCopyToOtherPane)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.copyToOtherPane.name,
          label: copyToOtherLabel ?? strings.copyToRightPane,
          icon: Icons.compare_arrows_rounded,
        ),
      ),
    if (canMoveToOtherPane)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.moveToOtherPane.name,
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
          id: DesktopEntryMenuAction.download.name,
          label: strings.downloadTo,
          icon: Icons.download_outlined,
        ),
      ),
    if (!entry.isDir) ...[
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.shareLink.name,
          label: strings.shareLinkQr,
          icon: Icons.share_outlined,
        ),
      ),
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.copyLink.name,
          label: strings.copyProxyLink,
          icon: Icons.link_rounded,
        ),
      ),
    ],
    OrbisMenuAction(
      OrbisMenuItem(
        id: DesktopEntryMenuAction.pin.name,
        label: isStarred ? strings.removeFromFavorites : strings.addToFavorites,
        icon: isStarred ? Icons.star_rounded : Icons.star_border_rounded,
      ),
    ),
    if (showInspect)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.inspect.name,
          label: strings.inspect,
          icon: Icons.info_outline_rounded,
        ),
      ),
    if (perms.canRename)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopEntryMenuAction.rename.name,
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
            id: DesktopEntryMenuAction.delete.name,
            label: strings.moveToTrash,
            icon: Icons.delete_outline_rounded,
            trailingHint: hint('delete') ?? 'Del',
          ),
        ),
        OrbisMenuAction(
          OrbisMenuItem(
            id: DesktopEntryMenuAction.deletePermanent.name,
            label: strings.deletePermanently,
            icon: Icons.delete_forever_outlined,
            trailingHint: 'Shift+Del',
            destructive: true,
          ),
        ),
      ] else
        OrbisMenuAction(
          OrbisMenuItem(
            id: DesktopEntryMenuAction.delete.name,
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
/// whitespace inside the Desktop file pane and returns a typed [DesktopBlankMenuAction].
Future<DesktopBlankMenuAction?> showDesktopBlankContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required DesktopViewMode viewMode,
  bool supportsOfflineDl = false,
  bool supportsUploadFolder = false,
  String? serverIdOverride,
  AccountPermissions? permissionsOverride,
}) async {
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
        id: DesktopBlankMenuAction.refresh.name,
        label: strings.refresh,
        icon: Icons.refresh_rounded,
        trailingHint: shortcuts['refresh'] ?? 'F5',
      ),
    ),
    if (canPasteHere && clip != null)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopBlankMenuAction.remotePaste.name,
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
          id: DesktopBlankMenuAction.newFolder.name,
          label: strings.newFolder,
          icon: Icons.create_new_folder_outlined,
          trailingHint: shortcuts['newFolder'],
        ),
      ),
      if (activeServerId != kLocalServerId)
        OrbisMenuAction(
          OrbisMenuItem(
            id: DesktopBlankMenuAction.upload.name,
            label: strings.uploadFile,
            icon: Icons.upload_file_outlined,
          ),
        ),
      if (supportsUploadFolder)
        OrbisMenuAction(
          OrbisMenuItem(
            id: DesktopBlankMenuAction.uploadFolder.name,
            label: strings.uploadFolder,
            icon: Icons.drive_folder_upload_outlined,
          ),
        ),
    ],
    if (supportsOfflineDl && perms.canOfflineDl)
      OrbisMenuAction(
        OrbisMenuItem(
          id: DesktopBlankMenuAction.offlineDownload.name,
          label: strings.addCloudOfflineDownload,
          icon: Icons.cloud_download_outlined,
        ),
      ),
    const OrbisMenuDivider(),
    OrbisMenuAction(
      OrbisMenuItem(
        id: DesktopBlankMenuAction.toggleView.name,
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
        id: DesktopBlankMenuAction.toggleGridPreview.name,
        label: strings.toggleGridPreview,
        icon: settings.gridInlinePreview
            ? Icons.check_box_outlined
            : Icons.check_box_outline_blank,
        checked: settings.gridInlinePreview,
      ),
    ),
    OrbisMenuAction(
      OrbisMenuItem(
        id: DesktopBlankMenuAction.selectAll.name,
        label: strings.selectAll,
        icon: Icons.select_all_rounded,
        trailingHint: shortcuts['selectAll'] ?? 'Ctrl+A',
      ),
    ),
  ];

  final picked = await showOrbisFrostedMenu(
    context: context,
    anchorPosition: globalPosition,
    entries: entries,
    minWidth: 224,
    maxWidth: 280,
  );
  if (picked == null) return null;
  for (final action in DesktopBlankMenuAction.values) {
    if (action.name == picked) return action;
  }
  return null;
}
