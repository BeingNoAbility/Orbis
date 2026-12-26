#!/usr/bin/env dart

// Permanent zero-allowlist, zero-ratchet AST Architecture, Security, A11y,
// L10n/ARB, Test-Honesty & Kotlin Guardrail Gate (OG-01..OG-19, OG-T1..OG-T2,
// OG-K1..OG-K6) for Orbis v3.2.0+.
//
// Usage:
//   dart run tool/arch_guard/check_architecture.dart [--root <dir>] [--json] [--only <prefix[,prefix...]>]

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';

import 'arb_and_test_rules.dart';
import 'dart_lib_rules.dart';
import 'guard_models.dart';
import 'kotlin_rules.dart';

export 'guard_models.dart' show GuardViolation;

/// Single-file Dart `lib/` AST check exposed for in-process unit testing.
List<GuardViolation> checkLibSourceForTesting({
  required String path,
  required String content,
}) {
  final violations = <GuardViolation>[];
  checkDartLibSource(path: path, content: content, violations: violations);
  if (normalizePath(path) == 'lib/main.dart') {
    checkMainLazyMediaKit(path: path, content: content, violations: violations);
  }
  return violations;
}

/// Multi-file `part` cluster check exposed for in-process unit testing.
List<GuardViolation> checkPartClusterForTesting(Map<String, String> files) {
  final violations = <GuardViolation>[];
  final units = <String, CompilationUnit>{};
  final locByPath = <String, int>{};
  for (final entry in files.entries) {
    final norm = normalizePath(entry.key);
    locByPath[norm] = countLoc(entry.value);
    units[norm] = checkDartLibSource(
      path: norm,
      content: entry.value,
      violations: violations,
    );
  }
  _checkPartClusters(units, locByPath, violations);
  return violations;
}

/// Single-file Dart `test/` AST check exposed for in-process unit testing.
List<GuardViolation> checkTestSourceForTesting({
  required String path,
  required String content,
}) {
  final violations = <GuardViolation>[];
  checkDartTestSource(path: path, content: content, violations: violations);
  return violations;
}

/// ARB integrity gate exposed for in-process unit testing.
List<GuardViolation> checkArbPairForTesting({
  required String enJson,
  required String zhJson,
  required Set<String> referencedIdentifiers,
}) {
  final violations = <GuardViolation>[];
  checkArbIntegrity(
    enJson: enJson,
    zhJson: zhJson,
    referencedIdentifiers: referencedIdentifiers,
    violations: violations,
  );
  return violations;
}

/// Mutation runner meta-honesty check exposed for in-process unit testing.
List<GuardViolation> checkMutationRunnersForTesting({
  required String? dartRunnerContent,
  required String? rustRunnerContent,
}) {
  final violations = <GuardViolation>[];
  checkMutationRunnersMetaHonesty(
    dartRunnerContent: dartRunnerContent,
    rustRunnerContent: rustRunnerContent,
    violations: violations,
  );
  return violations;
}

/// Single-file Android Kotlin check exposed for in-process unit testing.
List<GuardViolation> checkKotlinSourceForTesting({
  required String path,
  required String content,
}) {
  final violations = <GuardViolation>[];
  checkKotlinSource(path: path, content: content, violations: violations);
  return violations;
}

/// Runs the full repository guardrail suite under [rootDir], optionally
/// filtering violations to rule IDs matching any prefix in [onlyPrefixes].
({
  List<GuardViolation> violations,
  int dartLibCount,
  int dartTestCount,
  int kotlinCount,
})
runArchitectureAudit({
  required String rootDir,
  List<String> onlyPrefixes = const <String>[],
}) {
  final violations = <GuardViolation>[];
  final root = Directory(rootDir).absolute.path;
  final sep = Platform.pathSeparator;

  final libFiles = listFilesWithExtension('$root${sep}lib', '.dart');
  final testFiles = listFilesWithExtension('$root${sep}test', '.dart');
  final kotlinFiles = listFilesWithExtension(
    '$root${sep}android${sep}app${sep}src${sep}main${sep}kotlin',
    '.kt',
  );

  final parsedUnits = <String, CompilationUnit>{};
  final locByPath = <String, int>{};
  var handwrittenLibCount = 0;

  for (final file in libFiles) {
    final rel = relativePosixPath(root, file.path);
    final raw = file.readAsStringSync();
    locByPath[rel] = countLoc(raw);
    final unit = checkDartLibSource(
      path: rel,
      content: raw,
      violations: violations,
    );
    if (!isExcludedGeneratedDartPath(rel)) {
      handwrittenLibCount++;
      parsedUnits[rel] = unit;
    }
    if (rel == 'lib/main.dart') {
      checkMainLazyMediaKit(path: rel, content: raw, violations: violations);
    }
  }

  _checkPartClusters(parsedUnits, locByPath, violations);

  // OG-18: ARB completeness & dead-key gate
  final enFile = File('$root${sep}lib${sep}l10n${sep}app_en.arb');
  final zhFile = File('$root${sep}lib${sep}l10n${sep}app_zh.arb');
  if (!enFile.existsSync() || !zhFile.existsSync()) {
    violations.add(
      const GuardViolation(
        ruleId: 'OG-18',
        filePath: 'lib/l10n/',
        line: 1,
        message: 'Missing `lib/l10n/app_en.arb` or `lib/l10n/app_zh.arb`.',
      ),
    );
  } else {
    final refs = collectLibIdentifiers(parsedUnits.values);
    checkArbIntegrity(
      enJson: enFile.readAsStringSync(),
      zhJson: zhFile.readAsStringSync(),
      referencedIdentifiers: refs,
      violations: violations,
    );
  }

  // OG-T1: Test honesty across test/
  for (final file in testFiles) {
    final rel = relativePosixPath(root, file.path);
    checkDartTestSource(
      path: rel,
      content: file.readAsStringSync(),
      violations: violations,
    );
  }

  // OG-T2: Mutation runner meta-honesty
  checkMutationRunnersMetaHonesty(
    dartRunnerContent: readOptionalFile(
      '$root${sep}tool${sep}mutation_test${sep}run_mutations.dart',
    ),
    rustRunnerContent: readOptionalFile(
      '$root${sep}tool${sep}mutation_test${sep}run_rust_mutations.py',
    ),
    violations: violations,
  );

  // OG-K1..K6 (+ OG-02): Android Kotlin structural & hygiene checks
  for (final file in kotlinFiles) {
    final rel = relativePosixPath(root, file.path);
    checkKotlinSource(
      path: rel,
      content: file.readAsStringSync(),
      violations: violations,
    );
  }

  final filtered = onlyPrefixes.isEmpty
      ? violations
      : violations
            .where((v) => onlyPrefixes.any(v.ruleId.startsWith))
            .toList(growable: false);

  return (
    violations: filtered,
    dartLibCount: handwrittenLibCount,
    dartTestCount: testFiles.length,
    kotlinCount: kotlinFiles.length,
  );
}

