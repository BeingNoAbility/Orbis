import 'dart:async';
import 'dart:io';

/// Zero-dependency sandboxed source-level mutation testing runner for Orbis's
/// 26 highest-risk Dart security, canonical-path, undo-safety, persistence,
/// sync, parser, error-formatting, external-launch, OS-drop, Play-gate &
/// cross-pane parity invariants.
///
/// Guarantees:
/// 1. Never mutates the live workspace: stages isolated temporary sandboxes
///    reusing `.dart_tool/package_config.json` (zero `pub get` overhead).
/// 2. Symbol-scoped unique-match preflight (`count != 1` fails loudly with
///    exit code 2 before staging any sandbox).
/// 3. Mandatory unmutated baseline PASS verification inside the sandbox before
///    counting any failure as a mutant kill.
/// 4. Compilation errors and toolchain crashes are FATAL (never counted as
///    killed mutants).
/// 5. Enforces 100% real kills (26/26).
///
/// Usage:
///   dart run tool/mutation_test/run_mutations.dart
///   dart run tool/mutation_test/run_mutations.dart --jobs=4
///   dart run tool/mutation_test/run_mutations.dart --filter=D-PATH
///   dart run tool/mutation_test/run_mutations.dart --preflight-only
class _DartMutant {
  const _DartMutant({
    required this.id,
    required this.module,
    required this.filePath,
    required this.symbol,
    required this.description,
    required this.target,
    required this.replacement,
    required this.testFiles,
  });

  final String id;
  final String module;
  final String filePath;
  final String symbol;
  final String description;
  final String target;
  final String replacement;
  final List<String> testFiles;
}

