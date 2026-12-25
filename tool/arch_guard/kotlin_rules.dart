import 'guard_models.dart';

/// Hard LOC ceiling for Android Kotlin files (`OG-K1`).
const int kKotlinFileLocLimit = 900;

/// Hard LOC ceiling for Android Kotlin functions (`OG-K1`).
const int kKotlinFunctionLocLimit = 120;

final RegExp _kotlinFunHeaderRegex = RegExp(
  r'^\s*(?:(?:private|public|internal|protected|override|open|final|suspend|inline|operator|infix|tailrec|external|synchronized)\s+)*fun\s+(?:<[^>]+>\s+)?(?:[A-Za-z0-9_.]+\.)?([A-Za-z_][A-Za-z0-9_]*)\s*\(',
);
final RegExp _kotlinCatchThrowableRegex = RegExp(
  r'\bcatch\s*\(\s*[A-Za-z_][A-Za-z0-9_]*\s*:\s*(?:kotlin\.)?Throwable\b',
);
final RegExp _kotlinEmptyCatchRegex = RegExp(r'\bcatch\s*\([^)]*\)\s*\{\s*\}');
final RegExp _kotlinDefaultLocaleCaseRegex = RegExp(
  r'\.(?:lowercase|uppercase)\s*\(\s*\)',
);
final RegExp _kotlinUncheckedCastRegex = RegExp(
  r'@Suppress\s*\([^)]*"UNCHECKED_CAST"[^)]*\)',
);
final RegExp _kotlinHardcodedSemverRegex = RegExp(
  r'(?:Orbis/|versionName|VERSION_NAME|fallbackVersion|userAgent|User-Agent)[^"\n]*"[^"\n]*\b\d+\.\d+\.\d+\b',
  caseSensitive: false,
);
final RegExp _kotlinIsZhRegex = RegExp(r'\bisZh\b');

/// Checks a single Android Kotlin source file for rules `OG-02` and `OG-K1..OG-K6`.
void checkKotlinSource({
  required String path,
  required String content,
  required List<GuardViolation> violations,
}) {
  final norm = normalizePath(path);
  final loc = countLoc(content);

  // OG-K1(a): File LOC ceiling <= 900
  if (loc > kKotlinFileLocLimit) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-K1',
        filePath: norm,
        line: loc,
        message:
            'Kotlin file has $loc LOC (hard limit is $kKotlinFileLocLimit LOC).',
      ),
    );
  }

  final stripped = _stripKotlinCommentsAndStrings(content, norm, violations);

  // OG-K1(b): Function LOC ceiling <= 120
  _checkKotlinFunctionSizes(norm, stripped.codeLines, violations);

  // OG-K2: Ban catch (...: Throwable) and empty catch blocks
  for (final match in _kotlinCatchThrowableRegex.allMatches(
    stripped.codeText,
  )) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-K2',
        filePath: norm,
        line: _lineOfOffset(stripped.codeText, match.start),
        message: 'Broad `catch (...: Throwable)` is forbidden in Kotlin; catch specific `Exception` subtypes.',
      ),
    );
  }
  for (final match in _kotlinEmptyCatchRegex.allMatches(stripped.codeText)) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-K2',
        filePath: norm,
        line: _lineOfOffset(stripped.codeText, match.start),
        message: 'Empty Kotlin `catch` block swallows errors silently.',
      ),
    );
  }

  // OG-K3: Ban default-locale .lowercase() / .uppercase()
  for (final match in _kotlinDefaultLocaleCaseRegex.allMatches(
    stripped.codeText,
  )) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-K3',
        filePath: norm,
        line: _lineOfOffset(stripped.codeText, match.start),
        message: 'Default-locale `.lowercase()`/`.uppercase()` breaks in `tr_TR`; pass `Locale.ROOT`.',
      ),
    );
  }

  // OG-K4: Ban @Suppress("UNCHECKED_CAST") (checked on comment-stripped raw with strings intact)
  for (final match in _kotlinUncheckedCastRegex.allMatches(
    stripped.codeWithStringsText,
  )) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-K4',
        filePath: norm,
        line: _lineOfOffset(stripped.codeWithStringsText, match.start),
        message: '`@Suppress("UNCHECKED_CAST")` is forbidden; use safe typed channel argument parsers.',
      ),
    );
  }

  // OG-K5: Ban hardcoded semver fallback strings in Kotlin
  for (final match in _kotlinHardcodedSemverRegex.allMatches(
    stripped.codeWithStringsText,
  )) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-K5',
        filePath: norm,
        line: _lineOfOffset(stripped.codeWithStringsText, match.start),
        message: 'Hardcoded semver literal in Kotlin is forbidden; use `BuildConfig.VERSION_NAME`.',
      ),
    );
  }

  // OG-K6: Ban isZh identifier & bare CJK string literals in Kotlin
  for (final match in _kotlinIsZhRegex.allMatches(stripped.codeText)) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-K6',
        filePath: norm,
        line: _lineOfOffset(stripped.codeText, match.start),
        message: '`isZh` branching in Kotlin is forbidden; pass localized strings from Dart `AppLocalizations`.',
      ),
    );
  }
  for (final lit in stripped.stringLiterals) {
    if (cjkRegex.hasMatch(lit.value)) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-K6',
          filePath: norm,
          line: lit.line,
          message: 'Bare CJK string literal in Kotlin is forbidden; pass localized strings from Dart `AppLocalizations`.',
        ),
      );
    }
  }
}

