import 'dart:async';

import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/markdown/markdown_horizontal_registry.dart';
import 'package:orbis/features/preview/markdown/markdown_image_widget.dart';
import 'package:orbis/features/preview/markdown/markdown_inline_rich_text.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/features/preview/syntax_highlighter.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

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

/// Renders block-level GFM Markdown AST nodes (headings, paragraphs, quotes,
/// lists, code blocks, tables, footnotes) into Flutter widgets.
class MarkdownBlockRenderer {
  /// Creates a block renderer bound to the active document & environment.
  const MarkdownBlockRenderer({
    required this.docPath,
    required this.serverId,
    required this.localRoots,
    required this.isAndroid,
    required this.isTv,
    required this.strings,
    required this.allowRemoteImages,
    required this.horizontalRegistry,
    required this.resolveLocalImage,
    required this.onLinkTap,
  });

  final String docPath;
  final String? serverId;
  final List<LocalRootEntry> localRoots;
  final bool isAndroid;
  final bool isTv;
  final AppLocalizations strings;
  final bool allowRemoteImages;
  final OrbisMarkdownHorizontalRegistry? horizontalRegistry;
  final Future<String>? Function(String virtualPath) resolveLocalImage;
  final Future<void> Function(String rawHref) onLinkTap;

  TextStyle _bodyStyle(BuildContext context) {
    final theme = Theme.of(context);
    return (theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 15.5))
        .copyWith(
          fontSize: 15.5,
          height: 1.62,
          color: theme.colorScheme.onSurface,
        );
  }

  /// Renders a single block-level [node] at nesting [depth].
  Widget buildBlockNode(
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
    final scheme = Theme.of(context).colorScheme;
    final children = element.children ?? const <md.Node>[];
    final start = ordered
        ? (int.tryParse(element.attributes['start'] ?? '') ?? 1)
        : 1;
    final items = <Widget>[];
    var orderIndex = 0;

    for (final child in children) {
      if (child is! md.Element || child.tag != 'li') {
        items.add(buildBlockNode(context, child, depth: depth + 1));
        continue;
      }
      final extracted = _extractTaskCheckbox(
        child.children ?? const <md.Node>[],
      );
      final marker = _buildListMarker(
        context,
        scheme: scheme,
        checkboxChecked: extracted.checkboxChecked,
        ordered: ordered,
        ordinal: start + orderIndex,
        depth: depth,
      );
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

  Widget _buildListMarker(
    BuildContext context, {
    required ColorScheme scheme,
    required bool? checkboxChecked,
    required bool ordered,
    required int ordinal,
    required int depth,
  }) {
    if (checkboxChecked != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Icon(
          checkboxChecked
              ? Icons.check_box_rounded
              : Icons.check_box_outline_blank_rounded,
          size: 18,
          color: checkboxChecked ? scheme.primary : scheme.onSurfaceVariant,
        ),
      );
    }
    if (ordered) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 24),
        child: Text(
          '$ordinal.',
          textAlign: TextAlign.end,
          style: _bodyStyle(context).copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    final bullet = switch (depth % 3) {
      0 => '•',
      1 => '◦',
      _ => '▪',
    };
    return SizedBox(
      width: 18,
      child: Text(
        bullet,
        textAlign: TextAlign.center,
        style: _bodyStyle(
          context,
        ).copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w700),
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
    var rawCode = preElement.textContent;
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

    final bgColor = isDark
        ? MicaPalette.darkInnerCard
        : EpubReaderPalettes.dayQuoteBg;
    final headerBg = isDark
        ? Colors.white.withValues(alpha: 0.04)
        : MicaPalette.lightInkDark.withValues(alpha: 0.04);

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
              excluding: isTv,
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
                      label: Text(strings.markdownCopyCode),
                    ),
                  ],
                ),
              ),
            ),
          ),
          MarkdownHorizontalScroller(
            isTv: isTv,
            registry: horizontalRegistry,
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
            child: _buildHighlightedCodeText(
              rawCode: rawCode,
              language: language,
              codeStyle: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13.5,
                height: 1.5,
                color: scheme.onSurface,
              ),
              brightness: theme.brightness,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHighlightedCodeText({
    required String rawCode,
    required String? language,
    required TextStyle codeStyle,
    required Brightness brightness,
  }) {
    final syntaxLanguage = resolveSyntaxLanguageForFence(language);
    if (syntaxLanguage != null &&
        rawCode.isNotEmpty &&
        rawCode.length <= kMaxHighlightBlockLength) {
      return Text.rich(
        highlightSyntaxBlock(
          rawCode,
          language: syntaxLanguage,
          baseStyle: codeStyle,
          brightness: brightness,
        ),
      );
    }
    return Text(rawCode.isEmpty ? ' ' : rawCode, style: codeStyle);
  }

  Future<void> _copyCode(BuildContext context, String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(strings.markdownCodeCopied)));
  }

  Widget _buildTable(BuildContext context, md.Element tableElement) {
    final allRows = _extractTableRows(tableElement);
    if (allRows.isEmpty) return const SizedBox.shrink();

    var colCount = 0;
    for (final entry in allRows) {
      final cells = _tableCellsOf(entry.row);
      if (cells.length > colCount) colCount = cells.length;
    }
    if (colCount == 0) return const SizedBox.shrink();

    final borderColor = AppTheme.hairline(context);
    final tableRows = _buildTableRows(context, allRows, colCount: colCount);

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: MarkdownHorizontalScroller(
          isTv: isTv,
          registry: horizontalRegistry,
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

  List<({md.Element row, bool isHeader})> _extractTableRows(
    md.Element tableElement,
  ) {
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
    return <({md.Element row, bool isHeader})>[
      for (final r in headerRows) (row: r, isHeader: true),
      for (final r in bodyRows) (row: r, isHeader: false),
    ];
  }

  List<TableRow> _buildTableRows(
    BuildContext context,
    List<({md.Element row, bool isHeader})> allRows, {
    required int colCount,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final headerBg = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : MicaPalette.lightInkDark.withValues(alpha: 0.05);
    final zebraBg = isDark
        ? Colors.white.withValues(alpha: 0.025)
        : MicaPalette.lightInkDark.withValues(alpha: 0.02);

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
    return tableRows;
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
        widgets.add(buildBlockNode(context, child, depth: depth));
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
    return MarkdownInlineRichText(
      nodes: nodes,
      baseStyle: baseStyle,
      textAlign: textAlign,
      docPath: docPath,
      serverId: serverId,
      localRoots: localRoots,
      isAndroid: isAndroid,
      isTv: isTv,
      allowRemoteImages: allowRemoteImages,
      resolveLocalImage: resolveLocalImage,
      onLinkTap: onLinkTap,
    );
  }

  Widget _buildImage({
    required String src,
    required String alt,
    required String? linkHref,
    required bool isBlock,
  }) {
    return MarkdownImageWidget(
      src: src,
      alt: alt,
      linkHref: linkHref,
      isBlock: isBlock,
      docPath: docPath,
      serverId: serverId,
      localRoots: localRoots,
      isAndroid: isAndroid,
      isTv: isTv,
      allowRemoteImages: allowRemoteImages,
      resolveLocalImage: resolveLocalImage,
      onLinkTap: onLinkTap,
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