const List<_DartMutant> _curatedDartMutants = <_DartMutant>[
  // 1. Canonical Path Normalizer (4 mutants: D-PATH-01..04)
  _DartMutant(
    id: 'D-PATH-01',
    module: 'PathNormalizer',
    filePath: 'lib/core/platform/path_normalizer.dart',
    symbol: 'normalizeVirtualPath',
    description: 'Disable .. parent pop clamping in normalizeVirtualPath',
    target: 'if (stack.isNotEmpty) stack.removeLast();',
    replacement: 'stack.add(seg);',
    testFiles: <String>['test/contracts/canonical_path_contract_test.dart'],
  ),
  _DartMutant(
    id: 'D-PATH-02',
    module: 'PathNormalizer',
    filePath: 'lib/core/platform/path_normalizer.dart',
    symbol: 'normalizeLocalVirtualPath',
    description: r'Drop /__unc__/ preservation on \\server\share UNC paths',
    target: r"if (cleaned.startsWith(r'\\')) {",
    replacement: r"if (false && cleaned.startsWith(r'\\')) {",
    testFiles: <String>['test/contracts/canonical_path_contract_test.dart'],
  ),
  _DartMutant(
    id: 'D-PATH-03',
    module: 'PathNormalizer',
    filePath: 'lib/core/platform/path_normalizer.dart',
    symbol: '_normalizeNonUncLocal',
    description: 'Drop Android /sdcard and /storage/self/primary alias mapping',
    target: 'if (isAndroid) {',
    replacement: 'if (false && isAndroid) {',
    testFiles: <String>['test/contracts/canonical_path_contract_test.dart'],
  ),
  _DartMutant(
    id: 'D-PATH-04',
    module: 'PathNormalizer',
    filePath: 'lib/core/platform/path_normalizer.dart',
    symbol: 'isPathWithinBoundary',
    description: 'Drop trailing slash segment boundary in isPathWithinBoundary',
    target:
        r"return normPath == normRoot || normPath.startsWith('$normRoot/');",
    replacement:
        'return normPath == normRoot || normPath.startsWith(normRoot);',
    testFiles: <String>['test/contracts/canonical_path_contract_test.dart'],
  ),

  // 2. File Undo Safety (5 mutants: D-UNDO-01..05)
  _DartMutant(
    id: 'D-UNDO-01',
    module: 'FileUndoExecutor',
    filePath: 'lib/features/browser/controllers/file_undo_executor.dart',
    symbol: '_executeCreateFolder',
    description: 'Bypass non-empty folder check before deleting created folder',
    target: 'if (page.entries.isNotEmpty || page.total > 0) {',
    replacement: 'if (false && (page.entries.isNotEmpty || page.total > 0)) {',
    testFiles: <String>['test/contracts/file_undo_safety_test.dart'],
  ),
  _DartMutant(
    id: 'D-UNDO-02',
    module: 'FileUndoExecutor',
    filePath: 'lib/features/browser/controllers/file_undo_executor.dart',
    symbol: '_executeCreateFolder',
    description: 'Bypass !hit.dstIsDir directory type check before folder undo',
    target: 'if (hit == null || !hit.dstIsDir) {',
    replacement: 'if (hit == null) {',
    testFiles: <String>['test/contracts/file_undo_safety_test.dart'],
  ),
  _DartMutant(
    id: 'D-UNDO-03',
    module: 'PathNormalizer',
    filePath: 'lib/core/platform/path_normalizer.dart',
    symbol: 'isSameOrInsideStrictDir',
    description:
        'Drop root-exclusion and segment-boundary guard in strict dir check',
    target: '''
  if (normTarget == '/') return false;
  final pathSegs = normPath.split('/').where((s) => s.isNotEmpty).toList();
  final targetSegs = normTarget.split('/').where((s) => s.isNotEmpty).toList();
  if (targetSegs.isEmpty || pathSegs.length < targetSegs.length) return false;
  for (var i = 0; i < targetSegs.length; i += 1) {
    final matches = caseInsensitive
        ? pathSegs[i].toLowerCase() == targetSegs[i].toLowerCase()
        : pathSegs[i] == targetSegs[i];
    if (!matches) return false;
  }
  return true;''',
    replacement: '''
  return caseInsensitive
      ? normPath.toLowerCase().startsWith(normTarget.toLowerCase())
      : normPath.startsWith(normTarget);''',
    testFiles: <String>['test/contracts/file_undo_safety_test.dart'],
  ),
  _DartMutant(
    id: 'D-UNDO-04',
    module: 'FileUndoController',
    filePath: 'lib/features/browser/controllers/file_undo_controller.dart',
    symbol: 'invalidateDeletedPaths',
    description: 'Bypass referencesPathOrSubtree stack pruning on delete',
    target: 'if (action.referencesPathOrSubtree(',
    replacement: 'if (false && action.referencesPathOrSubtree(',
    testFiles: <String>['test/contracts/file_undo_safety_test.dart'],
  ),
  _DartMutant(
    id: 'D-UNDO-05',
    module: 'FileUndoExecutor',
    filePath: 'lib/features/browser/controllers/file_undo_executor.dart',
    symbol: '_executeMoveGroups',
    description: 'Flip overwrite: false to overwrite: true on move restore',
    target: '''
            item: ResolvedTransferItem(
              srcName: s.fromName,
              dstName: s.toName,
              overwrite: false,
            ),''',
    replacement: '''
            item: ResolvedTransferItem(
              srcName: s.fromName,
              dstName: s.toName,
              overwrite: true,
            ),''',
    testFiles: <String>['test/contracts/file_undo_safety_test.dart'],
  ),

  // 3. SecretStore Symmetric Fail-Closed Semantics (3 mutants: D-SEC-01..03)
  _DartMutant(
    id: 'D-SEC-01',
    module: 'SecretStore',
    filePath: 'lib/core/security/secret_store.dart',
    symbol: 'readPassword',
    description: 'Return null instead of throwing TransientSecretStoreException on read error',
    target: 'throw TransientSecretStoreException(err.toString());',
    replacement: 'return null;',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),
  _DartMutant(
    id: 'D-SEC-02',
    module: 'SecretStore',
    filePath: 'lib/core/security/secret_store.dart',
    symbol: 'writePassword',
    description: 'Swallow transient keychain write error instead of rethrowing',
    target: 'throw TransientSecretStoreException(err.toString());',
    replacement: 'return;',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),
  _DartMutant(
    id: 'D-SEC-03',
    module: 'SecretStore',
    filePath: 'lib/core/security/secret_store.dart',
    symbol: 'deletePassword',
    description:
        'Swallow transient keychain delete error instead of rethrowing',
    target: 'throw TransientSecretStoreException(err.toString());',
    replacement: 'return;',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),

  // 4. AtomicJsonStore Persistence Invariants (2 mutants: D-PERS-01..02)
  _DartMutant(
    id: 'D-PERS-01',
    module: 'AtomicJsonStore',
    filePath: 'lib/core/providers/atomic_json_store.dart',
    symbol: 'read',
    description:
        'Swallow FileSystemException returning null in AtomicJsonStore.read',
    target: 'final raw = await file.readAsString();',
    replacement: '''
    final String raw;
    try {
      raw = await file.readAsString();
    } on FileSystemException {
      return null;
    }''',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),
  _DartMutant(
    id: 'D-PERS-02',
    module: 'AtomicJsonStore',
    filePath: 'lib/core/providers/atomic_json_store.dart',
    symbol: '_drainWrites',
    description: 'Skip coalesced pending-write loop re-drain in _drainWrites',
    target: '''
    try {
      while (_pendingWrite != null) {
        final next = _pendingWrite!;
        _pendingWrite = null;
        await _writeAtomic(next);
      }
    } finally {
      _drainFuture = null;
      if (_pendingWrite != null) {
        _drainFuture = _drainWrites();
      }
    }''',
    replacement: '''
    try {
      if (_pendingWrite != null) {
        final next = _pendingWrite!;
        _pendingWrite = null;
        await _writeAtomic(next);
      }
    } finally {
      _drainFuture = null;
    }''',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),

  // 5. ConfigSyncService Security Boundaries (3 mutants: D-SYNC-01..03)
  _DartMutant(
    id: 'D-SYNC-01',
    module: 'ConfigSyncService',
    filePath: 'lib/features/servers/config_sync_service.dart',
    symbol: 'exportBundle',
    description: 'Leak passwords even when includePasswords is false',
    target: 'if (includePasswords) {',
    replacement: 'if (true) {',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),
  _DartMutant(
    id: 'D-SYNC-02',
    module: 'ConfigSyncService',
    filePath: 'lib/features/servers/config_sync_service.dart',
    symbol: 'exportBundle',
    description: 'Stop excluding machine-local and sidecar servers from export',
    target: 'if (s.id == kLocalOpenListServerId || s.id == kLocalServerId) {',
    replacement: 'if (false) {',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),
  _DartMutant(
    id: 'D-SYNC-03',
    module: 'ConfigSyncService',
    filePath: 'lib/features/servers/config_sync_service.dart',
    symbol: '_importServerEntry',
    description: 'Allow non-http/https URL schemes during sync bundle import',
    target: "(uri.scheme != 'http' && uri.scheme != 'https') ||",
    replacement: 'false ||',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),

  // 6. EPUB ZIP Path Safety (2 mutants: D-EPUB-01..02)
  _DartMutant(
    id: 'D-EPUB-01',
    module: 'EpubParser',
    filePath: 'lib/features/preview/epub_parser.dart',
    symbol: '_normalizeZipPath',
    description: 'Disable .. parent pop resolution in _normalizeZipPath',
    target: 'if (parts.isNotEmpty) parts.removeLast();',
    replacement: 'parts.add(seg);',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),
  _DartMutant(
    id: 'D-EPUB-02',
    module: 'EpubParser',
    filePath: 'lib/features/preview/epub_parser.dart',
    symbol: 'resolveEpubZipPath',
    description: 'Skip #fragment and ?query stripping in resolveEpubZipPath',
    target: '''
  final hashIdx = clean.indexOf('#');
  if (hashIdx >= 0) clean = clean.substring(0, hashIdx);
  final queryIdx = clean.indexOf('?');
  if (queryIdx >= 0) clean = clean.substring(0, queryIdx);''',
    replacement: '  // mutated: skipped fragment and query stripping',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),

  // 7. Sidecar Subtitle Matcher Boundary Guard (1 mutant: D-SUB-01)
  _DartMutant(
    id: 'D-SUB-01',
    module: 'SidecarSubtitleMatcher',
    filePath: 'lib/features/preview/sidecar_subtitle_matcher.dart',
    symbol: 'findCandidates',
    description: 'Bypass stem boundary separator check in findCandidates',
    target: "if (sep == '.' || sep == '_' || sep == '-' || sep == ' ') {",
    replacement: 'if (true) {',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),

  // 8. Typed Error Formatter (1 mutant: D-ERR-01)
  _DartMutant(
    id: 'D-ERR-01',
    module: 'ErrorFormatter',
    filePath: 'lib/core/l10n/error_formatter.dart',
    symbol: 'formatCoreErrorCode',
    description:
        'Collapse cancelled and twoFactorRequired branches to generic error',
    target: '''
    CoreErrorCode.twoFactorRequired => l10n.twoFactorRequiredError,
    CoreErrorCode.auth => l10n.authenticationFailedOrSessionExpired,
    CoreErrorCode.passwordRequired => l10n.thisFolderIsPasswordProtected,
    CoreErrorCode.notFound => l10n.itemNotFoundItMay,
    CoreErrorCode.rateLimited =>
      retryAfterSecs != null && retryAfterSecs > 0
          ? l10n.rateLimitedRetryAfter(retryAfterSecs)
          : l10n.rateLimitedByServerHttp,
    CoreErrorCode.unsupported => l10n.thisOperationIsNotSupported,
    CoreErrorCode.cancelled => l10n.operationCancelled,''',
    replacement: '''
    CoreErrorCode.twoFactorRequired => l10n.operationFailedPleaseRetry,
    CoreErrorCode.auth => l10n.authenticationFailedOrSessionExpired,
    CoreErrorCode.passwordRequired => l10n.thisFolderIsPasswordProtected,
    CoreErrorCode.notFound => l10n.itemNotFoundItMay,
    CoreErrorCode.rateLimited =>
      retryAfterSecs != null && retryAfterSecs > 0
          ? l10n.rateLimitedRetryAfter(retryAfterSecs)
          : l10n.rateLimitedByServerHttp,
    CoreErrorCode.unsupported => l10n.thisOperationIsNotSupported,
    CoreErrorCode.cancelled => l10n.operationFailedPleaseRetry,''',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),

  // 9. SmartExternalOpener Direct-URL Auth Protection (1 mutant: D-EXT-01)
  _DartMutant(
    id: 'D-EXT-01',
    module: 'SmartExternalOpener',
    filePath: 'lib/features/browser/controllers/smart_external_opener.dart',
    symbol: '_openRemoteMediaTarget',
    description: 'Bypass !target.requiresAuth direct-URL guard for authenticated streams',
    target: '!target.requiresAuth &&',
    replacement: 'true &&',
    testFiles: <String>[
      'test/contracts/security_and_domain_invariants_test.dart',
    ],
  ),

  // 10. Desktop External Drag-In Scheme Filter (1 mutant: D-DROP-01)
  _DartMutant(
    id: 'D-DROP-01',
    module: 'DesktopExternalDropBridge',
    filePath: 'lib/core/platform/desktop_external_drop_bridge.dart',
    symbol: '_parseSingleFileUri',
    description:
        'Bypass file://-only scheme validation allowing gvfs:///http:// drops',
    target: '''
  final scheme = rawLine.substring(0, colonIdx).toLowerCase();
  if (scheme != 'file') return null;
  if (!rawLine.substring(colonIdx + 1).startsWith('//')) return null;

  final Uri uri;
  try {
    uri = Uri.parse(rawLine);
  } on FormatException {
    return null;
  }
  if (uri.scheme.toLowerCase() != 'file') return null;''',
    replacement: '''
  final scheme = rawLine.substring(0, colonIdx).toLowerCase();
  if (scheme.isEmpty) return null;
  if (!rawLine.substring(colonIdx + 1).startsWith('//')) return null;

  final Uri uri;
  try {
    uri = Uri.parse(rawLine);
  } on FormatException {
    return null;
  }''',
    testFiles: <String>[
      'test/contracts/desktop_external_drop_and_trash_test.dart',
    ],
  ),

  // 11. Play Flavor Self-Update Gate (1 mutant: D-UPD-01)
  _DartMutant(
    id: 'D-UPD-01',
    module: 'UpdateCheckerService',
    filePath: 'lib/core/platform/update_checker_service.dart',
    symbol: 'isManualUpdateCheckAllowed',
    description:
        'Bypass compile-time Play flavor self-update gate (ORBIS_FLAVOR=play)',
    target: 'if (!compileTimeAllowed) return false;',
    replacement: 'if (false && !compileTimeAllowed) return false;',
    testFiles: <String>[
      'test/contracts/inbound_share_and_update_checker_test.dart',
    ],
  ),

  // 12. Desktop Cross-Pane Parity & Overwrite-Move Relocation (2 mutants: D-MENU-01, D-UNDO-06)
  _DartMutant(
    id: 'D-MENU-01',
    module: 'DesktopPaneMenuDispatcher',
    filePath:
        'lib/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart',
    symbol: 'dispatchDesktopEntryMenuAction',
    description:
        'Drop multi-select targets to single [menu.entry] on delete dispatch',
    target: '''
    case DesktopEntryMenuAction.delete:
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: menu.paneId,
        entries: targets,
        serverId: menu.serverId,
        onDeleted: menu.onClearSelection,
      );''',
    replacement: '''
    case DesktopEntryMenuAction.delete:
      await DesktopPaneActionCoordinator.confirmAndDelete(
        context,
        ref,
        paneId: menu.paneId,
        entries: <FileEntry>[menu.entry],
        serverId: menu.serverId,
        onDeleted: menu.onClearSelection,
      );''',
    testFiles: <String>['test/contracts/desktop_pane_parity_unit_test.dart'],
  ),
  _DartMutant(
    id: 'D-UNDO-06',
    module: 'FileUndoController',
    filePath: 'lib/features/browser/controllers/file_undo_controller.dart',
    symbol: 'recordUndoableFileTransferWith',
    description:
        'Omit movedRelocations on same-site overwrite-move mutation epoch',
    target: '''
  if (overwrittenDstPaths.isNotEmpty) {
    undoNotifier.invalidateDeletedPaths(
      dstServerId,
      overwrittenDstPaths,
      relocatedDirs: movedRelocations,''',
    replacement: '''
  if (overwrittenDstPaths.isNotEmpty) {
    undoNotifier.invalidateDeletedPaths(
      dstServerId,
      overwrittenDstPaths,
      relocatedDirs: const <UndoRelocatedDir>[],''',
    testFiles: <String>['test/contracts/desktop_pane_parity_unit_test.dart'],
  ),
];

