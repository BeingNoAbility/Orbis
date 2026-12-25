import 'dart:isolate';

import 'package:markdown/markdown.dart' as md;
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';

/// Minimum source length (32 KiB) at which Markdown AST parsing offloads to a
/// background isolate so the UI thread stays jank-free.
const int kMarkdownIsolateThreshold = 32 * 1024;

/// Maximum frontmatter line count (excluding opening delimiter) stripped in
/// rendered preview mode.
const int kMaxFrontmatterLines = 32;

/// Maximum frontmatter byte/character span (4 KiB) stripped in rendered preview.
const int kMaxFrontmatterChars = 4 * 1024;

/// Maximum nested block depth (blockquotes / lists / fallback containers)
/// rendered recursively to prevent stack overflow on pathological Markdown.
const int kMaxMarkdownNestingDepth = 8;

/// Maximum nested inline element depth rendered recursively inside a rich-text
/// run before falling back to plain text.
const int kMaxMarkdownInlineNestingDepth = 16;

const Set<String> _kDepthIncrementingBlockTags = <String>{
  'blockquote',
  'ul',
  'ol',
  'section',
  'div',
  'details',
};

const Set<String> _kTableContainerTags = <String>{
  'table',
  'thead',
  'tbody',
  'tr',
  'li',
};

const Set<String> _kInlineRootBlockTags = <String>{
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'th',
  'td',
};

final RegExp _yamlKeyLinePattern = RegExp(
  r'^[A-Za-z0-9_.\-"'
  "'"
  r'\u0080-\uFFFF][^:\r\n]{0,80}:(?:\s|$)',
);
final RegExp _htmlCommentPattern = RegExp(r'<!--[\s\S]*?-->');
final RegExp _unterminatedHtmlCommentPattern = RegExp(r'<!--[\s\S]*$');
final RegExp _schemePrefixPattern = RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*:');
final RegExp _windowsDrivePrefixPattern = RegExp(r'^[A-Za-z]:');
final RegExp _windowsDriveSegmentPattern = RegExp(r'^[A-Za-z]:$');
final RegExp _percentEncodedBytePattern = RegExp(r'%[0-9A-Fa-f]{2}');
final RegExp _openingFencePattern = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');

/// Returns `true` when [path] has a Markdown file extension (`.md`,
/// `.markdown`, or `.mkd`, case-insensitively).
bool isMarkdownPath(String path) {
  final lower = path.trim().toLowerCase();
  return lower.endsWith('.md') ||
      lower.endsWith('.markdown') ||
      lower.endsWith('.mkd');
}

/// Strips a leading YAML frontmatter block (`--- ... ---` / `--- ... ...`)
/// when it appears at the very start of [source] and stays within
/// [kMaxFrontmatterLines] lines and [kMaxFrontmatterChars] characters.
///
/// Horizontal rules (`---`) inside the document body—or leading `---` dividers
/// wrapping normal Markdown prose—are preserved untouched.
String stripYamlFrontmatter(String source) {
  if (source.isEmpty) return source;
  final start = source.codeUnitAt(0) == 0xFEFF ? 1 : 0;
  final firstBreak = _nextLineBreak(source, start);
  if (firstBreak == null) return source;

  final firstLine = source.substring(start, firstBreak.contentEnd).trimRight();
  if (firstLine != '---') return source;

  var pos = firstBreak.nextLineStart;
  var lineIndex = 0;
  var hasKeyLine = false;

  while (pos < source.length) {
    lineIndex += 1;
    if (lineIndex > kMaxFrontmatterLines) return source;

    final br = _nextLineBreak(source, pos);
    final contentEnd = br?.contentEnd ?? source.length;
    final nextStart = br?.nextLineStart ?? source.length;
    if (nextStart - start > kMaxFrontmatterChars) return source;

    final line = source.substring(pos, contentEnd);
    final trimmedRight = line.trimRight();
    if (trimmedRight == '---' || trimmedRight == '...') {
      if (!hasKeyLine) return source;
      return source.substring(nextStart);
    }

    if (line.trim().isNotEmpty) {
      if (_yamlKeyLinePattern.hasMatch(line)) {
        hasKeyLine = true;
      } else if (line.startsWith(' ') ||
          line.startsWith('\t') ||
          line.startsWith('#') ||
          line.startsWith('- ') ||
          line == '-') {
        // Valid YAML continuation, comment, or sequence item.
      } else {
        return source;
      }
    }

    if (br == null) break;
    pos = nextStart;
  }

  return source;
}

