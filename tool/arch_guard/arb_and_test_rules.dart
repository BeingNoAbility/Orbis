import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

import 'guard_models.dart';

final RegExp _opaquePlaceholderRegex = RegExp(r'^p\d+$');
final RegExp _pseudoPluralRegex = RegExp(r'[A-Za-z]\(s\)');
final RegExp _numericSuffixKeyRegex = RegExp(
  r'^([a-zA-Z_][a-zA-Z0-9_]*?)([2-9])$',
);

/// Extracts all ICU placeholder names (`{name}`, `{count, plural, ...}`, and
/// nested placeholders inside ICU plural/select branches) from an ARB template.
Set<String> extractIcuPlaceholders(String template) {
  final out = <String>{};
  _scanIcuTemplate(template, 0, template.length, out);
  return out;
}

final RegExp _icuIdentStartRegex = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_]*');

void _scanIcuTemplate(String s, int start, int end, Set<String> out) {
  var i = start;
  var inQuote = false;
  while (i < end) {
    final ch = s[i];
    if (ch == "'") {
      if (i + 1 < end && s[i + 1] == "'") {
        i += 2;
        continue;
      }
      if (!inQuote && i + 1 < end && (s[i + 1] == '{' || s[i + 1] == '}')) {
        inQuote = true;
        i++;
        continue;
      }
      if (inQuote) {
        inQuote = false;
        i++;
        continue;
      }
      i++;
      continue;
    }
    if (inQuote) {
      i++;
      continue;
    }
    if (ch == '{') {
      final closeIdx = _findMatchingBrace(s, i, end);
      if (closeIdx < 0) break;
      final innerStart = _skipWs(s, i + 1, closeIdx);
      final nameMatch = _icuIdentStartRegex.firstMatch(
        s.substring(innerStart, closeIdx),
      );
      if (nameMatch != null) {
        final name = nameMatch.group(0)!;
        out.add(name);
        final afterName = _skipWs(s, innerStart + name.length, closeIdx);
        if (afterName < closeIdx && s[afterName] == ',') {
          final typeStart = _skipWs(s, afterName + 1, closeIdx);
          final typeMatch = _icuIdentStartRegex.firstMatch(
            s.substring(typeStart, closeIdx),
          );
          final icuType = typeMatch?.group(0) ?? '';
          if (icuType == 'plural' ||
              icuType == 'select' ||
              icuType == 'selectordinal') {
            final commaAfterType = s.indexOf(',', typeStart + icuType.length);
            if (commaAfterType >= 0 && commaAfterType < closeIdx) {
              _scanIcuSubMessages(s, commaAfterType + 1, closeIdx, out);
            }
          }
        }
      }
      i = closeIdx + 1;
      continue;
    }
    i++;
  }
}

void _scanIcuSubMessages(String s, int start, int end, Set<String> out) {
  var i = start;
  while (i < end) {
    final openBrace = s.indexOf('{', i);
    if (openBrace < 0 || openBrace >= end) break;
    final closeBrace = _findMatchingBrace(s, openBrace, end);
    if (closeBrace < 0) break;
    _scanIcuTemplate(s, openBrace + 1, closeBrace, out);
    i = closeBrace + 1;
  }
}

