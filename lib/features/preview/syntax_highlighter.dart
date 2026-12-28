import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';

/// Maximum single-line length highlighted in `TextPreviewPage` so minified
/// single-line files fall back safely to plain monospace `Text`.
const int kMaxHighlightLineLength = 2048;

/// Maximum fenced code-block length highlighted in `MarkdownBlockRenderer`.
const int kMaxHighlightBlockLength = 32 * 1024;

/// Multi-line scanner states persisted as 1 byte per line in `TextPreviewPage`.
const int kSyntaxStateNormal = 0;
const int kSyntaxStateBlockComment = 1;
const int kSyntaxStateHtmlComment = 2;
const int kSyntaxStateTripleDouble = 3;
const int kSyntaxStateTripleSingle = 4;

/// Table-driven grammar families supported by the zero-regex character scanner.
enum SyntaxGrammarFamily { brace, hash, json, markup, sql, diff }

/// Resolved highlighting language configuration.
@immutable
class SyntaxLanguage {
  /// Creates a language specification.
  const SyntaxLanguage({
    required this.family,
    required this.keywords,
    this.allowBlockComments = false,
    this.allowSlashComments = false,
    this.allowTripleQuotes = false,
    this.allowBacktickStrings = false,
    this.singleQuoteCharLiteralOnly = false,
    this.caseInsensitiveKeywords = false,
    this.highlightKeyBeforeColonOrEq = false,
  });

  final SyntaxGrammarFamily family;
  final Set<String> keywords;
  final bool allowBlockComments;
  final bool allowSlashComments;
  final bool allowTripleQuotes;
  final bool allowBacktickStrings;
  final bool singleQuoteCharLiteralOnly;
  final bool caseInsensitiveKeywords;
  final bool highlightKeyBeforeColonOrEq;
}

enum _TokenKind { plain, keyword, string, comment, number, typeOrKey, metaTag }

const Set<String> _kBraceKeywords = <String>{
  'abstract',
  'as',
  'async',
  'await',
  'bool',
  'break',
  'case',
  'catch',
  'char',
  'class',
  'const',
  'continue',
  'crate',
  'default',
  'defer',
  'do',
  'double',
  'dyn',
  'else',
  'enum',
  'export',
  'extends',
  'extern',
  'false',
  'final',
  'finally',
  'float',
  'fn',
  'for',
  'from',
  'fun',
  'func',
  'function',
  'go',
  'if',
  'impl',
  'implements',
  'import',
  'in',
  'inline',
  'int',
  'interface',
  'is',
  'late',
  'let',
  'long',
  'loop',
  'match',
  'mixin',
  'mod',
  'mut',
  'new',
  'nil',
  'null',
  'object',
  'override',
  'package',
  'private',
  'protected',
  'pub',
  'public',
  'range',
  'ref',
  'required',
  'return',
  'sealed',
  'self',
  'short',
  'static',
  'struct',
  'super',
  'switch',
  'this',
  'throw',
  'trait',
  'true',
  'try',
  'type',
  'typeof',
  'unsigned',
  'use',
  'using',
  'val',
  'var',
  'void',
  'where',
  'while',
  'with',
  'yield',
};

const Set<String> _kHashKeywords = <String>{
  'add',
  'and',
  'arg',
  'as',
  'assert',
  'async',
  'await',
  'break',
  'case',
  'class',
  'cmd',
  'continue',
  'copy',
  'def',
  'del',
  'do',
  'done',
  'echo',
  'elif',
  'else',
  'end',
  'entrypoint',
  'env',
  'esac',
  'except',
  'export',
  'expose',
  'false',
  'fi',
  'finally',
  'for',
  'from',
  'function',
  'global',
  'if',
  'import',
  'in',
  'is',
  'label',
  'lambda',
  'local',
  'module',
  'nil',
  'none',
  'not',
  'or',
  'pass',
  'raise',
  'return',
  'run',
  'set',
  'then',
  'true',
  'try',
  'unset',
  'until',
  'user',
  'volume',
  'while',
  'with',
  'workdir',
  'yield',
};