void _checkKotlinFunctionSizes(
  String path,
  List<String> codeLines,
  List<GuardViolation> violations,
) {
  for (var i = 0; i < codeLines.length; i++) {
    final line = codeLines[i];
    final match = _kotlinFunHeaderRegex.firstMatch(line);
    if (match == null) continue;
    final fnName = match.group(1)!;

    // Scan forward for opening `{` (skip expression-body `=` functions without block braces)
    var braceLine = -1;
    var depth = 0;
    var foundBlock = false;
    var isExpressionBody = false;
    for (var j = i; j < codeLines.length && j <= i + 12; j++) {
      final scan = codeLines[j];
      for (var k = 0; k < scan.length; k++) {
        final ch = scan[k];
        if (ch == '{') {
          braceLine = j;
          foundBlock = true;
          break;
        }
        if (ch == '=' &&
            (k + 1 >= scan.length || scan[k + 1] != '=') &&
            (k == 0 ||
                scan[k - 1] != '!' &&
                    scan[k - 1] != '=' &&
                    scan[k - 1] != '<' &&
                    scan[k - 1] != '>')) {
          // Only treat `=` after closing `)` of parameter list as expression body.
          final prefix = codeLines.sublist(i, j + 1).join('\n');
          if (_parensBalancedAfterFun(prefix)) {
            isExpressionBody = true;
            break;
          }
        }
      }
      if (foundBlock || isExpressionBody) break;
    }
    if (!foundBlock || braceLine < 0) continue;

    var endLine = braceLine;
    for (var j = braceLine; j < codeLines.length; j++) {
      final scan = codeLines[j];
      for (var k = 0; k < scan.length; k++) {
        if (scan[k] == '{') depth++;
        if (scan[k] == '}') {
          depth--;
          if (depth == 0) {
            endLine = j;
            break;
          }
        }
      }
      if (depth == 0) break;
    }

    final fnLoc = endLine - i + 1;
    if (fnLoc > kKotlinFunctionLocLimit) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-K1',
          filePath: path,
          line: i + 1,
          message:
              'Kotlin function `$fnName` is $fnLoc LOC (hard limit is $kKotlinFunctionLocLimit LOC).',
        ),
      );
    }
  }
}

bool _parensBalancedAfterFun(String snippet) {
  final idx = snippet.indexOf('(');
  if (idx < 0) return false;
  var depth = 0;
  for (var i = idx; i < snippet.length; i++) {
    if (snippet[i] == '(') depth++;
    if (snippet[i] == ')') {
      depth--;
      if (depth == 0) return true;
    }
  }
  return false;
}

class _StrippedKotlin {
  const _StrippedKotlin({
    required this.codeText,
    required this.codeWithStringsText,
    required this.codeLines,
    required this.stringLiterals,
  });

  final String codeText;
  final String codeWithStringsText;
  final List<String> codeLines;
  final List<({int line, String value})> stringLiterals;
}

