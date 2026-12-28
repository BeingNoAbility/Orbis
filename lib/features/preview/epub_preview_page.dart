import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:orbis/features/preview/epub_parser.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Maximum number of parsed EPUB chapters retained in RAM at once.
const int kEpubChapterCacheLimit = 8;

/// Eye-care color presets for [EpubPreviewPage].
enum EpubReaderTheme {
  /// Clean daylight paper.
  light(
    bg: EpubReaderPalettes.dayBg,
    panel: EpubReaderPalettes.dayPanel,
    text: EpubReaderPalettes.dayText,
    muted: EpubReaderPalettes.dayMuted,
    quoteBg: EpubReaderPalettes.dayQuoteBg,
    accent: EpubReaderPalettes.dayAccent,
    isDark: false,
  ),

  /// Warm sepia paper.
  sepia(
    bg: EpubReaderPalettes.sepiaBg,
    panel: EpubReaderPalettes.sepiaPanel,
    text: EpubReaderPalettes.sepiaText,
    muted: EpubReaderPalettes.sepiaMuted,
    quoteBg: EpubReaderPalettes.sepiaQuoteBg,
    accent: EpubReaderPalettes.sepiaAccent,
    isDark: false,
  ),

  /// Low-glare obsidian night mode.
  dark(
    bg: EpubReaderPalettes.nightBg,
    panel: EpubReaderPalettes.nightPanel,
    text: EpubReaderPalettes.nightText,
    muted: EpubReaderPalettes.nightMuted,
    quoteBg: EpubReaderPalettes.nightQuoteBg,
    accent: EpubReaderPalettes.nightAccent,
    isDark: true,
  );

  const EpubReaderTheme({
    required this.bg,
    required this.panel,
    required this.text,
    required this.muted,
    required this.quoteBg,
    required this.accent,
    required this.isDark,
  });

  final Color bg;
  final Color panel;
  final Color text;
  final Color muted;
  final Color quoteBg;
  final Color accent;
  final bool isDark;
}

/// Zero-download HTTP Range streaming EPUB reader powered by Rust's
/// `peekArchive` + `extractArchiveEntry` ZIP engine and pure-Dart XHTML parsing.
class EpubPreviewPage extends ConsumerStatefulWidget {
  /// Creates an EPUB reader screen.
  const EpubPreviewPage({
    required this.remotePath,
    required this.displayName,
    this.serverId,
    super.key,
  });

  /// Virtual path of the remote `.epub` file.
  final String remotePath;

  /// Display filename fallback shown before metadata loads.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  @override
  ConsumerState<EpubPreviewPage> createState() => _EpubPreviewPageState();
}

