import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Right-hand Inspector glass pane showing metadata and quick actions for the
/// currently selected [FileEntry], or a multi-selection summary when 2+ items
/// are selected (never pointing at an unrelated unselected folder).
class DesktopInspectorPane extends ConsumerWidget {
  /// Creates the inspector pane.
  const DesktopInspectorPane({
    required this.entry,
    required this.onClose,
    this.selectedEntries = const <FileEntry>[],
    this.onOpen,
    this.onDownload,
    this.onShare,
    this.isFavorite = false,
    this.onToggleFavorite,
    this.onRename,
    this.onDelete,
    this.onBatchDownload,
    this.onBatchDelete,
    this.canRename = true,
    this.canDelete = true,
    super.key,
  });

  /// Single entry being inspected, or `null` when empty / multi-select.
  final FileEntry? entry;

  /// All currently selected entries (shows summary card when `length > 1`).
  final List<FileEntry> selectedEntries;

  /// Closes the inspector pane.
  final VoidCallback onClose;

  /// Opens/previews the entry.
  final VoidCallback? onOpen;

  /// Downloads the single entry.
  final VoidCallback? onDownload;

  /// Shares the single entry.
  final VoidCallback? onShare;

  /// Whether [entry] is starred in Favorites.
  final bool isFavorite;

  /// Toggles favorite status for [entry] (supports both files and folders).
  final VoidCallback? onToggleFavorite;

  /// Renames the single entry.
  final VoidCallback? onRename;

  /// Deletes the single entry.
  final VoidCallback? onDelete;

  /// Downloads all selected files in multi-select mode.
  final VoidCallback? onBatchDownload;

  /// Deletes all selected items in multi-select mode.
  final VoidCallback? onBatchDelete;

  /// Whether rename is allowed on the active site.
  final bool canRename;

  /// Whether delete is allowed on the active site.
  final bool canDelete;

  static String _localizedFileType(FileType type, AppStrings strings) {
    if (!strings.isZh) {
      return switch (type) {
        FileType.directory => 'Folder',
        FileType.video => 'Video',
        FileType.audio => 'Audio',
        FileType.image => 'Image',
        FileType.pdf => 'PDF Document',
        FileType.epub => 'EPUB eBook',
        FileType.archive => 'Archive',
        FileType.text => 'Text',
        FileType.other => 'File',
      };
    }
    return switch (type) {
      FileType.directory => '文件夹',
      FileType.video => '视频',
      FileType.audio => '音频',
      FileType.image => '图片',
      FileType.pdf => 'PDF 文档',
      FileType.epub => '电子书 (EPUB)',
      FileType.archive => '压缩包',
      FileType.text => '文本文档',
      FileType.other => '其他文件',
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isMulti = selectedEntries.length > 1;
    final item = isMulti ? null : entry;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
          child: Row(
            children: [
              Text(
                strings.l10n.inspector,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: strings.l10n.closeInspector,
                visualDensity: VisualDensity.compact,
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 16),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: isMulti
              ? _buildMultiSelectionSummary(context, strings)
              : item == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      strings.l10n.selectAnItemToInspect,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(14),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxHeight: 240,
                          maxWidth: 180,
                        ),
                        child: AspectRatio(
                          aspectRatio: 0.72,
                          child: EntryArtwork(
                            entry: item,
                            borderRadius: 12,
                            iconSize: 52,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      item.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    _MetaRow(
                      label: strings.l10n.l10nType,
                      value: _localizedFileType(item.fileType, strings),
                    ),
                    if (!item.isDir)
                      _MetaRow(
                        label: strings.colSize,
                        value: formatFileSize(item.size),
                      ),
                    _MetaRow(
                      label: strings.colModified,
                      value: formatModifiedAt(item.modifiedAt),
                    ),
                    _MetaRow(
                      label: strings.l10n.path,
                      value: item.path,
                    ),
                    if (item.etag != null)
                      _MetaRow(label: 'ETag', value: item.etag!),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: onOpen,
                      icon: Icon(
                        item.isDir ? Icons.folder_open : Icons.open_in_new,
                        size: 16,
                      ),
                      label: Text(
                        item.isDir
                            ? (strings.l10n.openFolder)
                            : strings.preview,
                      ),
                    ),
                    if (onToggleFavorite != null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: onToggleFavorite,
                        icon: Icon(
                          isFavorite
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: 16,
                          color: isFavorite
                              ? (theme.brightness == Brightness.dark
                                    ? const Color(0xFFE5A42B)
                                    : const Color(0xFFB45309))
                              : null,
                        ),
                        label: Text(
                          isFavorite
                              ? (strings.l10n.removeFromFavorites)
                              : (strings.l10n.addToFavorites),
                        ),
                      ),
                    ],
                    if (onDownload != null &&
                        !ref.watch(isLocalStorageActiveProvider)) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: onDownload,
                        icon: const Icon(Icons.download_outlined, size: 16),
                        label: Text(strings.download),
                      ),
                    ],
                    if (!item.isDir && onShare != null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: onShare,
                        icon: const Icon(Icons.share_outlined, size: 16),
                        label: Text(strings.l10n.shareLink2),
                      ),
                    ],
                    if (canRename || canDelete) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (canRename)
                            Expanded(
                              child: OutlinedButton(
                                onPressed: onRename,
                                child: Text(strings.rename),
                              ),
                            ),
                          if (canRename && canDelete) const SizedBox(width: 8),
                          if (canDelete)
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: scheme.error,
                                ),
                                onPressed: onDelete,
                                child: Text(strings.delete),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildMultiSelectionSummary(BuildContext context, AppStrings strings) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dirCount = selectedEntries.where((e) => e.isDir).length;
    final fileCount = selectedEntries.length - dirCount;
    final totalBytes = selectedEntries.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          height: 108,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.checklist_rounded, size: 36, color: scheme.primary),
                const SizedBox(height: 6),
                Text(
                  strings.l10n.itemsSelected(selectedEntries.length),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        _MetaRow(label: strings.l10n.files2, value: '$fileCount'),
        _MetaRow(label: strings.l10n.folders, value: '$dirCount'),
        _MetaRow(
          label: strings.l10n.totalSize,
          value: formatFileSize(totalBytes),
        ),
        const SizedBox(height: 16),
        if (fileCount > 0 && onBatchDownload != null)
          FilledButton.icon(
            onPressed: onBatchDownload,
            icon: const Icon(Icons.download_outlined, size: 16),
            label: Text(
              strings.l10n.download2(fileCount),
            ),
          ),
        if (canDelete && onBatchDelete != null) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
            onPressed: onBatchDelete,
            icon: const Icon(Icons.delete_outline, size: 16),
            label: Text(
              strings.l10n.delete2(selectedEntries.length),
            ),
          ),
        ],
      ],
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 68,
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.labelSmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