int _findMatchingBrace(String s, int openIdx, int end) {
  var depth = 0;
  var inQuote = false;
  for (var i = openIdx; i < end; i++) {
    final ch = s[i];
    if (ch == "'") {
      if (i + 1 < end && s[i + 1] == "'") {
        i++;
        continue;
      }
      if (!inQuote && i + 1 < end && (s[i + 1] == '{' || s[i + 1] == '}')) {
        inQuote = true;
        continue;
      }
      if (inQuote) {
        inQuote = false;
        continue;
      }
      continue;
    }
    if (inQuote) continue;
    if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

int _skipWs(String s, int i, int end) {
  while (i < end &&
      (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) {
    i++;
  }
  return i;
}

/// Rule `OG-18`: Validates EN/ZH ARB parity, zero dead keys, zero duplicate
/// `(EN, ZH)` pairs, zero numeric-suffix dupes, zero `{p0}` placeholders,
/// zero `(s)` pseudo-plurals, and typed `@key.placeholders` on parameterized keys.
void checkArbIntegrity({
  required String enJson,
  required String zhJson,
  required Set<String> referencedIdentifiers,
  required List<GuardViolation> violations,
  String enPath = 'lib/l10n/app_en.arb',
  String zhPath = 'lib/l10n/app_zh.arb',
}) {
  final Object? decodedEn = jsonDecode(enJson);
  final Object? decodedZh = jsonDecode(zhJson);
  if (decodedEn is! Map<String, Object?> ||
      decodedZh is! Map<String, Object?>) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-18',
        filePath: enPath,
        line: 1,
        message: 'ARB files must decode to JSON objects.',
      ),
    );
    return;
  }

  final enKeys = decodedEn.keys.where((k) => !k.startsWith('@')).toSet();
  final zhKeys = decodedZh.keys.where((k) => !k.startsWith('@')).toSet();

  for (final k in enKeys.difference(zhKeys)) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-18',
        filePath: zhPath,
        line: 1,
        message: 'Missing Chinese translation for ARB key `$k`.',
      ),
    );
  }
  for (final k in zhKeys.difference(enKeys)) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-18',
        filePath: enPath,
        line: 1,
        message: 'Orphan Chinese ARB key `$k` missing from `$enPath`.',
      ),
    );
  }

  final seenPairs = <String, String>{};
  for (final k in enKeys.toList()..sort()) {
    final enVal = decodedEn[k];
    final zhVal = decodedZh[k];
    if (enVal is! String || zhVal is! String) continue;

    // Zero dead keys
    if (!referencedIdentifiers.contains(k)) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-18',
          filePath: enPath,
          line: 1,
          message:
              'Dead/unreferenced ARB key `$k` (never referenced in `lib/`).',
        ),
      );
    }

    // Zero duplicate (EN, ZH) pairs
    final pairKey = '$enVal\u0000$zhVal';
    final priorKey = seenPairs[pairKey];
    if (priorKey != null) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-18',
          filePath: enPath,
          line: 1,
          message:
              'Duplicate (EN, ZH) copy between `$priorKey` and `$k` (`"$enVal"`).',
        ),
      );
    } else {
      seenPairs[pairKey] = k;
    }

    // Zero numeric-suffix duplicate keys (*2/*3/*4) when base key exists
    final suffixMatch = _numericSuffixKeyRegex.firstMatch(k);
    if (suffixMatch != null && enKeys.contains(suffixMatch.group(1)!)) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-18',
          filePath: enPath,
          line: 1,
          message:
              'Numeric-suffix duplicate ARB key `$k` (collides with `${suffixMatch.group(1)}`); use a semantic key name.',
        ),
      );
    }

    // Zero (s) pseudo-plurals
    if (_pseudoPluralRegex.hasMatch(enVal)) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-18',
          filePath: enPath,
          line: 1,
          message:
              'Pseudo-plural `(s)` in key `$k` (`"$enVal"`); use ICU `{count, plural, ...}`.',
        ),
      );
    }

    // Placeholders parity, no {p0}, typed @metadata on parameterized keys
    final enPlaceholders = extractIcuPlaceholders(enVal);
    final zhPlaceholders = extractIcuPlaceholders(zhVal);
    if (enPlaceholders.length != zhPlaceholders.length ||
        !enPlaceholders.containsAll(zhPlaceholders)) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-18',
          filePath: zhPath,
          line: 1,
          message:
              'Placeholder mismatch on `$k`: EN=${enPlaceholders.toList()..sort()} vs ZH=${zhPlaceholders.toList()..sort()}.',
        ),
      );
    }
    for (final p in enPlaceholders) {
      if (_opaquePlaceholderRegex.hasMatch(p)) {
        violations.add(
          GuardViolation(
            ruleId: 'OG-18',
            filePath: enPath,
            line: 1,
            message:
                'Opaque placeholder `{$p}` in ARB key `$k`; use a semantic placeholder name.',
          ),
        );
      }
    }
    if (enPlaceholders.isNotEmpty) {
      final meta = decodedEn['@$k'];
      final placeholdersMeta = meta is Map<String, Object?>
          ? meta['placeholders']
          : null;
      if (placeholdersMeta is! Map<String, Object?>) {
        violations.add(
          GuardViolation(
            ruleId: 'OG-18',
            filePath: enPath,
            line: 1,
            message:
                'Parameterized ARB key `$k` is missing `@$k.placeholders` typed metadata.',
          ),
        );
      } else {
        for (final p in enPlaceholders) {
          final pMeta = placeholdersMeta[p];
          final type = pMeta is Map<String, Object?> ? pMeta['type'] : null;
          if (type is! String || type.trim().isEmpty) {
            violations.add(
              GuardViolation(
                ruleId: 'OG-18',
                filePath: enPath,
                line: 1,
                message:
                    'Placeholder `$p` in `@$k.placeholders` must declare an explicit `type`.',
              ),
            );
          }
        }
      }
    }
  }
}

