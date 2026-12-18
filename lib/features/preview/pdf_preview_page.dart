import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/smart_external_opener.dart';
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
    this.serverId,
    super.key,
  });

  /// Virtual path of the PDF file.
  final String remotePath;

  /// Human-readable file name shown in the app bar.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  @override
  ConsumerState<PdfPreviewPage> createState() => _PdfPreviewPageState();
}

class _PdfPreviewPageState extends ConsumerState<PdfPreviewPage> {
  final PdfViewerController _controller = PdfViewerController();
  final ValueNotifier<({int current, int total})> _pageNotifier =
      ValueNotifier<({int current, int total})>((current: 1, total: 0));
  String? _proxyUrl;
  String? _error;
  bool _resolving = true;
  int _reloadToken = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_resolvePdfUrl());
  }

  @override
  void dispose() {
    _pageNotifier.dispose();
    super.dispose();
  }

  Future<void> _resolvePdfUrl() async {
    _pageNotifier.value = (current: 1, total: 0);
    setState(() {
      _resolving = true;
      _error = null;
      _proxyUrl = null;
      _reloadToken += 1;
    });

    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(() {
        _error = ref.read(appStringsProvider).l10n.noServerSelectedError;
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
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null || !mounted) return;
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
        size: 0,
        modifiedAt: 0,
        fileType: FileType.pdf,
      ),
    );
  }

  Future<String?> _promptPdfPassword() async {
    if (!mounted) return null;
    final strings = ref.read(appStringsProvider);
    final ctrl = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(strings.l10n.pdfPasswordPromptTitle),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(
              labelText: strings.l10n.pdfPasswordPromptHint,
            ),
            onSubmitted: (v) => Navigator.of(ctx).pop(v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(ctrl.text),
              child: Text(strings.l10n.unlock),
            ),
          ],
        ),
      );
    } finally {
      ctrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final proxyUrl = _proxyUrl;
    final isNarrow = MediaQuery.sizeOf(context).width < 520;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.equal, control: true): () {
          if (_controller.isReady) unawaited(_controller.zoomUp());
        },
        const SingleActivator(LogicalKeyboardKey.minus, control: true): () {
          if (_controller.isReady) unawaited(_controller.zoomDown());
        },
        const SingleActivator(LogicalKeyboardKey.digit0, control: true): () {
          if (_controller.isReady) {
            unawaited(
              _controller.setZoom(
                _controller.centerPosition,
                _controller.minScale,
              ),
            );
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              widget.displayName.isEmpty
                  ? widget.remotePath
                  : widget.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              ValueListenableBuilder<({int current, int total})>(
                valueListenable: _pageNotifier,
                builder: (context, page, _) {
                  if (page.total <= 0) return const SizedBox.shrink();
                  if (isNarrow) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          '${page.current}/${page.total}',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                    );
                  }
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (proxyUrl != null) ...[
                        IconButton(
                          tooltip: strings.l10n.zoomOut,
                          onPressed: () {
                            if (_controller.isReady) {
                              unawaited(_controller.zoomDown());
                            }
                          },
                          icon: const Icon(Icons.zoom_out_rounded, size: 20),
                        ),
                        IconButton(
                          tooltip: strings.l10n.fitPage,
                          onPressed: () {
                            if (_controller.isReady) {
                              unawaited(
                                _controller.setZoom(
                                  _controller.centerPosition,
                                  _controller.minScale,
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.fit_screen_rounded, size: 19),
                        ),
                        IconButton(
                          tooltip: strings.l10n.zoomIn,
                          onPressed: () {
                            if (_controller.isReady) {
                              unawaited(_controller.zoomUp());
                            }
                          },
                          icon: const Icon(Icons.zoom_in_rounded, size: 20),
                        ),
                      ],
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            '${page.current} / ${page.total}',
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                        ),
                      ),
                      if (proxyUrl != null && page.total > 1) ...[
                        IconButton(
                          tooltip: strings.l10n.previousPage,
                          onPressed: page.current > 1
                              ? () => unawaited(
                                  _controller.goToPage(
                                    pageNumber: page.current - 1,
                                  ),
                                )
                              : null,
                          icon: const Icon(
                            Icons.chevron_left_rounded,
                            size: 22,
                          ),
                        ),
                        IconButton(
                          tooltip: strings.l10n.nextPage,
                          onPressed: page.current < page.total
                              ? () => unawaited(
                                  _controller.goToPage(
                                    pageNumber: page.current + 1,
                                  ),
                                )
                              : null,
                          icon: const Icon(
                            Icons.chevron_right_rounded,
                            size: 22,
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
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
                : Stack(
                    children: [
                      PdfViewer.uri(
                        Uri.parse(proxyUrl),
                        key: ValueKey<String>('$proxyUrl#$_reloadToken'),
                        controller: _controller,
                        passwordProvider: _promptPdfPassword,
                        preferRangeAccess: true,
                        useProgressiveLoading: true,
                        params: PdfViewerParams(
                          onViewerReady: (document, controller) {
                            if (!mounted) return;
                            _pageNotifier.value = (
                              current: controller.pageNumber ?? 1,
                              total: document.pages.length,
                            );
                          },
                          onPageChanged: (pageNumber) {
                            if (!mounted || pageNumber == null) return;
                            final prev = _pageNotifier.value;
                            if (prev.current != pageNumber) {
                              _pageNotifier.value = (
                                current: pageNumber,
                                total: prev.total,
                              );
                            }
                          },
                          loadingBannerBuilder:
                              (context, bytesDownloaded, totalBytes) {
                                final progress =
                                    (totalBytes != null && totalBytes > 0)
                                    ? (bytesDownloaded / totalBytes).clamp(
                                        0.0,
                                        1.0,
                                      )
                                    : null;
                                return Center(
                                  child: CircularProgressIndicator(
                                    value: progress,
                                  ),
                                );
                              },
                          errorBannerBuilder: (context, error, _, _) {
                            return _buildErrorView(context, error.toString());
                          },
                        ),
                      ),
                      if (isNarrow)
                        Positioned(
                          left: 12,
                          right: 12,
                          bottom: 12,
                          child: SafeArea(
                            top: false,
                            child: Center(
                              child:
                                  ValueListenableBuilder<
                                    ({int current, int total})
                                  >(
                                    valueListenable: _pageNotifier,
                                    builder: (context, page, _) {
                                      if (page.total <= 0) {
                                        return const SizedBox.shrink();
                                      }
                                      return AppTheme.frostedPanel(
                                        context,
                                        elevated: true,
                                        borderRadius: 999,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (page.total > 1)
                                                IconButton(
                                                  tooltip:
                                                      strings.l10n.previousPage,
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  onPressed: page.current > 1
                                                      ? () => unawaited(
                                                          _controller.goToPage(
                                                            pageNumber:
                                                                page.current -
                                                                1,
                                                          ),
                                                        )
                                                      : null,
                                                  icon: const Icon(
                                                    Icons.chevron_left_rounded,
                                                    size: 20,
                                                  ),
                                                ),
                                              IconButton(
                                                tooltip: strings.l10n.zoomOut,
                                                visualDensity:
                                                    VisualDensity.compact,
                                                onPressed: () {
                                                  if (_controller.isReady) {
                                                    unawaited(
                                                      _controller.zoomDown(),
                                                    );
                                                  }
                                                },
                                                icon: const Icon(
                                                  Icons.zoom_out_rounded,
                                                  size: 19,
                                                ),
                                              ),
                                              IconButton(
                                                tooltip: strings.l10n.fitPage,
                                                visualDensity:
                                                    VisualDensity.compact,
                                                onPressed: () {
                                                  if (_controller.isReady) {
                                                    unawaited(
                                                      _controller.setZoom(
                                                        _controller
                                                            .centerPosition,
                                                        _controller.minScale,
                                                      ),
                                                    );
                                                  }
                                                },
                                                icon: const Icon(
                                                  Icons.fit_screen_rounded,
                                                  size: 18,
                                                ),
                                              ),
                                              IconButton(
                                                tooltip: strings.l10n.zoomIn,
                                                visualDensity:
                                                    VisualDensity.compact,
                                                onPressed: () {
                                                  if (_controller.isReady) {
                                                    unawaited(
                                                      _controller.zoomUp(),
                                                    );
                                                  }
                                                },
                                                icon: const Icon(
                                                  Icons.zoom_in_rounded,
                                                  size: 19,
                                                ),
                                              ),
                                              if (page.total > 1)
                                                IconButton(
                                                  tooltip:
                                                      strings.l10n.nextPage,
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  onPressed:
                                                      page.current < page.total
                                                      ? () => unawaited(
                                                          _controller.goToPage(
                                                            pageNumber:
                                                                page.current +
                                                                1,
                                                          ),
                                                        )
                                                      : null,
                                                  icon: const Icon(
                                                    Icons.chevron_right_rounded,
                                                    size: 20,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                            ),
                          ),
                        ),
                    ],
                  ),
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