typedef _Span = ({int start, int end});

int _skipDartCommentOrString(String source, int index) {
  final len = source.length;
  final ch = source[index];
  if (ch == '/' && index + 1 < len) {
    final next = source[index + 1];
    if (next == '/') {
      final nl = source.indexOf('\n', index + 2);
      return nl < 0 ? len : nl + 1;
    }
    if (next == '*') {
      final end = source.indexOf('*/', index + 2);
      return end < 0 ? len : end + 2;
    }
  }
  final isRaw =
      ch == 'r' &&
      index + 1 < len &&
      (source[index + 1] == "'" || source[index + 1] == '"');
  final quoteStart = isRaw ? index + 1 : index;
  final q = source[quoteStart];
  if (q == "'" || q == '"') {
    final isTriple =
        quoteStart + 2 < len &&
        source[quoteStart + 1] == q &&
        source[quoteStart + 2] == q;
    final delim = isTriple ? '$q$q$q' : q;
    var cur = quoteStart + delim.length;
    while (cur < len) {
      if (!isRaw && source[cur] == r'\') {
        cur += 2;
        continue;
      }
      if (source.startsWith(delim, cur)) {
        return cur + delim.length;
      }
      cur += 1;
    }
    return len;
  }
  return index;
}

int _findMatchingDelimiter(
  String source,
  int openIndex,
  String openCh,
  String closeCh,
) {
  final len = source.length;
  var depth = 0;
  var i = openIndex;
  while (i < len) {
    final skipped = _skipDartCommentOrString(source, i);
    if (skipped != i) {
      i = skipped;
      continue;
    }
    final ch = source[i];
    if (ch == openCh) {
      depth += 1;
    } else if (ch == closeCh) {
      depth -= 1;
      if (depth == 0) return i;
    }
    i += 1;
  }
  return -1;
}