void _checkPartClusters(
  Map<String, CompilationUnit> parsedUnits,
  Map<String, int> locByPath,
  List<GuardViolation> violations,
) {
  final partsByLibrary = <String, Set<String>>{};
  for (final entry in parsedUnits.entries) {
    final filePath = entry.key;
    final unit = entry.value;
    for (final directive in unit.directives) {
      if (directive is PartDirective && directive.uri.stringValue != null) {
        final resolved = _resolveRelativePosix(
          filePath,
          directive.uri.stringValue!,
        );
        partsByLibrary.putIfAbsent(filePath, () => <String>{}).add(resolved);
      } else if (directive is PartOfDirective &&
          directive.uri?.stringValue != null) {
        final resolved = _resolveRelativePosix(
          filePath,
          directive.uri!.stringValue!,
        );
        partsByLibrary.putIfAbsent(resolved, () => <String>{}).add(filePath);
      }
    }
  }

  for (final entry in partsByLibrary.entries) {
    final mainPath = entry.key;
    final parts = entry.value;
    final totalLoc =
        (locByPath[mainPath] ?? 0) +
        parts.fold<int>(0, (sum, p) => sum + (locByPath[p] ?? 0));
    if (totalLoc > kDartPartClusterLocLimit) {
      violations.add(
        GuardViolation(
          ruleId: 'OG-01',
          filePath: mainPath,
          line: 1,
          message:
              'Library `part` cluster ($mainPath + ${parts.length} part file(s)) has $totalLoc LOC (hard limit is $kDartPartClusterLocLimit LOC).',
        ),
      );
    }
  }
}

String _resolveRelativePosix(String fromPosixPath, String relUri) {
  final baseSegments = fromPosixPath.split('/')..removeLast();
  for (final seg in relUri.replaceAll('\\', '/').split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (baseSegments.isNotEmpty) baseSegments.removeLast();
      continue;
    }
    baseSegments.add(seg);
  }
  return baseSegments.join('/');
}

void main(List<String> args) {
  var rootDir = Directory.current.path;
  var jsonMode = false;
  final onlyPrefixes = <String>[];

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--root') {
      if (i + 1 >= args.length) {
        stderr.writeln('ERROR: `--root` requires a directory argument.');
        exit(2);
      }
      rootDir = args[++i];
    } else if (arg == '--json') {
      jsonMode = true;
    } else if (arg == '--only') {
      if (i + 1 >= args.length) {
        stderr.writeln(
          'ERROR: `--only` requires comma-separated rule prefixes.',
        );
        exit(2);
      }
      for (final raw in args[++i].split(',')) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty) onlyPrefixes.add(trimmed);
      }
    } else {
      stderr.writeln('ERROR: Unknown option `$arg`.');
      exit(2);
    }
  }

  final libDir = Directory('$rootDir${Platform.pathSeparator}lib');
  if (!libDir.existsSync()) {
    stderr.writeln(
      'ERROR: Invalid repository root `$rootDir` (missing `lib/`).',
    );
    exit(2);
  }

  final sw = Stopwatch()..start();
  final result = runArchitectureAudit(
    rootDir: rootDir,
    onlyPrefixes: onlyPrefixes,
  );
  sw.stop();

  if (jsonMode) {
    final payload = <String, Object?>{
      'passed': result.violations.isEmpty,
      'elapsedMs': sw.elapsedMilliseconds,
      'dartLibFiles': result.dartLibCount,
      'dartTestFiles': result.dartTestCount,
      'kotlinFiles': result.kotlinCount,
      'violationCount': result.violations.length,
      'violations': result.violations
          .map((v) => v.toJson())
          .toList(growable: false),
    };
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(payload));
  } else if (result.violations.isEmpty) {
    stdout.writeln(
      'PASS: Orbis Architecture Guard (${result.dartLibCount} lib, '
      '${result.dartTestCount} test, ${result.kotlinCount} Kotlin files; '
      '0 violations in ${sw.elapsedMilliseconds}ms).',
    );
  } else {
    stderr.writeln(
      'FAIL: Orbis Architecture Guard found ${result.violations.length} violation(s) '
      'in ${sw.elapsedMilliseconds}ms:',
    );
    for (final v in result.violations) {
      stderr.writeln(v.toString());
    }
  }

  exit(result.violations.isEmpty ? 0 : 1);
}
