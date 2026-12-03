import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:orbis/src/rust/models.dart';

/// Icon shown for a given [FileType].
IconData iconForFileType(FileType type) {
  return switch (type) {
    FileType.directory => Icons.folder_rounded,
    FileType.video => Icons.movie_outlined,
    FileType.audio => Icons.audiotrack_outlined,
    FileType.image => Icons.image_outlined,
    FileType.pdf => Icons.picture_as_pdf_outlined,
    FileType.epub => Icons.menu_book_outlined,
    FileType.archive => Icons.archive_outlined,
    FileType.text => Icons.description_outlined,
    FileType.other => Icons.insert_drive_file_outlined,
  };
}

/// Colour tint applied to the icon of a given [FileType].
Color colorForFileType(FileType type, ColorScheme scheme) {
  return switch (type) {
    FileType.directory => const Color(0xFFE0A93B),
    FileType.video => const Color(0xFF6C8CD5),
    FileType.audio => const Color(0xFF9B7BD4),
    FileType.image => const Color(0xFF4FAE8B),
    FileType.pdf => const Color(0xFFD26A5C),
    FileType.epub => const Color(0xFFB07CC6),
    FileType.archive => const Color(0xFF8A8F98),
    FileType.text => scheme.primary,
    FileType.other => scheme.onSurfaceVariant,
  };
}

/// Formats a byte count the way a desktop file manager does.
String formatFileSize(int bytes) {
  if (bytes < 0) return '—';
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB', 'PB'];
  var value = bytes / 1024;
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex += 1;
  }
  final digits = value >= 100 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[unitIndex]}';
}

/// Formats a Unix-seconds timestamp as `yyyy-MM-dd HH:mm`.
String formatModifiedAt(int seconds) {
  if (seconds <= 0) return '—';
  final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  return DateFormat('yyyy-MM-dd HH:mm').format(date);
}

/// One row of the unified file list.
class FileListTile extends StatelessWidget {
  /// Creates the tile.
  const FileListTile({
    required this.entry,
    this.onTap,
    this.onAction,
    this.trailing,
    this.selected = false,
    super.key,
  });

  /// Entry to render.
  final FileEntry entry;

  /// Invoked on tap (enter directory or preview).
  final VoidCallback? onTap;

  /// Invoked when the trailing menu is used.
  final ValueChanged<String>? onAction;

  /// Replaces the default trailing menu.
  final Widget? trailing;

  /// Whether the row is highlighted.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListTile(
      onTap: onTap,
      selected: selected,
      dense: true,
      leading: Icon(
        iconForFileType(entry.fileType),
        size: 20,
        color: colorForFileType(entry.fileType, scheme),
      ),
      title: Text(
        entry.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium,
      ),
      subtitle: entry.isDir
          ? null
          : Text(
              '${formatFileSize(entry.size)}  ·  ${formatModifiedAt(entry.modifiedAt)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
      trailing:
          trailing ??
          (onAction == null
              ? null
              : PopupMenuButton<String>(
                  tooltip: 'Actions',
                  icon: const Icon(Icons.more_vert, size: 18),
                  onSelected: onAction,
                  itemBuilder: (context) => <PopupMenuEntry<String>>[
                    if (!entry.isDir)
                      const PopupMenuItem<String>(
                        value: 'preview',
                        child: Text('Preview'),
                      ),
                    if (!entry.isDir)
                      const PopupMenuItem<String>(
                        value: 'download',
                        child: Text('Download'),
                      ),
                    const PopupMenuItem<String>(
                      value: 'rename',
                      child: Text('Rename'),
                    ),
                    const PopupMenuItem<String>(
                      value: 'delete',
                      child: Text('Delete'),
                    ),
                  ],
                )),
    );
  }
}