const Set<String> _kJsonKeywords = <String>{'true', 'false', 'null'};

const Set<String> _kSqlKeywords = <String>{
  'add',
  'all',
  'alter',
  'and',
  'as',
  'asc',
  'begin',
  'between',
  'by',
  'case',
  'commit',
  'count',
  'create',
  'delete',
  'desc',
  'distinct',
  'drop',
  'else',
  'end',
  'exists',
  'false',
  'from',
  'group',
  'having',
  'in',
  'index',
  'inner',
  'insert',
  'into',
  'is',
  'join',
  'key',
  'left',
  'like',
  'limit',
  'not',
  'null',
  'offset',
  'on',
  'or',
  'order',
  'outer',
  'primary',
  'right',
  'rollback',
  'select',
  'set',
  'table',
  'then',
  'true',
  'union',
  'unique',
  'update',
  'values',
  'view',
  'when',
  'where',
};

const SyntaxLanguage _kBraceLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.brace,
  keywords: _kBraceKeywords,
  allowBlockComments: true,
  allowSlashComments: true,
  allowBacktickStrings: true,
);

const SyntaxLanguage _kRustLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.brace,
  keywords: _kBraceKeywords,
  allowBlockComments: true,
  allowSlashComments: true,
  singleQuoteCharLiteralOnly: true,
);

const SyntaxLanguage _kPythonLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.hash,
  keywords: _kHashKeywords,
  allowTripleQuotes: true,
);

const Set<String> _kDockerfileKeywords = <String>{
  'add',
  'arg',
  'as',
  'cmd',
  'copy',
  'entrypoint',
  'env',
  'expose',
  'from',
  'healthcheck',
  'label',
  'onbuild',
  'run',
  'shell',
  'stopsignal',
  'user',
  'volume',
  'workdir',
};

const SyntaxLanguage _kDockerfileLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.hash,
  keywords: _kDockerfileKeywords,
  caseInsensitiveKeywords: true,
);

const SyntaxLanguage _kHashScriptLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.hash,
  keywords: _kHashKeywords,
  allowBacktickStrings: true,
);

const SyntaxLanguage _kHashConfigLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.hash,
  keywords: _kJsonKeywords,
  highlightKeyBeforeColonOrEq: true,
);

const SyntaxLanguage _kJsonLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.json,
  keywords: _kJsonKeywords,
);

const SyntaxLanguage _kJsoncLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.json,
  keywords: _kJsonKeywords,
  allowBlockComments: true,
  allowSlashComments: true,
);

const SyntaxLanguage _kMarkupLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.markup,
  keywords: <String>{},
);

const SyntaxLanguage _kSqlLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.sql,
  keywords: _kSqlKeywords,
  allowBlockComments: true,
  caseInsensitiveKeywords: true,
);

const SyntaxLanguage _kDiffLang = SyntaxLanguage(
  family: SyntaxGrammarFamily.diff,
  keywords: <String>{},
);

const Map<String, SyntaxLanguage> _kSpecialFileLanguages =
    <String, SyntaxLanguage>{
      'dockerfile': _kDockerfileLang,
      'containerfile': _kDockerfileLang,
      'makefile': _kHashScriptLang,
      'gnumakefile': _kHashScriptLang,
      'cmakelists.txt': _kHashScriptLang,
      'justfile': _kHashScriptLang,
      'cargo.toml': _kHashConfigLang,
      'pubspec.yaml': _kHashConfigLang,
      'package.json': _kJsonLang,
      'pyproject.toml': _kHashConfigLang,
      'build.gradle': _kBraceLang,
      'build.gradle.kts': _kBraceLang,
      'settings.gradle': _kBraceLang,
      'settings.gradle.kts': _kBraceLang,
      '.gitignore': _kHashConfigLang,
      '.dockerignore': _kHashConfigLang,
      '.editorconfig': _kHashConfigLang,
      '.env': _kHashConfigLang,
      '.env.local': _kHashConfigLang,
      '.env.example': _kHashConfigLang,
      '.bashrc': _kHashScriptLang,
      '.zshrc': _kHashScriptLang,
    };