({int contentEnd, int nextLineStart})? _nextLineBreak(String s, int from) {
  for (var i = from; i < s.length; i++) {
    final cu = s.codeUnitAt(i);
    if (cu == 0x0A) {
      return (contentEnd: i, nextLineStart: i + 1);
    }
    if (cu == 0x0D) {
      final next = (i + 1 < s.length && s.codeUnitAt(i + 1) == 0x0A)
          ? i + 2
          : i + 1;
      return (contentEnd: i, nextLineStart: next);
    }
  }
  return null;
}

/// Closes an unterminated CommonMark fenced code block (```` ``` ```` or `~~~`)
/// when [truncated] is `true` so a 256 KiB slice still parses cleanly.
String healTruncatedCodeFences(String source, {required bool truncated}) {
  if (!truncated || source.isEmpty) return source;

  String? openFenceChar;
  var openFenceLen = 0;
  var openBlockquoteDepth = 0;

  var pos = 0;
  while (pos < source.length) {
    final br = _nextLineBreak(source, pos);
    final line = source.substring(pos, br?.contentEnd ?? source.length);
    pos = br?.nextLineStart ?? source.length;

    if (openFenceChar != null) {
      final (:depth, :rest) = _stripBlockquotePrefix(
        line,
        maxDepth: openBlockquoteDepth,
      );
      if (depth < openBlockquoteDepth) {
        // Exiting the blockquote closes any code fence opened inside it; fall
        // through to check whether this line starts a new fence.
        openFenceChar = null;
        openFenceLen = 0;
        openBlockquoteDepth = 0;
      } else if (_isClosingFence(rest, openFenceChar, openFenceLen)) {
        openFenceChar = null;
        openFenceLen = 0;
        openBlockquoteDepth = 0;
        continue;
      } else {
        continue;
      }
    }

    final (:depth, :rest) = _stripBlockquotePrefix(line);
    final match = _openingFencePattern.firstMatch(rest);
    if (match == null) continue;
    final fence = match.group(1)!;
    final info = match.group(2)!;
    if (fence.startsWith('`') && info.contains('`')) continue;
    openFenceChar = fence[0];
    openFenceLen = fence.length;
    openBlockquoteDepth = depth;
  }

  if (openFenceChar == null) return source;

  final needsNewline = !source.endsWith('\n') && !source.endsWith('\r');
  final bqPrefix = openBlockquoteDepth > 0 ? '> ' * openBlockquoteDepth : '';
  final closer = openFenceChar * openFenceLen;
  return '${needsNewline ? '$source\n' : source}$bqPrefix$closer\n';
}

({int depth, String rest}) _stripBlockquotePrefix(
  String line, {
  int? maxDepth,
}) {
  var i = 0;
  var depth = 0;
  while (i < line.length && (maxDepth == null || depth < maxDepth)) {
    var spaces = 0;
    while (i + spaces < line.length &&
        spaces < 3 &&
        line.codeUnitAt(i + spaces) == 0x20) {
      spaces++;
    }
    if (i + spaces < line.length && line.codeUnitAt(i + spaces) == 0x3E) {
      depth++;
      i += spaces + 1;
      if (i < line.length && line.codeUnitAt(i) == 0x20) {
        i++;
      }
    } else {
      break;
    }
  }
  return (depth: depth, rest: line.substring(i));
}

bool _isClosingFence(String line, String fenceChar, int minLen) {
  var i = 0;
  var spaces = 0;
  while (i < line.length && spaces < 3 && line.codeUnitAt(i) == 0x20) {
    i++;
    spaces++;
  }
  final target = fenceChar.codeUnitAt(0);
  var count = 0;
  while (i < line.length && line.codeUnitAt(i) == target) {
    i++;
    count++;
  }
  if (count < minLen) return false;
  while (i < line.length) {
    final cu = line.codeUnitAt(i);
    if (cu != 0x20 && cu != 0x09) return false;
    i++;
  }
  return true;
}

