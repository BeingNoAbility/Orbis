import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/smart_external_opener.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:pdfrx/pdfrx.dart';

/// Computes a comfortable initial zoom scale for a PDF page in [viewSize].
///
/// - On wide desktop viewports (`viewSize.width >= 900`), prevents `pdfrx`'s
///   default cover/fit-width scaling from blowing up A4 portrait pages to
///   250%–350%. Normal-aspect pages (`height / width <= 2.2`) open at
///   `min(fitPageScale, 1.25)` so the entire page is comfortable at a glance;
///   tall strip/receipt pages (`height / width > 2.2`) open at
///   `min(fitWidthScale, 1.20)` so text remains legible instead of microscopic.
/// - On narrow / mobile viewports (`viewSize.width < 900`), uses fit-width
///   scaling for comfortable vertical scrolling.
double computeDesktopPdfInitialScale({
  required Size viewSize,
  required double pageWidth,
  required double pageHeight,
  double pageMargin = 8.0,
  double minScale = 0.1,
  double maxScale = 8.0,
}) {
  if (viewSize.width <= 0 ||
      viewSize.height <= 0 ||
      pageWidth <= 0 ||
      pageHeight <= 0) {
    return 1.0;
  }
  final marginTwice = pageMargin * 2;
  final fitWidth = viewSize.width / (pageWidth + marginTwice);
  final fitHeight = viewSize.height / (pageHeight + marginTwice);
  final fitPage = math.min(fitWidth, fitHeight);
  final aspect = pageHeight / pageWidth;

  final double raw;
  if (viewSize.width >= 900) {
    raw = aspect > 2.2 ? math.min(fitWidth, 1.20) : math.min(fitPage, 1.25);
  } else {
    raw = fitWidth;
  }
  final clampedMin = math.min(minScale, maxScale);
  return raw.clamp(clampedMin, maxScale);
}

/// Adaptive `pdfrx` sizing delegate provider that opens Desktop PDFs at a
/// comfortable centered reading zoom while keeping Mobile fit-width ergonomics
/// and smooth window-resize adaptation.
class OrbisPdfSizeDelegateProvider extends PdfViewerSizeDelegateProvider {
  /// Creates the Orbis PDF size delegate provider.
  const OrbisPdfSizeDelegateProvider({
    this.minScale = 0.1,
    this.maxScale = 8.0,
    this.smartMaxScale = 1.25,
    this.maxPagesVisible = 3.0,
    this.onePassRenderingScaleThreshold = 200 / 72,
  });

  final double minScale;
  final double maxScale;
  final double smartMaxScale;
  final double maxPagesVisible;
  final double onePassRenderingScaleThreshold;

  @override
  PdfViewerSizeDelegate create() => _OrbisPdfSizeDelegate(
    minScale: minScale,
    maxScale: maxScale,
    smartMaxScale: smartMaxScale,
    maxPagesVisible: maxPagesVisible,
    onePassRenderingScaleThreshold: onePassRenderingScaleThreshold,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrbisPdfSizeDelegateProvider &&
          other.minScale == minScale &&
          other.maxScale == maxScale &&
          other.smartMaxScale == smartMaxScale &&
          other.maxPagesVisible == maxPagesVisible &&
          other.onePassRenderingScaleThreshold ==
              onePassRenderingScaleThreshold;

  @override
  int get hashCode => Object.hash(
    minScale,
    maxScale,
    smartMaxScale,
    maxPagesVisible,
    onePassRenderingScaleThreshold,
  );
}

class _OrbisPdfSizeDelegate implements PdfViewerSizeDelegate {
  _OrbisPdfSizeDelegate({
    required double minScale,
    required double maxScale,
    required double smartMaxScale,
    required double maxPagesVisible,
    required double onePassRenderingScaleThreshold,
  }) : _maxScale = maxScale,
       _inner = PdfViewerSizeDelegateSmart(
         minScale: minScale,
         maxScale: maxScale,
         smartMaxScale: smartMaxScale,
         maxPagesVisible: maxPagesVisible,
         onePassRenderingScaleThreshold: onePassRenderingScaleThreshold,
       );

  final double _maxScale;
  final PdfViewerSizeDelegateSmart _inner;
  PdfViewerController? _controller;

  @override
  void init(PdfViewerController controller) {
    _controller = controller;
    _inner.init(controller);
  }

  @override
  void dispose() {
    _controller = null;
    _inner.dispose();
  }

  @override
  double get onePassRenderingScaleThreshold =>
      _inner.onePassRenderingScaleThreshold;

  @override
  PdfViewerLayoutMetrics calculateMetrics({
    required Size viewSize,
    required PdfPageLayout? layout,
    required int? pageNumber,
    required double pageMargin,
    required EdgeInsets? boundaryMargin,
  }) => _inner.calculateMetrics(
    viewSize: viewSize,
    layout: layout,
    pageNumber: pageNumber,
    pageMargin: pageMargin,
    boundaryMargin: boundaryMargin,
  );