const Map<String, SyntaxLanguage>
_kExtensionLanguages = <String, SyntaxLanguage>{
  // Brace/C family (CRITICAL: `.ts` excluded for file paths — MPEG-TS video!)
  'dart': _kBraceLang,
  'rs': _kRustLang,
  'js': _kBraceLang,
  'jsx': _kBraceLang,
  'tsx': _kBraceLang,
  'mjs': _kBraceLang,
  'cjs': _kBraceLang,
  'mts': _kBraceLang,
  'cts': _kBraceLang,
  'go': _kBraceLang,
  'kt': _kBraceLang,
  'kts': _kBraceLang,
  'java': _kBraceLang,
  'c': _kBraceLang,
  'h': _kBraceLang,
  'cpp': _kBraceLang,
  'cc': _kBraceLang,
  'cxx': _kBraceLang,
  'hpp': _kBraceLang,
  'cs': _kBraceLang,
  'swift': _kBraceLang,
  'php': _kBraceLang,
  'css': _kBraceLang,
  'scss': _kBraceLang,
  'less': _kBraceLang,
  'proto': _kBraceLang,
  'gradle': _kBraceLang,
  // Hash / scripting / config
  'py': _kPythonLang,
  'sh': _kHashScriptLang,
  'bash': _kHashScriptLang,
  'zsh': _kHashScriptLang,
  'fish': _kHashScriptLang,
  'ps1': _kHashScriptLang,
  'bat': _kHashScriptLang,
  'cmd': _kHashScriptLang,
  'rb': _kHashScriptLang,
  'yaml': _kHashConfigLang,
  'yml': _kHashConfigLang,
  'toml': _kHashConfigLang,
  'ini': _kHashConfigLang,
  'cfg': _kHashConfigLang,
  'conf': _kHashConfigLang,
  'env': _kHashConfigLang,
  'properties': _kHashConfigLang,
  // JSON / Markup / SQL / Diff
  'json': _kJsonLang,
  'jsonc': _kJsoncLang,
  'html': _kMarkupLang,
  'htm': _kMarkupLang,
  'xml': _kMarkupLang,
  'svg': _kMarkupLang,
  'vue': _kMarkupLang,
  'svelte': _kMarkupLang,
  'sql': _kSqlLang,
  'diff': _kDiffLang,
  'patch': _kDiffLang,
};

const Map<String, SyntaxLanguage> _kFenceAliases = <String, SyntaxLanguage>{
  'ts': _kBraceLang,
  'typescript': _kBraceLang,
  'javascript': _kBraceLang,
  'rust': _kRustLang,
  'kotlin': _kBraceLang,
  'golang': _kBraceLang,
  'c++': _kBraceLang,
  'csharp': _kBraceLang,
  'python': _kPythonLang,
  'shell': _kHashScriptLang,
  'powershell': _kHashScriptLang,
  'ruby': _kHashScriptLang,
  'docker': _kDockerfileLang,
  'dockerfile': _kDockerfileLang,
  'make': _kHashScriptLang,
  'makefile': _kHashScriptLang,
  'cmake': _kHashScriptLang,
};

/// Resolves a [SyntaxLanguage] for a file path/name opened in `TextPreviewPage`.
///
/// Returns `null` for plain text (`.txt`, `.log`, `.csv`, `.md`, `.srt`),
/// `.ts` MPEG-TS video files, and unrecognized extensions.
SyntaxLanguage? resolveSyntaxLanguageForPath(String fileNameOrPath) {
  if (fileNameOrPath.isEmpty) return null;
  final slash = fileNameOrPath.lastIndexOf('/');
  final backslash = fileNameOrPath.lastIndexOf('\\');
  final sep = slash > backslash ? slash : backslash;
  final base = (sep >= 0 ? fileNameOrPath.substring(sep + 1) : fileNameOrPath)
      .trim()
      .toLowerCase();
  if (base.isEmpty) return null;
  final special = _kSpecialFileLanguages[base];
  if (special != null) return special;
  final dot = base.lastIndexOf('.');
  if (dot <= 0 || dot >= base.length - 1) return null;
  return _kExtensionLanguages[base.substring(dot + 1)];
}