/// Collects all property/identifier names referenced across parsed `lib/` units
/// for dead ARB key detection.
Set<String> collectLibIdentifiers(Iterable<CompilationUnit> units) {
  final ids = <String>{};
  for (final unit in units) {
    unit.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is SimpleIdentifier) {
            ids.add(n.name);
          }
        },
      ),
    );
  }
  return ids;
}

/// Rule `OG-T1`: Checks a single `test/` file for testing-honesty violations.
void checkDartTestSource({
  required String path,
  required String content,
  required List<GuardViolation> violations,
}) {
  final norm = normalizePath(path);
  final parsed = parseString(
    content: content,
    path: norm,
    throwIfDiagnostics: false,
  );
  parsed.unit.accept(
    _OrbisTestAstChecker(
      path: norm,
      lineInfo: parsed.lineInfo,
      violations: violations,
    ),
  );
}

/// Rule `OG-T1` (lazy init check): Verifies `lib/main.dart` does not eagerly
/// invoke `MediaKit.ensureInitialized()`.
void checkMainLazyMediaKit({
  required String path,
  required String content,
  required List<GuardViolation> violations,
}) {
  final norm = normalizePath(path);
  final parsed = parseString(
    content: content,
    path: norm,
    throwIfDiagnostics: false,
  );
  parsed.unit.accept(
    ClosureAstVisitor(
      onNode: (n) {
        if (n is MethodInvocation &&
            n.target?.toSource() == 'MediaKit' &&
            n.methodName.name == 'ensureInitialized') {
          violations.add(
            GuardViolation(
              ruleId: 'OG-T1',
              filePath: norm,
              line: parsed.lineInfo.getLocation(n.offset).lineNumber,
              message: '`lib/main.dart` must not eagerly call `MediaKit.ensureInitialized()`; initialize lazily on playback.',
            ),
          );
        }
      },
    ),
  );
}

/// Rule `OG-T2`: Meta-honesty check verifying BOTH Dart and Rust mutation runners
/// exist and retain unique-match preflight, baseline PASS verification, and
/// compile-failure / toolchain-crash FATAL rejection.
void checkMutationRunnersMetaHonesty({
  required String? dartRunnerContent,
  required String? rustRunnerContent,
  required List<GuardViolation> violations,
  String dartRunnerPath = 'tool/mutation_test/run_mutations.dart',
  String rustRunnerPath = 'tool/mutation_test/run_rust_mutations.py',
}) {
  if (dartRunnerContent == null) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: dartRunnerPath,
        line: 1,
        message: 'Missing required Dart mutation runner `$dartRunnerPath`.',
      ),
    );
  } else {
    _validateDartMutationRunner(dartRunnerPath, dartRunnerContent, violations);
  }

  if (rustRunnerContent == null) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: rustRunnerPath,
        line: 1,
        message: 'Missing required Rust mutation runner `$rustRunnerPath`.',
      ),
    );
  } else {
    _validateRustMutationRunner(rustRunnerPath, rustRunnerContent, violations);
  }
}

