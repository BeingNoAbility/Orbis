import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/features/browser/widgets/file_icon_resolver.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Modern Frosted file card for formats without inline rendering (PDF, EPUB,
/// non-ZIP archives, or arbitrary binary files) — prevents garbled text dumps
/// and gives one-tap external open & proxy link copy.
class FileInfoPreviewPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const FileInfoPreviewPage({
    required this.remotePath,
    required this.displayName,
    this.serverId,
    this.fileSize = 0,
    this.fileTypeName = 'other',
    super.key,
  });

  /// Virtual path on the remote site.
  final String remotePath;

  /// File name shown in the header.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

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

  @override
  void didUpdateWidget(covariant FileInfoPreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remotePath != widget.remotePath ||
        oldWidget.serverId != widget.serverId ||
        oldWidget.fileTypeName != widget.fileTypeName) {
      _proxyUrl = null;
      _resolving = false;
    }
  }

  FileType get _resolvedType => switch (widget.fileTypeName) {
    'pdf' => FileType.pdf,
    'epub' => FileType.epub,
    'archive' => FileType.archive,
    _ => FileType.other,
  };

  String _formatLabel(AppLocalizations strings) => switch (_resolvedType) {
    FileType.pdf => strings.formatPdfDocument,
    FileType.epub => strings.formatEpubEbook,
    FileType.archive => strings.formatArchiveNonZip,
    _ => strings.formatBinaryFile,
  };

  Future<(String?, Object?)> _ensureDirectLink() async {
    if (_proxyUrl != null) return (_proxyUrl, null);
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      return (null, ref.read(appLocalizationsProvider).noServerSelectedError);
    }
    setState(() => _resolving = true);
    try {
      final share = await ref
          .read(coreRepositoryProvider)
          .resolveShareLink(serverId: serverId, path: widget.remotePath);
      if (mounted) {
        setState(() {
          _proxyUrl = share.url;
          _resolving = false;
        });
      }
      return (share.url, null);
    } catch (error) {
      if (mounted) setState(() => _resolving = false);
      return (null, error);
    }
  }

  Future<void> _openExternally() async {
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null || !mounted) return;
    setState(() => _resolving = true);
    try {
      await SmartExternalOpener.open(
        context: context,
        ref: ref,
        serverId: serverId,
        entry: FileEntry(
          name: widget.displayName.isEmpty
              ? widget.remotePath.split('/').last
              : widget.displayName,
          path: widget.remotePath,
          isDir: false,
          size: widget.fileSize,
          modifiedAt: 0,
          fileType: _resolvedType,
        ),
      );
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<void> _copyLink() async {
    final strings = ref.read(appLocalizationsProvider);
    final (url, error) = await _ensureDirectLink();
    if (!mounted) return;
    if (url == null) {
      final isLocal =
          (widget.serverId ?? ref.read(activeServerIdProvider)) ==
          kLocalServerId;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              error != null
                  ? formatCoreError(error, strings, isLocal: isLocal)
                  : strings.operationFailedPleaseRetry,
            ),
          ),
        );
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(strings.linkCopied)));
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final theme = Theme.of(context);
    final title = widget.displayName.isEmpty
        ? widget.remotePath
        : widget.displayName;
    final extLabel = extractFileExtensionLabel(title);
    final iconSpec = resolveFileIcon(
      fileType: _resolvedType,
      fileName: title,
      isDir: false,
    );
    final badgeTint = iconSpec.resolveColor(theme.colorScheme);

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
                        FileTypeBadge(
                          fileType: _resolvedType,
                          fileName: title,
                          size: 64,
                        ),
                        if (extLabel != null) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: badgeTint.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: badgeTint.withValues(alpha: 0.28),
                              ),
                            ),
                            child: Text(
                              extLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: badgeTint,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ],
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
                          '${_formatLabel(strings)} · ${widget.fileSize > 0 ? formatFileSize(widget.fileSize) : widget.remotePath}',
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
