import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// 2B Modern Frosted file card for formats without inline rendering (PDF, EPUB,
/// non-ZIP archives, or arbitrary binary files) — prevents garbled text dumps
/// and gives one-tap external open & proxy link copy.
class FileInfoPreviewPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const FileInfoPreviewPage({
    required this.remotePath,
    required this.displayName,
    this.fileSize = 0,
    this.fileTypeName = 'other',
    super.key,
  });

  /// Virtual path on the remote site.
  final String remotePath;

  /// File name shown in the header.
  final String displayName;

  /// File size in bytes when known.
  final int fileSize;

  /// Serialized [FileType] name (e.g. `pdf`, `epub`, `archive`, `other`).
  final String fileTypeName;

  @override
  ConsumerState<FileInfoPreviewPage> createState() =>
      _FileInfoPreviewPageState();
}

class _FileInfoPreviewPageState extends ConsumerState<FileInfoPreviewPage> {
  String? _proxyUrl;
  bool _resolving = false;

  FileType get _resolvedType => switch (widget.fileTypeName) {
    'pdf' => FileType.pdf,
    'epub' => FileType.epub,
    'archive' => FileType.archive,
    _ => FileType.other,
  };

  String get _formatLabel => switch (_resolvedType) {
    FileType.pdf => 'PDF Document',
    FileType.epub => 'EPUB eBook',
    FileType.archive => 'Archive (Non-ZIP)',
    _ => 'Binary / File',
  };

  Future<String?> _ensureProxyUrl() async {
    if (_proxyUrl != null) return _proxyUrl;
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return null;
    setState(() => _resolving = true);
    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolvePassthroughUrl(serverId: serverId, path: widget.remotePath);
      if (mounted) {
        setState(() {
          _proxyUrl = url;
          _resolving = false;
        });
      }
      return url;
    } catch (_) {
      if (mounted) setState(() => _resolving = false);
      return null;
    }
  }

  Future<void> _openExternally() async {
    final serverId = ref.read(activeServerIdProvider);
    final strings = ref.read(appStringsProvider);
    if (serverId == null) return;
    setState(() => _resolving = true);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh ? '正在缓存到本地（可在传输列表查看进度），完成后自动调用系统应用打开…' : 'Caching locally (see Transfers for progress); will open with default app…',
          ),
        ),
      );
    }
    try {
      final entry = FileEntry(
        name: widget.displayName.isEmpty
            ? widget.remotePath.split('/').last
            : widget.displayName,
        path: widget.remotePath,
        isDir: false,
        size: 0,
        modifiedAt: 0,
        fileType: FileType.other,
      );
      final localPath = await NativeFileBridge.cacheViaTransferQueue(
        ref: ref,
        serverId: serverId,
        entry: entry,
      );
      final launched = await NativeFileBridge.openWithNativeApp(localPath);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.isZh
                  ? '无法调用系统默认应用打开此文件'
                  : 'Could not open with a native app',
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<void> _copyLink() async {
    final strings = ref.read(appStringsProvider);
    final url = await _ensureProxyUrl();
    if (url == null || !mounted) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(strings.linkCopied)));
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final title = widget.displayName.isEmpty
        ? widget.remotePath
        : widget.displayName;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: AppTheme.micaBackdrop(
        context,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: AppTheme.frostedPanel(
                  context,
                  elevated: true,
                  borderRadius: AppTheme.radiusLg,
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FileTypeBadge(fileType: _resolvedType, size: 64),
                        const SizedBox(height: 16),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '$_formatLabel · ${widget.fileSize > 0 ? formatFileSize(widget.fileSize) : widget.remotePath}',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.08,
                            ),
                            borderRadius: BorderRadius.circular(
                              AppTheme.radiusMd,
                            ),
                          ),
                          child: Text(
                            strings.fileInfoNoInlineTitle,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        const SizedBox(height: 20),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              onPressed: _resolving ? null : _openExternally,
                              icon: const Icon(Icons.open_in_new, size: 18),
                              label: Text(strings.openExternalApp),
                            ),
                            OutlinedButton.icon(
                              onPressed: _resolving ? null : _copyLink,
                              icon: const Icon(Icons.link, size: 18),
                              label: Text(strings.copyProxyLink),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
