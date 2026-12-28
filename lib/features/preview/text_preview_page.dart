import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/http_reader.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/features/preview/markdown_preview_view.dart';
import 'package:orbis/features/preview/syntax_highlighter.dart';
import 'package:url_launcher/url_launcher.dart';

/// Maximum number of bytes read for a text preview (keeps huge logs off the heap).
const int maxTextPreviewBytes = 256 * 1024;

/// Lightweight 2B frosted text preview: reads at most [maxTextPreviewBytes]
/// through the proxy and guards against accidental binary content.
class TextPreviewPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const TextPreviewPage({
    required this.remotePath,
    required this.displayName,
    this.serverId,
    super.key,
  });

  /// Virtual path of the text file.
  final String remotePath;

  /// Name shown in the app bar.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  @override
  ConsumerState<TextPreviewPage> createState() => _TextPreviewPageState();
}

class _TextPreviewPageState extends ConsumerState<TextPreviewPage> {
  static const double _kVerticalKeyStep = 160.0;
  static const double _kPageKeyStep = 440.0;
  static const double _kHorizontalKeyStep = 180.0;

  final ScrollController _scrollController = ScrollController();
  final FocusScopeNode _tvScopeNode = FocusScopeNode(
    debugLabel: 'text-preview-scope',
  );
  final FocusNode _tvBackFocus = FocusNode(debugLabel: 'text-preview-back');
  final FocusNode _tvToggleFocus = FocusNode(debugLabel: 'text-preview-toggle');
  final FocusNode _tvBannerFocus = FocusNode(debugLabel: 'text-preview-banner');
  final FocusNode _bodyFocusNode = FocusNode(debugLabel: 'text-preview-body');
  final OrbisMarkdownHorizontalRegistry _horizontalRegistry =
      OrbisMarkdownHorizontalRegistry();
  FocusNode? _lastTopBarFocus;
  bool _bodyFocused = false;
  bool? _lastIsTv;
  List<String>? _lines;
  String? _rawText;
  ParsedMarkdownDocument? _parsedMarkdown;
  SyntaxLanguage? _syntaxLanguage;
  Uint8List? _syntaxLineStates;
  String? _effectiveServerId;
  String? _error;
  bool _truncated = false;
  bool _looksBinary = false;
  bool _isMarkdown = false;
  bool _renderMarkdown = false;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onVerticalScroll);
    _bodyFocusNode.addListener(_onBodyFocusChanged);
    FocusManager.instance.addEarlyKeyEventHandler(_handleOuterScopeRecoveryKey);
    HardwareKeyboard.instance.addHandler(_handleNullFocusRecoveryKey);
    _isMarkdown =
        isMarkdownPath(widget.remotePath) || isMarkdownPath(widget.displayName);
    _renderMarkdown = _isMarkdown;
    unawaited(_load(fromInitState: true));
    _scheduleTvSync();
  }

  @override
  void didUpdateWidget(covariant TextPreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.remotePath != oldWidget.remotePath ||
        widget.displayName != oldWidget.displayName ||
        widget.serverId != oldWidget.serverId) {
      _lines = null;
      _rawText = null;
      _parsedMarkdown = null;
      _syntaxLanguage = null;
      _syntaxLineStates = null;
      _effectiveServerId = null;
      _error = null;
      _truncated = false;
      _looksBinary = false;
      _lastTopBarFocus = null;
      _isMarkdown =
          isMarkdownPath(widget.remotePath) ||
          isMarkdownPath(widget.displayName);
      _renderMarkdown = _isMarkdown;
      _scheduleTvSync();
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(
      _handleOuterScopeRecoveryKey,
    );
    HardwareKeyboard.instance.removeHandler(_handleNullFocusRecoveryKey);
    _scrollController.removeListener(_onVerticalScroll);
    _bodyFocusNode.removeListener(_onBodyFocusChanged);
    _scrollController.dispose();
    _horizontalRegistry.dispose();
    _tvBackFocus.dispose();
    _tvToggleFocus.dispose();
    _tvBannerFocus.dispose();
    _bodyFocusNode.dispose();
    _tvScopeNode.dispose();
    super.dispose();
  }

  void _scheduleTvSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _horizontalRegistry.refreshActive();
      _ensureTvFocus();
    });
  }

  ScrollPosition? get _activeScrollPosition {
    if (!_scrollController.hasClients ||
        _scrollController.positions.length != 1) {
      return null;
    }
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions || !pos.hasPixels) return null;
    return pos;
  }

  bool _resolveIsTv() {
    return const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.read(nativeAndroidTvProvider) ||
        ref.read(formFactorOverrideProvider) == AppFormFactor.tv;
  }

  void _onVerticalScroll() {
    _horizontalRegistry.scheduleRefresh();
  }

  void _onBodyFocusChanged() {
    final focused = _bodyFocusNode.hasPrimaryFocus;
    if (focused != _bodyFocused && mounted) {
      setState(() => _bodyFocused = focused);
    }
  }

  bool _canFocusNode(FocusNode node) {
    final ctx = node.context;
    return ctx != null &&
        ctx.mounted &&
        node.parent != null &&
        node.canRequestFocus;
  }

  bool _isAnyPageNodeFocused() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    return primary == _bodyFocusNode ||
        primary == _tvBackFocus ||
        primary == _tvToggleFocus ||
        primary == _tvBannerFocus;
  }

  void _ensureTvFocus() {
    if (!mounted || !_resolveIsTv()) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (_isAnyPageNodeFocused()) return;
    if (_canFocusNode(_bodyFocusNode)) {
      _bodyFocusNode.requestFocus();
    }
  }

  void _focusBody() {
    if (_canFocusNode(_bodyFocusNode)) {
      _bodyFocusNode.requestFocus();
    }
  }

  bool _canFocusRemoteBanner() {
    if (!_canFocusNode(_tvBannerFocus)) return false;
    final pos = _activeScrollPosition;
    if (pos == null) return true;
    return pos.pixels <= 24.0;
  }

  void _focusTopBar({required bool preferToggle}) {
    final last = _lastTopBarFocus;
    if (last != null && _canFocusNode(last)) {
      last.requestFocus();
      return;
    }
    if (preferToggle && _canFocusNode(_tvToggleFocus)) {
      _tvToggleFocus.requestFocus();
      return;
    }
    if (_canFocusNode(_tvBackFocus)) {
      _tvBackFocus.requestFocus();
      return;
    }
    if (_canFocusNode(_tvToggleFocus)) {
      _tvToggleFocus.requestFocus();
    }
  }

  void _focusFromTopBarDown() {
    if (_canFocusRemoteBanner()) {
      _tvBannerFocus.requestFocus();
      return;
    }
    _focusBody();
  }

  void _onRemoteImagesLoaded() {
    _focusBody();
    _horizontalRegistry.scheduleRefresh();
  }

  static bool _isTvMenuShortcutKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.contextMenu ||
      key == LogicalKeyboardKey.info ||
      key == LogicalKeyboardKey.gameButtonY;

  static bool _isRecognizedTvRecoveryKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.arrowUp ||
      key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight ||
      key == LogicalKeyboardKey.pageDown ||
      key == LogicalKeyboardKey.pageUp ||
      isTvSelectKey(key) ||
      _isTvMenuShortcutKey(key);

  void _scrollBy(double delta) {
    final pos = _activeScrollPosition;
    if (pos == null) return;
    final target = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    _scrollController.jumpTo(target);
  }

  KeyEventResult _dispatchBodyKey(KeyEvent event, {required bool isTv}) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _scrollBy(_kVerticalKeyStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final pos = _activeScrollPosition;
      final atTop = pos == null || pos.pixels <= 1.0;
      if (isTv && atTop) {
        if (event is KeyDownEvent) {
          if (_canFocusRemoteBanner()) {
            _tvBannerFocus.requestFocus();
          } else {
            _focusTopBar(preferToggle: false);
          }
        }
        return KeyEventResult.handled;
      }
      _scrollBy(-_kVerticalKeyStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _scrollBy(_kPageKeyStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _scrollBy(-_kPageKeyStep);
      return KeyEventResult.handled;
    }
    if (isTv && key == LogicalKeyboardKey.arrowRight) {
      _horizontalRegistry.scrollActiveHorizontally(_kHorizontalKeyStep);
      return KeyEventResult.handled;
    }
    if (isTv && key == LogicalKeyboardKey.arrowLeft) {
      _horizontalRegistry.scrollActiveHorizontally(-_kHorizontalKeyStep);
      return KeyEventResult.handled;
    }
    if (isTv &&
        event is KeyDownEvent &&
        (isTvSelectKey(key) || _isTvMenuShortcutKey(key))) {
      _focusTopBar(preferToggle: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleBodyKeyEvent(
    FocusNode node,
    KeyEvent event, {
    required bool isTv,
  }) {
    if (isTv && !node.hasPrimaryFocus) {
      return KeyEventResult.ignored;
    }
    return _dispatchBodyKey(event, isTv: isTv);
  }

  KeyEventResult _handleScopeFallbackKeyEvent(
    KeyEvent event, {
    required bool isTv,
  }) {
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        Navigator.of(context).maybePop();
        return KeyEventResult.handled;
      }
      if (event is KeyRepeatEvent) {
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (!isTv) {
      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
        return KeyEventResult.ignored;
      }
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.arrowDown) {
        _scrollBy(_kVerticalKeyStep);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        _scrollBy(-_kVerticalKeyStep);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.pageDown) {
        _scrollBy(_kPageKeyStep);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.pageUp) {
        _scrollBy(-_kPageKeyStep);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_isAnyPageNodeFocused()) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_isRecognizedTvRecoveryKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    _focusBody();
    return _dispatchBodyKey(event, isTv: true);
  }

  /// Recovers TV focus when [FocusManager.primaryFocus] escapes to an outer
  /// [FocusScopeNode] (such as `ModalRoute`'s scope or `rootScope`).
  ///
  /// Running as an early [FocusManager] handler guarantees returning
  /// [KeyEventResult.handled] stops the event before ancestor [Shortcuts] or
  /// [Focus] handlers can double-process it.
  KeyEventResult _handleOuterScopeRecoveryKey(KeyEvent event) {
    if (!mounted || !_resolveIsTv()) return KeyEventResult.ignored;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return KeyEventResult.ignored;
    final primary = FocusManager.instance.primaryFocus;
    final escapedToOuterScope =
        primary is FocusScopeNode &&
        primary != _tvScopeNode &&
        !primary.ancestors.contains(_tvScopeNode);
    if (!escapedToOuterScope) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_isRecognizedTvRecoveryKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    _focusBody();
    return _dispatchBodyKey(event, isTv: true);
  }

  /// Recovers TV focus in the transient window where
  /// [FocusManager.primaryFocus] is `null` (when [FocusManager] drops key
  /// messages before invoking early/tree/late handlers).
  bool _handleNullFocusRecoveryKey(KeyEvent event) {
    if (!mounted || !_resolveIsTv()) return false;
    if (FocusManager.instance.primaryFocus != null) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (!_isRecognizedTvRecoveryKey(event.logicalKey)) return false;
    _focusBody();
    return _dispatchBodyKey(event, isTv: true) == KeyEventResult.handled;
  }

  static String? _decodeUtf16IfDetected(List<int> bytes) {
    if (bytes.length < 2) return null;
    // UTF-16LE BOM (FF FE)
    if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16Units(bytes, start: 2, littleEndian: true);
    }
    // UTF-16BE BOM (FE FF)
    if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16Units(bytes, start: 2, littleEndian: false);
    }
    // BOM-less UTF-16 heuristic for ASCII-dominant UTF-16 text (e.g. Windows
    // logs): high fraction of NUL bytes concentrated strictly in odd or even
    // byte lanes while the opposite lane holds printable ASCII.
    final sample = bytes.length > 512 ? 512 : (bytes.length & ~1);
    if (sample >= 8) {
      var evenNuls = 0;
      var oddNuls = 0;
      var evenPrintable = 0;
      var oddPrintable = 0;
      final pairs = sample ~/ 2;
      for (var i = 0; i < sample; i += 2) {
        final b0 = bytes[i];
        final b1 = bytes[i + 1];
        if (b0 == 0) evenNuls++;
        if (b1 == 0) oddNuls++;
        if (b0 == 0x09 ||
            b0 == 0x0A ||
            b0 == 0x0D ||
            (b0 >= 0x20 && b0 <= 0x7E)) {
          evenPrintable++;
        }
        if (b1 == 0x09 ||
            b1 == 0x0A ||
            b1 == 0x0D ||
            (b1 >= 0x20 && b1 <= 0x7E)) {
          oddPrintable++;
        }
      }
      if (oddNuls >= (pairs * 0.6) &&
          evenNuls == 0 &&
          evenPrintable >= (pairs * 0.6)) {
        return _decodeUtf16Units(bytes, start: 0, littleEndian: true);
      }
      if (evenNuls >= (pairs * 0.6) &&
          oddNuls == 0 &&
          oddPrintable >= (pairs * 0.6)) {
        return _decodeUtf16Units(bytes, start: 0, littleEndian: false);
      }
    }
    return null;
  }

  static String _decodeUtf16Units(
    List<int> bytes, {
    required int start,
    required bool littleEndian,
  }) {
    final len = (bytes.length - start) ~/ 2;
    final units = List<int>.filled(len, 0);
    for (var i = 0; i < len; i++) {
      final lo = bytes[start + i * 2];
      final hi = bytes[start + i * 2 + 1];
      units[i] = littleEndian ? (lo | (hi << 8)) : ((lo << 8) | hi);
    }
    return String.fromCharCodes(units);
  }

  static bool _containsBinaryBytes(List<int> bytes) {
    final sample = bytes.length > 4096 ? 4096 : bytes.length;
    var nulCount = 0;
    for (var i = 0; i < sample; i++) {
      if (bytes[i] == 0) {
        nulCount++;
        if (nulCount >= 2) return true;
      }
    }
    return false;
  }

  /// Decodes raw preview bytes to text, returning `null` when binary data is
  /// detected. Supports UTF-8 (with optional BOM) and UTF-16LE/BE before
  /// applying binary NUL rejection.
  static String? decodeTextPreviewBytes(List<int> bytes) {
    final utf16 = _decodeUtf16IfDetected(bytes);
    if (utf16 != null) return utf16;
    if (_containsBinaryBytes(bytes)) return null;
    final start =
        (bytes.length >= 3 &&
            bytes[0] == 0xEF &&
            bytes[1] == 0xBB &&
            bytes[2] == 0xBF)
        ? 3
        : 0;
    return utf8.decode(
      start == 0 ? bytes : bytes.sublist(start),
      allowMalformed: true,
    );
  }

  Future<void> _load({bool fromInitState = false}) async {
    final gen = ++_loadGeneration;
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      final err = ref.read(appLocalizationsProvider).noServerSelectedError;
      if (fromInitState) {
        _error = err;
      } else if (mounted) {
        setState(() => _error = err);
      }
      _scheduleTvSync();
      return;
    }
    try {
      final rawUrl = await ref
          .read(coreRepositoryProvider)
          .resolvePassthroughUrl(serverId: serverId, path: widget.remotePath);
      final parsed = Uri.tryParse(rawUrl);
      final fetchUrl =
          (parsed != null &&
              (parsed.host == '127.0.0.1' || parsed.host == 'localhost') &&
              parsed.path.startsWith('/stream/'))
          ? parsed
                .replace(
                  queryParameters: <String, String>{
                    ...parsed.queryParameters,
                    'decode_text': '1',
                  },
                )
                .toString()
          : rawUrl;
      final response = await readPreviewBytes(fetchUrl);
      final bytes = response.length > maxTextPreviewBytes
          ? response.sublist(0, maxTextPreviewBytes)
          : response;
      if (!mounted || gen != _loadGeneration) return;
      final decoded = decodeTextPreviewBytes(bytes);
      if (decoded == null) {
        setState(() {
          _looksBinary = true;
          _lines = const <String>[];
          _rawText = null;
          _parsedMarkdown = null;
        });
        _scheduleTvSync();
        return;
      }
      final lines = const LineSplitter().convert(decoded);
      final truncated = response.length > maxTextPreviewBytes;
      ParsedMarkdownDocument? parsedMarkdown;
      if (_isMarkdown) {
        try {
          parsedMarkdown = await parseMarkdownDocument(
            decoded,
            truncated: truncated,
          );
        } catch (_) {
          // Fall back gracefully to raw source view if Markdown parsing fails.
          parsedMarkdown = null;
        }
      }
      final syntaxLanguage = _isMarkdown
          ? null
          : resolveSyntaxLanguageForPath(
              widget.displayName.isNotEmpty
                  ? widget.displayName
                  : widget.remotePath,
            );
      final syntaxLineStates = syntaxLanguage != null
          ? computeSyntaxLineStates(lines, syntaxLanguage)
          : null;
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _effectiveServerId = serverId;
        _rawText = decoded;
        _lines = lines;
        _truncated = truncated;
        _parsedMarkdown = parsedMarkdown;
        _syntaxLanguage = syntaxLanguage;
        _syntaxLineStates = syntaxLineStates;
        if (_isMarkdown && parsedMarkdown == null) {
          _renderMarkdown = false;
        }
      });
      _scheduleTvSync();
    } catch (error) {
      if (!mounted || gen != _loadGeneration) return;
      final l10n = ref.read(appLocalizationsProvider);
      setState(
        () => _error = formatCoreError(
          error,
          l10n,
          isLocal: serverId == kLocalServerId,
        ),
      );
      _scheduleTvSync();
    }
  }

  void _toggleMarkdownMode() {
    final beforePos = _activeScrollPosition;
    if (beforePos != null && beforePos.pixels != 0) {
      _scrollController.jumpTo(0);
    }
    setState(() => _renderMarkdown = !_renderMarkdown);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final afterPos = _activeScrollPosition;
      if (afterPos != null && afterPos.pixels != 0) {
        _scrollController.jumpTo(0);
      }
      _horizontalRegistry.refreshActive();
      _ensureTvFocus();
    });
  }

  Future<void> _handleMarkdownLinkTap(String rawHref) async {
    final trimmed = rawHref.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      return;
    }
    final strings = ref.read(appLocalizationsProvider);
    final serverId =
        _effectiveServerId ??
        widget.serverId ??
        ref.read(activeServerIdProvider);
    final resolved = resolveMarkdownTarget(
      rawTarget: trimmed,
      currentDocPath: widget.remotePath,
      serverId: serverId,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
    );
    switch (resolved.kind) {
      case MarkdownTargetKind.externalUrl:
        final uri = resolved.externalUri!;
        var launched = false;
        try {
          launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
        } catch (_) {
          launched = false;
        }
        if (!launched && mounted) {
          await Clipboard.setData(ClipboardData(text: uri.toString()));
          if (!mounted) return;
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(strings.markdownLinkCopied)));
        }
      case MarkdownTargetKind.localOrRemoteRelative:
        final targetPath = resolved.virtualPath!;
        await Clipboard.setData(ClipboardData(text: targetPath));
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('${strings.markdownLinkCopied}: $targetPath'),
            ),
          );
      case MarkdownTargetKind.blocked:
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(strings.markdownUnsafeLinkBlocked)),
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider) ||
        ref.watch(formFactorOverrideProvider) == AppFormFactor.tv;
    if (_lastIsTv != isTv) {
      final transitionedToTv = _lastIsTv == false && isTv;
      _lastIsTv = isTv;
      if (transitionedToTv) {
        _scheduleTvSync();
      }
    }
    final showMarkdownToggle =
        _isMarkdown &&
        _rawText != null &&
        !_looksBinary &&
        _parsedMarkdown != null;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return FocusScope(
      node: _tvScopeNode,
      autofocus: true,
      onKeyEvent: (_, event) => _handleScopeFallbackKeyEvent(event, isTv: isTv),
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          leading: isTv
              ? Center(
                  child: TvFocusableSurface(
                    key: const ValueKey<String>('text-preview-back'),
                    focusNode: _tvBackFocus,
                    width: 40,
                    height: 40,
                    borderRadius: 10,
                    borderWidth: 2.0,
                    focusedGlow: false,
                    backgroundColor: Colors.transparent,
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.24,
                    ),
                    borderColor: Colors.transparent,
                    focusedBorderColor: AppTheme.focusRing,
                    tooltip: strings.back,
                    clampUp: true,
                    clampLeft: true,
                    clampRight: !showMarkdownToggle,
                    clampDown: true,
                    onMoveRight: showMarkdownToggle
                        ? () {
                            if (_canFocusNode(_tvToggleFocus)) {
                              _tvToggleFocus.requestFocus();
                            }
                          }
                        : null,
                    onMoveDown: _focusFromTopBarDown,
                    onFocusChange: (focused) {
                      if (focused) _lastTopBarFocus = _tvBackFocus;
                    },
                    onPressed: () => Navigator.of(context).maybePop(),
                    builder: (_, focused) => Center(
                      child: Icon(
                        Icons.arrow_back_rounded,
                        size: 22,
                        color: focused ? AppTheme.focusRing : onSurface,
                      ),
                    ),
                  ),
                )
              : null,
          title: Text(
            widget.displayName.isEmpty ? widget.remotePath : widget.displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (_truncated)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(child: Text(strings.truncatedTo256Kb)),
              ),
            if (showMarkdownToggle)
              if (isTv)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Center(
                    child: TvFocusableSurface(
                      key: const ValueKey<String>('markdown-mode-toggle'),
                      focusNode: _tvToggleFocus,
                      width: 40,
                      height: 40,
                      borderRadius: 10,
                      borderWidth: 2.0,
                      focusedGlow: false,
                      backgroundColor: Colors.transparent,
                      focusedBackgroundColor: AppTheme.focusRing.withValues(
                        alpha: 0.24,
                      ),
                      borderColor: Colors.transparent,
                      focusedBorderColor: AppTheme.focusRing,
                      tooltip: _renderMarkdown
                          ? strings.markdownSourceView
                          : strings.markdownRenderedView,
                      clampUp: true,
                      clampLeft: true,
                      clampRight: true,
                      clampDown: true,
                      onMoveLeft: () {
                        if (_canFocusNode(_tvBackFocus)) {
                          _tvBackFocus.requestFocus();
                        }
                      },
                      onMoveDown: _focusFromTopBarDown,
                      onFocusChange: (focused) {
                        if (focused) _lastTopBarFocus = _tvToggleFocus;
                      },
                      onPressed: _toggleMarkdownMode,
                      builder: (_, focused) => Center(
                        child: Icon(
                          _renderMarkdown
                              ? Icons.code_rounded
                              : Icons.article_outlined,
                          size: 21,
                          color: focused ? AppTheme.focusRing : onSurface,
                        ),
                      ),
                    ),
                  ),
                )
              else
                IconButton(
                  key: const ValueKey<String>('markdown-mode-toggle'),
                  tooltip: _renderMarkdown
                      ? strings.markdownSourceView
                      : strings.markdownRenderedView,
                  onPressed: _toggleMarkdownMode,
                  icon: Icon(
                    _renderMarkdown
                        ? Icons.code_rounded
                        : Icons.article_outlined,
                  ),
                ),
          ],
        ),
        body: AppTheme.micaBackdrop(
          context,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(AppTheme.gutter),
              child: Focus(
                focusNode: _bodyFocusNode,
                autofocus: true,
                onKeyEvent: (node, event) =>
                    _handleBodyKeyEvent(node, event, isTv: isTv),
                child: _buildBodyFrame(
                  context,
                  isTv: isTv,
                  child: _buildBody(context, isTv: isTv),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBodyFrame(
    BuildContext context, {
    required bool isTv,
    required Widget child,
  }) {
    final panel = AppTheme.frostedPanel(
      context,
      borderRadius: AppTheme.radiusLg,
      enableBlur: !isTv,
      child: child,
    );
    if (!isTv) return panel;
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 110),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg + 2),
        border: Border.all(
          color: _bodyFocused
              ? AppTheme.focusRing.withValues(alpha: 0.65)
              : Colors.transparent,
          width: 2.0,
        ),
      ),
      child: panel,
    );
  }

  Widget _buildBody(BuildContext context, {required bool isTv}) {
    final strings = ref.watch(appLocalizationsProvider);
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }
    if (_looksBinary) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.block_outlined, size: 40),
              const SizedBox(height: 12),
              Text(strings.binaryFallbackBanner, textAlign: TextAlign.center),
            ],
          ),
        ),
      );
    }
    final lines = _lines;
    if (lines == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final parsedMarkdown = _parsedMarkdown;
    if (_isMarkdown && _renderMarkdown && parsedMarkdown != null) {
      final effectiveServerId =
          _effectiveServerId ??
          widget.serverId ??
          ref.watch(activeServerIdProvider);
      return OrbisMarkdownView(
        document: parsedMarkdown,
        scrollController: _scrollController,
        docPath: widget.remotePath,
        serverId: effectiveServerId,
        localRoots: ref.watch(localRootsProvider),
        isAndroid: ref.watch(isAndroidHostProvider),
        isTv: isTv,
        strings: strings,
        horizontalRegistry: _horizontalRegistry,
        remoteBannerFocusNode: isTv ? _tvBannerFocus : null,
        onBannerMoveUp: isTv ? () => _focusTopBar(preferToggle: false) : null,
        onBannerMoveDown: isTv ? _focusBody : null,
        onRemoteImagesLoaded: isTv ? _onRemoteImagesLoaded : null,
        resolvePassthroughUrl: (virtualPath) {
          if (effectiveServerId == null) {
            return Future<String>.error(
              StateError(strings.noServerSelectedError),
            );
          }
          return ref
              .read(coreRepositoryProvider)
              .resolvePassthroughUrl(
                serverId: effectiveServerId,
                path: virtualPath,
              );
        },
        onLinkTap: _handleMarkdownLinkTap,
      );
    }
    final brightness = Theme.of(context).brightness;
    const baseStyle = TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      height: 1.45,
    );
    final syntaxLanguage = _syntaxLanguage;
    final syntaxLineStates = _syntaxLineStates;
    final sourceList = ListView.builder(
      key: const ValueKey<String>('text-source-list'),
      controller: _scrollController,
      padding: const EdgeInsets.all(16),
      itemCount: lines.length,
      itemBuilder: (_, index) {
        final line = lines[index];
        if (syntaxLanguage != null &&
            line.isNotEmpty &&
            line.length <= kMaxHighlightLineLength) {
          return Text.rich(
            highlightSyntaxLine(
              line,
              language: syntaxLanguage,
              baseStyle: baseStyle,
              brightness: brightness,
              startState:
                  syntaxLineStates != null && index < syntaxLineStates.length
                  ? syntaxLineStates[index]
                  : kSyntaxStateNormal,
            ),
          );
        }
        return Text(line.isEmpty ? ' ' : line, style: baseStyle);
      },
    );
    return Scrollbar(
      controller: _scrollController,
      child: isTv ? sourceList : SelectionArea(child: sourceList),
    );
  }
}

/// Minimal byte-level GET against the loopback proxy.
///
/// Kept dependency-free on purpose: the proxy already carries every auth header,
/// so no repository call is needed beyond resolving the URL.
Future<List<int>> readPreviewBytes(String url) async {
  final client = HttpClientFactory.instance();
  return client.getBytes(Uri.parse(url), maxBytes: maxTextPreviewBytes + 1);
}

/// Indirection so tests can swap the HTTP transport without a real socket.
abstract interface class TextPreviewHttpClient {
  /// Fetches up to [maxBytes] bytes of [uri].
  Future<List<int>> getBytes(Uri uri, {required int maxBytes});
}

/// Holds the active text-preview transport.
class HttpClientFactory {
  /// Currently installed client.
  static TextPreviewHttpClient instance() => _instance;

  static TextPreviewHttpClient _instance = const _IoTextPreviewHttpClient();

  /// Replaces the transport (tests only).
  static void override(TextPreviewHttpClient client) => _instance = client;
}

class _IoTextPreviewHttpClient implements TextPreviewHttpClient {
  const _IoTextPreviewHttpClient();

  @override
  Future<List<int>> getBytes(Uri uri, {required int maxBytes}) {
    return IoHttpReader.read(uri, maxBytes: maxBytes);
  }
}
