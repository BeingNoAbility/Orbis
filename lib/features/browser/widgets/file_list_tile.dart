import 'package:orbis/core/theme/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/core_providers.dart';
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
    FileType.directory => const Color(0xFFE5A42B),
    FileType.video => const Color(0xFF4F7DF3),
    FileType.audio => const Color(0xFF9366E8),
    FileType.image => const Color(0xFF14B8A6),
    FileType.pdf => const Color(0xFFE05D52),
    FileType.epub => const Color(0xFFB56BD6),
    FileType.archive => const Color(0xFF64748B),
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

/// Tinted squircle icon badge used across list rows and cards.
class FileTypeBadge extends StatelessWidget {
  /// Creates the badge.
  const FileTypeBadge({required this.fileType, this.size = 32, super.key});

  /// File type determining icon & colour.
  final FileType fileType;

  /// Outer square dimension.
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = colorForFileType(fileType, Theme.of(context).colorScheme);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(size * 0.28),
        border: Border.all(color: color.withValues(alpha: 0.22), width: 0.8),
      ),
      child: Icon(iconForFileType(fileType), size: size * 0.56, color: color),
    );
  }
}

/// One row of the unified file list (supports both mobile ListTile layout and
/// Windows Explorer-aligned desktop tabular columns).
class FileListTile extends ConsumerWidget {
  /// Creates the tile.
  const FileListTile({
    required this.entry,
    this.onTap,
    this.onDoubleTap,
    this.onAction,
    this.trailing,
    this.selected = false,
    this.tabular = false,
    this.touchFriendly = false,
    super.key,
  });

  /// Entry to render.
  final FileEntry entry;

  /// Invoked on tap (select or enter directory/preview).
  final VoidCallback? onTap;

  /// Invoked on double-tap (desktop open).
  final VoidCallback? onDoubleTap;

  /// Invoked when the trailing menu is used.
  final ValueChanged<String>? onAction;

  /// Replaces the default trailing menu.
  final Widget? trailing;

  /// Whether the row is highlighted.
  final bool selected;

  /// When true, renders Name / Size / Modified aligned under desktop column headers.
  final bool tabular;

  /// Relaxes row height to 48dp for wide touch-primary Android/iOS tablets.
  final bool touchFriendly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final menu = _buildTrailing(strings);

    if (tabular) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            onTap: onTap,
            onDoubleTap: onDoubleTap,
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            hoverColor: scheme.primary.withValues(alpha: 0.06),
            child: Container(
              height: touchFriendly ? 48 : 44,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: selected
                  ? BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.32),
                      ),
                    )
                  : null,
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Row(
                      children: [
                        FileTypeBadge(fileType: entry.fileType, size: 30),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            entry.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: entry.isDir
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        entry.isDir ? '—' : formatFileSize(entry.size),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      formatModifiedAt(entry.modifiedAt),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 40,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: menu ?? const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.14)
            : AppTheme.panelSurface(context).withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: ListTile(
          onTap: onTap,
          selected: selected,
          dense: false,
          minVerticalPadding: 10,
          contentPadding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            side: BorderSide(
              color: selected
                  ? scheme.primary.withValues(alpha: 0.38)
                  : scheme.outlineVariant.withValues(alpha: 0.25),
            ),
          ),
          leading: FileTypeBadge(fileType: entry.fileType, size: 40),
          title: Text(
            entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyLarge?.copyWith(
              fontSize: 15,
              fontWeight: entry.isDir ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              entry.isDir
                  ? '${strings.folder}  ·  ${formatModifiedAt(entry.modifiedAt)}'
                  : '${formatFileSize(entry.size)}  ·  ${formatModifiedAt(entry.modifiedAt)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          trailing: menu,
        ),
      ),
    );
  }

  Widget? _buildTrailing(AppStrings strings) {
    if (trailing != null) return trailing;
    if (onAction == null) return null;
    return PopupMenuButton<String>(
      tooltip: strings.isZh ? '更多操作' : 'Actions',
      icon: const Icon(Icons.more_vert, size: 18),
      onSelected: onAction,
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        if (!entry.isDir)
          PopupMenuItem<String>(value: 'preview', child: Text(strings.preview)),
        if (!entry.isDir)
          PopupMenuItem<String>(
            value: 'download',
            child: Text(strings.download),
          ),
        PopupMenuItem<String>(value: 'rename', child: Text(strings.rename)),
        PopupMenuItem<String>(value: 'delete', child: Text(strings.delete)),
      ],
    );
  }
}