int _skipWsAndComments(String source, int index) {
  final len = source.length;
  var i = index;
  while (i < len) {
    final ch = source[i];
    if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
      i += 1;
      continue;
    }
    if (ch == '/' &&
        i + 1 < len &&
        (source[i + 1] == '/' || source[i + 1] == '*')) {
      i = _skipDartCommentOrString(source, i);
      continue;
    }
    break;
  }
  return i;
}

/// Locates the exact body span of [symbol] in Dart [source] (supporting both
/// `{ ... }` block bodies and `=> ...;` expression bodies).
_Span? _findDartSymbolSpan(String source, String symbol) {
  final pattern = RegExp(
    '(?:^|\\n)[ \\t]*(?:(?:static|external|covariant|late|final|const|override)\\s+)*'
    '(?:[A-Za-z_][\\w<>?,\\.\\s\\(\\)]*\\s+)?'
    '${RegExp.escape(symbol)}\\s*(?:<[^>]*>)?\\s*\\(',
  );
  for (final match in pattern.allMatches(source)) {
    final lineStart = match.start == 0 ? 0 : match.start + 1;
    final linePrefix = source.substring(lineStart, match.end).trimLeft();
    if (linePrefix.startsWith('//') ||
        linePrefix.startsWith('*') ||
        linePrefix.startsWith('return ') ||
        linePrefix.startsWith('await ') ||
        linePrefix.contains('=')) {
      continue;
    }
    final openParen = match.end - 1;
    final closeParen = _findMatchingDelimiter(source, openParen, '(', ')');
    if (closeParen < 0) continue;

    var cur = _skipWsAndComments(source, closeParen + 1);
    for (final modifier in const <String>['async*', 'sync*', 'async']) {
      if (source.startsWith(modifier, cur)) {
        final after = cur + modifier.length;
        final isBoundary =
            after >= source.length ||
            !RegExp(r'[A-Za-z0-9_]').hasMatch(source[after]);
        if (isBoundary) {
          cur = _skipWsAndComments(source, after);
          break;
        }
      }
    }

    if (cur < source.length && source[cur] == '{') {
      final closeBrace = _findMatchingDelimiter(source, cur, '{', '}');
      if (closeBrace >= 0) {
        return (start: cur, end: closeBrace + 1);
      }
    } else if (cur + 1 < source.length && source.startsWith('=>', cur)) {
      var i = cur + 2;
      var parenDepth = 0;
      var braceDepth = 0;
      var bracketDepth = 0;
      while (i < source.length) {
        final skipped = _skipDartCommentOrString(source, i);
        if (skipped != i) {
          i = skipped;
          continue;
        }
        final ch = source[i];
        if (ch == '(') {
          parenDepth += 1;
        } else if (ch == ')') {
          parenDepth -= 1;
        } else if (ch == '{') {
          braceDepth += 1;
        } else if (ch == '}') {
          braceDepth -= 1;
        } else if (ch == '[') {
          bracketDepth += 1;
        } else if (ch == ']') {
          bracketDepth -= 1;
        } else if (ch == ';' &&
            parenDepth == 0 &&
            braceDepth == 0 &&
            bracketDepth == 0) {
          return (start: cur, end: i + 1);
        }
        i += 1;
      }
    }
  }
  return null;
}