/// Resolves a [SyntaxLanguage] for a Markdown fenced code-block language tag.
SyntaxLanguage? resolveSyntaxLanguageForFence(String? rawTag) {
  final tag = rawTag?.trim().toLowerCase() ?? '';
  if (tag.isEmpty || tag == 'txt' || tag == 'text' || tag == 'plain') {
    return null;
  }
  return _kFenceAliases[tag] ?? _kExtensionLanguages[tag];
}

/// Precomputes the 1-byte start state of each line in O(n) time so virtualized
/// `ListView.builder` rendering handles multi-line comments and triple-quoted
/// strings accurately with zero upfront `TextSpan` heap allocations.
Uint8List computeSyntaxLineStates(List<String> lines, SyntaxLanguage language) {
  final states = Uint8List(lines.length);
  var state = kSyntaxStateNormal;
  for (var i = 0; i < lines.length; i++) {
    states[i] = state;
    final line = lines[i];
    if (line.isEmpty || line.length > kMaxHighlightLineLength) continue;
    state = _scanSegment(line, language: language, startState: state);
  }
  return states;
}

/// Highlights a single visible line in `TextPreviewPage` starting from
/// [startState], falling back to plain monospace text when oversized.
TextSpan highlightSyntaxLine(
  String line, {
  required SyntaxLanguage language,
  required TextStyle baseStyle,
  required Brightness brightness,
  int startState = kSyntaxStateNormal,
}) {
  if (line.isEmpty) return TextSpan(text: ' ', style: baseStyle);
  if (line.length > kMaxHighlightLineLength) {
    return TextSpan(text: line, style: baseStyle);
  }
  final spans = <TextSpan>[];
  _scanSegment(
    line,
    language: language,
    startState: startState,
    emit: (start, end, kind) =>
        _appendSpan(spans, line, start, end, kind, brightness),
  );
  return TextSpan(style: baseStyle, children: spans);
}

/// Highlights a Markdown fenced code block in a single O(n) pass, falling back
/// to plain monospace text when oversized.
TextSpan highlightSyntaxBlock(
  String code, {
  required SyntaxLanguage language,
  required TextStyle baseStyle,
  required Brightness brightness,
}) {
  if (code.isEmpty) return TextSpan(text: ' ', style: baseStyle);
  if (code.length > kMaxHighlightBlockLength) {
    return TextSpan(text: code, style: baseStyle);
  }
  final spans = <TextSpan>[];
  var state = kSyntaxStateNormal;
  var pos = 0;
  final len = code.length;
  while (pos < len) {
    final nl = code.indexOf('\n', pos);
    final lineEnd = nl < 0 ? len : nl;
    final line = code.substring(pos, lineEnd);
    if (line.length > kMaxHighlightLineLength) {
      _appendSpan(spans, code, pos, lineEnd, _TokenKind.plain, brightness);
    } else if (line.isNotEmpty) {
      state = _scanSegment(
        line,
        language: language,
        startState: state,
        emit: (start, end, kind) =>
            _appendSpan(spans, line, start, end, kind, brightness),
      );
    }
    if (nl >= 0) {
      _appendSpan(spans, code, nl, nl + 1, _TokenKind.plain, brightness);
      pos = nl + 1;
    } else {
      break;
    }
  }
  return TextSpan(style: baseStyle, children: spans);
}

void _appendSpan(
  List<TextSpan> spans,
  String source,
  int start,
  int end,
  _TokenKind kind,
  Brightness brightness,
) {
  if (end <= start) return;
  final text = source.substring(start, end);
  final color = _colorForToken(kind, brightness);
  if (spans.isNotEmpty && spans.last.style?.color == color) {
    final prev = spans.removeLast();
    spans.add(TextSpan(text: '${prev.text}$text', style: prev.style));
    return;
  }
  spans.add(
    TextSpan(
      text: text,
      style: color == null ? null : TextStyle(color: color),
    ),
  );
}

