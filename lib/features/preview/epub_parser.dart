import 'package:flutter/foundation.dart';

/// Structural semantic kind of one text block inside an EPUB XHTML chapter.
enum EpubBlockKind {
  /// Top-level chapter title (`<h1>`).
  heading1,

  /// Section subheading (`<h2>`–`<h4>`).
  heading2,

  /// Standard body paragraph (`<p>`, `<li>`, or fallback text).
  paragraph,

  /// Quoted passage (`<blockquote>`).
  quote,
}

/// One parsed structural block ready for native Flutter typography rendering.
@immutable
class EpubTextBlock {
  /// Creates a text block.
  const EpubTextBlock({required this.kind, required this.text});

  /// Semantic typography role.
  final EpubBlockKind kind;

  /// Decoded plain text content.
  final String text;
}

/// One reading-order chapter entry resolved from the OPF `<spine>`.
@immutable
class EpubChapterRef {
  /// Creates a chapter reference.
  const EpubChapterRef({
    required this.id,
    required this.href,
    required this.zipPath,
    required this.title,
  });

  /// Manifest item identifier.
  final String id;

  /// Original OPF-relative href.
  final String href;

  /// Normalized archive entry path inside the `.epub` ZIP container.
  final String zipPath;

  /// Display title resolved from TOC (`toc.ncx` / `nav.xhtml`) or fallback.
  final String title;

  /// Returns a copy with an updated title.
  EpubChapterRef withTitle(String nextTitle) =>
      EpubChapterRef(id: id, href: href, zipPath: zipPath, title: nextTitle);
}

/// Book metadata, spine chapters, and optional TOC paths parsed from `.opf`.
@immutable
class EpubBookMetadata {
  /// Creates parsed EPUB metadata.
  const EpubBookMetadata({
    required this.title,
    required this.author,
    required this.opfPath,
    required this.chapters,
    this.tocZipPath,
    this.navZipPath,
  });

  /// Book title (`dc:title`).
  final String title;

  /// Primary author (`dc:creator`), empty if omitted.
  final String author;

  /// Normalized ZIP path of the `.opf` package document.
  final String opfPath;

  /// Reading-order chapter references from `<spine>`.
  final List<EpubChapterRef> chapters;

  /// Optional EPUB 2 NCX table-of-contents ZIP path.
  final String? tocZipPath;

  /// Optional EPUB 3 XHTML navigation document ZIP path.
  final String? navZipPath;
}