void _validateDartMutationRunner(
  String path,
  String content,
  List<GuardViolation> violations,
) {
  final hasUniquePreflight =
      content.contains('allMatches') || content.contains('!= 1');
  final hasBaseline =
      content.contains('BASELINE') || content.contains('baseline');
  final hasCompileGuard =
      content.contains('Compilation failed') ||
      content.contains('Failed to load') ||
      content.contains('compile');
  final hasFatalGuard = content.contains('FATAL') || content.contains('fatal');
  final countsCompileAsKill = RegExp(
    r'isGenuineTestFailure\s*=[\s\S]{0,200}Compilation failed',
  ).hasMatch(content);

  if (!hasUniquePreflight) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: path,
        line: 1,
        message: 'Dart mutation runner must enforce unique target preflight matching.',
      ),
    );
  }
  if (!hasBaseline) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: path,
        line: 1,
        message:
            'Dart mutation runner must run an unmutated baseline PASS gate.',
      ),
    );
  }
  if (!hasCompileGuard || !hasFatalGuard || countsCompileAsKill) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: path,
        line: 1,
        message: 'Dart mutation runner must fail loudly (FATAL) on compilation failure and never count it as a kill.',
      ),
    );
  }
}

void _validateRustMutationRunner(
  String path,
  String content,
  List<GuardViolation> violations,
) {
  final hasUniquePreflight =
      content.contains('.count(') || content.contains('!= 1');
  final hasBaseline =
      content.contains('BASELINE') || content.contains('baseline');
  final hasCompileGuard =
      content.contains('could not compile') || content.contains('error[E');
  final hasRealFailCheck = content.contains('test result: FAILED');

  if (!hasUniquePreflight) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: path,
        line: 1,
        message: 'Rust mutation runner must enforce unique target preflight matching.',
      ),
    );
  }
  if (!hasBaseline) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: path,
        line: 1,
        message:
            'Rust mutation runner must run an unmutated baseline PASS gate.',
      ),
    );
  }
  if (!hasCompileGuard || !hasRealFailCheck) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-T2',
        filePath: path,
        line: 1,
        message: 'Rust mutation runner must reject compile errors as FATAL and require `test result: FAILED` for kills.',
      ),
    );
  }
}

/// Helper to read optional file contents cleanly.
String? readOptionalFile(String filePath) {
  final file = File(filePath);
  return file.existsSync() ? file.readAsStringSync() : null;
}

class _OrbisTestAstChecker extends RecursiveAstVisitor<void> {
  _OrbisTestAstChecker({
    required this.path,
    required this.lineInfo,
    required this.violations,
  }) : isContractsDir = path.startsWith('test/contracts/'),
       isArchGuardSelfTest = path.startsWith('test/arch_guard/');

  final String path;
  final LineInfo lineInfo;
  final List<GuardViolation> violations;
  final bool isContractsDir;
  final bool isArchGuardSelfTest;

  final Set<String> _assertingHelpers = <String>{};

  int _line(int offset) => lineInfo.getLocation(offset).lineNumber;

  void _add(String ruleId, int offset, String message) {
    violations.add(
      GuardViolation(
        ruleId: ruleId,
        filePath: path,
        line: _line(offset),
        message: message,
      ),
    );
  }

