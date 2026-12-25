import 'dart:async';

import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/markdown/markdown_block_renderer.dart';
import 'package:orbis/features/preview/markdown/markdown_horizontal_registry.dart';
import 'package:orbis/features/preview/markdown/markdown_image_widget.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

export 'package:orbis/features/preview/markdown/markdown_horizontal_registry.dart'
    show OrbisMarkdownHorizontalRegistry;
export 'package:orbis/features/preview/markdown/markdown_image_widget.dart'
    show kMaxMarkdownLocalImagesPerDoc;

/// Block-virtualized, theme-aware GFM Markdown renderer for Orbis.
///
/// Renders top-level AST nodes lazily inside a [ListView.builder] constrained
/// to a comfortable 860 px reading measure, enforces strict image/link
/// sandboxing, renders visible horizontal scrollbars for overflowing tables
/// and code blocks, cooperates with [OrbisMarkdownHorizontalRegistry] for
/// Android TV D-pad horizontal scrolling, and skips [SelectionArea] on TV.
class OrbisMarkdownView extends StatefulWidget {
  /// Creates a Markdown preview view.
  const OrbisMarkdownView({
    required this.document,
    required this.scrollController,
    required this.docPath,
    required this.serverId,
    required this.localRoots,
    required this.isAndroid,
    required this.isTv,
    required this.strings,
    required this.resolvePassthroughUrl,
    required this.onLinkTap,
    this.horizontalRegistry,
    this.remoteBannerFocusNode,
    this.onBannerMoveUp,
    this.onBannerMoveDown,
    this.onRemoteImagesLoaded,
    super.key,
  });

  /// Parsed GFM AST and remote raster image metadata.
  final ParsedMarkdownDocument document;

  /// Shared scroll controller owned by the hosting preview page.
  final ScrollController scrollController;

  /// Virtual path of the Markdown file currently displayed.
  final String docPath;

  /// Active server ID (`kLocalServerId` for local storage or remote site ID).
  final String? serverId;

  /// Known local storage roots used to enforce local relative-path ceilings.
  final List<LocalRootEntry> localRoots;

  /// Whether the host platform is Android (for volume-root boundary matching).
  final bool isAndroid;

  /// Whether 10-foot Android TV navigation and styling are active.
  final bool isTv;

  /// Active localized strings bundle.
  final AppLocalizations strings;

  /// Resolves a sandbox-approved relative virtual path into a loopback proxy
  /// stream URL.
  final Future<String> Function(String virtualPath) resolvePassthroughUrl;

  /// Callback invoked when the user taps a link or linked image.
  final Future<void> Function(String rawHref) onLinkTap;

  /// Optional registry tracking visible overflowing horizontal blocks for TV
  /// D-pad left/right scrolling.
  final OrbisMarkdownHorizontalRegistry? horizontalRegistry;

  /// Optional focus node bound to the remote-image load action in TV mode.
  final FocusNode? remoteBannerFocusNode;

  /// Callback invoked when pressing `ArrowUp` on the TV remote-image banner.
  final VoidCallback? onBannerMoveUp;

  /// Callback invoked when pressing `ArrowDown` on the TV remote-image banner.
  final VoidCallback? onBannerMoveDown;

  /// Callback invoked immediately after loading remote images so the host can
  /// transfer TV focus back to the reading pane before the banner unmounts.
  final VoidCallback? onRemoteImagesLoaded;

  @override
  State<OrbisMarkdownView> createState() => _OrbisMarkdownViewState();
}

class _OrbisMarkdownViewState extends State<OrbisMarkdownView> {
  final GlobalKey _viewportKey = GlobalKey(debugLabel: 'markdown-viewport');
  final Map<String, Future<String>> _resolvedImageFutures =
      <String, Future<String>>{};
  bool _allowRemoteImages = false;
  late List<md.Node> _visibleNodes;

  @override
  void initState() {
    super.initState();
    _visibleNodes = _filterVisibleTopLevelNodes(widget.document.nodes);
    widget.scrollController.addListener(_onParentScroll);
    widget.horizontalRegistry?.attachViewport(_viewportKey);
  }

