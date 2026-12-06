import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/src/rust/models.dart';

/// Displays the right-click context menu for a file or folder row/card and
/// returns the chosen action identifier (or `null` if dismissed).
Future<String?> showDesktopEntryContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required FileEntry entry,
}) {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final position = RelativeRect.fromRect(
    Rect.fromPoints(globalPosition, globalPosition),
    Offset.zero & overlay.size,
  );
  final strings = ref.read(appStringsProvider);
  final activeServerId = ref.read(activeServerIdProvider);
  final clip = ref.read(remoteClipboardProvider);
  final canPasteHere =
      clip != null && activeServerId != null && clip.serverId == activeServerId;

  return showMenu<String>(
    context: context,
    position: position,
    popUpAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 80),
      reverseDuration: Duration(milliseconds: 60),
    ),
    items: <PopupMenuEntry<String>>[
      PopupMenuItem<String>(
        value: entry.isDir ? 'open' : 'preview',
        child: Text(entry.isDir ? strings.open : strings.preview),
      ),
      if (!entry.isDir)
        PopupMenuItem<String>(
          value: 'open_external',
          child: Text(strings.openExternalApp),
        ),
      const PopupMenuDivider(),
      PopupMenuItem<String>(
        value: 'remote_copy',
        child: Text(strings.isZh ? '复制（站内）' : 'Copy (Remote)'),
      ),
      PopupMenuItem<String>(
        value: 'remote_cut',
        child: Text(strings.isZh ? '剪切（站内）' : 'Cut (Remote)'),
      ),
      if (canPasteHere)
        PopupMenuItem<String>(
          value: 'remote_paste',
          child: Text(
            strings.isZh
                ? '粘贴到此处（${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项）'
                : 'Paste Here (${clip.isCut ? 'Move' : 'Copy'} ${clip.names.length})',
          ),
        ),
      PopupMenuItem<String>(
        value: 'remote_move',
        child: Text(strings.isZh ? '移动到…' : 'Move to…'),
      ),
      const PopupMenuDivider(),
      if (!entry.isDir) ...[
        PopupMenuItem<String>(
          value: 'download',
          child: Text(strings.isZh ? '下载到…' : 'Download to…'),
        ),
        PopupMenuItem<String>(
          value: 'copy_file',
          child: Text(
            strings.isZh
                ? '复制到电脑剪贴板 (Ctrl+C)'
                : 'Copy to Computer Clipboard (Ctrl+C)',
          ),
        ),
        PopupMenuItem<String>(
          value: 'copy_link',
          child: Text(strings.copyProxyLink),
        ),
      ],
      if (entry.isDir)
        PopupMenuItem<String>(
          value: 'pin',
          child: Text(
            ref.read(libraryProvider).isFavorite(activeServerId, entry.path)
                ? strings.unpinFromSidebar
                : strings.pinToQuickAccess,
          ),
        ),
      PopupMenuItem<String>(value: 'inspect', child: Text(strings.inspect)),
      PopupMenuItem<String>(value: 'rename', child: Text(strings.rename)),
      PopupMenuItem<String>(value: 'delete', child: Text(strings.delete)),
    ],
  );
}

/// Displays the right-click context menu for blank whitespace inside the
/// Desktop file pane and returns the chosen action identifier.
Future<String?> showDesktopBlankContextMenu({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required DesktopViewMode viewMode,
}) {
  final strings = ref.read(appStringsProvider);
  final settings = ref.read(appSettingsProvider);
  final clip = ref.read(remoteClipboardProvider);
  final activeServerId = ref.read(activeServerIdProvider);
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final position = RelativeRect.fromRect(
    Rect.fromPoints(globalPosition, globalPosition),
    Offset.zero & overlay.size,
  );
  return showMenu<String>(
    context: context,
    position: position,
    popUpAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 80),
      reverseDuration: Duration(milliseconds: 60),
    ),
    items: <PopupMenuEntry<String>>[
      PopupMenuItem<String>(
        value: 'refresh',
        child: Row(
          children: [
            const Icon(Icons.refresh_rounded, size: 17),
            const SizedBox(width: 10),
            Text(strings.refresh),
          ],
        ),
      ),
      if (clip != null && clip.serverId == activeServerId)
        PopupMenuItem<String>(
          value: 'remote_paste',
          child: Row(
            children: [
              const Icon(Icons.content_paste_rounded, size: 17),
              const SizedBox(width: 10),
              Text(
                strings.isZh
                    ? '粘贴到此处（${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项）'
                    : 'Paste Here (${clip.isCut ? 'Move' : 'Copy'} ${clip.names.length})',
              ),
            ],
          ),
        ),
      PopupMenuItem<String>(
        value: 'new_folder',
        child: Row(
          children: [
            const Icon(Icons.create_new_folder_outlined, size: 17),
            const SizedBox(width: 10),
            Text(strings.newFolder),
          ],
        ),
      ),
      PopupMenuItem<String>(
        value: 'upload',
        child: Row(
          children: [
            const Icon(Icons.upload_file_outlined, size: 17),
            const SizedBox(width: 10),
            Text(strings.uploadFile),
          ],
        ),
      ),
      const PopupMenuDivider(),
      PopupMenuItem<String>(
        value: 'toggle_view',
        child: Row(
          children: [
            Icon(
              viewMode == DesktopViewMode.details
                  ? Icons.grid_view_outlined
                  : Icons.view_list_outlined,
              size: 17,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                viewMode == DesktopViewMode.details
                    ? strings.switchToGrid
                    : strings.switchToList,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      PopupMenuItem<String>(
        value: 'toggle_grid_preview',
        child: Row(
          children: [
            Icon(
              settings.gridInlinePreview
                  ? Icons.check_box_outlined
                  : Icons.check_box_outline_blank,
              size: 17,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                strings.toggleGridPreview,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      PopupMenuItem<String>(
        value: 'select_all',
        child: Row(
          children: [
            const Icon(Icons.select_all_rounded, size: 17),
            const SizedBox(width: 10),
            Text(strings.selectAll),
          ],
        ),
      ),
    ],
  );
}

/// Reusable single-line text input dialog for Rename / New Folder / Move / Speed Limit.
Future<String?> promptDesktopTextDialog(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(labelText: label),
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(controller.text),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