  @override
  void onLayoutInitialized({
    required PdfViewerLayoutSnapshot state,
    required int initialPageNumber,
    required double coverScale,
    required double? alternativeFitScale,
    required PdfPageLayout layout,
    required PdfDocument document,
  }) {
    final controller = _controller;
    if (controller == null) return;
    if (layout.pageLayouts.isEmpty) {
      _inner.onLayoutInitialized(
        state: state,
        initialPageNumber: initialPageNumber,
        coverScale: coverScale,
        alternativeFitScale: alternativeFitScale,
        layout: layout,
        document: document,
      );
      return;
    }

    final pageIdx = (initialPageNumber - 1).clamp(
      0,
      layout.pageLayouts.length - 1,
    );
    final pageRect = layout.pageLayouts[pageIdx];
    final zoom = computeDesktopPdfInitialScale(
      viewSize: state.viewSize,
      pageWidth: pageRect.width,
      pageHeight: pageRect.height,
      pageMargin: layout.margin,
      minScale: state.minScale,
      maxScale: _maxScale,
    );

    final scaledPageHeight = (pageRect.height + layout.margin * 2) * zoom;
    final Offset anchor;
    if (scaledPageHeight <= state.viewSize.height) {
      anchor = pageRect.center;
    } else {
      final topOffset = (state.viewSize.height / 2 - layout.margin) / zoom;
      anchor = Offset(pageRect.center.dx, pageRect.top + topOffset);
    }

    final matrix = controller.calcMatrixFor(
      anchor,
      zoom: zoom,
      viewSize: state.viewSize,
    );
    unawaited(controller.goTo(matrix, duration: Duration.zero));
  }

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) => _inner.onLayoutUpdate(
    oldState: oldState,
    newState: newState,
    currentZoom: currentZoom,
    oldVisibleRect: oldVisibleRect,
    anchorPageNumber: anchorPageNumber,
    isLayoutChanged: isLayoutChanged,
    isViewSizeChanged: isViewSizeChanged,
  );
}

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

  void _fitCurrentPage() {
    if (!_controller.isReady) return;
    final total = _controller.pageCount;
    final pageNum = (_controller.pageNumber ?? _pageNotifier.value.current)
        .clamp(1, math.max(1, total))
        .toInt();
    final fitMatrix = _controller.calcMatrixForFit(pageNumber: pageNum);
    if (fitMatrix != null) {
      unawaited(_controller.goTo(fitMatrix));
      return;
    }
    final fallbackZoom =
        _controller.alternativeFitScale ?? _controller.minScale;
    unawaited(_controller.setZoom(_controller.centerPosition, fallbackZoom));
  }

  void _zoomIn() {
    if (_controller.isReady) unawaited(_controller.zoomUp());
  }

  void _zoomOut() {
    if (_controller.isReady) unawaited(_controller.zoomDown());
  }

  void _stepPage(int delta) {
    final page = _pageNotifier.value;
    if (page.total <= 1) return;
    final target = (page.current + delta).clamp(1, page.total);
    if (target == page.current) return;
    if (_controller.isReady) {
      unawaited(_controller.goToPage(pageNumber: target));
    }
  }

  bool get _hasEditableFocus {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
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
        const SingleActivator(LogicalKeyboardKey.equal, control: true): _zoomIn,
        const SingleActivator(
          LogicalKeyboardKey.equal,
          control: true,
          shift: true,
        ): _zoomIn,
        const SingleActivator(LogicalKeyboardKey.add, control: true): _zoomIn,
        const SingleActivator(
          LogicalKeyboardKey.add,
          control: true,
          shift: true,
        ): _zoomIn,
        const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true):
            _zoomIn,
        const SingleActivator(LogicalKeyboardKey.equal, meta: true): _zoomIn,
        const SingleActivator(
          LogicalKeyboardKey.equal,
          meta: true,
          shift: true,
        ): _zoomIn,
        const SingleActivator(LogicalKeyboardKey.add, meta: true): _zoomIn,
        const SingleActivator(LogicalKeyboardKey.add, meta: true, shift: true):
            _zoomIn,
        const SingleActivator(LogicalKeyboardKey.numpadAdd, meta: true):
            _zoomIn,
        const SingleActivator(LogicalKeyboardKey.minus, control: true):
            _zoomOut,
        const SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true):
            _zoomOut,
        const SingleActivator(LogicalKeyboardKey.minus, meta: true): _zoomOut,
        const SingleActivator(LogicalKeyboardKey.numpadSubtract, meta: true):
            _zoomOut,
        const SingleActivator(LogicalKeyboardKey.digit0, control: true):
            _fitCurrentPage,
        const SingleActivator(LogicalKeyboardKey.numpad0, control: true):
            _fitCurrentPage,
        const SingleActivator(LogicalKeyboardKey.digit0, meta: true):
            _fitCurrentPage,
        const SingleActivator(LogicalKeyboardKey.numpad0, meta: true):
            _fitCurrentPage,
        const SingleActivator(LogicalKeyboardKey.pageUp): () {
          if (!_hasEditableFocus) _stepPage(-1);
        },
        const SingleActivator(LogicalKeyboardKey.pageDown): () {
          if (!_hasEditableFocus) _stepPage(1);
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
                          onPressed: _fitCurrentPage,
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
                          sizeDelegateProvider:
                              const OrbisPdfSizeDelegateProvider(),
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
                                                onPressed: _fitCurrentPage,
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