/// Strips comments (checking `OG-02` archaeology comments) and optionally
/// blanks string contents while preserving exact line offsets.
_StrippedKotlin _stripKotlinCommentsAndStrings(
  String src,
  String path,
  List<GuardViolation> violations,
) {
  final codeBuf = StringBuffer();
  final withStringsBuf = StringBuffer();
  final stringLiterals = <({int line, String value})>[];

  var line = 1;
  var i = 0;
  final len = src.length;

  while (i < len) {
    final ch = src[i];
    final next = i + 1 < len ? src[i + 1] : '';

    // Line comment
    if (ch == '/' && next == '/') {
      final startLine = line;
      final commentBuf = StringBuffer();
      while (i < len && src[i] != '\n') {
        commentBuf.write(src[i]);
        codeBuf.write(' ');
        withStringsBuf.write(' ');
        i++;
      }
      _checkKotlinComment(commentBuf.toString(), startLine, path, violations);
      continue;
    }

    // Block comment (Kotlin supports nested /* /* */ */)
    if (ch == '/' && next == '*') {
      final startLine = line;
      final commentBuf = StringBuffer();
      var depth = 1;
      commentBuf.write('/*');
      codeBuf.write('  ');
      withStringsBuf.write('  ');
      i += 2;
      while (i < len && depth > 0) {
        if (src[i] == '/' && i + 1 < len && src[i + 1] == '*') {
          depth++;
          commentBuf.write('/*');
          codeBuf.write('  ');
          withStringsBuf.write('  ');
          i += 2;
          continue;
        }
        if (src[i] == '*' && i + 1 < len && src[i + 1] == '/') {
          depth--;
          commentBuf.write('*/');
          codeBuf.write('  ');
          withStringsBuf.write('  ');
          i += 2;
          continue;
        }
        final c = src[i];
        commentBuf.write(c);
        if (c == '\n') {
          line++;
          codeBuf.write('\n');
          withStringsBuf.write('\n');
        } else {
          codeBuf.write(' ');
          withStringsBuf.write(' ');
        }
        i++;
      }
      _checkKotlinComment(commentBuf.toString(), startLine, path, violations);
      continue;
    }

    // Triple-quoted raw string
    if (ch == '"' && i + 2 < len && src[i + 1] == '"' && src[i + 2] == '"') {
      final startLine = line;
      final litBuf = StringBuffer();
      codeBuf.write('"" ');
      withStringsBuf.write('"""');
      i += 3;
      while (i < len) {
        if (src[i] == '"' &&
            i + 2 < len &&
            src[i + 1] == '"' &&
            src[i + 2] == '"') {
          codeBuf.write(' ""');
          withStringsBuf.write('"""');
          i += 3;
          break;
        }
        final c = src[i];
        litBuf.write(c);
        withStringsBuf.write(c);
        if (c == '\n') {
          line++;
          codeBuf.write('\n');
        } else {
          codeBuf.write(' ');
        }
        i++;
      }
      stringLiterals.add((line: startLine, value: litBuf.toString()));
      continue;
    }

    // Normal double-quoted string
    if (ch == '"') {
      final startLine = line;
      final litBuf = StringBuffer();
      codeBuf.write('"');
      withStringsBuf.write('"');
      i++;
      while (i < len && src[i] != '"') {
        final c = src[i];
        if (c == '\\' && i + 1 < len) {
          litBuf.write(c);
          litBuf.write(src[i + 1]);
          withStringsBuf.write(c);
          withStringsBuf.write(src[i + 1]);
          codeBuf.write('  ');
          i += 2;
          continue;
        }
        litBuf.write(c);
        withStringsBuf.write(c);
        if (c == '\n') {
          line++;
          codeBuf.write('\n');
        } else {
          codeBuf.write(' ');
        }
        i++;
      }
      if (i < len && src[i] == '"') {
        codeBuf.write('"');
        withStringsBuf.write('"');
        i++;
      }
      stringLiterals.add((line: startLine, value: litBuf.toString()));
      continue;
    }

    // Char literal
    if (ch == '\'') {
      codeBuf.write('\'');
      withStringsBuf.write('\'');
      i++;
      while (i < len && src[i] != '\'') {
        if (src[i] == '\\' && i + 1 < len) {
          codeBuf.write('  ');
          withStringsBuf.write(src[i]);
          withStringsBuf.write(src[i + 1]);
          i += 2;
          continue;
        }
        codeBuf.write(' ');
        withStringsBuf.write(src[i]);
        i++;
      }
      if (i < len && src[i] == '\'') {
        codeBuf.write('\'');
        withStringsBuf.write('\'');
        i++;
      }
      continue;
    }

    if (ch == '\n') line++;
    codeBuf.write(ch);
    withStringsBuf.write(ch);
    i++;
  }

  final codeText = codeBuf.toString();
  return _StrippedKotlin(
    codeText: codeText,
    codeWithStringsText: withStringsBuf.toString(),
    codeLines: codeText.split('\n'),
    stringLiterals: stringLiterals,
  );
}

void _checkKotlinComment(
  String comment,
  int startLine,
  String path,
  List<GuardViolation> violations,
) {
  final match = archaeologyCommentRegex.firstMatch(comment);
  if (match != null) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-02',
        filePath: path,
        line: startLine,
        message:
            'Archaeology comment `${match.group(0)}` is forbidden; describe present-tense behavior.',
      ),
    );
  }
}

int _lineOfOffset(String text, int offset) {
  var line = 1;
  for (var i = 0; i < offset && i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) line++;
  }
  return line;
}
