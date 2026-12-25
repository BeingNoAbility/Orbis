import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:orbis/features/preview/markdown/markdown_image_widget.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/src/rust/models.dart';

/// Stateful inline rich-text builder that owns and deterministically disposes
/// every [TapGestureRecognizer] created for links inside its [nodes].
class MarkdownInlineRichText extends StatefulWidget {
  /// Creates an inline rich-text widget for Markdown AST nodes.
  const MarkdownInlineRichText({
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
    super.key,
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
  State<MarkdownInlineRichText> createState() => _MarkdownInlineRichTextState();
}

class _MarkdownInlineRichTextState extends State<MarkdownInlineRichText> {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];
  InlineSpan? _cachedSpan;
  bool _dirty = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dirty = true;
  }

  @override
  void didUpdateWidget(covariant MarkdownInlineRichText oldWidget) {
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

    _collectElementSpan(
      context,
      node,
      style: style,
      activeHref: activeHref,
      activeRecognizer: activeRecognizer,
      depth: depth,
      out: out,
    );
  }

  void _collectElementSpan(
    BuildContext context,
    md.Element node, {
    required TextStyle style,
    required String? activeHref,
    required TapGestureRecognizer? activeRecognizer,
    required int depth,
    required List<InlineSpan> out,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    switch (node.tag) {
      case 'br':
        out.add(const TextSpan(text: '\n'));
      case 'input':
        // Task list checkboxes are rendered as leading icons in block lists.
        return;
      case 'strong' || 'b':
        _collectChildren(
          context,
          node.children,
          style: style.copyWith(fontWeight: FontWeight.w700),
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'em' || 'i':
        _collectChildren(
          context,
          node.children,
          style: style.copyWith(fontStyle: FontStyle.italic),
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'del' || 's':
        _collectChildren(
          context,
          node.children,
          style: style.copyWith(
            decoration: _combineDecoration(
              style.decoration,
              TextDecoration.lineThrough,
            ),
          ),
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'code':
        _appendInlineCodeSpan(
          node,
          style: style,
          scheme: scheme,
          isDark: isDark,
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          out: out,
        );
      case 'a':
        _collectLinkElement(
          context,
          node,
          style: style,
          scheme: scheme,
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth,
          out: out,
        );
      case 'sup' || 'sub':
        _collectChildren(
          context,
          node.children,
          style: style.copyWith(fontSize: (style.fontSize ?? 15.5) * 0.78),
          activeHref: activeHref,
          activeRecognizer: activeRecognizer,
          depth: depth + 1,
          out: out,
        );
      case 'img':
        _appendInlineImageSpan(node, activeHref: activeHref, out: out);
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

  void _appendInlineCodeSpan(
    md.Element node, {
    required TextStyle style,
    required ColorScheme scheme,
    required bool isDark,
    required String? activeHref,
    required TapGestureRecognizer? activeRecognizer,
    required List<InlineSpan> out,
  }) {
    final codeBg = isDark
        ? Colors.white.withValues(alpha: 0.10)
        : MicaPalette.lightInkDark.withValues(alpha: 0.07);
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
  }

  void _collectLinkElement(
    BuildContext context,
    md.Element node, {
    required TextStyle style,
    required ColorScheme scheme,
    required String? activeHref,
    required TapGestureRecognizer? activeRecognizer,
    required int depth,
    required List<InlineSpan> out,
  }) {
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
  }

  void _appendInlineImageSpan(
    md.Element node, {
    required String? activeHref,
    required List<InlineSpan> out,
  }) {
    out.add(
      WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: MarkdownImageWidget(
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