Color? _colorForToken(_TokenKind kind, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return switch (kind) {
    _TokenKind.plain => null,
    _TokenKind.keyword =>
      dark ? SyntaxPalette.keywordDark : SyntaxPalette.keywordLight,
    _TokenKind.string =>
      dark ? SyntaxPalette.stringDark : SyntaxPalette.stringLight,
    _TokenKind.comment =>
      dark ? SyntaxPalette.commentDark : SyntaxPalette.commentLight,
    _TokenKind.number =>
      dark ? SyntaxPalette.numberDark : SyntaxPalette.numberLight,
    _TokenKind.typeOrKey =>
      dark ? SyntaxPalette.typeOrKeyDark : SyntaxPalette.typeOrKeyLight,
    _TokenKind.metaTag =>
      dark ? SyntaxPalette.metaTagDark : SyntaxPalette.metaTagLight,
  };
}

typedef _TokenEmit = void Function(int start, int end, _TokenKind kind);

int _scanSegment(
  String line, {
  required SyntaxLanguage language,
  required int startState,
  _TokenEmit? emit,
}) {
  return switch (language.family) {
    SyntaxGrammarFamily.diff => _scanDiffLine(line, emit),
    SyntaxGrammarFamily.markup => _scanMarkupLine(line, startState, emit),
    SyntaxGrammarFamily.json => _scanJsonLine(line, language, startState, emit),
    SyntaxGrammarFamily.brace ||
    SyntaxGrammarFamily.hash ||
    SyntaxGrammarFamily.sql => _scanCodeLine(line, language, startState, emit),
  };
}

int _scanDiffLine(String line, _TokenEmit? emit) {
  if (line.isEmpty) return kSyntaxStateNormal;
  final first = line.codeUnitAt(0);
  final kind = switch (first) {
    0x2B => _TokenKind.string, // '+'
    0x2D => _TokenKind.metaTag, // '-'
    0x40 => _TokenKind.typeOrKey, // '@'
    _ => _TokenKind.plain,
  };
  emit?.call(0, line.length, kind);
  return kSyntaxStateNormal;
}

int _scanMarkupLine(String line, int state, _TokenEmit? emit) {
  final len = line.length;
  var i = 0;
  var curState = state;
  while (i < len) {
    if (curState == kSyntaxStateHtmlComment) {
      final close = line.indexOf('-->', i);
      if (close < 0) {
        emit?.call(i, len, _TokenKind.comment);
        return kSyntaxStateHtmlComment;
      }
      emit?.call(i, close + 3, _TokenKind.comment);
      i = close + 3;
      curState = kSyntaxStateNormal;
      continue;
    }
    if (line.startsWith('<!--', i)) {
      final close = line.indexOf('-->', i + 4);
      if (close < 0) {
        emit?.call(i, len, _TokenKind.comment);
        return kSyntaxStateHtmlComment;
      }
      emit?.call(i, close + 3, _TokenKind.comment);
      i = close + 3;
      continue;
    }
    if (line.codeUnitAt(i) == 0x3C) {
      i = _scanMarkupTag(line, i, emit);
      continue;
    }
    final nextLt = line.indexOf('<', i);
    final end = nextLt < 0 ? len : nextLt;
    emit?.call(i, end, _TokenKind.plain);
    i = end;
  }
  return curState;
}

int _scanMarkupTag(String line, int start, _TokenEmit? emit) {
  final len = line.length;
  var i = start + 1;
  emit?.call(start, i, _TokenKind.metaTag);
  if (i < len && (line.codeUnitAt(i) == 0x2F || line.codeUnitAt(i) == 0x21)) {
    emit?.call(i, i + 1, _TokenKind.metaTag);
    i++;
  }
  final nameStart = i;
  while (i < len && _isTagChar(line.codeUnitAt(i))) {
    i++;
  }
  emit?.call(nameStart, i, _TokenKind.metaTag);
  while (i < len) {
    final c = line.codeUnitAt(i);
    if (c == 0x3E) {
      emit?.call(i, i + 1, _TokenKind.metaTag);
      return i + 1;
    }
    if (c == 0x22 || c == 0x27) {
      final end = _scanQuotedEnd(line, i, c);
      emit?.call(i, end, _TokenKind.string);
      i = end;
      continue;
    }
    if (_isIdentStart(c)) {
      final attrStart = i;
      while (i < len && _isTagChar(line.codeUnitAt(i))) {
        i++;
      }
      emit?.call(attrStart, i, _TokenKind.typeOrKey);
      continue;
    }
    emit?.call(i, i + 1, _TokenKind.plain);
    i++;
  }
  return len;
}

