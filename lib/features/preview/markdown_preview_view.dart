import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/src/rust/models.dart';

/// Maximum distinct relative/local images resolved through the loopback proxy
/// for a single Markdown document (protects Rust's passthrough session table).
const int kMaxMarkdownLocalImagesPerDoc = 48;

const Set<String> _kBlockElementTags = <String>{
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'p',
  'blockquote',
  'ul',
  'ol',
  'pre',
  'hr',
  'table',
  'section',
  'div',
  'details',
};

/// Tracks mounted horizontally scrollable Markdown blocks (tables and code
/// blocks) so Android TV D-pad `Left` / `Right` keys can scroll whichever
/// overflowing block is most centered inside the visible Markdown viewport.
class OrbisMarkdownHorizontalRegistry {
  final Map<Object, _HorizontalScrollEntry> _entries =
      <Object, _HorizontalScrollEntry>{};
  final ValueNotifier<Object?> _activeToken = ValueNotifier<Object?>(null);
  GlobalKey? _viewportKey;
  bool _refreshScheduled = false;
  bool _disposed = false;

  /// Token of the currently active visible overflowing horizontal block, or
  /// `null` when no overflowing block intersects the viewport.
  ValueListenable<Object?> get activeToken => _activeToken;

  /// Attaches the [GlobalKey] of the hosting vertical Markdown viewport so
  /// candidate blocks are clipped against the exact visible viewport rectangle.
  void attachViewport(GlobalKey key) {
    if (_disposed) return;
    _viewportKey = key;
    scheduleRefresh();
  }

  /// Detaches [key] when the hosting [OrbisMarkdownView] unmounts or swaps.
  void detachViewport(GlobalKey key) {
    if (_disposed) return;
    if (identical(_viewportKey, key)) {
      _viewportKey = null;
      // Never notify ValueNotifier listeners synchronously from dispose() or
      // didUpdateWidget() while the widget tree is locked or building.
      scheduleRefresh();
    }
  }

  /// Registers a mounted horizontal scroller identified by [token].
  void register(
    Object token, {
    required ScrollController controller,
    required BuildContext? Function() getContext,
  }) {
    if (_disposed) return;
    _entries[token] = _HorizontalScrollEntry(
      token: token,
      controller: controller,
      getContext: getContext,
    );
    scheduleRefresh();
  }

  /// Unregisters [token] when its horizontal scroller unmounts.
  void unregister(Object token) {
    if (_disposed) return;
    final removed = _entries.remove(token);
    if (removed != null) {
      // Defer activeToken updates to post-frame because unregister() is called
      // during dispose()/didUpdateWidget() while sibling ValueListenableBuilders
      // may still be mounted in a locked/building element tree.
      scheduleRefresh();
    }
  }

  /// Coalesces a post-frame recalculation of [activeToken].
  void scheduleRefresh() {
    if (_disposed || _refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (_disposed) return;
      refreshActive();
    });
  }

  /// Recomputes [activeToken] immediately using the current laid-out geometry.
  ///
  /// Each overflowing block is clipped to its visible intersection
  /// `[visTop, visBottom]` with the hosting viewport (`visHeight >= 24.0`).
  /// The block whose visible intersection midpoint is closest to the viewport
  /// midpoint wins (breaking ties in favor of larger visible height), ensuring
  /// tall multi-screen tables stay active while on screen.
  void refreshActive() {
    if (_disposed) return;
    final next = _resolveActiveEntry();
    final nextToken = next?.token;
    if (_activeToken.value != nextToken) {
      _activeToken.value = nextToken;
    }
  }

  /// Scrolls the currently active visible overflowing block horizontally by
  /// [delta] pixels, clamping within `[minScrollExtent, maxScrollExtent]`.
  ///
  /// Returns `true` when an overflowing block is currently visible in the
  /// viewport, and `false` otherwise.
  bool scrollActiveHorizontally(double delta) {
    if (_disposed) return false;
    refreshActive();
    final token = _activeToken.value;
    if (token == null) return false;
    final entry = _entries[token];
    if (entry == null) return false;
    final controller = entry.controller;
    if (!controller.hasClients || controller.positions.length != 1) {
      return false;
    }
    final pos = controller.position;
    if (!pos.hasContentDimensions || !pos.hasPixels) return false;
    if (pos.maxScrollExtent <= 0.5) return false;
    final target = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((target - pos.pixels).abs() > 0.01) {
      controller.jumpTo(target);
    }
    return true;
  }

  _HorizontalScrollEntry? _resolveActiveEntry() {
    if (_entries.isEmpty) return null;
    final vpContext = _viewportKey?.currentContext;
    if (vpContext == null || !vpContext.mounted) return null;
    final vpRender = vpContext.findRenderObject();
    if (vpRender is! RenderBox || !vpRender.attached || !vpRender.hasSize) {
      return null;
    }
    final vpHeight = vpRender.size.height;
    if (vpHeight <= 0) return null;
    final vpTop = vpRender.localToGlobal(Offset.zero).dy;
    final vpBottom = vpTop + vpHeight;
    final vpMid = (vpTop + vpBottom) * 0.5;

    _HorizontalScrollEntry? best;
    var bestDistance = double.infinity;
    var bestVisibleHeight = -1.0;
    var bestVisTop = double.infinity;

    for (final entry in _entries.values) {
      final controller = entry.controller;
      if (!controller.hasClients || controller.positions.length != 1) {
        continue;
      }
      final pos = controller.position;
      if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0.5) continue;

      final ctx = entry.getContext();
      if (ctx == null || !ctx.mounted) continue;
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) continue;

      final top = ro.localToGlobal(Offset.zero).dy;
      final bottom = top + ro.size.height;
      final visTop = math.max(top, vpTop);
      final visBottom = math.min(bottom, vpBottom);
      final visHeight = visBottom - visTop;
      if (visHeight < 24.0) continue;

      final visMid = (visTop + visBottom) * 0.5;
      final distance = (visMid - vpMid).abs();
      final isCloser = distance < bestDistance - 0.5;
      final sameDistance = (distance - bestDistance).abs() <= 0.5;
      final isTieTaller = sameDistance && visHeight > bestVisibleHeight + 0.5;
      final isTieTopmost =
          sameDistance &&
          (visHeight - bestVisibleHeight).abs() <= 0.5 &&
          visTop < bestVisTop;
      if (isCloser || isTieTaller || isTieTopmost) {
        best = entry;
        bestDistance = distance;
        bestVisibleHeight = visHeight;
        bestVisTop = visTop;
      }
    }

    return best;
  }

  /// Releases resources held by this registry.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _entries.clear();
    _viewportKey = null;
    _activeToken.dispose();
  }
}