/// Applies [mutant] strictly inside its named [symbol] body and returns the
/// mutated file contents, or throws [StateError] if the symbol is missing or
/// [target] does not match uniquely (`count != 1`).
String _applyMutantStrictly(String source, _DartMutant mutant) {
  if (mutant.target == mutant.replacement) {
    throw StateError(
      'Mutant ${mutant.id} has identical target and replacement.',
    );
  }
  final span = _findDartSymbolSpan(source, mutant.symbol);
  if (span == null) {
    throw StateError(
      'Mutant ${mutant.id}: symbol "${mutant.symbol}" not found in ${mutant.filePath}.',
    );
  }
  final body = source.substring(span.start, span.end);
  final matches = mutant.target.allMatches(body).length;
  if (matches != 1) {
    throw StateError(
      'Mutant ${mutant.id} target in ${mutant.filePath}::${mutant.symbol} '
      'matched $matches times (expected exactly 1)!',
    );
  }
  final mutatedBody = body.replaceFirst(mutant.target, mutant.replacement);
  return '${source.substring(0, span.start)}$mutatedBody${source.substring(span.end)}';
}

void _copyDirSync(
  Directory src,
  Directory dst, {
  Set<String> skipNames = const <String>{},
}) {
  dst.createSync(recursive: true);
  for (final entity in src.listSync(followLinks: false)) {
    final name = entity.path.split(Platform.pathSeparator).last;
    if (skipNames.contains(name)) continue;
    final targetPath = '${dst.path}${Platform.pathSeparator}$name';
    if (entity is File) {
      entity.copySync(targetPath);
    } else if (entity is Directory) {
      _copyDirSync(entity, Directory(targetPath), skipNames: skipNames);
    }
  }
}