int _scanJsonLine(
  String line,
  SyntaxLanguage language,
  int state,
  _TokenEmit? emit,
) {
  final len = line.length;
  var i = 0;
  var curState = state;
  while (i < len) {
    if (curState == kSyntaxStateBlockComment) {
      final close = line.indexOf('*/', i);
      if (close < 0) {
        emit?.call(i, len, _TokenKind.comment);
        return kSyntaxStateBlockComment;
      }
      emit?.call(i, close + 2, _TokenKind.comment);
      i = close + 2;
      curState = kSyntaxStateNormal;
      continue;
    }
    final c = line.codeUnitAt(i);
    if (language.allowSlashComments && c == 0x2F && i + 1 < len) {
      final next = line.codeUnitAt(i + 1);
      if (next == 0x2F) {
        emit?.call(i, len, _TokenKind.comment);
        return kSyntaxStateNormal;
      }
      if (next == 0x2A) {
        final close = line.indexOf('*/', i + 2);
        if (close < 0) {
          emit?.call(i, len, _TokenKind.comment);
          return kSyntaxStateBlockComment;
        }
        emit?.call(i, close + 2, _TokenKind.comment);
        i = close + 2;
        continue;
      }
    }
    if (c == 0x22) {
      final end = _scanQuotedEnd(line, i, 0x22);
      var probe = end;
      while (probe < len && _isSpace(line.codeUnitAt(probe))) {
        probe++;
      }
      final isKey = probe < len && line.codeUnitAt(probe) == 0x3A;
      emit?.call(i, end, isKey ? _TokenKind.typeOrKey : _TokenKind.string);
      i = end;
      continue;
    }
    if (_isDigit(c) ||
        (c == 0x2D && i + 1 < len && _isDigit(line.codeUnitAt(i + 1)))) {
      final end = _scanNumberEnd(line, i);
      emit?.call(i, end, _TokenKind.number);
      i = end;
      continue;
    }
    if (_isIdentStart(c)) {
      final end = _scanIdentEnd(line, i);
      final word = line.substring(i, end);
      emit?.call(
        i,
        end,
        language.keywords.contains(word)
            ? _TokenKind.keyword
            : _TokenKind.plain,
      );
      i = end;
      continue;
    }
    emit?.call(i, i + 1, _TokenKind.plain);
    i++;
  }
  return curState;
}