class _EpubPreviewPageState extends ConsumerState<EpubPreviewPage> {
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'orbis-epub-reader');

  /// Exact zip entry name lookup (`lowercasePath -> exactArchiveName`).
  final Map<String, String> _archiveEntryNames = <String, String>{};

  /// Bounded 8-chapter LRU cache of parsed chapter blocks.
  final LinkedHashMap<String, List<EpubTextBlock>> _chapterCache =
      LinkedHashMap<String, List<EpubTextBlock>>();

  CoreRepository? _repository;
  String? _serverId;
  EpubBookMetadata? _book;
  int _chapterIndex = 0;
  int _bookGeneration = 0;
  int _chapterSeq = 0;
  List<EpubTextBlock>? _activeBlocks;
  bool _loadingBook = true;
  bool _loadingChapter = false;
  String? _error;

  EpubReaderTheme? _readerTheme;
  double _fontSize = 18.0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadBook(fromInitState: true));
  }

  @override
  void didUpdateWidget(covariant EpubPreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remotePath != widget.remotePath ||
        oldWidget.serverId != widget.serverId ||
        oldWidget.displayName != widget.displayName) {
      _persistChapterProgress(remotePathOverride: oldWidget.remotePath);
      _bookGeneration += 1;
      _chapterSeq += 1;
      _archiveEntryNames.clear();
      _chapterCache.clear();
      _book = null;
      _activeBlocks = null;
      _chapterIndex = 0;
      _loadingBook = true;
      _loadingChapter = false;
      _error = null;
      unawaited(_loadBook(fromInitState: true));
    }
  }

  @override
  void dispose() {
    _persistChapterProgress();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  EpubReaderTheme _effectiveTheme(BuildContext context) {
    return _readerTheme ??
        (Theme.of(context).brightness == Brightness.dark
            ? EpubReaderTheme.dark
            : EpubReaderTheme.sepia);
  }

  List<EpubTextBlock>? _cacheGet(String zipPath) {
    final existing = _chapterCache.remove(zipPath);
    if (existing != null) {
      _chapterCache[zipPath] = existing;
    }
    return existing;
  }

  void _cachePut(String zipPath, List<EpubTextBlock> blocks) {
    _chapterCache.remove(zipPath);
    _chapterCache[zipPath] = blocks;
    while (_chapterCache.length > kEpubChapterCacheLimit) {
      _chapterCache.remove(_chapterCache.keys.first);
    }
  }

  String? _resolveExactEntry(String candidatePath) {
    final clean = candidatePath.startsWith('/')
        ? candidatePath.substring(1)
        : candidatePath;
    return _archiveEntryNames[clean.toLowerCase()];
  }

  Future<String> _extractUtf8(String serverId, String archiveEntry) async {
    final bytes = await ref
        .read(coreRepositoryProvider)
        .extractArchiveEntry(
          serverId: serverId,
          remotePath: widget.remotePath,
          entryName: archiveEntry,
        );
    return utf8.decode(bytes, allowMalformed: true);
  }

  Future<void> _loadBook({bool fromInitState = false}) async {
    final generation = ++_bookGeneration;
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      final err = ref.read(appLocalizationsProvider).noServerSelectedError;
      if (fromInitState) {
        _error = err;
        _loadingBook = false;
      } else if (mounted) {
        setState(() {
          _error = err;
          _loadingBook = false;
        });
      }
      return;
    }

    try {
      final repo = ref.read(coreRepositoryProvider);
      _repository = repo;
      _serverId = serverId;
      final entries = await repo.peekArchive(
        serverId: serverId,
        remotePath: widget.remotePath,
      );
      if (generation != _bookGeneration || !mounted) return;

      _archiveEntryNames.clear();
      String? fallbackOpf;
      for (final e in entries) {
        if (e.isDir) continue;
        final key = e.name.startsWith('/') ? e.name.substring(1) : e.name;
        _archiveEntryNames[key.toLowerCase()] = e.name;
        if (fallbackOpf == null && key.toLowerCase().endsWith('.opf')) {
          fallbackOpf = e.name;
        }
      }

      String? opfEntry;
      final containerEntry = _resolveExactEntry('META-INF/container.xml');
      if (containerEntry != null) {
        final containerXml = await _extractUtf8(serverId, containerEntry);
        final rootfile = parseContainerRootfile(containerXml);
        if (rootfile != null) {
          opfEntry = _resolveExactEntry(rootfile) ?? rootfile;
        }
      }
      opfEntry ??= fallbackOpf;

      if (opfEntry == null) {
        throw StateError('Valid OPF package not found inside EPUB archive.');
      }

      final opfXml = await _extractUtf8(serverId, opfEntry);
      if (generation != _bookGeneration || !mounted) return;
      var metadata = parseOpfPackage(opfXml, opfEntry);
      metadata = await _enrichTocTitles(serverId, metadata);
      if (generation != _bookGeneration || !mounted) return;

      if (metadata.chapters.isEmpty) {
        throw StateError('No readable XHTML chapters found in EPUB spine.');
      }

      final initialChapter = await _restoreSavedChapter(
        repo,
        serverId: serverId,
        chapterCount: metadata.chapters.length,
      );
      if (generation != _bookGeneration || !mounted) return;
      setState(() {
        _book = metadata;
        _chapterIndex = initialChapter;
        _loadingBook = false;
      });
      await _openChapter(initialChapter);
    } catch (error) {
      if (generation != _bookGeneration || !mounted) return;
      final l10n = ref.read(appLocalizationsProvider);
      setState(() {
        _error = formatCoreError(
          error,
          l10n,
          isLocal: serverId == kLocalServerId,
        );
        _loadingBook = false;
      });
    }
  }

  Future<EpubBookMetadata> _enrichTocTitles(
    String serverId,
    EpubBookMetadata metadata,
  ) async {
    Map<String, String> tocTitles = const <String, String>{};
    final navEntry = metadata.navZipPath != null
        ? _resolveExactEntry(metadata.navZipPath!)
        : null;
    final ncxEntry = metadata.tocZipPath != null
        ? _resolveExactEntry(metadata.tocZipPath!)
        : null;
    if (navEntry != null) {
      try {
        final navXml = await _extractUtf8(serverId, navEntry);
        tocTitles = parseTocTitles(navXml, metadata.navZipPath!);
      } catch (error) {
        _logNonFatal('parse EPUB3 NAV TOC', error);
      }
    }
    if (tocTitles.isEmpty && ncxEntry != null) {
      try {
        final ncxXml = await _extractUtf8(serverId, ncxEntry);
        tocTitles = parseTocTitles(ncxXml, metadata.tocZipPath!);
      } catch (error) {
        _logNonFatal('parse EPUB2 NCX TOC', error);
      }
    }
    if (tocTitles.isEmpty) return metadata;
    final enrichedChapters = List<EpubChapterRef>.unmodifiable(<EpubChapterRef>[
      for (final ch in metadata.chapters)
        if ((tocTitles[ch.zipPath] ?? tocTitles[ch.href]) case final nextTitle?)
          ch.withTitle(nextTitle)
        else
          ch,
    ]);
    return EpubBookMetadata(
      title: metadata.title,
      author: metadata.author,
      opfPath: metadata.opfPath,
      chapters: enrichedChapters,
      tocZipPath: metadata.tocZipPath,
      navZipPath: metadata.navZipPath,
    );
  }

  Future<int> _restoreSavedChapter(
    CoreRepository repo, {
    required String serverId,
    required int chapterCount,
  }) async {
    try {
      final saved = await repo.getPlaybackProgress(
        serverId: serverId,
        remotePath: widget.remotePath,
      );
      if (saved != null && saved.positionMs >= 0) {
        return saved.positionMs.clamp(0, chapterCount - 1);
      }
    } catch (error) {
      _logNonFatal('restore saved EPUB chapter', error);
    }
    return 0;
  }

  Future<List<EpubTextBlock>> _parseChapterBlocks(String xhtml) {
    if (xhtml.length < 32 * 1024) {
      return Future<List<EpubTextBlock>>.value(parseXhtmlToBlocks(xhtml));
    }
    return Isolate.run(() => parseXhtmlToBlocks(xhtml));
  }

  Future<void> _openChapter(int index) async {
    final book = _book;
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (book == null || serverId == null) return;
    final generation = _bookGeneration;
    final seq = ++_chapterSeq;
    final safeIdx = index.clamp(0, book.chapters.length - 1);
    final chapter = book.chapters[safeIdx];

    final cached = _cacheGet(chapter.zipPath);
    if (cached != null) {
      setState(() {
        _chapterIndex = safeIdx;
        _activeBlocks = cached;
        _loadingChapter = false;
        _error = null;
      });
      _scrollToTop();
      _persistChapterProgress();
      unawaited(_prefetchNext(serverId, book, safeIdx + 1, generation));
      return;
    }

    setState(() {
      _chapterIndex = safeIdx;
      _loadingChapter = true;
      _error = null;
    });

    try {
      final exactName = _resolveExactEntry(chapter.zipPath) ?? chapter.zipPath;
      final xhtml = await _extractUtf8(serverId, exactName);
      final blocks = await _parseChapterBlocks(xhtml);
      if (generation != _bookGeneration || !mounted || seq != _chapterSeq) {
        return;
      }
      _cachePut(chapter.zipPath, blocks);
      setState(() {
        _activeBlocks = blocks;
        _loadingChapter = false;
      });
      _scrollToTop();
      _persistChapterProgress();
      unawaited(_prefetchNext(serverId, book, safeIdx + 1, generation));
    } catch (error) {
      if (generation != _bookGeneration || !mounted || seq != _chapterSeq) {
        return;
      }
      final l10n = ref.read(appLocalizationsProvider);
      setState(() {
        _error = formatCoreError(
          error,
          l10n,
          isLocal: serverId == kLocalServerId,
        );
        _loadingChapter = false;
      });
    }
  }

  Future<void> _prefetchNext(
    String serverId,
    EpubBookMetadata book,
    int nextIndex,
    int generation,
  ) async {
    if (nextIndex < 0 || nextIndex >= book.chapters.length) return;
    final next = book.chapters[nextIndex];
    if (_chapterCache.containsKey(next.zipPath)) return;
    try {
      final exactName = _resolveExactEntry(next.zipPath) ?? next.zipPath;
      final xhtml = await _extractUtf8(serverId, exactName);
      final blocks = await _parseChapterBlocks(xhtml);
      if (generation != _bookGeneration || !mounted) return;
      _cachePut(next.zipPath, blocks);
    } catch (error) {
      _logNonFatal('prefetch next chapter', error);
    }
  }

  void _logNonFatal(String label, Object error) {
    if (kDebugMode) {
      debugPrint('EpubPreviewPage [$label]: $error');
    }
  }

  void _scrollToTop() {
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  void _scrollBy(double delta) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final target = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    _scrollController.jumpTo(target);
  }

  void _persistChapterProgress({String? remotePathOverride}) {
    final book = _book;
    final serverId = _serverId;
    final repo = _repository;
    if (book == null ||
        serverId == null ||
        repo == null ||
        book.chapters.isEmpty) {
      return;
    }
    unawaited(
      repo
          .savePlaybackProgress(
            PlaybackProgress(
              serverId: serverId,
              remotePath: remotePathOverride ?? widget.remotePath,
              positionMs: _chapterIndex,
              durationMs: book.chapters.length,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          )
          .catchError((Object error) {
            _logNonFatal('save EPUB progress', error);
          }),
    );
  }

  void _goPrevChapter() {
    if (_chapterIndex > 0 && !_loadingChapter) {
      unawaited(_openChapter(_chapterIndex - 1));
    }
  }

  void _goNextChapter() {
    final book = _book;
    if (book != null &&
        _chapterIndex + 1 < book.chapters.length &&
        !_loadingChapter) {
      unawaited(_openChapter(_chapterIndex + 1));
    }
  }

  void _cycleTheme(BuildContext context) {
    final current = _effectiveTheme(context);
    const order = EpubReaderTheme.values;
    final next = order[(order.indexOf(current) + 1) % order.length];
    setState(() => _readerTheme = next);
  }

  void _adjustFontSize(double delta) {
    setState(() {
      _fontSize = (_fontSize + delta).clamp(15.0, 26.0);
    });
  }

  Future<void> _showTocSheet(BuildContext context, EpubReaderTheme palette) {
    final book = _book;
    if (book == null) return Future<void>.value();
    final l10n = ref.read(appLocalizationsProvider);
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 16, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.menu_book_rounded,
                      color: palette.text,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            book.title.isNotEmpty
                                ? book.title
                                : widget.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.text,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            book.author.isNotEmpty
                                ? '${book.author} · ${book.chapters.length} ${l10n.chapters}'
                                : '${book.chapters.length} ${l10n.chapters}',
                            style: TextStyle(
                              color: palette.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.close,
                      onPressed: () => Navigator.of(sheetCtx).pop(),
                      icon: Icon(Icons.close_rounded, color: palette.muted),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemExtent: 44,
                  itemCount: book.chapters.length,
                  itemBuilder: (_, idx) {
                    final ch = book.chapters[idx];
                    final active = idx == _chapterIndex;
                    return ListTile(
                      dense: true,
                      autofocus: active,
                      leading: Text(
                        '${idx + 1}',
                        style: TextStyle(
                          color: active ? palette.accent : palette.muted,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      title: Text(
                        ch.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? palette.accent : palette.text,
                          fontWeight: active
                              ? FontWeight.w700
                              : FontWeight.w400,
                        ),
                      ),
                      trailing: active
                          ? Icon(
                              Icons.bookmark_rounded,
                              color: palette.accent,
                              size: 18,
                            )
                          : null,
                      onTap: () {
                        Navigator.of(sheetCtx).pop();
                        unawaited(_openChapter(idx));
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final palette = _effectiveTheme(context);
    final book = _book;
    final bookTitle = (book != null && book.title.isNotEmpty)
        ? book.title
        : (widget.displayName.isEmpty ? widget.remotePath : widget.displayName);
    final currentChapterTitle =
        (book != null &&
            _chapterIndex >= 0 &&
            _chapterIndex < book.chapters.length)
        ? book.chapters[_chapterIndex].title
        : '';

    final themeName = switch (palette) {
      EpubReaderTheme.light => strings.light,
      EpubReaderTheme.sepia => strings.sepia,
      EpubReaderTheme.dark => strings.dark,
    };

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _scrollBy(-140),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _scrollBy(140),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): _goPrevChapter,
        const SingleActivator(LogicalKeyboardKey.pageUp): _goPrevChapter,
        const SingleActivator(LogicalKeyboardKey.arrowRight): _goNextChapter,
        const SingleActivator(LogicalKeyboardKey.pageDown): _goNextChapter,
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        child: Scaffold(
          backgroundColor: palette.bg,
          appBar: AppBar(
            backgroundColor: palette.panel,
            foregroundColor: palette.text,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  bookTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (currentChapterTitle.isNotEmpty)
                  Text(
                    currentChapterTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.muted, fontSize: 11),
                  ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: strings.decreaseFontSize,
                onPressed: _fontSize > 15.0
                    ? () => _adjustFontSize(-1.5)
                    : null,
                icon: const Icon(Icons.text_decrease_rounded, size: 20),
              ),
              IconButton(
                tooltip: strings.increaseFontSize,
                onPressed: _fontSize < 26.0 ? () => _adjustFontSize(1.5) : null,
                icon: const Icon(Icons.text_increase_rounded, size: 20),
              ),
              TextButton.icon(
                onPressed: () => _cycleTheme(context),
                icon: Icon(
                  palette.isDark
                      ? Icons.dark_mode_outlined
                      : Icons.light_mode_outlined,
                  size: 18,
                  color: palette.text,
                ),
                label: Text(
                  themeName,
                  style: TextStyle(color: palette.text, fontSize: 12),
                ),
              ),
              if (book != null)
                IconButton(
                  tooltip: strings.tableOfContents,
                  onPressed: () => unawaited(_showTocSheet(context, palette)),
                  icon: const Icon(Icons.menu_book_rounded, size: 20),
                ),
            ],
          ),
          body: _buildBody(context, palette, strings),
          bottomNavigationBar: book == null
              ? null
              : _buildBottomBar(context, palette, book, strings),
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    EpubReaderTheme palette,
    AppLocalizations l10n,
  ) {
    if (_loadingBook) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 14),
            Text(
              l10n.streamingEpubIndexViaHttp,
              style: TextStyle(color: palette.muted, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 36, color: palette.muted),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.text),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () {
                  if (_book != null) {
                    unawaited(_openChapter(_chapterIndex));
                  } else {
                    setState(() {
                      _error = null;
                      _loadingBook = true;
                    });
                    unawaited(_loadBook());
                  }
                },
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(l10n.retry),
              ),
            ],
          ),
        ),
      );
    }

    if (_loadingChapter) {
      return const Center(child: CircularProgressIndicator());
    }

    final blocks = _activeBlocks ?? const <EpubTextBlock>[];
    if (blocks.isEmpty) {
      return Center(
        child: Text(
          l10n.thisChapterContainsNoReadable,
          style: TextStyle(color: palette.muted),
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: SelectionArea(
          child: ListView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 48),
            itemCount: blocks.length,
            itemBuilder: (_, index) =>
                _buildBlockWidget(blocks[index], palette),
          ),
        ),
      ),
    );
  }

  Widget _buildBlockWidget(EpubTextBlock block, EpubReaderTheme palette) {
    return switch (block.kind) {
      EpubBlockKind.heading1 => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 20),
        child: Text(
          block.text,
          style: TextStyle(
            color: palette.text,
            fontSize: _fontSize + 7,
            fontWeight: FontWeight.w800,
            height: 1.35,
          ),
        ),
      ),
      EpubBlockKind.heading2 => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 12),
        child: Text(
          block.text,
          style: TextStyle(
            color: palette.text,
            fontSize: _fontSize + 3,
            fontWeight: FontWeight.w700,
            height: 1.4,
          ),
        ),
      ),
      EpubBlockKind.quote => Container(
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: palette.quoteBg,
          borderRadius: BorderRadius.circular(8),
          border: Border(left: BorderSide(color: palette.accent, width: 3.5)),
        ),
        child: Text(
          block.text,
          style: TextStyle(
            color: palette.muted,
            fontSize: _fontSize - 0.5,
            fontStyle: FontStyle.italic,
            height: 1.7,
          ),
        ),
      ),
      EpubBlockKind.paragraph => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Text(
          block.text,
          style: TextStyle(
            color: palette.text,
            fontSize: _fontSize,
            height: 1.78,
          ),
        ),
      ),
    };
  }

  Widget _buildBottomBar(
    BuildContext context,
    EpubReaderTheme palette,
    EpubBookMetadata book,
    AppLocalizations l10n,
  ) {
    final total = book.chapters.length;
    final progress = total > 0 ? (_chapterIndex + 1) / total : 0.0;
    final hasPrev = _chapterIndex > 0;
    final hasNext = _chapterIndex + 1 < total;

    return Material(
      color: palette.panel,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(
              value: progress,
              minHeight: 2.5,
              backgroundColor: palette.muted.withValues(alpha: 0.16),
              valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: palette.text,
                      disabledForegroundColor: palette.muted.withValues(
                        alpha: 0.45,
                      ),
                    ),
                    onPressed: hasPrev ? _goPrevChapter : null,
                    icon: const Icon(Icons.chevron_left_rounded, size: 20),
                    label: Text(l10n.previous),
                  ),
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => unawaited(_showTocSheet(context, palette)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          l10n.chPx(
                            _chapterIndex + 1,
                            total,
                            _fontSize.round(),
                          ),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: palette.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: palette.text,
                      disabledForegroundColor: palette.muted.withValues(
                        alpha: 0.45,
                      ),
                    ),
                    onPressed: hasNext ? _goNextChapter : null,
                    icon: const Icon(Icons.chevron_right_rounded, size: 20),
                    label: Text(l10n.next),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
