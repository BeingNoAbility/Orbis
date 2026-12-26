import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

import 'guard_models.dart';

/// Hard LOC ceiling for any handwritten Dart file under `lib/`.
const int kDartFileLocLimit = 1200;

/// Hard LOC ceiling for any `library` + `part` cluster under `lib/`.
const int kDartPartClusterLocLimit = 1200;

/// Hard LOC ceiling for any `Widget build(...)` method.
const int kDartBuildLocLimit = 200;

/// Hard LOC ceiling for any non-declarative method or function under `lib/`.
const int kDartMethodLocLimit = 140;

const Set<String> _bannedRawColorHues = <String>{
  'blue',
  'red',
  'green',
  'orange',
  'amber',
  'teal',
  'purple',
  'indigo',
  'grey',
  'pink',
  'cyan',
  'yellow',
  'lime',
  'brown',
  'deepOrange',
  'deepPurple',
  'lightBlue',
  'lightGreen',
  'blueGrey',
};

const Set<String> _syncFsMethods = <String>{
  'readAsStringSync',
  'readAsBytesSync',
  'readAsLinesSync',
  'writeAsStringSync',
  'writeAsBytesSync',
  'existsSync',
  'listSync',
  'statSync',
  'createSync',
  'deleteSync',
  'renameSync',
  'copySync',
  'lengthSync',
  'lastModifiedSync',
  'lastAccessedSync',
  'resolveSymbolicLinksSync',
  'openSync',
  'createTempSync',
};

const Set<String> _credentialFieldNames = <String>{
  'password',
  'serverPassword',
  'authToken',
  'jwtToken',
  'totpSecret',
  'serverSecrets',
  'folderVaultKey',
};

final RegExp _credentialFieldRegex = RegExp(
  r'(password|passwd|secret|token|totp|passphrase|apikey|privatekey|credential)',
  caseSensitive: false,
);

const Set<String> _dialogControllerTypes = <String>{
  'TextEditingController',
  'FocusNode',
  'ScrollController',
};

const Set<String> _outerContextApis = <String>{
  'Navigator',
  'Theme',
  'AppLocalizations',
  'ScaffoldMessenger',
};

const Set<String> _cjkExemptPaths = <String>{
  'lib/core/l10n/locale_autonyms.dart',
  'lib/core/player/player_backend.dart',
  'lib/features/preview/sidecar_subtitle_matcher.dart',
};

const Set<String> _paneAgnosticSharedHelperPaths = <String>{
  'lib/features/browser/controllers/browser_download_helper.dart',
  'lib/features/browser/controllers/browser_transfer_actions.dart',
  'lib/features/browser/shells/desktop/desktop_pane_action_coordinator.dart',
  'lib/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart',
  'lib/features/browser/shells/desktop/desktop_pane_shortcuts.dart',
  'lib/features/browser/shells/desktop/desktop_context_menus.dart',
};

const String _desktopMenuDispatcherPath =
    'lib/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart';
const String _desktopContextMenusPath =
    'lib/features/browser/shells/desktop/desktop_context_menus.dart';
const Set<String> _directDesktopMenuCalls = <String>{
  'showDesktopEntryContextMenu',
  'showDesktopBlankContextMenu',
};

final RegExp _underscoreBaseClassRegex = RegExp(r'^_[A-Za-z0-9_]+Base$');
final RegExp _hostVarRegex = RegExp(
  r'(?:host|endpoint|address|authority|uri|url|ip|server|target|rawHost|rawAddr)',
  caseSensitive: false,
);
final RegExp _codecBoundaryMethodRegex = RegExp(
  r'(?:fromJson|toJson|decode|encode|parse|channel|codec|payload|event|invoke|map)',
  caseSensitive: false,
);

/// Returns true when [path] is a generated Dart file excluded from handwritten checks.
bool isExcludedGeneratedDartPath(String path) {
  final norm = normalizePath(path);
  return norm.startsWith('lib/src/rust/') ||
      (norm.startsWith('lib/l10n/app_localizations') && norm.endsWith('.dart'));
}