int _scanCodeLine(
  String line,
  SyntaxLanguage language,
  int state,
  _TokenEmit? emit,
) {
  final len = line.length;
  var i = 0;
  var curState = state;
  var atLineStart = true;

  while (i < len) {
    if (curState == kSyntaxStateBlockComment) {
      final close = line.indexOf('*/', i);
      if (close < 0) {
        emit?.call(i, len, _TokenKind.comment);
        return kSyntaxStateBlockComment;
      }
      emit?.call(i, close + 2, _TokenKind.comment);
      i = close + 2;
      curState = kSyntaxStateNormal;
      continue;
    }
    if (curState == kSyntaxStateTripleDouble ||
        curState == kSyntaxStateTripleSingle) {
      final delim = curState == kSyntaxStateTripleDouble ? '"""' : "'''";
      final close = line.indexOf(delim, i);
      if (close < 0) {
        emit?.call(i, len, _TokenKind.string);
        return curState;
      }
      emit?.call(i, close + 3, _TokenKind.string);
      i = close + 3;
      curState = kSyntaxStateNormal;
      continue;
    }

    final c = line.codeUnitAt(i);
    if (_isSpace(c)) {
      final wsEnd = _scanSpacesEnd(line, i);
      emit?.call(i, wsEnd, _TokenKind.plain);
      i = wsEnd;
      continue;
    }
    final isFirstToken = atLineStart;
    atLineStart = false;

    final commentRes = _tryScanComment(line, i, language, emit);
    if (commentRes != null) {
      if (commentRes.nextState != kSyntaxStateNormal) {
        return commentRes.nextState;
      }
      i = commentRes.nextIndex;
      continue;
    }

    if (language.allowTripleQuotes &&
        (line.startsWith('"""', i) || line.startsWith("'''", i))) {
      final isDouble = c == 0x22;
      final delim = isDouble ? '"""' : "'''";
      final close = line.indexOf(delim, i + 3);
      if (close < 0) {
        emit?.call(i, len, _TokenKind.string);
        return isDouble ? kSyntaxStateTripleDouble : kSyntaxStateTripleSingle;
      }
      emit?.call(i, close + 3, _TokenKind.string);
      i = close + 3;
      continue;
    }

    if (c == 0x22 ||
        (language.allowBacktickStrings && c == 0x60) ||
        (c == 0x27 && !language.singleQuoteCharLiteralOnly)) {
      final end = _scanQuotedEnd(line, i, c);
      emit?.call(i, end, _TokenKind.string);
      i = end;
      continue;
    }

    if (c == 0x27 && language.singleQuoteCharLiteralOnly) {
      final charEnd = _tryScanCharLiteralEnd(line, i);
      if (charEnd != null) {
        emit?.call(i, charEnd, _TokenKind.string);
        i = charEnd;
        continue;
      }
      final lifeEnd = _scanIdentEnd(line, i + 1);
      emit?.call(i, lifeEnd, _TokenKind.metaTag);
      i = lifeEnd;
      continue;
    }

    if (language.family == SyntaxGrammarFamily.brace &&
        (c == 0x40 || (c == 0x23 && isFirstToken))) {
      final end = _scanIdentEnd(line, i + 1);
      emit?.call(i, end, _TokenKind.metaTag);
      i = end;
      continue;
    }

    if (_isDigit(c)) {
      final end = _scanNumberEnd(line, i);
      emit?.call(i, end, _TokenKind.number);
      i = end;
      continue;
    }

    if (_isIdentStart(c) ||
        (language.highlightKeyBeforeColonOrEq && isFirstToken && c == 0x5B)) {
      final end = _scanIdentOrConfigKey(
        line,
        i,
        language,
        isFirstToken: isFirstToken,
        emit: emit,
      );
      i = end;
      continue;
    }

    emit?.call(i, i + 1, _TokenKind.plain);
    i++;
  }
  return curState;
}

({int nextIndex, int nextState})? _tryScanComment(
  String line,
  int i,
  SyntaxLanguage language,
  _TokenEmit? emit,
) {
  final len = line.length;
  final c = line.codeUnitAt(i);
  if (language.family == SyntaxGrammarFamily.hash && c == 0x23) {
    emit?.call(i, len, _TokenKind.comment);
    return (nextIndex: len, nextState: kSyntaxStateNormal);
  }
  if (language.family == SyntaxGrammarFamily.sql &&
      c == 0x2D &&
      i + 1 < len &&
      line.codeUnitAt(i + 1) == 0x2D) {
    emit?.call(i, len, _TokenKind.comment);
    return (nextIndex: len, nextState: kSyntaxStateNormal);
  }
  if (c == 0x2F && i + 1 < len) {
    final next = line.codeUnitAt(i + 1);
    if (language.allowSlashComments && next == 0x2F) {
      emit?.call(i, len, _TokenKind.comment);
      return (nextIndex: len, nextState: kSyntaxStateNormal);
    }
    if (language.allowBlockComments && next == 0x2A) {
      final close = line.indexOf('*/', i + 2);
      if (close < 0) {
        emit?.call(i, len, _TokenKind.comment);
        return (nextIndex: len, nextState: kSyntaxStateBlockComment);
      }
      emit?.call(i, close + 2, _TokenKind.comment);
      return (nextIndex: close + 2, nextState: kSyntaxStateNormal);
    }
  }
  return null;
}