Directory _stageSandbox(Directory repoRoot, int workerIndex) {
  final sandbox = Directory.systemTemp.createTempSync(
    'orbis_dart_mut_w${workerIndex}_',
  );
  for (final fileName in const <String>[
    'pubspec.yaml',
    'pubspec.lock',
    'analysis_options.yaml',
    'l10n.yaml',
    '.gitignore',
  ]) {
    final src = File('${repoRoot.path}${Platform.pathSeparator}$fileName');
    if (src.existsSync()) {
      src.copySync('${sandbox.path}${Platform.pathSeparator}$fileName');
    }
  }

  final dartToolSrc = Directory(
    '${repoRoot.path}${Platform.pathSeparator}.dart_tool',
  );
  final pkgConfig = File(
    '${dartToolSrc.path}${Platform.pathSeparator}package_config.json',
  );
  if (!pkgConfig.existsSync()) {
    throw StateError(
      'Missing .dart_tool/package_config.json — run `flutter pub get` first.',
    );
  }
  final dartToolDst = Directory(
    '${sandbox.path}${Platform.pathSeparator}.dart_tool',
  )..createSync(recursive: true);
  for (final entity in dartToolSrc.listSync(followLinks: false)) {
    if (entity is File) {
      final name = entity.path.split(Platform.pathSeparator).last;
      entity.copySync('${dartToolDst.path}${Platform.pathSeparator}$name');
    }
  }

  _copyDirSync(
    Directory('${repoRoot.path}${Platform.pathSeparator}lib'),
    Directory('${sandbox.path}${Platform.pathSeparator}lib'),
  );
  _copyDirSync(
    Directory('${repoRoot.path}${Platform.pathSeparator}test'),
    Directory('${sandbox.path}${Platform.pathSeparator}test'),
    skipNames: const <String>{'goldens'},
  );
  final assetsDir = Directory(
    '${repoRoot.path}${Platform.pathSeparator}assets',
  );
  if (assetsDir.existsSync()) {
    _copyDirSync(
      assetsDir,
      Directory('${sandbox.path}${Platform.pathSeparator}assets'),
    );
  }
  return sandbox;
}