class _HorizontalScrollEntry {
  const _HorizontalScrollEntry({
    required this.token,
    required this.controller,
    required this.getContext,
  });

  final Object token;
  final ScrollController controller;
  final BuildContext? Function() getContext;
}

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
  final AppStrings strings;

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

  @override
  Widget build(BuildContext context) {
    final showRemoteBanner =
        widget.document.remoteRasterImageCount > 0 && !_allowRemoteImages;
    final totalCount = _visibleNodes.length + (showRemoteBanner ? 1 : 0);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final horizontalPad = viewportWidth < 420 ? 14.0 : 24.0;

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
              content = _buildBlockNode(context, node, depth: 0);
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

  void _loadRemoteImages() {
    if (_allowRemoteImages) return;
    setState(() => _allowRemoteImages = true);
    widget.onRemoteImagesLoaded?.call();
    widget.horizontalRegistry?.scheduleRefresh();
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
              widget.strings.l10n.markdownLoadRemoteImages,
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
            child: Text(widget.strings.l10n.markdownLoadRemoteImages),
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
                    widget.strings.l10n.markdownRemoteImagesBanner(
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

  TextStyle _bodyStyle(BuildContext context) {
    final theme = Theme.of(context);
    return (theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 15.5))
        .copyWith(
          fontSize: 15.5,
          height: 1.62,
          color: theme.colorScheme.onSurface,
        );
  }

  Widget _buildBlockNode(
    BuildContext context,
    md.Node node, {
    required int depth,
  }) {
    if (depth >= kMaxMarkdownNestingDepth) {
      final plain = _extractPlainTextIterative(node).trim();
      if (plain.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(plain, style: _bodyStyle(context)),
      );
    }

    if (node is md.Text) {
      final cleaned = stripHtmlComments(
        node.text,
        stripUnterminated: true,
      ).trim();
      if (cleaned.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(cleaned, style: _bodyStyle(context)),
      );
    }

    if (node is! md.Element) {
      final fallback = stripHtmlComments(node.textContent).trim();
      if (fallback.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(fallback, style: _bodyStyle(context)),
      );
    }

    return switch (node.tag) {
      'h1' ||
      'h2' ||
      'h3' ||
      'h4' ||
      'h5' ||
      'h6' => _buildHeading(context, node),
      'p' => _buildParagraph(context, node),
      'blockquote' => _buildBlockquote(context, node, depth: depth),
      'ul' => _buildList(context, node, ordered: false, depth: depth),
      'ol' => _buildList(context, node, ordered: true, depth: depth),
      'pre' => _buildCodeBlock(context, node),
      'hr' => Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Divider(height: 1, color: AppTheme.hairline(context)),
      ),
      'table' => _buildTable(context, node),
      'section' => _buildSection(context, node, depth: depth),
      _ => _buildFallbackElement(context, node, depth: depth),
    };
  }

  Widget _buildHeading(BuildContext context, md.Element element) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final level = int.tryParse(element.tag.substring(1)) ?? 3;
    final (
      double fontSize,
      FontWeight weight,
      double topPad,
      double bottomPad,
    ) = switch (level) {
      1 => (26.0, FontWeight.w700, 10.0, 12.0),
      2 => (21.5, FontWeight.w700, 16.0, 10.0),
      3 => (18.5, FontWeight.w700, 14.0, 8.0),
      4 => (16.5, FontWeight.w600, 12.0, 6.0),
      5 => (15.5, FontWeight.w600, 10.0, 6.0),
      _ => (14.5, FontWeight.w600, 10.0, 6.0),
    };
    final style = (theme.textTheme.titleLarge ?? const TextStyle(fontSize: 20))
        .copyWith(
          fontSize: fontSize,
          fontWeight: weight,
          height: 1.32,
          color: level == 6 ? scheme.onSurfaceVariant : scheme.onSurface,
        );
    final showRule = level <= 2;
    return Padding(
      padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildRichText(
            nodes: element.children ?? const <md.Node>[],
            baseStyle: style,
          ),
          if (showRule) ...[
            const SizedBox(height: 6),
            Divider(height: 1, color: AppTheme.hairline(context)),
          ],
        ],
      ),
    );
  }

  Widget _buildParagraph(BuildContext context, md.Element element) {
    final children = element.children ?? const <md.Node>[];
    final standaloneImg = _extractStandaloneImage(children);
    if (standaloneImg != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: _buildImage(
          src: standaloneImg.src,
          alt: standaloneImg.alt,
          linkHref: standaloneImg.linkHref,
          isBlock: true,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _buildRichText(nodes: children, baseStyle: _bodyStyle(context)),
    );
  }

  ({String src, String alt, String? linkHref})? _extractStandaloneImage(
    List<md.Node> children,
  ) {
    md.Element? meaningful;
    for (final child in children) {
      if (child is md.Text) {
        if (stripHtmlComments(child.text).trim().isEmpty) continue;
        return null;
      }
      if (child is md.Element) {
        if (meaningful != null) return null;
        meaningful = child;
      } else {
        return null;
      }
    }
    if (meaningful == null) return null;
    if (meaningful.tag == 'img') {
      return (
        src: meaningful.attributes['src'] ?? '',
        alt: unescapeMarkdownImageAlt(meaningful.attributes['alt'] ?? ''),
        linkHref: null,
      );
    }
    if (meaningful.tag == 'a') {
      final inner = _extractStandaloneImage(
        meaningful.children ?? const <md.Node>[],
      );
      if (inner != null && inner.linkHref == null) {
        return (
          src: inner.src,
          alt: inner.alt,
          linkHref: meaningful.attributes['href'],
        );
      }
    }
    return null;
  }

  Widget _buildBlockquote(
    BuildContext context,
    md.Element element, {
    required int depth,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final children = element.children ?? const <md.Node>[];
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: isDark ? 0.09 : 0.05),
        border: Border(
          left: BorderSide(
            color: scheme.primary.withValues(alpha: isDark ? 0.78 : 0.65),
            width: 3.5,
          ),
        ),
        borderRadius: const BorderRadius.only(
          topRight: Radius.circular(AppTheme.radiusSm),
          bottomRight: Radius.circular(AppTheme.radiusSm),
        ),
      ),
      child: _buildMixedChildren(context, children, depth: depth + 1),
    );
  }

  Widget _buildList(
    BuildContext context,
    md.Element element, {
    required bool ordered,
    required int depth,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final children = element.children ?? const <md.Node>[];
    final start = ordered
        ? (int.tryParse(element.attributes['start'] ?? '') ?? 1)
        : 1;
    final items = <Widget>[];
    var orderIndex = 0;

    for (final child in children) {
      if (child is! md.Element || child.tag != 'li') {
        items.add(_buildBlockNode(context, child, depth: depth + 1));
        continue;
      }
      final extracted = _extractTaskCheckbox(
        child.children ?? const <md.Node>[],
      );
      final Widget marker;
      if (extracted.checkboxChecked != null) {
        final checked = extracted.checkboxChecked!;
        marker = Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Icon(
            checked
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded,
            size: 18,
            color: checked ? scheme.primary : scheme.onSurfaceVariant,
          ),
        );
      } else if (ordered) {
        marker = ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 24),
          child: Text(
            '${start + orderIndex}.',
            textAlign: TextAlign.end,
            style: _bodyStyle(context).copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
      } else {
        final bullet = switch (depth % 3) {
          0 => '•',
          1 => '◦',
          _ => '▪',
        };
        marker = SizedBox(
          width: 18,
          child: Text(
            bullet,
            textAlign: TextAlign.center,
            style: _bodyStyle(context).copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      }
      orderIndex += 1;

      items.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectionContainer.disabled(child: marker),
              const SizedBox(width: 8),
              Expanded(
                child: _buildMixedChildren(
                  context,
                  extracted.remainingChildren,
                  depth: depth + 1,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(
        left: depth == 0 ? 4 : 8,
        bottom: depth == 0 ? 12 : 4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: items,
      ),
    );
  }

  ({bool? checkboxChecked, List<md.Node> remainingChildren})
  _extractTaskCheckbox(List<md.Node> children) {
    if (children.isEmpty) {
      return (checkboxChecked: null, remainingChildren: children);
    }
    final first = children.first;
    if (first is md.Element &&
        first.tag == 'input' &&
        first.attributes['type'] == 'checkbox') {
      return (
        checkboxChecked: first.attributes['checked'] == 'true',
        remainingChildren: children.sublist(1),
      );
    }
    if (first is md.Element && first.tag == 'p') {
      final pChildren = first.children ?? const <md.Node>[];
      if (pChildren.isNotEmpty) {
        final pFirst = pChildren.first;
        if (pFirst is md.Element &&
            pFirst.tag == 'input' &&
            pFirst.attributes['type'] == 'checkbox') {
          final updatedP = md.Element('p', pChildren.sublist(1));
          return (
            checkboxChecked: pFirst.attributes['checked'] == 'true',
            remainingChildren: <md.Node>[updatedP, ...children.sublist(1)],
          );
        }
      }
    }
    return (checkboxChecked: null, remainingChildren: children);
  }

  Widget _buildCodeBlock(BuildContext context, md.Element preElement) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    String? language;
    String rawCode = preElement.textContent;
    final children = preElement.children;
    if (children != null && children.isNotEmpty) {
      final first = children.first;
      if (first is md.Element && first.tag == 'code') {
        rawCode = first.textContent;
        final cls = first.attributes['class'] ?? '';
        if (cls.startsWith('language-') && cls.length > 'language-'.length) {
          language = cls.substring('language-'.length).trim();
        }
      }
    }
    if (rawCode.endsWith('\n')) {
      rawCode = rawCode.substring(0, rawCode.length - 1);
    }

    final bgColor = isDark ? const Color(0xFF0D1422) : const Color(0xFFF1F5F9);
    final headerBg = isDark
        ? Colors.white.withValues(alpha: 0.04)
        : const Color(0xFF0F172A).withValues(alpha: 0.04);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: AppTheme.hairline(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionContainer.disabled(
            child: ExcludeFocus(
              excluding: widget.isTv,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: headerBg,
                  border: Border(
                    bottom: BorderSide(color: AppTheme.hairline(context)),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        (language == null || language.isEmpty)
                            ? 'TEXT'
                            : language.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const ValueKey<String>('markdown-copy-code'),
                      onPressed: () => unawaited(_copyCode(context, rawCode)),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                      ),
                      icon: const Icon(Icons.copy_rounded, size: 15),
                      label: Text(widget.strings.l10n.markdownCopyCode),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _MarkdownHorizontalScroller(
            isTv: widget.isTv,
            registry: widget.horizontalRegistry,
            contentPaddingWhenFits: const EdgeInsets.all(14),
            contentPaddingWhenScrollable: const EdgeInsets.fromLTRB(
              14,
              14,
              14,
              20,
            ),
            activeBorderRadius: const BorderRadius.only(
              bottomLeft: Radius.circular(AppTheme.radiusMd - 1),
              bottomRight: Radius.circular(AppTheme.radiusMd - 1),
            ),
            child: Text(
              rawCode.isEmpty ? ' ' : rawCode,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13.5,
                height: 1.5,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _copyCode(BuildContext context, String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(widget.strings.l10n.markdownCodeCopied)),
      );
  }

  Widget _buildTable(BuildContext context, md.Element tableElement) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final headerRows = <md.Element>[];
    final bodyRows = <md.Element>[];
    for (final child in tableElement.children ?? const <md.Node>[]) {
      if (child is! md.Element) continue;
      if (child.tag == 'thead') {
        for (final row in child.children ?? const <md.Node>[]) {
          if (row is md.Element && row.tag == 'tr') headerRows.add(row);
        }
      } else if (child.tag == 'tbody') {
        for (final row in child.children ?? const <md.Node>[]) {
          if (row is md.Element && row.tag == 'tr') bodyRows.add(row);
        }
      } else if (child.tag == 'tr') {
        bodyRows.add(child);
      }
    }

    final allRows = <({md.Element row, bool isHeader})>[
      for (final r in headerRows) (row: r, isHeader: true),
      for (final r in bodyRows) (row: r, isHeader: false),
    ];
    if (allRows.isEmpty) return const SizedBox.shrink();

    var colCount = 0;
    for (final entry in allRows) {
      final cells = _tableCellsOf(entry.row);
      if (cells.length > colCount) colCount = cells.length;
    }
    if (colCount == 0) return const SizedBox.shrink();

    final borderColor = AppTheme.hairline(context);
    final headerBg = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFF0F172A).withValues(alpha: 0.05);
    final zebraBg = isDark
        ? Colors.white.withValues(alpha: 0.025)
        : const Color(0xFF0F172A).withValues(alpha: 0.02);

    final tableRows = <TableRow>[];
    var bodyIdx = 0;
    for (final entry in allRows) {
      final cells = _tableCellsOf(entry.row);
      final isHeader = entry.isHeader;
      final rowColor = isHeader
          ? headerBg
          : (bodyIdx.isOdd ? zebraBg : Colors.transparent);
      if (!isHeader) bodyIdx += 1;

      final widgets = <Widget>[];
      for (var c = 0; c < colCount; c++) {
        final cell = c < cells.length ? cells[c] : null;
        final alignAttr = cell?.attributes['align']?.toLowerCase();
        final textAlign = switch (alignAttr) {
          'center' => TextAlign.center,
          'right' => TextAlign.right,
          _ => TextAlign.left,
        };
        final boxAlign = switch (alignAttr) {
          'center' => Alignment.center,
          'right' => Alignment.centerRight,
          _ => Alignment.centerLeft,
        };
        final cellStyle = _bodyStyle(context).copyWith(
          fontSize: 14.5,
          height: 1.45,
          fontWeight: isHeader ? FontWeight.w700 : FontWeight.w400,
          color: scheme.onSurface,
        );
        widgets.add(
          Container(
            alignment: boxAlign,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            constraints: const BoxConstraints(minWidth: 64, maxWidth: 320),
            child: cell == null
                ? const SizedBox.shrink()
                : _buildRichText(
                    nodes: cell.children ?? const <md.Node>[],
                    baseStyle: cellStyle,
                    textAlign: textAlign,
                  ),
          ),
        );
      }

      tableRows.add(
        TableRow(
          decoration: BoxDecoration(color: rowColor),
          children: widgets,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: _MarkdownHorizontalScroller(
          isTv: widget.isTv,
          registry: widget.horizontalRegistry,
          contentPaddingWhenFits: EdgeInsets.zero,
          contentPaddingWhenScrollable: const EdgeInsets.only(bottom: 14),
          activeBorderRadius: BorderRadius.circular(AppTheme.radiusMd + 2),
          addTvFramePadding: true,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                border: Border.all(color: borderColor),
              ),
              child: Table(
                defaultColumnWidth: const IntrinsicColumnWidth(),
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                border: TableBorder.symmetric(
                  inside: BorderSide(color: borderColor),
                ),
                children: tableRows,
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<md.Element> _tableCellsOf(md.Element row) {
    final result = <md.Element>[];
    for (final child in row.children ?? const <md.Node>[]) {
      if (child is md.Element && (child.tag == 'th' || child.tag == 'td')) {
        result.add(child);
      }
    }
    return result;
  }

  Widget _buildSection(
    BuildContext context,
    md.Element element, {
    required int depth,
  }) {
    final isFootnotes = element.attributes['class'] == 'footnotes';
    final body = _buildMixedChildren(
      context,
      element.children ?? const <md.Node>[],
      depth: depth + 1,
    );
    if (!isFootnotes) return body;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Divider(height: 1, color: AppTheme.hairline(context)),
          const SizedBox(height: 12),
          body,
        ],
      ),
    );
  }

  Widget _buildFallbackElement(
    BuildContext context,
    md.Element element, {
    required int depth,
  }) {
    final children = element.children;
    if (children == null || children.isEmpty) {
      final text = stripHtmlComments(element.textContent).trim();
      if (text.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(text, style: _bodyStyle(context)),
      );
    }
    return _buildMixedChildren(context, children, depth: depth + 1);
  }

  Widget _buildMixedChildren(
    BuildContext context,
    List<md.Node> children, {
    required int depth,
  }) {
    if (children.isEmpty) return const SizedBox.shrink();
    if (depth >= kMaxMarkdownNestingDepth) {
      final parts = <String>[];
      for (final child in children) {
        final plain = _extractPlainTextIterative(child).trim();
        if (plain.isNotEmpty) parts.add(plain);
      }
      if (parts.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(parts.join('\n'), style: _bodyStyle(context)),
      );
    }
    final widgets = <Widget>[];
    final inlineRun = <md.Node>[];

    void flushInline() {
      if (inlineRun.isEmpty) return;
      final run = List<md.Node>.of(inlineRun);
      inlineRun.clear();
      final standaloneImg = _extractStandaloneImage(run);
      if (standaloneImg != null) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _buildImage(
              src: standaloneImg.src,
              alt: standaloneImg.alt,
              linkHref: standaloneImg.linkHref,
              isBlock: true,
            ),
          ),
        );
        return;
      }
      final hasVisible = run.any(
        (n) => n is! md.Text || stripHtmlComments(n.text).trim().isNotEmpty,
      );
      if (!hasVisible) return;
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: _buildRichText(nodes: run, baseStyle: _bodyStyle(context)),
        ),
      );
    }

    for (final child in children) {
      if (child is md.Element && _kBlockElementTags.contains(child.tag)) {
        flushInline();
        widgets.add(_buildBlockNode(context, child, depth: depth));
      } else {
        inlineRun.add(child);
      }
    }
    flushInline();

    if (widgets.isEmpty) return const SizedBox.shrink();
    if (widgets.length == 1) return widgets.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: widgets,
    );
  }

  Widget _buildRichText({
    required List<md.Node> nodes,
    required TextStyle baseStyle,
    TextAlign textAlign = TextAlign.start,
  }) {
    return _MarkdownRichText(
      nodes: nodes,
      baseStyle: baseStyle,
      textAlign: textAlign,
      docPath: widget.docPath,
      serverId: widget.serverId,
      localRoots: widget.localRoots,
      isAndroid: widget.isAndroid,
      isTv: widget.isTv,
      allowRemoteImages: _allowRemoteImages,
      resolveLocalImage: _resolveLocalImage,
      onLinkTap: widget.onLinkTap,
    );
  }

  Widget _buildImage({
    required String src,
    required String alt,
    required String? linkHref,
    required bool isBlock,
  }) {
    return _MarkdownImage(
      src: src,
      alt: alt,
      linkHref: linkHref,
      isBlock: isBlock,
      docPath: widget.docPath,
      serverId: widget.serverId,
      localRoots: widget.localRoots,
      isAndroid: widget.isAndroid,
      isTv: widget.isTv,
      allowRemoteImages: _allowRemoteImages,
      resolveLocalImage: _resolveLocalImage,
      onLinkTap: widget.onLinkTap,
    );
  }

  static String _extractPlainTextIterative(md.Node root) {
    final buffer = StringBuffer();
    final stack = <md.Node>[root];
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      if (node is md.Text) {
        buffer.write(stripHtmlComments(node.text));
      } else if (node is md.Element) {
        if (node.tag == 'br') {
          buffer.write('\n');
        } else if (node.children != null) {
          for (var i = node.children!.length - 1; i >= 0; i--) {
            stack.add(node.children![i]);
          }
        }
      }
    }
    return buffer.toString();
  }
}

