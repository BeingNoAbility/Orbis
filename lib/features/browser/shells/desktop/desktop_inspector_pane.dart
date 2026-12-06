import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Right-hand Inspector glass pane showing metadata and quick actions for the
/// currently focused/selected [FileEntry].
class DesktopInspectorPane extends ConsumerWidget {
  /// Creates the inspector pane.
  const DesktopInspectorPane({
    required this.entry,
    required this.onClose,
    this.onOpen,
    this.onDownload,
    this.onRename,
    this.onDelete,
    super.key,
  });

  /// Entry being inspected, or `null` when directory is empty.
  final FileEntry? entry;

  /// Closes the inspector pane.
  final VoidCallback onClose;

  /// Opens/previews the entry.
  final VoidCallback? onOpen;

  /// Downloads the entry.
  final VoidCallback? onDownload;

  /// Renames the entry.
  final VoidCallback? onRename;

  /// Deletes the entry.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final item = entry;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
          child: Row(
            children: [
              Text(
                'Inspector',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Close inspector',
                visualDensity: VisualDensity.compact,
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 16),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: item == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      'Select an item to inspect details.',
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
                    SizedBox(
                      height: 126,
                      child: EntryArtwork(
                        entry: item,
                        borderRadius: 12,
                        iconSize: 52,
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
                      label: strings.isZh ? '类型' : 'Type',
                      value: item.fileType.name,
                    ),
                    _MetaRow(
                      label: strings.colSize,
                      value: item.isDir
                          ? strings.folder
                          : formatFileSize(item.size),
                    ),
                    _MetaRow(
                      label: strings.colModified,
                      value: formatModifiedAt(item.modifiedAt),
                    ),
                    _MetaRow(
                      label: strings.isZh ? '路径' : 'Path',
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
                            ? (strings.isZh ? '打开文件夹' : 'Open Folder')
                            : strings.preview,
                      ),
                    ),
                    if (!item.isDir && onDownload != null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: onDownload,
                        icon: const Icon(Icons.download_outlined, size: 16),
                        label: Text(strings.download),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: onRename,
                            child: Text(strings.rename),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: onDelete,
                            child: Text(strings.delete),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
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