  @override
  void visitCompilationUnit(CompilationUnit node) {
    // Pre-scan local helper functions/methods that themselves contain assertions
    // so tests delegating assertions to helpers do not false-positive on 0-assertion check.
    node.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is FunctionDeclaration) {
            if (_containsDirectAssertion(n.functionExpression.body)) {
              _assertingHelpers.add(n.name.lexeme);
            }
          } else if (n is MethodDeclaration) {
            if (_containsDirectAssertion(n.body)) {
              _assertingHelpers.add(n.name.lexeme);
            }
          }
        },
      ),
    );
    // Second pass for 2-hop helpers
    node.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is FunctionDeclaration) {
            if (_containsAssertionOrHelperCall(n.functionExpression.body)) {
              _assertingHelpers.add(n.name.lexeme);
            }
          } else if (n is MethodDeclaration) {
            if (_containsAssertionOrHelperCall(n.body)) {
              _assertingHelpers.add(n.name.lexeme);
            }
          }
        },
      ),
    );
    super.visitCompilationUnit(node);
  }

  @override
  void visitIfStatement(IfStatement node) {
    final condSrc = node.expression.toSource();
    // OG-T1(a): Ban conditional evaluate().isNotEmpty / isEmpty guards
    if (condSrc.contains('.evaluate().isNotEmpty') ||
        condSrc.contains('.evaluate().isEmpty')) {
      _add(
        'OG-T1',
        node.offset,
        'Conditional `evaluate().isNotEmpty`/`isEmpty` branch masks false greens; assert finder state unconditionally.',
      );
    }

    // OG-T1(b): Ban Platform.environment early-return silent skip
    if (condSrc.contains('Platform.environment') &&
        _containsEarlyReturn(node.thenStatement)) {
      _add(
        'OG-T1',
        node.offset,
        'Silent early `return` gated by `Platform.environment` creates false-green tests; fail loudly or move scripts to `tool/`.',
      );
    }
    super.visitIfStatement(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;

    // OG-T1(c): Ban 0-assertion test() / testWidgets() blocks
    if (node.target == null && (name == 'test' || name == 'testWidgets')) {
      if (node.argumentList.arguments.length >= 2) {
        final callback = node.argumentList.arguments[1];
        if (callback is FunctionExpression) {
          if (!_containsAssertionOrHelperCall(callback.body)) {
            _add(
              'OG-T1',
              node.offset,
              '`$name` contains zero assertions (`expect`/`expectLater`/`fail`); every test must verify behavior.',
            );
          }
          // Check for Platform.environment early return directly inside test body
          _checkEnvEarlyReturnInTest(callback.body);
        }
      }
    }

    // OG-T1(d): Ban File('lib/...').readAsStringSync() outside test/contracts/
    if (!isContractsDir &&
        !isArchGuardSelfTest &&
        (name == 'readAsStringSync' || name == 'readAsString')) {
      final targetSrc = node.target?.toSource() ?? '';
      if (targetSrc.contains("File('lib/") ||
          targetSrc.contains('File("lib/')) {
        _add(
          'OG-T1',
          node.offset,
          'Raw source inspection of `lib/` via `File(...).$name()` is forbidden outside `test/contracts/`; use behavioral tests or `tool/arch_guard`.',
        );
      }
    }

    super.visitMethodInvocation(node);
  }

  void _checkEnvEarlyReturnInTest(FunctionBody body) {
    final envVars = <String>{};
    body.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is VariableDeclaration &&
              (n.initializer?.toSource().contains('Platform.environment') ??
                  false)) {
            envVars.add(n.name.lexeme);
          }
        },
      ),
    );
    if (envVars.isEmpty) return;
    body.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is IfStatement && _containsEarlyReturn(n.thenStatement)) {
            final cond = n.expression.toSource();
            if (envVars.any(cond.contains)) {
              _add(
                'OG-T1',
                n.offset,
                'Silent early `return` gated by environment variable masks false-green tests.',
              );
            }
          }
        },
      ),
    );
  }

  bool _containsEarlyReturn(Statement stmt) {
    var hasReturn = false;
    stmt.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is ReturnStatement && n.expression == null) {
            hasReturn = true;
          }
        },
      ),
    );
    return hasReturn;
  }

  bool _containsDirectAssertion(AstNode node) {
    var found = false;
    node.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is MethodInvocation && n.target == null) {
            final name = n.methodName.name;
            if (name == 'expect' ||
                name == 'expectLater' ||
                name == 'expectAsync0' ||
                name == 'expectAsync1' ||
                name == 'fail') {
              found = true;
            }
          } else if (n is AssertStatement) {
            found = true;
          }
        },
      ),
    );
    return found;
  }

  bool _containsAssertionOrHelperCall(AstNode node) {
    if (_containsDirectAssertion(node)) return true;
    var found = false;
    node.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is MethodInvocation &&
              _assertingHelpers.contains(n.methodName.name)) {
            found = true;
          }
        },
      ),
    );
    return found;
  }
}