/// Stateful inline rich-text builder that owns and deterministically disposes
/// every [TapGestureRecognizer] created for links inside its [nodes].
class _MarkdownRichText extends StatefulWidget {
  const _MarkdownRichText({
    required this.nodes,
    required this.baseStyle,
    required this.textAlign,
    required this.docPath,
    required this.serverId,
    required this.localRoots,
    required this.isAndroid,
    required this.isTv,
    required this.allowRemoteImages,
    required this.resolveLocalImage,
    required this.onLinkTap,
  });

  final List<md.Node> nodes;
  final TextStyle baseStyle;
  final TextAlign textAlign;
  final String docPath;
  final String? serverId;
  final List<LocalRootEntry> localRoots;
  final bool isAndroid;
  final bool isTv;
  final bool allowRemoteImages;
  final Future<String>? Function(String virtualPath) resolveLocalImage;
  final Future<void> Function(String rawHref) onLinkTap;

  @override
  State<_MarkdownRichText> createState() => _MarkdownRichTextState();
}

class _MarkdownRichTextState extends State<_MarkdownRichText> {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];
  InlineSpan? _cachedSpan;
  bool _dirty = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dirty = true;
  }

  @override
  void didUpdateWidget(covariant _MarkdownRichText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_nodeListsEqual(widget.nodes, oldWidget.nodes) ||
        widget.baseStyle != oldWidget.baseStyle ||
        widget.textAlign != oldWidget.textAlign ||
        widget.allowRemoteImages != oldWidget.allowRemoteImages ||
        widget.isTv != oldWidget.isTv ||
        widget.docPath != oldWidget.docPath ||
        widget.serverId != oldWidget.serverId ||
        widget.isAndroid != oldWidget.isAndroid ||
        !_localRootsEqual(widget.localRoots, oldWidget.localRoots)) {
      _dirty = true;
    }
  }

  static bool _nodeListsEqual(List<md.Node> a, List<md.Node> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  static bool _localRootsEqual(List<LocalRootEntry> a, List<LocalRootEntry> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].path != b[i].path || a[i].kind != b[i].kind) return false;
    }
    return true;
  }

  Future<String>? _resolveLocalImageProxy(String virtualPath) =>
      widget.resolveLocalImage(virtualPath);

  Future<void> _onLinkTapProxy(String rawHref) => widget.onLinkTap(rawHref);

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  TapGestureRecognizer _registerLinkRecognizer(String href) {
    final recognizer = TapGestureRecognizer()
      ..onTap = () => unawaited(widget.onLinkTap(href));
    _recognizers.add(recognizer);
    return recognizer;
  }

  @override
  Widget build(BuildContext context) {
    if (_dirty || _cachedSpan == null) {
      _disposeRecognizers();
      _cachedSpan = _buildRootSpan(context);
      _dirty = false;
    }
    return Text.rich(_cachedSpan!, textAlign: widget.textAlign);
  }

  InlineSpan _buildRootSpan(BuildContext context) {
    final spans = <InlineSpan>[];
    for (final node in widget.nodes) {
      _collectSpans(
        context,
        node,
        style: widget.baseStyle,
        activeHref: null,
        activeRecognizer: null,
        depth: 0,
        out: spans,
      );
    }
    return TextSpan(style: widget.baseStyle, children: spans);
  }

  void _collectSpans(
    BuildContext context,
    md.Node node, {
    required TextStyle style,
    required String? activeHref,
    required TapGestureRecognizer? activeRecognizer,
    required int depth,
    required List<InlineSpan> out,
  }) {
    if (depth >= kMaxMarkdownInlineNestingDepth) {
      final fallback = stripHtmlComments(node.textContent);
      if (fallback.isNotEmpty) {
        out.add(
          TextSpan(text: fallback, style: style, recognizer: activeRecognizer),
        );
      }
      return;
    }

    if (node is md.Text) {
      final cleaned = stripHtmlComments(node.text);
      if (cleaned.isNotEmpty) {
        out.add(
          TextSpan(text: cleaned, style: style, recognizer: activeRecognizer),
        );
      }
      return;
    }

    if (node is! md.Element) {
      final fallback = stripHtmlComments(node.textContent);
      if (fallback.isNotEmpty) {
        out.add(
          TextSpan(text: fallback, style: style, recognizer: activeRecognizer),
        );
      }
      return;
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    switch (node.tag) {
      case 'br':
        out.add(const TextSpan(text: '\n'));
      case 'input':
        // Task list checkboxes are rendered as leading icons in `_buildList`.
        return;
      case 'strong' || 'b':
        final nextStyle = style.copyWith(fontWeight: FontWeight.w700);
        _collectChildren(
          context,
          node.children,
          style: nextStyle,
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'em' || 'i':
        final nextStyle = style.copyWith(fontStyle: FontStyle.italic);
        _collectChildren(
          context,
          node.children,
          style: nextStyle,
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'del' || 's':
        final nextStyle = style.copyWith(
          decoration: _combineDecoration(
            style.decoration,
            TextDecoration.lineThrough,
          ),
        );
        _collectChildren(
          context,
          node.children,
          style: nextStyle,
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'code':
        final codeBg = isDark
            ? Colors.white.withValues(alpha: 0.10)
            : const Color(0xFF0F172A).withValues(alpha: 0.07);
        final nextStyle = style.copyWith(
          fontFamily: 'monospace',
          fontSize: (style.fontSize ?? 15.5) * 0.88,
          backgroundColor: codeBg,
          color: activeHref != null ? scheme.primary : scheme.onSurface,
        );
        final codeText = node.textContent;
        if (codeText.isNotEmpty) {
          out.add(
            TextSpan(
              text: codeText,
              style: nextStyle,
              recognizer: activeRecognizer,
            ),
          );
        }
      case 'a':
        final href = node.attributes['href'];
        final nextHref = (href != null && href.trim().isNotEmpty)
            ? href
            : activeHref;
        final recognizer = nextHref != null
            ? _registerLinkRecognizer(nextHref)
            : activeRecognizer;
        final linkColor = scheme.primary;
        final nextStyle = style.copyWith(
          color: linkColor,
          decoration: _combineDecoration(
            style.decoration,
            TextDecoration.underline,
          ),
          decorationColor: linkColor.withValues(alpha: 0.72),
        );
        _collectChildren(
          context,
          node.children,
          style: nextStyle,
          activeHref: nextHref,
          activeRecognizer: recognizer,
          depth: depth + 1,
          out: out,
        );
      case 'sup' || 'sub':
        final nextStyle = style.copyWith(
          fontSize: (style.fontSize ?? 15.5) * 0.78,
        );
        _collectChildren(
          context,
          node.children,
          style: nextStyle,
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'img':
        out.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: _MarkdownImage(
                src: node.attributes['src'] ?? '',
                alt: unescapeMarkdownImageAlt(node.attributes['alt'] ?? ''),
                linkHref: activeHref,
                isBlock: false,
                docPath: widget.docPath,
                serverId: widget.serverId,
                localRoots: widget.localRoots,
                isAndroid: widget.isAndroid,
                isTv: widget.isTv,
                allowRemoteImages: widget.allowRemoteImages,
                resolveLocalImage: _resolveLocalImageProxy,
                onLinkTap: _onLinkTapProxy,
              ),
            ),
          ),
        );
      default:
        _collectChildren(
          context,
          node.children,
          style: style,
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
    }
  }

  void _collectChildren(
    BuildContext context,
    List<md.Node>? children, {
    required TextStyle style,
    required String? activeHref,
    required TapGestureRecognizer? activeRecognizer,
    required int depth,
    required List<InlineSpan> out,
  }) {
    if (children == null || children.isEmpty) return;
    for (final child in children) {
      _collectSpans(
        context,
        child,
        style: style,
        activeHref: activeHref,
        activeRecognizer: activeRecognizer,
        depth: depth,
        out: out,
      );
    }
  }

  static TextDecoration _combineDecoration(
    TextDecoration? existing,
    TextDecoration added,
  ) {
    if (existing == null || existing == TextDecoration.none) return added;
    return TextDecoration.combine(<TextDecoration>[existing, added]);
  }
}

/// Sandboxed Markdown image widget supporting:
/// - Same-server/local relative raster images via Orbis's loopback proxy
///   (capped at [kMaxMarkdownLocalImagesPerDoc] per document),
/// - Opt-in `https://` remote raster images (never `http://`, never `.svg`),
/// - Memory-bounded `cacheWidth` decoding and graceful alt-pill fallbacks.
class _MarkdownImage extends StatelessWidget {
  const _MarkdownImage({
    required this.src,
    required this.alt,
    required this.linkHref,
    required this.isBlock,
    required this.docPath,
    required this.serverId,
    required this.localRoots,
    required this.isAndroid,
    required this.isTv,
    required this.allowRemoteImages,
    required this.resolveLocalImage,
    required this.onLinkTap,
  });

  final String src;
  final String alt;
  final String? linkHref;
  final bool isBlock;
  final String docPath;
  final String? serverId;
  final List<LocalRootEntry> localRoots;
  final bool isAndroid;
  final bool isTv;
  final bool allowRemoteImages;
  final Future<String>? Function(String virtualPath) resolveLocalImage;
  final Future<void> Function(String rawHref) onLinkTap;

  @override
  Widget build(BuildContext context) {
    final resolution = resolveMarkdownTarget(
      rawTarget: src,
      currentDocPath: docPath,
      serverId: serverId,
      localRoots: localRoots,
      isAndroid: isAndroid,
    );

    final Widget child = switch (resolution.kind) {
      MarkdownTargetKind.blocked => _buildAltPill(
        context,
        icon: Icons.broken_image_outlined,
      ),
      MarkdownTargetKind.localOrRemoteRelative =>
        !resolution.isRasterImage
            ? _buildAltPill(context, icon: Icons.image_outlined)
            : _buildRelativeImage(context, resolution.virtualPath!),
      MarkdownTargetKind.externalUrl => _buildExternalImage(
        context,
        uri: resolution.externalUri!,
        isRaster: resolution.isRasterImage,
      ),
    };

    Widget result = child;
    if (linkHref != null && linkHref!.trim().isNotEmpty) {
      final radius = BorderRadius.circular(
        isBlock ? AppTheme.radiusMd : AppTheme.radiusSm,
      );
      result = SelectionContainer.disabled(
        child: ExcludeFocus(
          excluding: isTv,
          child: InkWell(
            borderRadius: radius,
            onTap: () => unawaited(onLinkTap(linkHref!)),
            child: child,
          ),
        ),
      );
    }
    if (isBlock) {
      return Align(alignment: Alignment.centerLeft, child: result);
    }
    return result;
  }

  Widget _buildRelativeImage(BuildContext context, String virtualPath) {
    final urlFuture = resolveLocalImage(virtualPath);
    if (urlFuture == null) {
      return _buildAltPill(context, icon: Icons.image_outlined);
    }
    return FutureBuilder<String>(
      future: urlFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _buildLoadingPlaceholder(context);
        }
        final resolvedUrl = snapshot.data;
        if (snapshot.hasError || resolvedUrl == null || resolvedUrl.isEmpty) {
          return _buildAltPill(context, icon: Icons.broken_image_outlined);
        }
        return _buildNetworkImage(context, resolvedUrl);
      },
    );
  }

  Widget _buildExternalImage(
    BuildContext context, {
    required Uri uri,
    required bool isRaster,
  }) {
    if (uri.scheme.toLowerCase() != 'https' || !isRaster) {
      return _buildAltPill(context, icon: Icons.image_outlined);
    }
    if (!allowRemoteImages) {
      return _buildAltPill(context, icon: Icons.cloud_off_outlined);
    }
    return _buildNetworkImage(context, uri.toString());
  }

  Widget _buildNetworkImage(BuildContext context, String url) {
    final mq = MediaQuery.of(context);
    final logicalWidth = mq.size.width.clamp(240.0, 860.0);
    final targetPx = isBlock
        ? (logicalWidth * mq.devicePixelRatio).round().clamp(240, 1600)
        : (240 * mq.devicePixelRatio).round().clamp(120, 480);

    final image = Image.network(
      url,
      fit: BoxFit.contain,
      cacheWidth: targetPx,
      loadingBuilder: (context, child, loadingProgress) {
        if (loadingProgress == null) return child;
        return _buildLoadingPlaceholder(context);
      },
      errorBuilder: (context, _, _) =>
          _buildAltPill(context, icon: Icons.broken_image_outlined),
    );

    if (!isBlock) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 36, maxWidth: 220),
        child: ClipRRect(borderRadius: BorderRadius.circular(4), child: image),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 420),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: image,
      ),
    );
  }

  Widget _buildLoadingPlaceholder(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0xFF0F172A).withValues(alpha: 0.05);
    return SelectionContainer.disabled(
      child: Container(
        width: isBlock ? 180 : 64,
        height: isBlock ? 96 : 22,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(
            isBlock ? AppTheme.radiusMd : AppTheme.radiusSm,
          ),
          border: Border.all(color: AppTheme.hairline(context)),
        ),
        child: Icon(
          Icons.image_outlined,
          size: isBlock ? 22 : 14,
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
        ),
      ),
    );
  }

  Widget _buildAltPill(BuildContext context, {required IconData icon}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final label = alt.trim().isNotEmpty ? alt.trim() : _fallbackLabelFromSrc();
    return SelectionContainer.disabled(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: isBlock ? double.infinity : 260),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : const Color(0xFF0F172A).withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            border: Border.all(color: AppTheme.hairline(context)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fallbackLabelFromSrc() {
    var clean = src.trim();
    final hashIdx = clean.indexOf('#');
    if (hashIdx >= 0) clean = clean.substring(0, hashIdx);
    final queryIdx = clean.indexOf('?');
    if (queryIdx >= 0) clean = clean.substring(0, queryIdx);
    final parts = clean
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (parts.isNotEmpty) return parts.last;
    return 'image';
  }
}

class _MarkdownHorizontalScroller extends StatefulWidget {
  const _MarkdownHorizontalScroller({
    required this.child,
    required this.isTv,
    required this.registry,
    required this.contentPaddingWhenFits,
    required this.contentPaddingWhenScrollable,
    required this.activeBorderRadius,
    this.addTvFramePadding = false,
  });

  final Widget child;
  final bool isTv;
  final OrbisMarkdownHorizontalRegistry? registry;
  final EdgeInsetsGeometry contentPaddingWhenFits;
  final EdgeInsetsGeometry contentPaddingWhenScrollable;
  final BorderRadiusGeometry activeBorderRadius;
  final bool addTvFramePadding;

  @override
  State<_MarkdownHorizontalScroller> createState() =>
      _MarkdownHorizontalScrollerState();
}

class _MarkdownHorizontalScrollerState
    extends State<_MarkdownHorizontalScroller> {
  final ScrollController _controller = ScrollController();
  final Object _token = Object();
  bool _canScroll = false;
  bool _metricsSyncScheduled = false;
  bool _pendingRegistryRefresh = false;

  @override
  void initState() {
    super.initState();
    widget.registry?.register(
      _token,
      controller: _controller,
      getContext: () => mounted ? context : null,
    );
    _scheduleMetricsSync(forceRegistryRefresh: true);
  }

  @override
  void didUpdateWidget(covariant _MarkdownHorizontalScroller oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.registry != oldWidget.registry) {
      oldWidget.registry?.unregister(_token);
      widget.registry?.register(
        _token,
        controller: _controller,
        getContext: () => mounted ? context : null,
      );
      _scheduleMetricsSync(forceRegistryRefresh: true);
    } else {
      _scheduleMetricsSync(forceRegistryRefresh: false);
    }
  }

  @override
  void dispose() {
    widget.registry?.unregister(_token);
    _controller.dispose();
    super.dispose();
  }

  void _scheduleMetricsSync({required bool forceRegistryRefresh}) {
    if (forceRegistryRefresh) {
      _pendingRegistryRefresh = true;
    }
    if (_metricsSyncScheduled) return;
    _metricsSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsSyncScheduled = false;
      final forceRefresh = _pendingRegistryRefresh;
      _pendingRegistryRefresh = false;
      if (!mounted ||
          !_controller.hasClients ||
          _controller.positions.length != 1) {
        return;
      }
      final pos = _controller.position;
      if (!pos.hasContentDimensions) return;
      final next = pos.maxScrollExtent > 0.5;
      if (next != _canScroll) {
        setState(() => _canScroll = next);
        widget.registry?.scheduleRefresh();
      } else if (forceRefresh) {
        widget.registry?.scheduleRefresh();
      }
    });
  }

  bool _isDesktopPlatform(BuildContext context) {
    if (widget.isTv) return false;
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.windows ||
        platform == TargetPlatform.linux ||
        platform == TargetPlatform.macOS;
  }

  Widget _buildScrollbarShell(
    BuildContext context, {
    required bool isActiveOnTv,
    required Widget scrollChild,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isDesktop = _isDesktopPlatform(context);

    final scrollbarTheme = ScrollbarThemeData(
      thickness: WidgetStatePropertyAll<double>(widget.isTv ? 6.0 : 8.0),
      radius: const Radius.circular(4),
      crossAxisMargin: 2.0,
      mainAxisMargin: 4.0,
      thumbColor: widget.isTv
          ? WidgetStatePropertyAll<Color>(
              isActiveOnTv
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.42),
            )
          : WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.dragged)) {
                return scheme.onSurface.withValues(alpha: isDark ? 0.74 : 0.62);
              }
              if (states.contains(WidgetState.hovered)) {
                return scheme.onSurface.withValues(alpha: isDark ? 0.58 : 0.48);
              }
              return scheme.onSurface.withValues(alpha: isDark ? 0.40 : 0.34);
            }),
      trackColor: WidgetStatePropertyAll<Color>(
        scheme.onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
      ),
      trackBorderColor: WidgetStatePropertyAll<Color>(
        scheme.onSurface.withValues(alpha: isDark ? 0.16 : 0.10),
      ),
    );

    final Widget scrollbar = MediaQuery.removePadding(
      context: context,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: ScrollbarTheme(
        data: scrollbarTheme,
        child: Scrollbar(
          controller: _controller,
          thumbVisibility: _canScroll,
          trackVisibility: isDesktop && _canScroll,
          interactive: true,
          notificationPredicate: (notification) =>
              notification.depth == 0 &&
              notification.metrics.axis == Axis.horizontal,
          child: scrollChild,
        ),
      ),
    );

    if (!widget.isTv) return scrollbar;

    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 110),
      padding: widget.addTvFramePadding
          ? const EdgeInsets.all(2)
          : EdgeInsets.zero,
      decoration: BoxDecoration(
        color: isActiveOnTv
            ? AppTheme.focusRing.withValues(alpha: 0.06)
            : Colors.transparent,
        borderRadius: widget.activeBorderRadius,
        border: Border.all(
          color: isActiveOnTv
              ? AppTheme.focusRing.withValues(alpha: 0.78)
              : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: scrollbar,
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget scrollChild = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == Axis.horizontal) {
          final next = notification.metrics.maxScrollExtent > 0.5;
          if (next != _canScroll) {
            _scheduleMetricsSync(forceRegistryRefresh: true);
          }
        }
        return false;
      },
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        controller: _controller,
        padding: _canScroll
            ? widget.contentPaddingWhenScrollable
            : widget.contentPaddingWhenFits,
        child: widget.child,
      ),
    );

    final registry = widget.registry;
    if (widget.isTv && registry != null) {
      return ValueListenableBuilder<Object?>(
        valueListenable: registry.activeToken,
        child: scrollChild,
        builder: (context, activeToken, child) {
          return _buildScrollbarShell(
            context,
            isActiveOnTv: _canScroll && activeToken == _token,
            scrollChild: child!,
          );
        },
      );
    }

    return _buildScrollbarShell(
      context,
      isActiveOnTv: false,
      scrollChild: scrollChild,
    );
  }
}