final RegExp _reRootfileTag = RegExp(
  r'<rootfile\b([^>]*)/?>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reTitleTag = RegExp(
  r'<(?:dc:)?title\b[^>]*>(.*?)</(?:dc:)?title>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reCreatorTag = RegExp(
  r'<(?:dc:)?creator\b[^>]*>(.*?)</(?:dc:)?creator>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reItemTag = RegExp(
  r'<item\b([^>]*)/?>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reWhitespace = RegExp(r'\s+');
final RegExp _reSpineTag = RegExp(
  r'<spine\b([^>]*)>(.*?)</spine>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reItemRefTag = RegExp(
  r'<itemref\b([^>]*)/?>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reNcxEntry = RegExp(
  r'<navLabel\b[^>]*>.*?<text\b[^>]*>(.*?)</text>.*?</navLabel>\s*<content\b([^>]*)/?>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reNavBlock = RegExp(
  r'<nav\b([^>]*)>(.*?)</nav>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reAnchorTag = RegExp(
  r'<a\b([^>]*)>(.*?)</a>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reBodyTag = RegExp(
  r'<body\b[^>]*>(.*?)</body>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reHtmlComment = RegExp(r'<!--.*?-->', dotAll: true);
final RegExp _reSelfClosingStrip = RegExp(
  r'<(?:head|script|style|rt|rp)\b[^>]*/>',
  caseSensitive: false,
);
final RegExp _reStripElements = RegExp(
  r'<(head|script|style|rt|rp)\b[^>]*?(?<!/)>.*?</\1>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reBlockElement = RegExp(
  r'<(h1|h2|h3|h4|blockquote|p|li)\b[^>]*?(?<!/)>(.*?)</\1>'
  r'|<div\b[^>]*?(?<!/)>((?:(?!</?div\b|<(?:h[1-4]|p|blockquote|li)\b).)*?)</div>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _reDivEndTag = RegExp(
  r'</(?:div|section|article|tr)\b[^>]*>',
  caseSensitive: false,
);
final RegExp _reBrTag = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _reAnyTag = RegExp(r'<[^>]+>');
final RegExp _reMultiNewline = RegExp(r'\n{2,}');
final RegExp _reInlineSpaces = RegExp(r'[ \t\r]+');
final RegExp _reHtmlEntity = RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);');
final RegExp _reGenericStem = RegExp(
  r'^(ch|chap|chapter|part|sec|text|item)?\d+$',
  caseSensitive: false,
);
final Map<String, RegExp> _attrRegexCache = <String, RegExp>{};

const Map<String, String> _kNamedHtmlEntities = <String, String>{
  'nbsp': ' ',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'mdash': '—',
  'ndash': '–',
  'hellip': '…',
  'ldquo': '“',
  'rdquo': '”',
  'lsquo': '‘',
  'rsquo': '’',
  'middot': '·',
  'copy': '©',
  'reg': '®',
  'trade': '™',
  'emsp': '　',
  'ensp': ' ',
};

/// Extracts the `.opf` `full-path` from `META-INF/container.xml`.
String? parseContainerRootfile(String containerXml) {
  final tagMatch = _reRootfileTag.firstMatch(containerXml);
  if (tagMatch == null) return null;
  final fullPath = _readXmlAttr(tagMatch.group(1) ?? '', 'full-path');
  if (fullPath == null || fullPath.trim().isEmpty) return null;
  return _normalizeZipPath(decodeHtmlEntities(fullPath.trim()));
}

/// Resolves [relativeHref] against [baseDir] inside an EPUB ZIP container,
/// stripping `#fragment` / `?query`, decoding percent-escapes, and normalizing
/// `.` / `..` segments without a leading slash.
String resolveEpubZipPath(String baseDir, String relativeHref) {
  var clean = relativeHref.trim();
  final hashIdx = clean.indexOf('#');
  if (hashIdx >= 0) clean = clean.substring(0, hashIdx);
  final queryIdx = clean.indexOf('?');
  if (queryIdx >= 0) clean = clean.substring(0, queryIdx);
  clean = _safeUriDecode(clean);
  if (clean.startsWith('/')) {
    return _normalizeZipPath(clean);
  }
  final prefix = baseDir.trim();
  if (prefix.isEmpty) {
    return _normalizeZipPath(clean);
  }
  return _normalizeZipPath('$prefix/$clean');
}

/// Returns the parent directory segment of a normalized ZIP entry path.
String epubDirOf(String zipPath) {
  final norm = _normalizeZipPath(zipPath);
  final idx = norm.lastIndexOf('/');
  return idx > 0 ? norm.substring(0, idx) : '';
}

/// Parses an EPUB `.opf` package document into [EpubBookMetadata].
EpubBookMetadata parseOpfPackage(
  String opfXml,
  String opfPath, {
  Map<String, String> tocTitles = const <String, String>{},
}) {
  final opfDir = epubDirOf(opfPath);
  final titleMatch = _reTitleTag.firstMatch(opfXml);
  final creatorMatch = _reCreatorTag.firstMatch(opfXml);

  final title = _cleanInlineText(titleMatch?.group(1) ?? '');
  final author = _cleanInlineText(creatorMatch?.group(1) ?? '');

  final manifestHrefById = <String, String>{};
  final manifestMediaById = <String, String>{};
  String? navZipPath;
  String? ncxZipPath;

  for (final match in _reItemTag.allMatches(opfXml)) {
    final attrs = match.group(1) ?? '';
    final id = _readXmlAttr(attrs, 'id');
    final href = _readXmlAttr(attrs, 'href');
    if (id == null || href == null || id.isEmpty || href.isEmpty) continue;
    final decodedHref = decodeHtmlEntities(href);
    manifestHrefById[id] = decodedHref;
    final mediaType = (_readXmlAttr(attrs, 'media-type') ?? '').toLowerCase();
    manifestMediaById[id] = mediaType;
    final props = (_readXmlAttr(attrs, 'properties') ?? '').toLowerCase();
    if (props.split(_reWhitespace).contains('nav')) {
      navZipPath ??= resolveEpubZipPath(opfDir, decodedHref);
    }
    if (mediaType == 'application/x-dtbncx+xml') {
      ncxZipPath ??= resolveEpubZipPath(opfDir, decodedHref);
    }
  }

  final spineTagMatch = _reSpineTag.firstMatch(opfXml);
  final spineAttrs = spineTagMatch?.group(1) ?? '';
  final spineBody = spineTagMatch?.group(2) ?? opfXml;

  final spineTocId = _readXmlAttr(spineAttrs, 'toc');
  if (spineTocId != null && manifestHrefById.containsKey(spineTocId)) {
    ncxZipPath = resolveEpubZipPath(opfDir, manifestHrefById[spineTocId]!);
  }

  final chapters = <EpubChapterRef>[];
  var index = 0;
  for (final match in _reItemRefTag.allMatches(spineBody)) {
    final attrs = match.group(1) ?? '';
    final idref = _readXmlAttr(attrs, 'idref');
    if (idref == null || idref.isEmpty) continue;
    final href = manifestHrefById[idref];
    if (href == null || href.isEmpty) continue;
    final mediaType = manifestMediaById[idref] ?? '';
    if (mediaType.isNotEmpty &&
        !mediaType.contains('html') &&
        !mediaType.contains('xml')) {
      continue;
    }
    index += 1;
    final zipPath = resolveEpubZipPath(opfDir, href);
    final resolvedTitle =
        tocTitles[zipPath] ??
        tocTitles[href] ??
        _fallbackChapterTitle(zipPath, index);
    chapters.add(
      EpubChapterRef(
        id: idref,
        href: href,
        zipPath: zipPath,
        title: resolvedTitle,
      ),
    );
  }

  return EpubBookMetadata(
    title: title,
    author: author,
    opfPath: _normalizeZipPath(opfPath),
    chapters: List<EpubChapterRef>.unmodifiable(chapters),
    tocZipPath: ncxZipPath,
    navZipPath: navZipPath,
  );
}

/// Extracts human-readable chapter titles from either EPUB 2 `toc.ncx` or
/// EPUB 3 `nav.xhtml`, returning a `normalizedZipPath -> title` map.
Map<String, String> parseTocTitles(String ncxOrNavXml, String tocZipPath) {
  final baseDir = epubDirOf(tocZipPath);
  final titles = <String, String>{};

  // EPUB 2 NCX: <navLabel>...<text>TITLE</text>...</navLabel> ... <content src="..."/>
  for (final match in _reNcxEntry.allMatches(ncxOrNavXml)) {
    final label = _cleanInlineText(match.group(1) ?? '');
    final src = _readXmlAttr(match.group(2) ?? '', 'src');
    if (label.isEmpty || src == null || src.isEmpty) continue;
    final zipPath = resolveEpubZipPath(baseDir, decodeHtmlEntities(src));
    titles.putIfAbsent(zipPath, () => label);
  }

  // EPUB 3 NAV: <a href="...">TITLE</a> (preferring <nav epub:type="toc"> over landmarks)
  if (titles.isEmpty) {
    final navMatches = _reNavBlock.allMatches(ncxOrNavXml).toList();
    RegExpMatch? tocNav;
    for (final m in navMatches) {
      final attrs = m.group(1) ?? '';
      final epubType =
          (_readXmlAttr(attrs, 'epub:type') ??
                  _readXmlAttr(attrs, 'type') ??
                  _readXmlAttr(attrs, 'role') ??
                  '')
              .toLowerCase();
      final tokens = epubType.split(_reWhitespace);
      if (tokens.contains('toc') || tokens.contains('doc-toc')) {
        tocNav = m;
        break;
      }
    }
    final navMatch =
        tocNav ?? (navMatches.isNotEmpty ? navMatches.first : null);
    final scope = navMatch?.group(2) ?? ncxOrNavXml;
    for (final match in _reAnchorTag.allMatches(scope)) {
      final href = _readXmlAttr(match.group(1) ?? '', 'href');
      final label = _cleanInlineText(match.group(2) ?? '');
      if (label.isEmpty || href == null || href.isEmpty) continue;
      final zipPath = resolveEpubZipPath(baseDir, decodeHtmlEntities(href));
      titles.putIfAbsent(zipPath, () => label);
    }
  }

  return Map<String, String>.unmodifiable(titles);
}

/// Parses an EPUB chapter XHTML document into clean [EpubTextBlock] paragraphs.
List<EpubTextBlock> parseXhtmlToBlocks(String xhtml) {
  var content = xhtml;

  // Prefer the <body> contents if present.
  final bodyMatch = _reBodyTag.firstMatch(content);
  if (bodyMatch != null) {
    content = bodyMatch.group(1) ?? content;
  }

  // Strip comments, self-closing annotations, head, scripts, styles, and ruby furigana.
  content = content
      .replaceAll(_reHtmlComment, '')
      .replaceAll(_reSelfClosingStrip, '')
      .replaceAll(_reStripElements, '');

  final blocks = <EpubTextBlock>[];
  for (final match in _reBlockElement.allMatches(content)) {
    final tag = match.group(1)?.toLowerCase();
    final inner = tag != null ? (match.group(2) ?? '') : (match.group(3) ?? '');
    final text = _cleanBlockText(inner);
    if (text.isEmpty) continue;
    final kind = switch (tag) {
      'h1' => EpubBlockKind.heading1,
      'h2' || 'h3' || 'h4' => EpubBlockKind.heading2,
      'blockquote' => EpubBlockKind.quote,
      _ => EpubBlockKind.paragraph,
    };
    blocks.add(EpubTextBlock(kind: kind, text: text));
  }

  // Fallback for EPUBs that place text inside <div> or bare <body> without <p>.
  if (blocks.isEmpty) {
    final divBroken = content
        .replaceAll(_reDivEndTag, '\n\n')
        .replaceAll(_reBrTag, '\n');
    final stripped = decodeHtmlEntities(divBroken.replaceAll(_reAnyTag, ''));
    for (final rawPara in stripped.split(_reMultiNewline)) {
      final clean = rawPara
          .split('\n')
          .map((l) => l.replaceAll(_reInlineSpaces, ' ').trim())
          .where((l) => l.isNotEmpty)
          .join('\n');
      if (clean.isNotEmpty) {
        blocks.add(EpubTextBlock(kind: EpubBlockKind.paragraph, text: clean));
      }
    }
  }

  return List<EpubTextBlock>.unmodifiable(blocks);
}

/// Decodes standard named, decimal (`&#123;`), and hex (`&#x1F4D6;`) HTML/XML entities.
String decodeHtmlEntities(String input) {
  if (!input.contains('&')) return input;
  return input.replaceAllMapped(_reHtmlEntity, (m) {
    final token = m.group(1)!;
    if (token.startsWith('#x') || token.startsWith('#X')) {
      final code = int.tryParse(token.substring(2), radix: 16);
      if (code != null && code > 0 && code <= 0x10FFFF) {
        return String.fromCharCode(code);
      }
      return m.group(0)!;
    }
    if (token.startsWith('#')) {
      final code = int.tryParse(token.substring(1));
      if (code != null && code > 0 && code <= 0x10FFFF) {
        return String.fromCharCode(code);
      }
      return m.group(0)!;
    }
    return _kNamedHtmlEntities[token.toLowerCase()] ?? m.group(0)!;
  });
}

String? _readXmlAttr(String attrs, String attrName) {
  final pattern = _attrRegexCache.putIfAbsent(
    attrName,
    () => RegExp(
      '(?:^|\\s)${RegExp.escape(attrName)}\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
      caseSensitive: false,
      dotAll: true,
    ),
  );
  final match = pattern.firstMatch(attrs);
  if (match == null) return null;
  return match.group(1) ?? match.group(2);
}

String _cleanInlineText(String raw) {
  final stripped = raw.replaceAll(_reAnyTag, '');
  return decodeHtmlEntities(stripped).replaceAll(_reWhitespace, ' ').trim();
}

String _cleanBlockText(String raw) {
  final withBreaks = raw.replaceAll(_reBrTag, '\n');
  final stripped = withBreaks.replaceAll(_reAnyTag, '');
  final decoded = decodeHtmlEntities(stripped);
  return decoded
      .split('\n')
      .map((line) => line.replaceAll(_reInlineSpaces, ' ').trim())
      .where((line) => line.isNotEmpty)
      .join('\n')
      .trim();
}

String _normalizeZipPath(String raw) {
  final parts = <String>[];
  for (final seg in raw.replaceAll('\\', '/').split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(seg);
    }
  }
  return parts.join('/');
}

String _safeUriDecode(String value) {
  try {
    return Uri.decodeFull(value);
  } catch (_) {
    return value;
  }
}

String _fallbackChapterTitle(String zipPath, int oneBasedIndex) {
  final slash = zipPath.lastIndexOf('/');
  final file = slash >= 0 ? zipPath.substring(slash + 1) : zipPath;
  final dot = file.lastIndexOf('.');
  final stem = dot > 0 ? file.substring(0, dot) : file;
  if (stem.isEmpty || _reGenericStem.hasMatch(stem)) {
    return 'Chapter $oneBasedIndex';
  }
  return stem;
}