int _scanIdentOrConfigKey(
  String line,
  int i,
  SyntaxLanguage language, {
  required bool isFirstToken,
  required _TokenEmit? emit,
}) {
  final len = line.length;
  if (language.highlightKeyBeforeColonOrEq &&
      isFirstToken &&
      line.codeUnitAt(i) == 0x5B) {
    final close = line.indexOf(']', i + 1);
    final end = close < 0 ? len : close + 1;
    emit?.call(i, end, _TokenKind.metaTag);
    return end;
  }
  final end = language.highlightKeyBeforeColonOrEq && isFirstToken
      ? _scanConfigKeyEnd(line, i)
      : _scanIdentEnd(line, i);
  if (language.highlightKeyBeforeColonOrEq && isFirstToken) {
    var probe = end;
    while (probe < len && _isSpace(line.codeUnitAt(probe))) {
      probe++;
    }
    if (probe < len &&
        (line.codeUnitAt(probe) == 0x3A || line.codeUnitAt(probe) == 0x3D)) {
      emit?.call(i, end, _TokenKind.typeOrKey);
      return end;
    }
  }
  final word = line.substring(i, end);
  final lookup = language.caseInsensitiveKeywords ? word.toLowerCase() : word;
  final _TokenKind kind;
  if (language.keywords.contains(lookup)) {
    kind = _TokenKind.keyword;
  } else if (language.family == SyntaxGrammarFamily.brace &&
      word.length > 1 &&
      _isUpperAlpha(word.codeUnitAt(0))) {
    kind = _TokenKind.typeOrKey;
  } else {
    kind = _TokenKind.plain;
  }
  emit?.call(i, end, kind);
  return end;
}

int? _tryScanCharLiteralEnd(String line, int start) {
  final len = line.length;
  if (start + 2 < len &&
      line.codeUnitAt(start + 1) != 0x5C &&
      line.codeUnitAt(start + 2) == 0x27) {
    return start + 3;
  }
  if (start + 3 < len &&
      line.codeUnitAt(start + 1) == 0x5C &&
      line.codeUnitAt(start + 3) == 0x27) {
    return start + 4;
  }
  return null;
}

int _scanQuotedEnd(String line, int start, int quote) {
  final len = line.length;
  var i = start + 1;
  while (i < len) {
    final c = line.codeUnitAt(i);
    if (c == 0x5C && i + 1 < len) {
      i += 2;
      continue;
    }
    if (c == quote) return i + 1;
    i++;
  }
  return len;
}

int _scanNumberEnd(String line, int start) {
  final len = line.length;
  var i = start + 1;
  while (i < len) {
    final c = line.codeUnitAt(i);
    if (_isDigit(c) ||
        c == 0x2E ||
        c == 0x5F ||
        (c >= 0x41 && c <= 0x46) ||
        (c >= 0x61 && c <= 0x66) ||
        c == 0x78 ||
        c == 0x58) {
      i++;
    } else {
      break;
    }
  }
  return i;
}

int _scanIdentEnd(String line, int start) {
  final len = line.length;
  var i = start;
  while (i < len && _isIdentPart(line.codeUnitAt(i))) {
    i++;
  }
  return i;
}

int _scanConfigKeyEnd(String line, int start) {
  final len = line.length;
  var i = start;
  while (i < len) {
    final c = line.codeUnitAt(i);
    if (_isIdentPart(c) || c == 0x2D || c == 0x2E) {
      i++;
    } else {
      break;
    }
  }
  return i;
}

int _scanSpacesEnd(String line, int start) {
  final len = line.length;
  var i = start;
  while (i < len && _isSpace(line.codeUnitAt(i))) {
    i++;
  }
  return i;
}

bool _isSpace(int c) => c == 0x20 || c == 0x09 || c == 0x0D;
bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
bool _isUpperAlpha(int c) => c >= 0x41 && c <= 0x5A;
bool _isIdentStart(int c) =>
    (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F;
bool _isIdentPart(int c) => _isIdentStart(c) || _isDigit(c);
bool _isTagChar(int c) =>
    _isIdentPart(c) || c == 0x2D || c == 0x3A || c == 0x2E;