/// Checks a single Dart `lib/` source string for rules `OG-01..OG-17`.
CompilationUnit checkDartLibSource({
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
  if (isExcludedGeneratedDartPath(norm)) {
    return parsed.unit;
  }

  final loc = countLoc(content);
  if (loc > kDartFileLocLimit) {
    violations.add(
      GuardViolation(
        ruleId: 'OG-01',
        filePath: norm,
        line: loc,
        message:
            'File has $loc LOC (hard limit is $kDartFileLocLimit LOC; decompose along domain seams).',
      ),
    );
  }

  // OG-02: Scan actual Dart comment tokens (never string literals) for archaeology markers.
  _scanCommentTokens(parsed.unit.beginToken, norm, parsed.lineInfo, violations);

  parsed.unit.accept(
    _OrbisLibAstChecker(
      path: norm,
      lineInfo: parsed.lineInfo,
      violations: violations,
    ),
  );
  return parsed.unit;
}

void _scanCommentTokens(
  Token firstToken,
  String path,
  LineInfo lineInfo,
  List<GuardViolation> violations,
) {
  Token? token = firstToken;
  while (token != null && !token.isEof) {
    Token? comment = token.precedingComments;
    while (comment != null) {
      final text = comment.lexeme;
      final match = archaeologyCommentRegex.firstMatch(text);
      if (match != null) {
        violations.add(
          GuardViolation(
            ruleId: 'OG-02',
            filePath: path,
            line: lineInfo.getLocation(comment.offset).lineNumber,
            message:
                'Archaeology comment `${match.group(0)}` is forbidden; describe present-tense behavior.',
          ),
        );
      }
      comment = comment.next;
    }
    token = token.next;
  }
}

class _OrbisLibAstChecker extends RecursiveAstVisitor<void> {
  _OrbisLibAstChecker({
    required this.path,
    required this.lineInfo,
    required this.violations,
  }) : isCore = path.startsWith('lib/core/'),
       isRouter = path == 'lib/core/router/app_router.dart',
       isFeature = path.startsWith('lib/features/'),
       isTheme = path.startsWith('lib/core/theme/'),
       isL10n = path.startsWith('lib/l10n/'),
       isAppRoot = path == 'lib/app.dart',
       isErrorFormatter = path == 'lib/core/l10n/error_formatter.dart',
       isAppSettingsFile =
           path.startsWith('lib/core/providers/app_settings_') &&
           path.endsWith('.dart'),
       isStrictCatchScope =
           path.startsWith('lib/core/') || path.contains('/controllers/'),
       isMobileUi =
           path.contains('/mobile/') ||
           path.split('/').last.startsWith('mobile_'),
       isCjkExempt =
           path.startsWith('lib/l10n/') || _cjkExemptPaths.contains(path),
       isPaneAgnosticSharedHelper = _paneAgnosticSharedHelperPaths.contains(
         path,
       );

  final String path;
  final LineInfo lineInfo;
  final List<GuardViolation> violations;

  final bool isCore;
  final bool isRouter;
  final bool isFeature;
  final bool isTheme;
  final bool isL10n;
  final bool isAppRoot;
  final bool isErrorFormatter;
  final bool isAppSettingsFile;
  final bool isStrictCatchScope;
  final bool isMobileUi;
  final bool isCjkExempt;
  final bool isPaneAgnosticSharedHelper;

  String? _currentClassSuper;
  final List<String> _callableStack = <String>[];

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

  bool get _inCodecBoundary =>
      _callableStack.any(_codecBoundaryMethodRegex.hasMatch);

  @override
  void visitImportDirective(ImportDirective node) {
    final uri = node.uri.stringValue ?? '';
    // OG-03: Layering boundaries
    if (isCore && !isRouter && uri.startsWith('package:orbis/features/')) {
      _add(
        'OG-03',
        node.offset,
        'Core layer (`$path`) must not import feature code (`$uri`).',
      );
    }
    if (isFeature && uri.startsWith('package:orbis/src/rust/api/')) {
      _add(
        'OG-03',
        node.offset,
        'Feature layer must not import `lib/src/rust/api/**` directly (`$uri`); route through `CoreRepository`.',
      );
    }
    // OG-04: Zero test runtime imports in lib/
    if (uri.startsWith('package:flutter_test/') ||
        uri.startsWith('package:test/')) {
      _add(
        'OG-04',
        node.offset,
        'Production `lib/` must never import test infrastructure (`$uri`).',
      );
    }
    // OG-17: Ban AppStrings import
    if (uri.endsWith('/app_strings.dart') || uri == 'app_strings.dart') {
      _add(
        'OG-17',
        node.offset,
        'Deleted `app_strings.dart` must not be imported; use `AppLocalizations` and `l10n_provider.dart`.',
      );
    }
    super.visitImportDirective(node);
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final clsName = node.namePart.typeName.lexeme;
    final superName = node.extendsClause?.superclass.name.lexeme;

    // OG-02: Ban artificial _FooBase inheritance shells
    if (_underscoreBaseClassRegex.hasMatch(clsName)) {
      _add(
        'OG-02',
        node.offset,
        'Artificial inheritance shell `$clsName` is forbidden; extract cohesive collaborators instead.',
      );
    }
    // OG-17: Ban AppStrings class declaration
    if (clsName == 'AppStrings') {
      _add(
        'OG-17',
        node.offset,
        '`AppStrings` is banned; use generated `AppLocalizations` + `Locale`.',
      );
    }

    final prevSuper = _currentClassSuper;
    _currentClassSuper = superName;
    super.visitClassDeclaration(node);
    _currentClassSuper = prevSuper;
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    for (final v in node.fields.variables) {
      final fieldName = v.name.lexeme;
      // OG-05: Credential isolation in AppSettingsState / app_settings_*.dart
      if (isAppSettingsFile &&
          (_credentialFieldNames.contains(fieldName) ||
              _credentialFieldRegex.hasMatch(fieldName))) {
        _add(
          'OG-05',
          v.offset,
          'Settings file must not store credential field `$fieldName`; keep secrets exclusively in `SecretStore`.',
        );
      }
      // OG-17: Ban bool isZh fields
      if (fieldName == 'isZh') {
        _add(
          'OG-17',
          v.offset,
          '`isZh` field is forbidden; resolve copy via `AppLocalizations` and `Locale`.',
        );
      }
    }
    super.visitFieldDeclaration(node);
  }

  @override
  void visitFormalParameterList(FormalParameterList node) {
    for (final param in node.parameters) {
      if (param.name?.lexeme == 'isZh') {
        _add(
          'OG-17',
          param.offset,
          '`isZh` parameter is forbidden; pass `AppLocalizations` or `Locale` instead.',
        );
      }
    }
    super.visitFormalParameterList(node);
  }

  @override
  void visitNamedType(NamedType node) {
    final name = node.name.lexeme;
    // OG-04: Ban WidgetTester / TestWidgetsFlutterBinding in lib/
    if (name == 'WidgetTester' || name == 'TestWidgetsFlutterBinding') {
      _add(
        'OG-04',
        node.offset,
        'Production `lib/` must never reference `$name`.',
      );
    }
    // OG-08: Ban dynamic outside JSON/platform-channel codec boundaries
    if (name == 'dynamic' && !_inCodecBoundary) {
      _add(
        'OG-08',
        node.offset,
        'Explicit `dynamic` is forbidden outside JSON/platform-channel codec boundaries; use `Object?` or concrete types.',
      );
    }
    // OG-17: Ban AppStrings type references
    if (name == 'AppStrings') {
      _add(
        'OG-17',
        node.offset,
        '`AppStrings` is forbidden; use `AppLocalizations`.',
      );
    }
    super.visitNamedType(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final name = node.name.lexeme;
    final isBuild =
        name == 'build' &&
        (node.returnType?.toSource() == 'Widget' ||
            (node.parameters?.parameters.any(
                  (p) => p.toSource().contains('BuildContext'),
                ) ??
                false));

    _callableStack.add(name);
    _checkCallableSize(
      name,
      node.body,
      node.name.offset,
      isWidgetBuild: isBuild,
    );
    _checkDialogLocalControllerDispose(node.body);
    _checkDialogOuterContextCapture(node.parameters, node.body);

    // OG-11: Ban sync setState inside initState / didUpdateWidget
    if (name == 'initState' || name == 'didUpdateWidget') {
      _checkSyncSetStateInLifecycle(name, node.body);
    }

    // OG-11: Require mounted / ref.mounted guard after await before state=/setState
    if (node.body.isAsynchronous) {
      _checkAsyncPostAwaitGuard(node.body);
    }

    super.visitMethodDeclaration(node);
    _callableStack.removeLast();
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final name = node.name.lexeme;
    _callableStack.add(name);
    _checkCallableSize(
      name,
      node.functionExpression.body,
      node.name.offset,
      isWidgetBuild: false,
    );
    _checkDialogLocalControllerDispose(node.functionExpression.body);
    _checkDialogOuterContextCapture(
      node.functionExpression.parameters,
      node.functionExpression.body,
    );
    if (node.functionExpression.body.isAsynchronous) {
      _checkAsyncPostAwaitGuard(node.functionExpression.body);
    }
    super.visitFunctionDeclaration(node);
    _callableStack.removeLast();
  }

  static const Set<String> _broadCatchTypes = <String>{
    'Object',
    'Exception',
    'Error',
    'dynamic',
  };

  @override
  void visitCatchClause(CatchClause node) {
    // OG-07: Ban empty catch (...) {} and empty broad `on Object/Exception/Error {}`
    // in core/ and controllers/. Narrow `on MissingPluginException { /* fallback */ }`
    // without a catch clause is allowed when immediately followed by fallback logic.
    if (isStrictCatchScope && node.body.statements.isEmpty) {
      final exType = node.exceptionType?.toSource();
      final isBroadOrUntyped =
          exType == null ||
          node.catchKeyword != null ||
          _broadCatchTypes.contains(exType);
      if (isBroadOrUntyped) {
        _add(
          'OG-07',
          node.offset,
          'Empty `catch` block in core/controller swallows errors silently; log, propagate, or return typed error state.',
        );
      }
    }
    super.visitCatchClause(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    // OG-19: Pane-agnostic shared transfer/coordinator/menu/shortcut helpers
    // must never hardcode Primary `browserProvider`; use `directoryPaneProvider(paneId)`.
    if (isPaneAgnosticSharedHelper &&
        node.name == 'browserProvider' &&
        node.parent is! CommentReference) {
      _add(
        'OG-19',
        node.offset,
        'Pane-agnostic helper `$path` must not hardcode `browserProvider`; parameterize `BrowserPaneId paneId` and read `directoryPaneProvider(paneId)`.',
      );
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    // OG-14: Ban Colors.<hue> outside lib/core/theme/
    if (!isTheme &&
        node.prefix.name == 'Colors' &&
        _bannedRawColorHues.contains(node.identifier.name)) {
      _add(
        'OG-14',
        node.offset,
        'Raw `Colors.${node.identifier.name}` is forbidden outside `lib/core/theme/**`; use `ColorScheme` or `OrbisPalettes`.',
      );
    }
    // OG-04: Ban WidgetTester / TestWidgetsFlutterBinding static access
    if (node.prefix.name == 'TestWidgetsFlutterBinding' ||
        node.prefix.name == 'WidgetTester') {
      _add(
        'OG-04',
        node.offset,
        'Production `lib/` must never reference `${node.toSource()}`.',
      );
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    final val = node.value;
    // OG-04: Ban FLUTTER_TEST environment sniffing in lib/
    if (val == 'FLUTTER_TEST') {
      _add(
        'OG-04',
        node.offset,
        'Sniffing `FLUTTER_TEST` in production `lib/` is forbidden; inject dependencies via Riverpod.',
      );
    }
    // OG-17: Ban bare CJK literals outside l10n & explicit autonym/subtitle token files
    if (!isCjkExempt && cjkRegex.hasMatch(val)) {
      _add(
        'OG-17',
        node.offset,
        'Bare CJK literal `"$val"` is forbidden outside `lib/l10n/**`; move UI copy into ARB.',
      );
    }
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    if (!isCjkExempt) {
      for (final elem in node.elements.whereType<InterpolationString>()) {
        if (cjkRegex.hasMatch(elem.value)) {
          _add(
            'OG-17',
            elem.offset,
            'Bare CJK interpolation `"${elem.value}"` is forbidden outside `lib/l10n/**`; move UI copy into ARB.',
          );
          break;
        }
      }
    }
    super.visitStringInterpolation(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    final targetSrc = node.target?.toSource() ?? '';

    // OG-06: Ban Process.runSync and sync filesystem *Sync() calls
    if (targetSrc == 'Process' && name == 'runSync') {
      _add(
        'OG-06',
        node.offset,
        '`Process.runSync` blocks the UI isolate; use async `Process.run`.',
      );
    }
    if (_syncFsMethods.contains(name)) {
      _add(
        'OG-06',
        node.offset,
        'Synchronous filesystem call `.$name()` is forbidden in `lib/`; use the async API.',
      );
    }

    // OG-08: Ban .split(':').first on host/URI/endpoint expressions (IPv6 hazard)
    if (name == 'split' &&
        node.argumentList.arguments.length == 1 &&
        node.argumentList.arguments.first.toSource() == "':'" &&
        _hostVarRegex.hasMatch(targetSrc)) {
      final parent = node.parent;
      if (parent is PropertyAccess && parent.propertyName.name == 'first') {
        _add(
          'OG-08',
          node.offset,
          'Splitting host/URI `$targetSrc` on `:` breaks IPv6 literals; use `Uri.tryParse`.',
        );
      }
    }

    // OG-12: Ban MediaQuery.of(context) outside lib/app.dart
    if (!isAppRoot && targetSrc == 'MediaQuery' && name == 'of') {
      _add(
        'OG-12',
        node.offset,
        'Broad `MediaQuery.of(context)` is forbidden outside `lib/app.dart`; use `MediaQuery.sizeOf`/`paddingOf`/`textScalerOf`/`devicePixelRatioOf`.',
      );
    }

    // OG-17: Ban l10nFor(...) calls
    if (name == 'l10nFor') {
      _add(
        'OG-17',
        node.offset,
        '`l10nFor(...)` is forbidden; read `AppLocalizations` via `context.l10n` or `appLocalizationsProvider`.',
      );
    }

    // OG-16: Disabled-state low-contrast alpha (< 0.38)
    if (name == 'withValues' || name == 'withOpacity') {
      _checkDisabledAlpha(node);
    }

    _checkCallWidgetsAndProviders(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _checkCallWidgetsAndProviders(node);
    super.visitInstanceCreationExpression(node);
  }

  void _checkCallableSize(
    String name,
    FunctionBody body,
    int nameOffset, {
    required bool isWidgetBuild,
  }) {
    if (body is EmptyFunctionBody) return;
    if (isPureDeclarativeBody(body, isWidgetBuild: isWidgetBuild)) return;
    final startLine = _line(body.offset);
    final endLine = _line(body.end);
    final loc = endLine - startLine + 1;
    final limit = isWidgetBuild ? kDartBuildLocLimit : kDartMethodLocLimit;
    if (loc > limit) {
      _add(
        'OG-01',
        nameOffset,
        '${isWidgetBuild ? 'Widget build()' : 'Method/function `$name`'} is $loc LOC (hard limit is $limit LOC; extract focused helpers/widgets).',
      );
    }
  }

  void _checkCallWidgetsAndProviders(AstNode node) {
    final call = extractCall(node);
    if (call == null) return;
    final recv = call.receiver;
    final name = call.name;
    final args = call.args;

    // OG-19: Ban direct showDesktop*ContextMenu calls outside unified dispatcher
    // (including prefixed imports like `menus.showDesktopEntryContextMenu()`).
    if (_directDesktopMenuCalls.contains(name) &&
        path != _desktopMenuDispatcherPath &&
        path != _desktopContextMenusPath) {
      _add(
        'OG-19',
        node.offset,
        'Direct call to `$name()` outside `desktop_pane_menu_dispatcher.dart` is forbidden; route all Desktop context menus through `showAndDispatchDesktop*ContextMenu`.',
      );
    }

    // OG-07: Ban raw error.toString() passed directly to SnackBar or Text in UI
    if (!isErrorFormatter &&
        recv == null &&
        (name == 'SnackBar' || name == 'Text')) {
      final src = args.toSource();
      if (RegExp(r'\b(?:err|error|ex|exception)\s*\.\s*toString\s*\(\s*\)')
          .hasMatch(src)) {
        _add(
          'OG-07',
          node.offset,
          'Raw `error.toString()` passed to `$name`; format via `formatCoreError(error, l10n)`.',
        );
      }
    }

    // OG-11: Provider creating GoRouter or StreamController must call ref.onDispose
    if (recv == null &&
        (name == 'Provider' || name == 'StreamProvider') &&
        args.arguments.isNotEmpty) {
      final first = args.arguments.first;
      if (first is FunctionExpression) {
        final bodySrc = first.body.toSource();
        final createsDisposable =
            bodySrc.contains('GoRouter(') ||
            bodySrc.contains('StreamController');
        if (createsDisposable && !bodySrc.contains('.onDispose(')) {
          _add(
            'OG-11',
            node.offset,
            '`$name` creates a `GoRouter`/`StreamController` without registering `ref.onDispose(...)`.',
          );
        }
      }
    }

    // OG-13: Ban fontSize < 11.0 in TextStyle
    if (recv == null && name == 'TextStyle') {
      final fontArg = findNamedArg(args, 'fontSize');
      if (fontArg != null) {
        final size = extractStaticNumber(fontArg.argumentExpression);
        if (size != null && size < 11.0) {
          _add(
            'OG-13',
            fontArg.offset,
            '`fontSize: $size` is below the 11.0pt readability floor.',
          );
        }
      }
    }

    // OG-13: Ban Transform.scale wrapping Switch
    if (recv == 'Transform' && name == 'scale') {
      final childArg = findNamedArg(args, 'child');
      if (childArg != null &&
          RegExp(r'\bSwitch(?:\.adaptive)?\s*\(')
              .hasMatch(childArg.argumentExpression.toSource())) {
        _add(
          'OG-13',
          node.offset,
          '`Transform.scale` wrapping `Switch` breaks visual alignment and hit targets.',
        );
      }
    }

    // OG-14: Ban raw Color(0x...) outside lib/core/theme/
    if (!isTheme &&
        recv == null &&
        name == 'Color' &&
        args.arguments.length == 1) {
      final firstSrc = args.arguments.first.toSource();
      if (firstSrc.startsWith('0x') || firstSrc.startsWith('0X')) {
        _add(
          'OG-14',
          node.offset,
          'Raw `Color($firstSrc)` is forbidden outside `lib/core/theme/**`; define a semantic token in `orbis_palettes.dart`.',
        );
      }
    }

    // OG-15: Every IconButton requires tooltip:
    if ((recv == null && name == 'IconButton') ||
        (recv == 'IconButton' &&
            (name == 'filled' ||
                name == 'filledTonal' ||
                name == 'outlined'))) {
      if (!hasNamedArg(args, 'tooltip')) {
        _add(
          'OG-15',
          node.offset,
          '`IconButton` must specify an accessible `tooltip:`.',
        );
      }
      // OG-15: Mobile IconButton touch targets must be >= 48dp
      if (isMobileUi) {
        final constraintsArg = findNamedArg(args, 'constraints');
        if (constraintsArg != null) {
          _checkSmallConstraints(
            constraintsArg.argumentExpression,
            constraintsArg.offset,
          );
        }
      }
    }

    // OG-15: Mobile SizedBox directly wrapping IconButton with < 48dp
    if (isMobileUi && recv == null && name == 'SizedBox') {
      final childArg = findNamedArg(args, 'child');
      if (childArg != null &&
          childArg.argumentExpression.toSource().contains('IconButton(')) {
        final wArg = findNamedArg(args, 'width');
        final hArg = findNamedArg(args, 'height');
        final w = wArg == null
            ? null
            : extractStaticNumber(wArg.argumentExpression);
        final h = hArg == null
            ? null
            : extractStaticNumber(hArg.argumentExpression);
        if ((w != null && w < 48.0) || (h != null && h < 48.0)) {
          _add(
            'OG-15',
            node.offset,
            'Mobile `IconButton` container size (${w ?? '-'}x${h ?? '-'}) is below the 48dp touch-target minimum.',
          );
        }
      }
    }

    // OG-16: Disabled button overriding foreground to active primary/accent
    if (recv == null &&
        (name == 'FilledButton' ||
            name == 'OutlinedButton' ||
            name == 'TextButton' ||
            name == 'ElevatedButton')) {
      final onPressed = findNamedArg(args, 'onPressed');
      if (onPressed != null && onPressed.argumentExpression is NullLiteral) {
        final styleArg = findNamedArg(args, 'style');
        if (styleArg != null) {
          final styleSrc = styleArg.argumentExpression.toSource();
          if (styleSrc.contains('foregroundColor:') &&
              (styleSrc.contains('.primary') ||
                  styleSrc.contains('OrbisPalettes.brand'))) {
            _add(
              'OG-16',
              styleArg.offset,
              'Disabled button (`onPressed: null`) must not style `foregroundColor` with active primary/brand color.',
            );
          }
        }
      }
    }
  }

  void _checkSmallConstraints(Expression expr, int offset) {
    expr.accept(
      ClosureAstVisitor(
        onNode: (n) {
          final call = extractCall(n);
          if (call == null || call.name != 'BoxConstraints') return;
          for (final key in const <String>[
            'minWidth',
            'minHeight',
            'maxWidth',
            'maxHeight',
          ]) {
            final arg = findNamedArg(call.args, key);
            if (arg == null) continue;
            final val = extractStaticNumber(arg.argumentExpression);
            if (val != null && val > 0 && val < 48.0) {
              _add(
                'OG-15',
                arg.offset,
                'Mobile `IconButton` constraint `$key: $val` is below the 48dp touch-target minimum.',
              );
            }
          }
        },
      ),
    );
  }

  void _checkDisabledAlpha(MethodInvocation node) {
    double? alpha;
    if (node.methodName.name == 'withValues') {
      final alphaArg = findNamedArg(node.argumentList, 'alpha');
      if (alphaArg != null) {
        alpha = extractStaticNumber(alphaArg.argumentExpression);
      }
    } else if (node.methodName.name == 'withOpacity' &&
        node.argumentList.arguments.length == 1) {
      alpha = extractStaticNumber(
        node.argumentList.arguments.first.argumentExpression,
      );
    }
    if (alpha == null || alpha >= 0.38) return;

    // Flag only when explicitly part of a disabled-state expression (ternary or disabled local).
    AstNode? cursor = node.parent;
    var depth = 0;
    while (cursor != null && depth < 4) {
      if (cursor is ConditionalExpression) {
        final condSrc = cursor.condition.toSource();
        if (condSrc.contains('enabled') || condSrc.contains('disabled')) {
          _add(
            'OG-16',
            node.offset,
            'Disabled-state foreground alpha `$alpha` is below the 0.38 readability floor.',
          );
          return;
        }
      } else if (cursor is VariableDeclaration &&
          cursor.name.lexeme.toLowerCase().contains('disabled')) {
        _add(
          'OG-16',
          node.offset,
          'Disabled-state color `${cursor.name.lexeme}` uses alpha `$alpha` (< 0.38).',
        );
        return;
      }
      cursor = cursor.parent;
      depth++;
    }
  }

  // OG-09: Local controller created + disposed in same function as showDialog/showModalBottomSheet
  void _checkDialogLocalControllerDispose(FunctionBody body) {
    if (body is! BlockFunctionBody) return;
    final localControllers = <String, int>{};
    var hasModalCall = false;
    final disposedTargets = <String>{};

    body.block.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is VariableDeclaration && n.initializer != null) {
            final call = extractCall(n.initializer!);
            if (call != null &&
                call.receiver == null &&
                _dialogControllerTypes.contains(call.name)) {
              localControllers[n.name.lexeme] = n.offset;
            }
          } else if (n is MethodInvocation) {
            final mName = n.methodName.name;
            if (mName == 'showDialog' || mName == 'showModalBottomSheet') {
              hasModalCall = true;
            } else if (mName == 'dispose' && n.target is SimpleIdentifier) {
              disposedTargets.add((n.target! as SimpleIdentifier).name);
            }
          }
        },
      ),
    );

    if (!hasModalCall) return;
    for (final entry in localControllers.entries) {
      if (disposedTargets.contains(entry.key)) {
        _add(
          'OG-09',
          entry.value,
          'Local controller `${entry.key}` is created and disposed around `showDialog`/`showModalBottomSheet` (crashes during exit animation; move into a `StatefulWidget` dialog).',
        );
      }
    }
  }

  // OG-10: Dialog/sheet builder must not capture enclosing BuildContext
  void _checkDialogOuterContextCapture(
    FormalParameterList? params,
    FunctionBody body,
  ) {
    String? outerCtxName;
    if (params != null) {
      for (final p in params.parameters) {
        final src = p.toSource();
        if (src.contains('BuildContext')) {
          outerCtxName = p.name?.lexeme;
          break;
        }
      }
    }
    outerCtxName ??= 'context';

    body.accept(
      ClosureAstVisitor(
        onNode: (n) {
          if (n is! MethodInvocation) return;
          final mName = n.methodName.name;
          if (mName != 'showDialog' && mName != 'showModalBottomSheet') return;
          final builderArg = findNamedArg(n.argumentList, 'builder');
          if (builderArg == null) return;
          final builderExpr = builderArg.argumentExpression;
          if (builderExpr is! FunctionExpression) return;
          final builderParams = builderExpr.parameters?.parameters;
          if (builderParams == null || builderParams.isEmpty) return;
          final innerCtxName = builderParams.first.name?.lexeme;
          if (innerCtxName == null || innerCtxName == outerCtxName) return;

          builderExpr.body.accept(
            ClosureAstVisitor(
              onNode: (inner) {
                if (inner is! MethodInvocation) return;
                final recv = inner.target?.toSource();
                if (recv == null || !_outerContextApis.contains(recv)) return;
                if (inner.methodName.name != 'of' &&
                    inner.methodName.name != 'maybeOf') {
                  return;
                }
                if (inner.argumentList.arguments.isEmpty) return;
                final arg0 = inner.argumentList.arguments.first;
                if (arg0 is SimpleIdentifier && arg0.name == outerCtxName) {
                  _add(
                    'OG-10',
                    inner.offset,
                    'Dialog/sheet `builder` calls `$recv.${inner.methodName.name}($outerCtxName)` using outer context; use `$innerCtxName`.',
                  );
                }
              },
            ),
          );
        },
      ),
    );
  }

  // OG-11(a): No synchronous setState inside initState or didUpdateWidget
  void _checkSyncSetStateInLifecycle(String methodName, FunctionBody body) {
    if (body is! BlockFunctionBody) return;
    void walk(AstNode node) {
      if (node is FunctionExpression) return;
      if (node is MethodInvocation &&
          node.target == null &&
          node.methodName.name == 'setState') {
        _add(
          'OG-11',
          node.offset,
          'Synchronous `setState()` inside `$methodName()` is forbidden.',
        );
        return;
      }
      for (final child in node.childEntities) {
        if (child is AstNode) walk(child);
      }
    }

    walk(body.block);
  }

  // OG-11(b): Flow-sensitive async post-await mounted / ref.mounted guard check.
  void _checkAsyncPostAwaitGuard(FunctionBody body) {
    if (body is! BlockFunctionBody) return;
    final superName = _currentClassSuper ?? '';
    final isNotifier =
        superName.endsWith('Notifier') ||
        superName.startsWith('Notifier') ||
        superName.startsWith('AsyncNotifier');
    final isState =
        superName == 'State' ||
        superName == 'ConsumerState' ||
        superName.endsWith('State');
    if (!isNotifier && !isState) return;

    _analyzeStatementList(
      body.block.statements,
      awaiting: false,
      isNotifier: isNotifier,
      isState: isState,
    );
  }

  ({bool awaiting, bool alwaysExits}) _analyzeStatementList(
    List<Statement> stmts, {
    required bool awaiting,
    required bool isNotifier,
    required bool isState,
  }) {
    var curAwaiting = awaiting;
    for (final stmt in stmts) {
      final res = _analyzeStatement(
        stmt,
        awaiting: curAwaiting,
        isNotifier: isNotifier,
        isState: isState,
      );
      if (res.alwaysExits) {
        return (awaiting: res.awaiting, alwaysExits: true);
      }
      curAwaiting = res.awaiting;
    }
    return (awaiting: curAwaiting, alwaysExits: false);
  }

  ({bool awaiting, bool alwaysExits}) _analyzeStatement(
    Statement stmt, {
    required bool awaiting,
    required bool isNotifier,
    required bool isState,
  }) {
    if (stmt is Block) {
      return _analyzeStatementList(
        stmt.statements,
        awaiting: awaiting,
        isNotifier: isNotifier,
        isState: isState,
      );
    }

    if (stmt is ReturnStatement) {
      if (awaiting) {
        _checkNodeForUnguardedWrite(
          stmt,
          isNotifier: isNotifier,
          isState: isState,
        );
      }
      return (
        awaiting: awaiting || _containsDirectAwait(stmt),
        alwaysExits: true,
      );
    }

    if (stmt is ExpressionStatement && stmt.expression is ThrowExpression) {
      if (awaiting) {
        _checkNodeForUnguardedWrite(
          stmt,
          isNotifier: isNotifier,
          isState: isState,
        );
      }
      return (
        awaiting: awaiting || _containsDirectAwait(stmt),
        alwaysExits: true,
      );
    }

    if (stmt is IfStatement) {
      final condSrc = stmt.expression.toSource();
      final condHasAwait = _containsDirectAwait(stmt.expression);
      final afterCondAwaiting = awaiting || condHasAwait;

      final isMountedGuard = condSrc.contains('mounted');
      final isNegatedMounted =
          isMountedGuard &&
          RegExp(r'!\s*(?:ref\.)?mounted\b').hasMatch(condSrc);

      final thenStartAwaiting = isMountedGuard
          ? (isNegatedMounted ? afterCondAwaiting : false)
          : afterCondAwaiting;
      final elseStartAwaiting = isMountedGuard
          ? (isNegatedMounted ? false : afterCondAwaiting)
          : afterCondAwaiting;

      final thenRes = _analyzeStatement(
        stmt.thenStatement,
        awaiting: thenStartAwaiting,
        isNotifier: isNotifier,
        isState: isState,
      );
      final elseStmt = stmt.elseStatement;
      final elseRes = elseStmt != null
          ? _analyzeStatement(
              elseStmt,
              awaiting: elseStartAwaiting,
              isNotifier: isNotifier,
              isState: isState,
            )
          : (awaiting: elseStartAwaiting, alwaysExits: false);

      if (thenRes.alwaysExits && elseRes.alwaysExits) {
        return (awaiting: false, alwaysExits: true);
      }
      if (thenRes.alwaysExits) {
        return (awaiting: elseRes.awaiting, alwaysExits: false);
      }
      if (elseRes.alwaysExits) {
        return (awaiting: thenRes.awaiting, alwaysExits: false);
      }
      return (
        awaiting: thenRes.awaiting || elseRes.awaiting,
        alwaysExits: false,
      );
    }

    if (stmt is TryStatement) {
      final bodyRes = _analyzeStatementList(
        stmt.body.statements,
        awaiting: awaiting,
        isNotifier: isNotifier,
        isState: isState,
      );
      final catchStartAwaiting = awaiting || _containsDirectAwait(stmt.body);
      var anyCatchFallsThrough = false;
      var catchAwaiting = false;
      for (final clause in stmt.catchClauses) {
        final cRes = _analyzeStatementList(
          clause.body.statements,
          awaiting: catchStartAwaiting,
          isNotifier: isNotifier,
          isState: isState,
        );
        if (!cRes.alwaysExits) {
          anyCatchFallsThrough = true;
          catchAwaiting = catchAwaiting || cRes.awaiting;
        }
      }
      var postAwaiting = bodyRes.alwaysExits
          ? (anyCatchFallsThrough ? catchAwaiting : false)
          : (bodyRes.awaiting || catchAwaiting);
      final postExits =
          bodyRes.alwaysExits &&
          (stmt.catchClauses.isEmpty || !anyCatchFallsThrough);

      final fin = stmt.finallyBlock;
      if (fin != null) {
        final finRes = _analyzeStatementList(
          fin.statements,
          awaiting: catchStartAwaiting || postAwaiting,
          isNotifier: isNotifier,
          isState: isState,
        );
        if (finRes.alwaysExits) {
          return (awaiting: finRes.awaiting, alwaysExits: true);
        }
        postAwaiting = finRes.awaiting;
      }
      return (awaiting: postAwaiting, alwaysExits: postExits);
    }

    if (stmt is SwitchStatement) {
      var anyAwaiting = awaiting || _containsDirectAwait(stmt.expression);
      for (final member in stmt.members) {
        final mRes = _analyzeStatementList(
          member.statements,
          awaiting: anyAwaiting,
          isNotifier: isNotifier,
          isState: isState,
        );
        if (!mRes.alwaysExits) {
          anyAwaiting = anyAwaiting || mRes.awaiting;
        }
      }
      return (awaiting: anyAwaiting, alwaysExits: false);
    }

    if (stmt is ForStatement) {
      final loopStart = awaiting || _containsDirectAwait(stmt.forLoopParts);
      final bodyRes = _analyzeStatement(
        stmt.body,
        awaiting: loopStart,
        isNotifier: isNotifier,
        isState: isState,
      );
      return (awaiting: loopStart || bodyRes.awaiting, alwaysExits: false);
    }

    if (stmt is WhileStatement) {
      final loopStart = awaiting || _containsDirectAwait(stmt.condition);
      final bodyRes = _analyzeStatement(
        stmt.body,
        awaiting: loopStart,
        isNotifier: isNotifier,
        isState: isState,
      );
      return (awaiting: loopStart || bodyRes.awaiting, alwaysExits: false);
    }

    // Simple statement (expression, declaration, etc.)
    if (awaiting) {
      _checkNodeForUnguardedWrite(
        stmt,
        isNotifier: isNotifier,
        isState: isState,
      );
    } else if (isNotifier &&
        stmt is ExpressionStatement &&
        stmt.expression is AssignmentExpression) {
      final assign = stmt.expression as AssignmentExpression;
      if (assign.leftHandSide is SimpleIdentifier &&
          (assign.leftHandSide as SimpleIdentifier).name == 'state' &&
          _containsDirectAwait(assign.rightHandSide)) {
        _add(
          'OG-11',
          stmt.offset,
          'Async Notifier assigns `state =` directly to an `await` expression without checking `ref.mounted`.',
        );
      }
    }

    return (
      awaiting: awaiting || _containsDirectAwait(stmt),
      alwaysExits: false,
    );
  }

  void _checkNodeForUnguardedWrite(
    AstNode root, {
    required bool isNotifier,
    required bool isState,
  }) {
    var reported = false;
    void walk(AstNode node) {
      if (reported || node is FunctionExpression) return;
      if (isNotifier &&
          node is AssignmentExpression &&
          node.leftHandSide is SimpleIdentifier &&
          (node.leftHandSide as SimpleIdentifier).name == 'state') {
        _add(
          'OG-11',
          node.offset,
          'Async Notifier assigns `state =` after `await` without checking `ref.mounted`.',
        );
        reported = true;
        return;
      }
      if (isState &&
          node is MethodInvocation &&
          node.target == null &&
          node.methodName.name == 'setState') {
        _add(
          'OG-11',
          node.offset,
          'Async State calls `setState()` after `await` without checking `mounted`.',
        );
        reported = true;
        return;
      }
      for (final child in node.childEntities) {
        if (child is AstNode) walk(child);
      }
    }

    walk(root);
  }

  bool _containsDirectAwait(AstNode root) {
    var found = false;
    void walk(AstNode node) {
      if (found || node is FunctionExpression) return;
      if (node is AwaitExpression) {
        found = true;
        return;
      }
      for (final child in node.childEntities) {
        if (child is AstNode) walk(child);
      }
    }

    walk(root);
    return found;
  }
}
