import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/http_reader.dart';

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
  String? _error;
  bool _truncated = false;
  bool _looksBinary = false;

  @override
  void initState() {
    super.initState();
    _load();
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

  Future<void> _load() async {
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(() => _error = 'No server selected');
      return;
    }
    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolvePassthroughUrl(serverId: serverId, path: widget.remotePath);
      final response = await readPreviewBytes(url);
      final bytes = response.length > maxTextPreviewBytes
          ? response.sublist(0, maxTextPreviewBytes)
          : response;
      if (!mounted) return;
      if (_containsBinaryBytes(bytes)) {
        setState(() {
          _looksBinary = true;
          _lines = const <String>[];
        });
        return;
      }
      final decoded = utf8.decode(bytes, allowMalformed: true);
      final lines = const LineSplitter().convert(decoded);
      setState(() {
        _lines = lines;
        _truncated = response.length > maxTextPreviewBytes;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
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
                child: _buildBody(context),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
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
    return Scrollbar(
      controller: _scrollController,
      child: SelectionArea(
        child: ListView.builder(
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