/// Removes HTML comments (`<!-- ... -->`) from raw text emitted by
/// `package:markdown` while leaving any other text inert and intact.
///
/// When [stripUnterminated] is `true` (used for block-level HTML nodes emitted
/// by `HtmlBlockSyntax`), an unclosed trailing `<!-- ...` comment (e.g. cut off
/// at the 256 KiB preview boundary) is also removed.
String stripHtmlComments(String text, {bool stripUnterminated = false}) {
  if (!text.contains('<!--')) return text;
  var cleaned = text.replaceAll(_htmlCommentPattern, '');
  if (stripUnterminated && cleaned.contains('<!--')) {
    cleaned = cleaned.replaceAll(_unterminatedHtmlCommentPattern, '');
  }
  return cleaned;
}

/// Reverses the HTML attribute escaping (`"`, `'`, `<`, `>`) that
/// `package:markdown`'s `ImageSyntax` unconditionally applies to `alt`
/// attributes even when `encodeHtml` is `false`.
String unescapeMarkdownImageAlt(String rawAlt) {
  if (!rawAlt.contains('&')) return rawAlt;
  return rawAlt
      .replaceAll('&quot;', '"')
      .replaceAll('&#x27;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}

/// True when [rawPath] points to a raster image format Flutter's `Image`
/// codec natively decodes (`.png`, `.jpg`, `.jpeg`, `.webp`, `.gif`, `.bmp`).
///
/// Strips any `#fragment` and `?query` before checking the extension.
bool isFlutterSupportedRasterImagePath(String rawPath) {
  var path = rawPath.trim();
  final hashIdx = path.indexOf('#');
  if (hashIdx >= 0) path = path.substring(0, hashIdx);
  final queryIdx = path.indexOf('?');
  if (queryIdx >= 0) path = path.substring(0, queryIdx);
  return _hasSupportedRasterExtension(path);
}

bool _hasSupportedRasterExtension(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.png') ||
      lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.webp') ||
      lower.endsWith('.gif') ||
      lower.endsWith('.bmp');
}

/// True when [rawSrc] is a safe, opt-in loadable remote `https://` raster image
/// URL. Plaintext `http://`, `.svg`, and extensionless badges return `false`.
bool isLoadableRemoteImageUrl(String rawSrc) {
  final trimmed = rawSrc.trim();
  if (trimmed.isEmpty || _containsControlOrNull(trimmed)) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.toLowerCase() != 'https') return false;
  if (!uri.hasAuthority || uri.host.isEmpty) return false;
  return isFlutterSupportedRasterImagePath(uri.path);
}

/// Result of parsing a Markdown document into GFM AST nodes.
class ParsedMarkdownDocument {
  /// Creates a parsed document.
  const ParsedMarkdownDocument({
    required this.nodes,
    required this.remoteRasterImageCount,
  });

  /// Top-level `package:markdown` GFM AST nodes.
  final List<md.Node> nodes;

  /// Exact count of opt-in loadable `https://` raster images in [nodes].
  final int remoteRasterImageCount;
}

/// Synchronously preprocesses and parses [rawText] into a
/// [ParsedMarkdownDocument].
ParsedMarkdownDocument parseMarkdownDocumentSync(
  String rawText, {
  required bool truncated,
}) {
  var prepared = stripYamlFrontmatter(rawText);
  prepared = healTruncatedCodeFences(prepared, truncated: truncated);
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  final nodes = document.parse(prepared);
  final remoteRasterImageCount = _countRemoteRasterImages(nodes);
  return ParsedMarkdownDocument(
    nodes: nodes,
    remoteRasterImageCount: remoteRasterImageCount,
  );
}

/// Parses [rawText] into a [ParsedMarkdownDocument], offloading documents at or
/// above [kMarkdownIsolateThreshold] to a background isolate via [Isolate.run].
Future<ParsedMarkdownDocument> parseMarkdownDocument(
  String rawText, {
  required bool truncated,
}) {
  if (rawText.length >= kMarkdownIsolateThreshold) {
    return Isolate.run(
      () => parseMarkdownDocumentSync(rawText, truncated: truncated),
    );
  }
  return Future<ParsedMarkdownDocument>.value(
    parseMarkdownDocumentSync(rawText, truncated: truncated),
  );
}

int _countRemoteRasterImages(List<md.Node> rootNodes) {
  var count = 0;
  final stack =
      <({md.Node node, int blockDepth, int inlineDepth, bool inInline})>[
        for (final node in rootNodes)
          (node: node, blockDepth: 0, inlineDepth: 0, inInline: false),
      ];
  while (stack.isNotEmpty) {
    final frame = stack.removeLast();
    final node = frame.node;
    if (node is! md.Element) continue;
    final tag = node.tag;

    if (frame.inInline) {
      if (frame.inlineDepth >= kMaxMarkdownInlineNestingDepth) continue;
      if (tag == 'code' || tag == 'input' || tag == 'br') continue;
      if (tag == 'img') {
        final src = node.attributes['src'] ?? '';
        if (isLoadableRemoteImageUrl(src)) {
          count++;
        }
        continue;
      }
      final children = node.children;
      if (children != null && children.isNotEmpty) {
        final nextInlineDepth = frame.inlineDepth + 1;
        for (final child in children) {
          stack.add((
            node: child,
            blockDepth: frame.blockDepth,
            inlineDepth: nextInlineDepth,
            inInline: true,
          ));
        }
      }
      continue;
    }

    if (frame.blockDepth >= kMaxMarkdownNestingDepth) continue;
    if (tag == 'pre' || tag == 'hr' || tag == 'code') continue;
    if (tag == 'img') {
      final src = node.attributes['src'] ?? '';
      if (isLoadableRemoteImageUrl(src)) {
        count++;
      }
      continue;
    }

    final children = node.children;
    if (children == null || children.isEmpty) continue;

    if (_kInlineRootBlockTags.contains(tag)) {
      for (final child in children) {
        stack.add((
          node: child,
          blockDepth: frame.blockDepth,
          inlineDepth: 0,
          inInline: true,
        ));
      }
      continue;
    }

    if (_kDepthIncrementingBlockTags.contains(tag)) {
      final nextBlockDepth = frame.blockDepth + 1;
      for (final child in children) {
        stack.add((
          node: child,
          blockDepth: nextBlockDepth,
          inlineDepth: 0,
          inInline: false,
        ));
      }
      continue;
    }

    if (_kTableContainerTags.contains(tag)) {
      for (final child in children) {
        stack.add((
          node: child,
          blockDepth: frame.blockDepth,
          inlineDepth: 0,
          inInline: false,
        ));
      }
      continue;
    }

    // Inline elements directly inside tight list items / blockquotes are
    // rendered via `_MarkdownRichText` starting at inline depth 0.
    stack.add((
      node: node,
      blockDepth: frame.blockDepth,
      inlineDepth: 0,
      inInline: true,
    ));
  }
  return count;
}

/// Normalizes a local document or local root path into Orbis's canonical
/// virtual path space while preserving raw Windows UNC (`\\host\share\...`,
/// `\\?\UNC\host\share\...`) and extended drive (`\\?\C:\...`) forms.
String _normalizeLocalDocPath(String raw) {
  final trimmed = raw.trim();
  String normalized;
  final upper = trimmed.toUpperCase();
  if (upper.startsWith(r'\\?\UNC\')) {
    final rest = trimmed
        .substring(r'\\?\UNC\'.length)
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^/+'), '');
    normalized = rest.isEmpty ? '/' : normalizeBoundaryPath('/__unc__/$rest');
  } else if (trimmed.startsWith(r'\\?\')) {
    normalized = normalizeBoundaryPath(trimmed.substring(r'\\?\'.length));
  } else if (trimmed.startsWith(r'\\')) {
    final rest = trimmed
        .substring(2)
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^/+'), '');
    normalized = rest.isEmpty ? '/' : normalizeBoundaryPath('/__unc__/$rest');
  } else {
    normalized = normalizeBoundaryPath(trimmed);
  }
  if (normalized.length >= 9 &&
      normalized.substring(0, 9).toLowerCase() == '/__unc__/') {
    return '/__unc__/${normalized.substring(9)}';
  }
  return normalized;
}

/// Computes the strict upper directory ceiling for relative Markdown links and
/// images inside host local storage (`kLocalServerId`).
///
/// Priority:
/// 1. Windows UNC share root (`/__unc__/host/share`)
/// 2. Windows drive root (`/C:`)
/// 3. Android storage volume root (`/storage/emulated/0` or `/storage/<UUID>`)
/// 4. Deepest matching non-root ancestor in [localRoots]
/// 5. Document's own parent directory
///
/// Never falls back to `'/'`; returns `null` when no safe ceiling exists.
String? resolveLocalMarkdownCeiling({
  required String currentDocPath,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  final normDoc = _normalizeLocalDocPath(currentDocPath);
  final segments = normDoc
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
  if (segments.isEmpty) return null;

  // 1. Windows UNC share root: `/__unc__/host/share/...`
  if (segments.first == '__unc__') {
    if (segments.length < 4) return null;
    return '/__unc__/${segments[1]}/${segments[2]}';
  }

  // 2. Windows drive root: `/C:/...`
  if (_windowsDriveSegmentPattern.hasMatch(segments.first)) {
    if (segments.length < 2) return null;
    return '/${segments.first}';
  }

  // 3. Android volume root (`/storage/emulated/0` or removable `/storage/<UUID>`)
  if (isAndroid) {
    for (final vol in androidVolumeRoots(localRoots)) {
      if (normDoc.startsWith('$vol/')) {
        return vol;
      }
    }
  }

  // 4. Deepest matching non-root ancestor from discovered/pinned local roots.
  final candidates = <String>[];
  for (final root in localRoots) {
    final normRoot = _normalizeLocalDocPath(root.path);
    if (normRoot == '/' ||
        normRoot == '/storage' ||
        normRoot == '/storage/emulated') {
      continue;
    }
    final rootSegs = normRoot
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (rootSegs.isEmpty) continue;
    if (rootSegs.first == '__unc__' && rootSegs.length < 3) {
      continue;
    }
    if (normDoc.startsWith('$normRoot/')) {
      candidates.add(normRoot);
    }
  }
  if (candidates.isNotEmpty) {
    candidates.sort((a, b) {
      final segCmp = b
          .split('/')
          .where((s) => s.isNotEmpty)
          .length
          .compareTo(a.split('/').where((s) => s.isNotEmpty).length);
      return segCmp != 0 ? segCmp : b.length.compareTo(a.length);
    });
    return candidates.first;
  }

  // 5. Fallback to the document's own parent directory (never `'/'`).
  if (segments.length < 2) return null;
  final parent = '/${segments.sublist(0, segments.length - 1).join('/')}';
  if (parent == '/' ||
      (isAndroid && (parent == '/storage' || parent == '/storage/emulated'))) {
    return null;
  }
  return parent;
}

/// Classification of a Markdown link or image target after security validation.
enum MarkdownTargetKind {
  /// Safe external URI (`http`, `https`, or `mailto`).
  externalUrl,

  /// Safe relative (or remote root-relative) virtual path within sandbox bounds.
  localOrRemoteRelative,

  /// Rejected target (unsafe scheme, traversal, malformed percent-encoding, etc.).
  blocked,
}

/// Resolved target produced by [resolveMarkdownTarget].
class MarkdownTargetResolution {
  const MarkdownTargetResolution._({
    required this.kind,
    this.externalUri,
    this.virtualPath,
    this.isRasterImage = false,
  });

  /// Constructs an allowed external URL resolution.
  const MarkdownTargetResolution.externalUrl(
    Uri uri, {
    required bool isRasterImage,
  }) : this._(
         kind: MarkdownTargetKind.externalUrl,
         externalUri: uri,
         isRasterImage: isRasterImage,
       );

  /// Constructs an allowed local/remote virtual path resolution.
  const MarkdownTargetResolution.localOrRemoteRelative(
    String path, {
    required bool isRasterImage,
  }) : this._(
         kind: MarkdownTargetKind.localOrRemoteRelative,
         virtualPath: path,
         isRasterImage: isRasterImage,
       );

  /// Constructs a blocked resolution.
  const MarkdownTargetResolution.blocked()
    : this._(kind: MarkdownTargetKind.blocked);

  /// Resolution classification.
  final MarkdownTargetKind kind;

  /// Parsed URI when [kind] is [MarkdownTargetKind.externalUrl].
  final Uri? externalUri;

  /// Canonical virtual path when [kind] is
  /// [MarkdownTargetKind.localOrRemoteRelative].
  final String? virtualPath;

  /// Whether the target path has a Flutter-decodable raster image extension.
  final bool isRasterImage;
}

/// Validates and resolves a Markdown link or image target against Orbis's
/// scheme whitelist and strict local/remote path sandbox.
///
/// Order of operations for relative targets:
/// 1. Reject ASCII control characters and `%00`.
/// 2. Reject protocol-relative (`//`), raw UNC (`\\`), and Windows drive paths.
/// 3. Handle explicit URI schemes (`http`, `https`, `mailto` only).
/// 4. Strip `#fragment` and `?query` before decoding and extension checks.
/// 5. Single-pass `Uri.decodeComponent` (rejecting malformed `%`, control
///    chars, and double-encoded `%XX` traversal payloads).
/// 6. Convert `\` to `/`, reject leading `/` & drive prefixes on local storage.
/// 7. Collapse `.`/`..` without ever stepping above the resolved ceiling, and
///    verify `isPathWithinBoundary`.
MarkdownTargetResolution resolveMarkdownTarget({
  required String rawTarget,
  required String currentDocPath,
  required String? serverId,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  final trimmed = rawTarget.trim();
  if (trimmed.isEmpty || _containsControlOrNull(trimmed)) {
    return const MarkdownTargetResolution.blocked();
  }

  // Reject protocol-relative URLs and raw Windows UNC paths unconditionally.
  if (trimmed.startsWith('//') || trimmed.startsWith(r'\\')) {
    return const MarkdownTargetResolution.blocked();
  }

  // Reject bare Windows drive prefixes (`C:\...`, `C:/...`, `D:...`).
  if (_windowsDrivePrefixPattern.hasMatch(trimmed)) {
    return const MarkdownTargetResolution.blocked();
  }

  // Explicit URI scheme handling: allow ONLY http, https, mailto.
  if (_schemePrefixPattern.hasMatch(trimmed)) {
    return _resolveExplicitSchemeTarget(trimmed);
  }

  // Relative/root-relative paths require a valid server context.
  if (serverId == null || serverId.trim().isEmpty) {
    return const MarkdownTargetResolution.blocked();
  }

  final decoded = _stripAndDecodeRelativeTarget(trimmed);
  if (decoded == null) {
    return const MarkdownTargetResolution.blocked();
  }

  return _resolveRelativeSandboxPath(
    normalizedSlashes: decoded,
    currentDocPath: currentDocPath,
    serverId: serverId,
    localRoots: localRoots,
    isAndroid: isAndroid,
  );
}

MarkdownTargetResolution _resolveExplicitSchemeTarget(String trimmed) {
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return const MarkdownTargetResolution.blocked();
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'http' || scheme == 'https') {
    if (!uri.hasAuthority || uri.host.isEmpty) {
      return const MarkdownTargetResolution.blocked();
    }
    return MarkdownTargetResolution.externalUrl(
      uri,
      isRasterImage: isFlutterSupportedRasterImagePath(uri.path),
    );
  }
  if (scheme == 'mailto') {
    if (uri.path.trim().isEmpty) {
      return const MarkdownTargetResolution.blocked();
    }
    return MarkdownTargetResolution.externalUrl(uri, isRasterImage: false);
  }
  return const MarkdownTargetResolution.blocked();
}

String? _stripAndDecodeRelativeTarget(String trimmed) {
  var pathPart = trimmed;
  final hashIdx = pathPart.indexOf('#');
  if (hashIdx >= 0) pathPart = pathPart.substring(0, hashIdx);
  final queryIdx = pathPart.indexOf('?');
  if (queryIdx >= 0) pathPart = pathPart.substring(0, queryIdx);
  if (pathPart.isEmpty) return null;

  final String decoded;
  try {
    decoded = Uri.decodeComponent(pathPart);
  } on ArgumentError {
    return null;
  }
  if (decoded.isEmpty ||
      _containsControlOrNull(decoded) ||
      _percentEncodedBytePattern.hasMatch(decoded) ||
      _schemePrefixPattern.hasMatch(decoded)) {
    return null;
  }
  if (decoded.startsWith(r'\\') || decoded.startsWith('//')) {
    return null;
  }
  final normalizedSlashes = decoded.replaceAll('\\', '/');
  if (normalizedSlashes.startsWith('//') ||
      _windowsDrivePrefixPattern.hasMatch(normalizedSlashes)) {
    return null;
  }
  return normalizedSlashes;
}

MarkdownTargetResolution _resolveRelativeSandboxPath({
  required String normalizedSlashes,
  required String currentDocPath,
  required String serverId,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  final isLocal = serverId == kLocalServerId;
  if (isLocal && normalizedSlashes.startsWith('/')) {
    return const MarkdownTargetResolution.blocked();
  }

  final normDoc = isLocal
      ? _normalizeLocalDocPath(currentDocPath)
      : normalizeBoundaryPath(currentDocPath);
  final docSegments = normDoc
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
  final docDirSegments = docSegments.length > 1
      ? docSegments.sublist(0, docSegments.length - 1)
      : const <String>[];

  final String ceiling;
  if (isLocal) {
    final resolvedCeiling = resolveLocalMarkdownCeiling(
      currentDocPath: normDoc,
      localRoots: localRoots,
      isAndroid: isAndroid,
    );
    if (resolvedCeiling == null || resolvedCeiling == '/') {
      return const MarkdownTargetResolution.blocked();
    }
    ceiling = resolvedCeiling;
  } else {
    ceiling = '/';
  }

  final ceilingSegments = ceiling == '/'
      ? const <String>[]
      : ceiling.split('/').where((s) => s.isNotEmpty).toList(growable: false);

  if (docDirSegments.length < ceilingSegments.length) {
    return const MarkdownTargetResolution.blocked();
  }
  for (var i = 0; i < ceilingSegments.length; i++) {
    if (docDirSegments[i] != ceilingSegments[i]) {
      return const MarkdownTargetResolution.blocked();
    }
  }

  final stack = (!isLocal && normalizedSlashes.startsWith('/'))
      ? <String>[]
      : List<String>.of(docDirSegments);

  for (final seg in normalizedSlashes.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (stack.length <= ceilingSegments.length) {
        return const MarkdownTargetResolution.blocked();
      }
      stack.removeLast();
      continue;
    }
    if (isLocal && _windowsDriveSegmentPattern.hasMatch(seg)) {
      return const MarkdownTargetResolution.blocked();
    }
    stack.add(seg);
  }

  if (stack.isEmpty) return const MarkdownTargetResolution.blocked();

  final resolved = '/${stack.join('/')}';
  if (isLocal) {
    if (!isPathWithinBoundary(resolved, ceiling) || resolved == ceiling) {
      return const MarkdownTargetResolution.blocked();
    }
    final ceilingIsUnc = ceiling.toLowerCase().startsWith('/__unc__/');
    final resolvedIsUnc = resolved.toLowerCase().startsWith('/__unc__/');
    if (resolvedIsUnc && !ceilingIsUnc) {
      return const MarkdownTargetResolution.blocked();
    }
  }

  return MarkdownTargetResolution.localOrRemoteRelative(
    resolved,
    isRasterImage: _hasSupportedRasterExtension(resolved),
  );
}

bool _containsControlOrNull(String value) {
  if (value.toLowerCase().contains('%00')) return true;
  for (var i = 0; i < value.length; i++) {
    final cu = value.codeUnitAt(i);
    if (cu <= 0x1F || cu == 0x7F) return true;
  }
  return false;
}
