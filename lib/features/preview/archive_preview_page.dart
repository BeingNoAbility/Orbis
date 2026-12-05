import 'package:material_ui/material_ui.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';

/// Lightweight UI model for one entry inside a remote ZIP/CBZ archive.
@immutable
class ArchiveItemView {
  /// Creates an entry view.
  const ArchiveItemView({
    required this.name,
    required this.isDir,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.compressionMethod,
  });

  /// Path inside the archive.
  final String name;

  /// Whether this entry is a folder.
  final bool isDir;

  /// Compressed byte count.
  final int compressedSize;

  /// Uncompressed byte count.
  final int uncompressedSize;

  /// ZIP compression method (`0` = STORE, `8` = DEFLATE).
  final int compressionMethod;

  /// Compression label.
  String get methodLabel => switch (compressionMethod) {
    0 => 'STORE',
    8 => 'DEFLATE',
    _ => 'M$compressionMethod',
  };
}

/// Online HTTP Range ZIP / CBZ Archive Peeker screen.
///
/// Displays the Central Directory entries fetched via a single 64 KiB tail
/// Range request without downloading the whole archive.
class ArchivePreviewPage extends StatelessWidget {
  /// Creates the archive preview page.
  const ArchivePreviewPage({
    required this.archiveName,
    required this.totalArchiveBytes,
    required this.entries,
    this.tailBytesRead = 65536,
    this.onExtractEntry,
    super.key,
  });

  /// Display name of the `.zip` / `.cbz` file.
  final String archiveName;

  /// Total remote size of the archive in bytes.
  final int totalArchiveBytes;

  /// Entries parsed from the ZIP Central Directory.
  final List<ArchiveItemView> entries;

  /// Number of tail bytes transferred to peek the index.
  final int tailBytesRead;

  /// Called when the user requests on-demand extraction of one entry.
  final ValueChanged<ArchiveItemView>? onExtractEntry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fileCount = entries.where((e) => !e.isDir).length;
    final savedPct = totalArchiveBytes > 0
        ? ((1 - (tailBytesRead / totalArchiveBytes)) * 100)
              .clamp(0, 99.9)
              .toStringAsFixed(1)
        : '0.0';

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(archiveName, style: theme.textTheme.titleMedium),
            Text(
              'HTTP Range Peek · $fileCount files · ${formatFileSize(totalArchiveBytes)}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: scheme.primaryContainer.withValues(alpha: 0.3),
            child: Row(
              children: [
                Icon(Icons.bolt, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Central Directory peeked using only ${formatFileSize(tailBytesRead)} '
                    '($savedPct% bandwidth saved — zero full download).',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              itemCount: entries.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final item = entries[index];
                final isImage =
                    item.name.toLowerCase().endsWith('.jpg') ||
                    item.name.toLowerCase().endsWith('.jpeg') ||
                    item.name.toLowerCase().endsWith('.png') ||
                    item.name.toLowerCase().endsWith('.webp');
                return ListTile(
                  dense: true,
                  leading: Icon(
                    item.isDir
                        ? Icons.folder_rounded
                        : isImage
                        ? Icons.image_outlined
                        : Icons.description_outlined,
                    size: 20,
                    color: item.isDir
                        ? const Color(0xFFE0A93B)
                        : isImage
                        ? const Color(0xFF4FAE8B)
                        : scheme.primary,
                  ),
                  title: Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: item.isDir
                      ? null
                      : Text(
                          '${formatFileSize(item.uncompressedSize)}  ·  '
                          '${item.methodLabel} (${formatFileSize(item.compressedSize)})',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                  trailing: item.isDir
                      ? null
                      : TextButton.icon(
                          onPressed: () => onExtractEntry?.call(item),
                          icon: Icon(
                            isImage
                                ? Icons.visibility_outlined
                                : Icons.download,
                            size: 16,
                          ),
                          label: Text(isImage ? 'Peek' : 'Extract'),
                        ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
