import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:pdfx/pdfx.dart';

/// Cross-platform inline PDF reader backed by `pdfx` (native Android
/// `PdfRenderer`, iOS/macOS `PDFKit`, Windows/Linux PDFium) loading through
/// Orbis's local loopback proxy (`http://127.0.0.1`).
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
  PdfControllerPinch? _controller;
  String? _proxyUrl;
  String? _error;
  double? _downloadProgress;
  int _currentPage = 1;
  int _totalPages = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPdf());
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _loadPdf() async {
    _controller?.dispose();
    _controller = null;
    setState(() {
      _error = null;
      _proxyUrl = null;
      _downloadProgress = null;
      _currentPage = 1;
      _totalPages = 0;
    });

    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(() => _error = 'No server selected');
      return;
    }

    final client = HttpClient();
    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolvePlaybackUrl(serverId: serverId, path: widget.remotePath);
      if (!mounted) return;
      setState(() => _proxyUrl = url);

      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}', uri: Uri.parse(url));
      }

      final total = response.contentLength;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in response) {
        if (!mounted) return;
        builder.add(chunk);
        received += chunk.length;
        if (total > 0) {
          setState(() {
            _downloadProgress = (received / total).clamp(0.0, 1.0);
          });
        }
      }

      final bytes = builder.takeBytes();
      if (bytes.isEmpty) {
        throw const FormatException('Empty PDF response');
      }

      final documentFuture = PdfDocument.openData(bytes);
      final controller = PdfControllerPinch(document: documentFuture);
      if (!mounted) {
        controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _downloadProgress = 1.0;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    } finally {
      client.close(force: true);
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
          fileType: FileType.other,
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
    final controller = _controller;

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
          if (controller != null && _totalPages > 1) ...[
            IconButton(
              onPressed: _currentPage > 1
                  ? () => unawaited(
                      controller.previousPage(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOut,
                      ),
                    )
                  : null,
              icon: const Icon(Icons.chevron_left_rounded, size: 22),
            ),
            IconButton(
              onPressed: _currentPage < _totalPages
                  ? () => unawaited(
                      controller.nextPage(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOut,
                      ),
                    )
                  : null,
              icon: const Icon(Icons.chevron_right_rounded, size: 22),
            ),
          ],
          if (_proxyUrl != null)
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
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.picture_as_pdf_outlined, size: 44),
                      const SizedBox(height: 12),
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton.icon(
                            onPressed: () => unawaited(_loadPdf()),
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: Text(strings.refresh),
                          ),
                          if (_proxyUrl != null)
                            OutlinedButton.icon(
                              onPressed: () => unawaited(_openExternally()),
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 18,
                              ),
                              label: Text(strings.openExternalApp),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              )
            : controller == null
            ? Center(child: CircularProgressIndicator(value: _downloadProgress))
            : PdfViewPinch(
                controller: controller,
                onDocumentLoaded: (document) {
                  if (!mounted) return;
                  setState(() {
                    _totalPages = document.pagesCount;
                    _currentPage = controller.page;
                  });
                },
                onPageChanged: (page) {
                  if (!mounted) return;
                  setState(() => _currentPage = page);
                },
                onDocumentError: (error) {
                  if (!mounted) return;
                  setState(() => _error = error.toString());
                },
              ),
      ),
    );
  }
}
