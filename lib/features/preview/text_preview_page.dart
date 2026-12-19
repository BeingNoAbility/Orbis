import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/http_reader.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/features/preview/markdown_preview_view.dart';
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
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'text-preview-keys');
  List<String>? _lines;
  String? _rawText;
  ParsedMarkdownDocument? _parsedMarkdown;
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
    _isMarkdown =
        isMarkdownPath(widget.remotePath) || isMarkdownPath(widget.displayName);
    _renderMarkdown = _isMarkdown;
    _load();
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
      _effectiveServerId = null;
      _error = null;
      _truncated = false;
      _looksBinary = false;
      _isMarkdown =
          isMarkdownPath(widget.remotePath) ||
          isMarkdownPath(widget.displayName);
      _renderMarkdown = _isMarkdown;
      _load();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final target = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    _scrollController.jumpTo(target);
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

  Future<void> _load() async {
    final gen = ++_loadGeneration;
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(
        () => _error = ref.read(appStringsProvider).l10n.noServerSelectedError,
      );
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
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _effectiveServerId = serverId;
        _rawText = decoded;
        _lines = lines;
        _truncated = truncated;
        _parsedMarkdown = parsedMarkdown;
        if (_isMarkdown && parsedMarkdown == null) {
          _renderMarkdown = false;
        }
      });
    } catch (error) {
      if (!mounted || gen != _loadGeneration) return;
      setState(() => _error = error.toString());
    }
  }

  void _toggleMarkdownMode() {
    if (_scrollController.hasClients && _scrollController.offset != 0) {
      _scrollController.jumpTo(0);
    }
    setState(() => _renderMarkdown = !_renderMarkdown);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (_scrollController.offset != 0) {
        _scrollController.jumpTo(0);
      }
    });
  }

  Future<void> _handleMarkdownLinkTap(String rawHref) async {
    final trimmed = rawHref.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      return;
    }
    final strings = ref.read(appStringsProvider);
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
            ..showSnackBar(
              SnackBar(content: Text(strings.l10n.markdownLinkCopied)),
            );
        }
      case MarkdownTargetKind.localOrRemoteRelative:
        final targetPath = resolved.virtualPath!;
        await Clipboard.setData(ClipboardData(text: targetPath));
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('${strings.l10n.markdownLinkCopied}: $targetPath'),
            ),
          );
      case MarkdownTargetKind.blocked:
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(strings.l10n.markdownUnsafeLinkBlocked)),
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape) {
          Navigator.of(context).maybePop();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown) {
          _scrollBy(120);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowUp) {
          _scrollBy(-120);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.pageDown) {
          _scrollBy(420);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.pageUp) {
          _scrollBy(-420);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          leading: isTv
              ? ExcludeFocus(
                  child: IconButton(
                    tooltip: strings.back,
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back_rounded),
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
                child: Center(child: Text(strings.l10n.truncatedTo256Kb)),
              ),
            if (_isMarkdown &&
                _rawText != null &&
                !_looksBinary &&
                _parsedMarkdown != null)
              ExcludeFocus(
                excluding: isTv,
                child: IconButton(
                  key: const ValueKey<String>('markdown-mode-toggle'),
                  tooltip: _renderMarkdown
                      ? strings.l10n.markdownSourceView
                      : strings.l10n.markdownRenderedView,
                  onPressed: _toggleMarkdownMode,
                  icon: Icon(
                    _renderMarkdown
                        ? Icons.code_rounded
                        : Icons.article_outlined,
                  ),
                ),
              ),
          ],
        ),
        body: AppTheme.micaBackdrop(
          context,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(AppTheme.gutter),
              child: AppTheme.frostedPanel(
                context,
                borderRadius: AppTheme.radiusLg,
                child: _buildBody(context, isTv: isTv),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, {required bool isTv}) {
    final strings = ref.watch(appStringsProvider);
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
        resolvePassthroughUrl: (virtualPath) {
          if (effectiveServerId == null) {
            return Future<String>.error(
              StateError(strings.l10n.noServerSelectedError),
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
    return Scrollbar(
      controller: _scrollController,
      child: SelectionArea(
        child: ListView.builder(
          key: const ValueKey<String>('text-source-list'),
          controller: _scrollController,
          padding: const EdgeInsets.all(16),
          itemCount: lines.length,
          itemBuilder: (_, index) => Text(
            lines[index].isEmpty ? ' ' : lines[index],
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 13,
              height: 1.45,
            ),
          ),
        ),
      ),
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
