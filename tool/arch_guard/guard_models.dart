import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// A single guardrail violation reported by `tool/arch_guard/check_architecture.dart`.
class GuardViolation {
  /// Creates an immutable violation record.
  const GuardViolation({
    required this.ruleId,
    required this.filePath,
    required this.line,
    required this.message,
  });

  /// Rule identifier (e.g. `OG-01`, `OG-T1`, `OG-K3`).
  final String ruleId;

  /// Repository-relative POSIX path.
  final String filePath;

  /// 1-based line number of the offending construct.
  final int line;

  /// Actionable violation message.
  final String message;

  /// Serializes this violation for `--json` output.
  Map<String, Object?> toJson() => <String, Object?>{
    'ruleId': ruleId,
    'filePath': filePath,
    'line': line,
    'message': message,
  };

  @override
  String toString() => '$ruleId $filePath:$line $message';
}

/// Normalizes OS separators to POSIX forward slashes.
String normalizePath(String raw) => raw.replaceAll('\\', '/');

/// Strips [rootDir] prefix from [filePath] to yield a clean repo-relative path.
String relativePosixPath(String rootDir, String filePath) {
  final normRoot = normalizePath(Directory(rootDir).absolute.path);
  final normFile = normalizePath(File(filePath).absolute.path);
  final prefix = normRoot.endsWith('/') ? normRoot : '$normRoot/';
  if (normFile.startsWith(prefix)) {
    return normFile.substring(prefix.length);
  }
  return normalizePath(filePath);
}

/// Counts lines of code in [raw] without counting a trailing empty newline.
int countLoc(String raw) {
  if (raw.isEmpty) return 0;
  final lines = raw.split('\n');
  return raw.endsWith('\n') ? lines.length - 1 : lines.length;
}

/// Lists all files under [dirPath] ending with [extension], sorted deterministically.
List<File> listFilesWithExtension(String dirPath, String extension) {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return const <File>[];
  final files = <File>[];
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File && entity.path.endsWith(extension)) {
      files.add(entity);
    }
  }
  files.sort((a, b) => normalizePath(a.path).compareTo(normalizePath(b.path)));
  return files;
}

/// Generic closure-backed AST visitor for localized subtree inspections.
class ClosureAstVisitor extends GeneralizingAstVisitor<void> {
  /// Creates a visitor invoking [onNode] on every visited AST node.
  ClosureAstVisitor({required this.onNode});

  /// Callback invoked for each visited node.
  final void Function(AstNode node) onNode;

  @override
  void visitNode(AstNode node) {
    onNode(node);
    super.visitNode(node);
  }
}

/// Extracts receiver, callable name, and arguments from either a
/// [MethodInvocation] or an [InstanceCreationExpression].
({String? receiver, String name, ArgumentList args})? extractCall(
  AstNode node,
) {
  if (node is MethodInvocation) {
    return (
      receiver: node.target?.toSource(),
      name: node.methodName.name,
      args: node.argumentList,
    );
  }
  if (node is InstanceCreationExpression) {
    final typeName = node.constructorName.type.name.lexeme;
    final ctorName = node.constructorName.name?.name;
    if (ctorName != null) {
      return (receiver: typeName, name: ctorName, args: node.argumentList);
    }
    return (receiver: null, name: typeName, args: node.argumentList);
  }
  return null;
}

/// Returns true when [args] contains a named argument with label [name].
bool hasNamedArg(ArgumentList args, String name) =>
    args.arguments.whereType<NamedArgument>().any((a) => a.name.lexeme == name);

/// Returns the named argument matching [name], or `null` if absent.
NamedArgument? findNamedArg(ArgumentList args, String name) {
  for (final arg in args.arguments.whereType<NamedArgument>()) {
    if (arg.name.lexeme == name) return arg;
  }
  return null;
}

/// Extracts a numeric literal value from an expression when statically constant.
double? extractStaticNumber(Expression expr) {
  if (expr is IntegerLiteral) return expr.value?.toDouble();
  if (expr is DoubleLiteral) return expr.value;
  if (expr is PrefixExpression && expr.operator.lexeme == '-') {
    final inner = extractStaticNumber(expr.operand);
    return inner == null ? null : -inner;
  }
  return null;
}

/// Tightened archaeology comment regex (`#49` §2 — avoids `OpenList v4`, `HTTP/1.1`, `enc:v2:`).
final RegExp archaeologyCommentRegex = RegExp(
  r'\b(?:Phase\s+\d|Sprint\s+[A-Z]\b|Root\s+Cause\s*#|v\d+\.\d+\.\d+\s+fix\b|P[012]-\d+\b)',
  caseSensitive: false,
);

/// CJK Unified Ideographs regex used for bare-CJK checks.
final RegExp cjkRegex = RegExp(r'[\u4e00-\u9fff]');

/// Returns true when [body] is a pure declarative lookup switch or pure
/// const/data-map table (NEVER a Flutter `Widget build()`).
bool isPureDeclarativeBody(FunctionBody body, {required bool isWidgetBuild}) {
  if (isWidgetBuild) return false;
  if (body is ExpressionFunctionBody) {
    final expr = body.expression;
    return expr is SwitchExpression ||
        ((expr is ListLiteral || expr is SetOrMapLiteral) &&
            !_containsWidgetOrLogicNodes(expr));
  }
  if (body is BlockFunctionBody) {
    final stmts = body.block.statements;
    if (stmts.isEmpty) return true;
    if (stmts.length == 1) {
      final only = stmts.first;
      if (only is ReturnStatement) {
        final expr = only.expression;
        if (expr == null) return true;
        return expr is SwitchExpression ||
            ((expr is ListLiteral || expr is SetOrMapLiteral) &&
                !_containsWidgetOrLogicNodes(expr));
      }
      if (only is SwitchStatement) {
        return only.members.every(
          (m) =>
              m.statements.length <= 2 &&
              m.statements.every(
                (s) =>
                    s is ReturnStatement ||
                    s is BreakStatement ||
                    s is ExpressionStatement,
              ),
        );
      }
    }
  }
  return false;
}

bool _containsWidgetOrLogicNodes(AstNode node) {
  var found = false;
  node.accept(
    ClosureAstVisitor(
      onNode: (n) {
        if (n is IfElement ||
            n is ForElement ||
            n is ConditionalExpression ||
            n is FunctionExpression ||
            n is InstanceCreationExpression) {
          found = true;
        }
      },
    ),
  );
  return found;
}
