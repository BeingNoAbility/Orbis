import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:pdfrx/pdfrx.dart';

/// Cross-platform inline PDF reader backed by `pdfrx` (PDFium) streaming via
/// HTTP Range requests over Orbis's zero-cache passthrough loopback proxy.
///
/// Unlike whole-file buffering, `preferRangeAccess: true` loads only the PDF
/// cross-reference table and visible pages on demand so 500 MiB+ manuals and
/// scanned books open near-instantly without OOM.
class PdfPreviewPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const PdfPreviewPage({
    required this.remotePath,
    required this.displayName,
    super.key,
  });

  /// Virtual path of the PDF file.
  final String remotePath;

  /// Human-readable file name shown in the app bar.
  final String displayName;

  @override
  ConsumerState<PdfPreviewPage> createState() => _PdfPreviewPageState();
}

class _PdfPreviewPageState extends ConsumerState<PdfPreviewPage> {
  final PdfViewerController _controller = PdfViewerController();
  String? _proxyUrl;
  String? _error;
  bool _resolving = true;
  int _currentPage = 1;
  int _totalPages = 0;
  int _reloadToken = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_resolvePdfUrl());
  }

  Future<void> _resolvePdfUrl() async {
    setState(() {
      _resolving = true;
      _error = null;
      _proxyUrl = null;
      _currentPage = 1;
      _totalPages = 0;
      _reloadToken += 1;
    });

    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(() {
        _error = 'No server selected';
        _resolving = false;
      });
      return;
    }

    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolvePassthroughUrl(serverId: serverId, path: widget.remotePath);
      if (!mounted) return;
      setState(() {
        _proxyUrl = url;
        _resolving = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _resolving = false;
      });
    }
  }

  Future<void> _openExternally() async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '正在缓存 PDF（可在传输列表查看进度），完成后调用本机应用打开…'
                : 'Caching PDF (see Transfers for progress)…',
          ),
        ),
      );
    }
    try {
      final localPath = await NativeFileBridge.cacheViaTransferQueue(
        ref: ref,
        serverId: serverId,
        entry: FileEntry(
          name: widget.displayName.isEmpty
              ? widget.remotePath.split('/').last
              : widget.displayName,
          path: widget.remotePath,
          isDir: false,
          size: 0,
          modifiedAt: 0,
          fileType: FileType.pdf,
        ),
      );
      await NativeFileBridge.openWithNativeApp(localPath);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final proxyUrl = _proxyUrl;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.displayName.isEmpty ? widget.remotePath : widget.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_totalPages > 0)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  '$_currentPage / $_totalPages',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ),
          if (proxyUrl != null && _totalPages > 1) ...[
            IconButton(
              onPressed: _currentPage > 1
                  ? () => unawaited(
                      _controller.goToPage(pageNumber: _currentPage - 1),
                    )
                  : null,
              icon: const Icon(Icons.chevron_left_rounded, size: 22),
            ),
            IconButton(
              onPressed: _currentPage < _totalPages
                  ? () => unawaited(
                      _controller.goToPage(pageNumber: _currentPage + 1),
                    )
                  : null,
              icon: const Icon(Icons.chevron_right_rounded, size: 22),
            ),
          ],
          if (proxyUrl != null)
            IconButton(
              tooltip: strings.openExternalApp,
              onPressed: () => unawaited(_openExternally()),
              icon: const Icon(Icons.open_in_new_rounded, size: 20),
            ),
        ],
      ),
      body: AppTheme.micaBackdrop(
        context,
        child: _error != null
            ? _buildErrorView(context, _error!)
            : (_resolving || proxyUrl == null)
            ? const Center(child: CircularProgressIndicator())
            : PdfViewer.uri(
                Uri.parse(proxyUrl),
                key: ValueKey<String>('$proxyUrl#$_reloadToken'),
                controller: _controller,
                preferRangeAccess: true,
                useProgressiveLoading: true,
                params: PdfViewerParams(
                  onViewerReady: (document, controller) {
                    if (!mounted) return;
                    setState(() {
                      _totalPages = document.pages.length;
                      _currentPage = controller.pageNumber ?? 1;
                    });
                  },
                  onPageChanged: (pageNumber) {
                    if (!mounted || pageNumber == null) return;
                    setState(() => _currentPage = pageNumber);
                  },
                  loadingBannerBuilder: (context, bytesDownloaded, totalBytes) {
                    final progress = (totalBytes != null && totalBytes > 0)
                        ? (bytesDownloaded / totalBytes).clamp(0.0, 1.0)
                        : null;
                    return Center(
                      child: CircularProgressIndicator(value: progress),
                    );
                  },
                  errorBannerBuilder: (context, error, _, _) {
                    return _buildErrorView(context, error.toString());
                  },
                ),
              ),
      ),
    );
  }

  Widget _buildErrorView(BuildContext context, String message) {
    final strings = ref.watch(appStringsProvider);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.picture_as_pdf_outlined, size: 44),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: () => unawaited(_resolvePdfUrl()),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(strings.refresh),
                ),
                if (_proxyUrl != null)
                  OutlinedButton.icon(
                    onPressed: () => unawaited(_openExternally()),
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: Text(strings.openExternalApp),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