({int jobs, String? filter, bool preflightOnly}) _parseArgs(List<String> args) {
  var jobs = 4;
  String? filter;
  var preflightOnly = false;
  for (var i = 0; i < args.length; i += 1) {
    final arg = args[i];
    if (arg == '--preflight-only') {
      preflightOnly = true;
    } else if (arg == '--jobs' && i + 1 < args.length) {
      jobs = int.tryParse(args[++i]) ?? 4;
    } else if (arg.startsWith('--jobs=')) {
      jobs = int.tryParse(arg.substring('--jobs='.length)) ?? 4;
    } else if (arg == '--filter' && i + 1 < args.length) {
      filter = args[++i].toLowerCase();
    } else if (arg.startsWith('--filter=')) {
      filter = arg.substring('--filter='.length).toLowerCase();
    } else {
      stderr.writeln('Unknown CLI argument: $arg');
      stderr.writeln(
        'Usage: dart run tool/mutation_test/run_mutations.dart '
        '[--jobs=4] [--filter=<id>] [--preflight-only]',
      );
      exit(2);
    }
  }
  return (jobs: jobs.clamp(1, 8), filter: filter, preflightOnly: preflightOnly);
}

Future<void> main(List<String> args) async {
  final config = _parseArgs(args);
  final repoRoot = Directory.current;

  final selected = config.filter == null
      ? _curatedDartMutants
      : _curatedDartMutants
            .where(
              (m) =>
                  m.id.toLowerCase().contains(config.filter!) ||
                  m.module.toLowerCase().contains(config.filter!) ||
                  m.symbol.toLowerCase().contains(config.filter!),
            )
            .toList(growable: false);

  if (selected.isEmpty) {
    stderr.writeln('No Dart mutants matched filter "${config.filter}".');
    exit(2);
  }

  // Preflight: verify every target matches uniquely (count == 1) inside its
  // named symbol BEFORE staging any temporary sandbox.
  for (final m in selected) {
    final file = File('${repoRoot.path}${Platform.pathSeparator}${m.filePath}');
    if (!file.existsSync()) {
      stderr.writeln('FATAL: Mutant ${m.id} file not found: ${m.filePath}');
      exit(2);
    }
    final content = file.readAsStringSync();
    try {
      _applyMutantStrictly(content, m);
    } on StateError catch (err) {
      stderr.writeln('FATAL: ${err.message}');
      exit(2);
    }
  }

  final moduleCount = selected.map((m) => m.module).toSet().length;
  stdout.writeln(
    'Preflight PASS: ${selected.length}/${selected.length} Dart mutants '
    'uniquely anchored inside named symbols across $moduleCount modules.',
  );

  if (config.preflightOnly) {
    return;
  }

  final uniqueTestFiles = <String>{
    for (final m in selected) ...m.testFiles,
  }.toList()..sort();
  for (final tf in uniqueTestFiles) {
    final f = File('${repoRoot.path}${Platform.pathSeparator}$tf');
    if (!f.existsSync()) {
      stderr.writeln('FATAL: Required contract test file missing: $tf');
      exit(2);
    }
  }

  final workerCount = config.jobs < selected.length
      ? config.jobs
      : selected.length;
  final sw = Stopwatch()..start();
  stdout.writeln(
    'Orbis Dart Sandboxed Mutation Audit: ${selected.length} curated mutants '
    '(workers=$workerCount, workspace untouched)...',
  );

  final sandboxes = <Directory>[];
  try {
    for (var w = 0; w < workerCount; w += 1) {
      sandboxes.add(_stageSandbox(repoRoot, w));
    }

    // Mandatory Unmutated Baseline Sanity Gate inside the isolated sandbox.
    stdout.writeln(
      '  [BASELINE] Verifying ${uniqueTestFiles.length} unmutated contract '
      'test suite(s) pass in sandbox...',
    );
    final baseSw = Stopwatch()..start();
    final baselineProc = await Process.run('flutter', <String>[
      'test',
      '--no-pub',
      '-r',
      'compact',
      ...uniqueTestFiles,
    ], workingDirectory: sandboxes.first.path);
    baseSw.stop();
    if (baselineProc.exitCode != 0) {
      stderr.writeln(
        'FATAL: Unmutated baseline FAILED inside sandbox '
        '(exit=${baselineProc.exitCode})!',
      );
      stderr.writeln(baselineProc.stdout);
      stderr.writeln(baselineProc.stderr);
      exitCode = 2;
      return;
    }
    stdout.writeln(
      '  [BASELINE] PASS (${(baseSw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s) '
      '— launching mutation sweep...',
    );

    var cursor = 0;
    final results =
        <
          ({String id, String module, String description, bool killed, int ms})
        >[];

    Future<void> runWorker(int workerIdx) async {
      final sandbox = sandboxes[workerIdx];
      while (true) {
        if (cursor >= selected.length) return;
        final m = selected[cursor++];
        final targetFile = File(
          '${sandbox.path}${Platform.pathSeparator}${m.filePath}',
        );
        final original = targetFile.readAsStringSync();
        final mutated = _applyMutantStrictly(original, m);
        final mSw = Stopwatch()..start();
        var killed = false;
        try {
          targetFile.writeAsStringSync(mutated, flush: true);
          final proc = await Process.run('flutter', <String>[
            'test',
            '--no-pub',
            '-r',
            'compact',
            ...m.testFiles,
          ], workingDirectory: sandbox.path);
          final out = '${proc.stdout}\n${proc.stderr}';
          // Compile failures and toolchain crashes are FATAL — never count
          // broken mutants or crashed test runners as real kills.
          if (out.contains('Compilation failed')) {
            throw StateError(
              'Mutant ${m.id} caused a compilation failure (fake kill forbidden):\n$out',
            );
          }
          final isGenuineTestFailure =
              proc.exitCode != 0 &&
              (out.contains('Some tests failed.') ||
                  out.contains('Expected:') ||
                  out.contains('package:matcher'));
          if (proc.exitCode != 0 && !isGenuineTestFailure) {
            throw StateError(
              'Toolchain failure while testing mutant ${m.id} '
              '(exit=${proc.exitCode}):\n$out',
            );
          }
          killed = isGenuineTestFailure;
        } finally {
          targetFile.writeAsStringSync(original, flush: true);
          mSw.stop();
        }
        results.add((
          id: m.id,
          module: m.module,
          description: m.description,
          killed: killed,
          ms: mSw.elapsedMilliseconds,
        ));
        final tag = killed ? 'KILLED  ' : 'SURVIVED';
        stdout.writeln(
          '  [$tag] ${m.id.padRight(9)} '
          '(${(mSw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s) '
          '${m.module}::${m.symbol}: ${m.description}',
        );
      }
    }

    await Future.wait<void>(<Future<void>>[
      for (var w = 0; w < workerCount; w += 1) runWorker(w),
    ]);

    sw.stop();
    final killedCount = results.where((r) => r.killed).length;
    final survived = results.where((r) => !r.killed).toList(growable: false);
    final rate = (killedCount * 100.0 / results.length).toStringAsFixed(1);

    stdout.writeln('');
    stdout.writeln(
      'Dart Mutation Score: $killedCount / ${results.length} killed ($rate%) '
      'in ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s.',
    );

    if (survived.isNotEmpty) {
      stderr.writeln(
        'FAIL: ${survived.length} critical Dart mutant(s) SURVIVED:',
      );
      for (final s in survived) {
        stderr.writeln('  - ${s.id} [${s.module}]: ${s.description}');
      }
      exitCode = 1;
    } else {
      stdout.writeln(
        'PASS: 100% of curated Dart security & domain mutants killed!',
      );
    }
  } finally {
    for (final sb in sandboxes) {
      try {
        if (sb.existsSync()) sb.deleteSync(recursive: true);
      } on FileSystemException catch (cleanupErr) {
        stderr.writeln(
          'Warning: failed removing Dart mutation sandbox ${sb.path}: $cleanupErr',
        );
      }
    }
  }
}