  @override
  void didUpdateWidget(covariant OrbisMarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scrollController != oldWidget.scrollController) {
      oldWidget.scrollController.removeListener(_onParentScroll);
      widget.scrollController.addListener(_onParentScroll);
    }
    if (widget.horizontalRegistry != oldWidget.horizontalRegistry) {
      oldWidget.horizontalRegistry?.detachViewport(_viewportKey);
      widget.horizontalRegistry?.attachViewport(_viewportKey);
    }
    if (widget.document != oldWidget.document) {
      _visibleNodes = _filterVisibleTopLevelNodes(widget.document.nodes);
      widget.horizontalRegistry?.scheduleRefresh();
    }
    if (widget.docPath != oldWidget.docPath ||
        widget.serverId != oldWidget.serverId ||
        widget.document != oldWidget.document) {
      _resolvedImageFutures.clear();
      _allowRemoteImages = false;
    }
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onParentScroll);
    widget.horizontalRegistry?.detachViewport(_viewportKey);
    super.dispose();
  }

  void _onParentScroll() {
    widget.horizontalRegistry?.scheduleRefresh();
  }

  static List<md.Node> _filterVisibleTopLevelNodes(List<md.Node> nodes) {
    final result = <md.Node>[];
    for (final node in nodes) {
      if (node is md.Text) {
        if (stripHtmlComments(
          node.text,
          stripUnterminated: true,
        ).trim().isEmpty) {
          continue;
        }
      }
      result.add(node);
    }
    return result;
  }

  Future<String>? _resolveLocalImage(String virtualPath) {
    final existing = _resolvedImageFutures[virtualPath];
    if (existing != null) return existing;
    if (_resolvedImageFutures.length >= kMaxMarkdownLocalImagesPerDoc) {
      return null;
    }
    late final Future<String> future;
    future =
        Future<String>.sync(() => widget.resolvePassthroughUrl(virtualPath))
            .catchError((Object error, StackTrace stackTrace) {
              if (identical(_resolvedImageFutures[virtualPath], future)) {
                _resolvedImageFutures.remove(virtualPath);
              }
              Error.throwWithStackTrace(error, stackTrace);
            });
    _resolvedImageFutures[virtualPath] = future;
    return future;
  }

  void _loadRemoteImages() {
    if (_allowRemoteImages) return;
    setState(() => _allowRemoteImages = true);
    widget.onRemoteImagesLoaded?.call();
    widget.horizontalRegistry?.scheduleRefresh();
  }

  @override
  Widget build(BuildContext context) {
    final showRemoteBanner =
        widget.document.remoteRasterImageCount > 0 && !_allowRemoteImages;
    final totalCount = _visibleNodes.length + (showRemoteBanner ? 1 : 0);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final horizontalPad = viewportWidth < 420 ? 14.0 : 24.0;
    final renderer = MarkdownBlockRenderer(
      docPath: widget.docPath,
      serverId: widget.serverId,
      localRoots: widget.localRoots,
      isAndroid: widget.isAndroid,
      isTv: widget.isTv,
      strings: widget.strings,
      allowRemoteImages: _allowRemoteImages,
      horizontalRegistry: widget.horizontalRegistry,
      resolveLocalImage: _resolveLocalImage,
      onLinkTap: widget.onLinkTap,
    );

    final listView = KeyedSubtree(
      key: _viewportKey,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical) {
            widget.horizontalRegistry?.scheduleRefresh();
          }
          return false;
        },
        child: ListView.builder(
          key: const ValueKey<String>('markdown-rendered-list'),
          controller: widget.scrollController,
          padding: EdgeInsets.symmetric(
            horizontal: horizontalPad,
            vertical: 18,
          ),
          itemCount: totalCount,
          itemBuilder: (context, index) {
            final Widget content;
            if (showRemoteBanner && index == 0) {
              content = _buildRemoteImagesBanner(context);
            } else {
              final node = _visibleNodes[index - (showRemoteBanner ? 1 : 0)];
              content = renderer.buildBlockNode(context, node, depth: 0);
            }
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: SizedBox(width: double.infinity, child: content),
              ),
            );
          },
        ),
      ),
    );

    return Scrollbar(
      controller: widget.scrollController,
      child: widget.isTv ? listView : SelectionArea(child: listView),
    );
  }

  Widget _buildRemoteImagesBanner(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final Widget actionButton = widget.isTv
        ? TvFocusableSurface(
            key: const ValueKey<String>('markdown-load-remote-images'),
            focusNode: widget.remoteBannerFocusNode,
            borderRadius: AppTheme.radiusMd,
            borderWidth: 2.0,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            backgroundColor: scheme.primary.withValues(alpha: 0.24),
            focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
            borderColor: scheme.primary.withValues(alpha: 0.36),
            focusedBorderColor: AppTheme.focusRing,
            onMoveUp: widget.onBannerMoveUp,
            onMoveDown: widget.onBannerMoveDown,
            clampUp: widget.onBannerMoveUp == null,
            clampDown: widget.onBannerMoveDown == null,
            clampLeft: true,
            clampRight: true,
            onPressed: _loadRemoteImages,
            builder: (context, focused) => Text(
              widget.strings.markdownLoadRemoteImages,
              style: theme.textTheme.labelLarge?.copyWith(
                color: focused ? Colors.white : scheme.onSurface,
                fontWeight: FontWeight.w700,
              ),
            ),
          )
        : FilledButton.tonal(
            key: const ValueKey<String>('markdown-load-remote-images'),
            onPressed: _loadRemoteImages,
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            child: Text(widget.strings.markdownLoadRemoteImages),
          );
    return SelectionContainer.disabled(
      child: Container(
        key: const ValueKey<String>('markdown-remote-image-banner'),
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: isDark ? 0.14 : 0.08),
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          border: Border.all(
            color: scheme.primary.withValues(alpha: isDark ? 0.30 : 0.22),
          ),
        ),
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.image_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    widget.strings.markdownRemoteImagesBanner(
                      widget.document.remoteRasterImageCount,
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            actionButton,
          ],
        ),
      ),
    );
  }
}
