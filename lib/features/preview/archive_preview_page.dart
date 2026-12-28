import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_icon_resolver.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Maximum number of decoded comic pages retained in RAM at once.
const int kArchiveComicPageCacheLimit = 8;

/// Lightweight UI model for one entry inside a remote ZIP/CBZ archive.
@immutable
class ArchiveItemView {
  /// Creates an entry view.
  const ArchiveItemView({
    required this.name,
    required this.isDir,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.compressionMethod,
  });

  /// Path inside the archive.
  final String name;

  /// Whether this entry is a folder.
  final bool isDir;

  /// Compressed byte count.
  final int compressedSize;

  /// Uncompressed byte count.
  final int uncompressedSize;

  /// ZIP compression method (`0` = STORE, `8` = DEFLATE).
  final int compressionMethod;

  /// Whether this entry is a supported comic/image page (excluding macOS
  /// AppleDouble `._*` and `__MACOSX/` resource-fork metadata junk).
  bool get isImage {
    if (isDir) return false;
    final lower = name.toLowerCase().replaceAll('\\', '/');
    if (lower.startsWith('__macosx/') || lower.contains('/__macosx/')) {
      return false;
    }
    final base = lower.contains('/')
        ? lower.substring(lower.lastIndexOf('/') + 1)
        : lower;
    if (base.startsWith('._')) return false;
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp');
  }

  /// Compression label.
  String get methodLabel => switch (compressionMethod) {
    0 => 'STORE',
    8 => 'DEFLATE',
    _ => 'M$compressionMethod',
  };

  /// Localized human-readable compression label without ZIP spec jargon.
  String localizedMethodLabel(AppLocalizations l10n) =>
      switch (compressionMethod) {
        0 => l10n.stored,
        8 => l10n.deflated,
        _ => l10n.method(compressionMethod),
      };
}

/// Live Riverpod-backed archive preview page that fetches remote ZIP/CBZ
/// entries over HTTP Range via [CoreRepository.peekArchive], extracts
/// individual entries via [CoreRepository.extractArchiveEntry], and offers
/// a memory-bounded Comic Page-by-Page Reader mode when the archive contains images.
class LiveArchivePreviewPage extends ConsumerStatefulWidget {
  /// Creates a live archive preview screen.
  const LiveArchivePreviewPage({
    required this.remotePath,
    required this.displayName,
    this.serverId,
    this.totalArchiveBytes = 0,
    super.key,
  });

  /// Virtual path of the remote archive.
  final String remotePath;

  /// Display name shown in the AppBar.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  /// Total size of the archive in bytes (optional metadata from file list).
  final int totalArchiveBytes;

  @override
  ConsumerState<LiveArchivePreviewPage> createState() =>
      _LiveArchivePreviewPageState();
}

class _LiveArchivePreviewPageState
    extends ConsumerState<LiveArchivePreviewPage> {
  List<ArchiveItemView>? _entries;
  String? _error;
  bool _loading = true;
  bool _comicMode = false;
  int _comicPageIndex = 0;
  bool _comicZoomed = false;
  int _loadGeneration = 0;
  PageController? _comicPageController;
  final Map<int, TransformationController> _comicTransforms =
      <int, TransformationController>{};

  /// Bounded LRU cache of extracted comic page bytes (capped at 8 pages).
  final LinkedHashMap<String, Uint8List> _pageCache =
      LinkedHashMap<String, Uint8List>();

  /// Deduplicates concurrent extractions for the same comic page.
  final Set<String> _inFlightPages = <String>{};

  /// Deduplicates concurrent single-entry extraction dialogs.
  final Set<String> _extractingEntries = <String>{};

  /// Tracks per-page extraction error messages so failed pages can be retried.
  final Map<String, String> _pageErrors = <String, String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_loadEntries(fromInitState: true));
  }

  @override
  void didUpdateWidget(covariant LiveArchivePreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remotePath != widget.remotePath ||
        oldWidget.serverId != widget.serverId ||
        oldWidget.displayName != widget.displayName) {
      _comicPageController?.dispose();
      _comicPageController = null;
      for (final ctrl in _comicTransforms.values) {
        ctrl.dispose();
      }
      _comicTransforms.clear();
      _pageCache.clear();
      _inFlightPages.clear();
      _extractingEntries.clear();
      _pageErrors.clear();
      _entries = null;
      _error = null;
      _loading = true;
      _comicMode = false;
      _comicPageIndex = 0;
      _comicZoomed = false;
      unawaited(_loadEntries(fromInitState: true));
    }
  }

  @override
  void dispose() {
    _comicPageController?.dispose();
    for (final ctrl in _comicTransforms.values) {
      ctrl.dispose();
    }
    _comicTransforms.clear();
    super.dispose();
  }

  PageController _ensureComicController(int initialPage) {
    final existing = _comicPageController;
    if (existing != null) return existing;
    final created = PageController(initialPage: initialPage);
    _comicPageController = created;
    return created;
  }

  TransformationController _comicTransformFor(int index) {
    return _comicTransforms.putIfAbsent(index, () {
      final ctrl = TransformationController();
      ctrl.addListener(() {
        if (!mounted || index != _comicPageIndex) return;
        final zoomed = ctrl.value.getMaxScaleOnAxis() > 1.01;
        if (zoomed != _comicZoomed) {
          setState(() => _comicZoomed = zoomed);
        }
      });
      return ctrl;
    });
  }

  void _goComicPage(int target, List<ArchiveItemView> imagePages) {
    if (imagePages.isEmpty) return;
    final clamped = target.clamp(0, imagePages.length - 1);
    if (clamped == _comicPageIndex) return;
    final ctrl = _comicPageController;
    if (ctrl != null && ctrl.hasClients) {
      if (MediaQuery.disableAnimationsOf(context)) {
        ctrl.jumpToPage(clamped);
      } else {
        unawaited(
          ctrl.animateToPage(
            clamped,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    } else {
      setState(() {
        _comicPageIndex = clamped;
        _comicZoomed =
            (_comicTransforms[clamped]?.value.getMaxScaleOnAxis() ?? 1.0) >
            1.01;
      });
      _ensureComicPageWindow(imagePages, clamped);
    }
  }

  Uint8List? _cacheGet(String entryName) {
    final existing = _pageCache.remove(entryName);
    if (existing != null) {
      _pageCache[entryName] = existing;
    }
    return existing;
  }

  void _cachePut(String entryName, Uint8List bytes) {
    _pageCache.remove(entryName);
    _pageCache[entryName] = bytes;
    while (_pageCache.length > kArchiveComicPageCacheLimit) {
      _pageCache.remove(_pageCache.keys.first);
    }
  }

  Future<void> _loadEntries({
    bool clearCache = false,
    bool fromInitState = false,
  }) async {
    final generation = ++_loadGeneration;
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      final err = ref.read(appLocalizationsProvider).noServerSelected;
      if (fromInitState) {
        _error = err;
        _loading = false;
      } else if (mounted) {
        setState(() {
          _error = err;
          _loading = false;
        });
      }
      return;
    }
    if (clearCache) {
      setState(() {
        _loading = true;
        _error = null;
        _pageCache.clear();
        _pageErrors.clear();
        _inFlightPages.clear();
      });
      try {
        await ref.read(coreRepositoryProvider).clearArchiveCache();
      } catch (error) {
        if (kDebugMode) {
          debugPrint('LiveArchivePreviewPage clearArchiveCache: $error');
        }
      }
    }
    try {
      final raw = await ref
          .read(coreRepositoryProvider)
          .peekArchive(serverId: serverId, remotePath: widget.remotePath);
      if (generation != _loadGeneration || !mounted) return;
      final nextEntries = <ArchiveItemView>[
        for (final item in raw)
          ArchiveItemView(
            name: item.name,
            isDir: item.isDir,
            compressedSize: item.compressedSize,
            uncompressedSize: item.uncompressedSize,
            compressionMethod: item.compressionMethod,
          ),
      ];
      final nextImages = nextEntries
          .where((e) => e.isImage)
          .toList(growable: false);
      final nextSafeIdx = nextImages.isEmpty
          ? 0
          : _comicPageIndex.clamp(0, nextImages.length - 1);
      setState(() {
        _entries = nextEntries;
        _comicPageIndex = nextSafeIdx;
        _comicZoomed = false;
        _loading = false;
      });
      if (_comicMode && nextImages.isNotEmpty) {
        final ctrl = _comicPageController;
        if (ctrl != null && ctrl.hasClients) {
          ctrl.jumpToPage(nextSafeIdx);
        }
        _ensureComicPageWindow(nextImages, nextSafeIdx);
      }
    } catch (error) {
      if (generation != _loadGeneration || !mounted) return;
      final l10n = ref.read(appLocalizationsProvider);
      setState(() {
        _error = formatCoreError(
          error,
          l10n,
          isLocal: serverId == kLocalServerId,
        );
        _loading = false;
      });
    }
  }

  Future<Uint8List?> _loadComicPage(String entryName) async {
    final cached = _cacheGet(entryName);
    if (cached != null) return cached;
    if (_inFlightPages.contains(entryName)) return null;
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) return null;

    final generation = _loadGeneration;
    _inFlightPages.add(entryName);
    _pageErrors.remove(entryName);
    try {
      final bytes = await ref
          .read(coreRepositoryProvider)
          .extractArchiveEntry(
            serverId: serverId,
            remotePath: widget.remotePath,
            entryName: entryName,
          );
      if (generation != _loadGeneration || !mounted) return null;
      setState(() {
        _cachePut(entryName, bytes);
      });
      return bytes;
    } catch (error) {
      if (generation != _loadGeneration || !mounted) return null;
      final l10n = ref.read(appLocalizationsProvider);
      setState(
        () => _pageErrors[entryName] = formatCoreError(
          error,
          l10n,
          isLocal: serverId == kLocalServerId,
        ),
      );
      return null;
    } finally {
      if (generation == _loadGeneration) {
        _inFlightPages.remove(entryName);
      }
    }
  }

  void _ensureComicPageWindow(List<ArchiveItemView> imagePages, int index) {
    if (imagePages.isEmpty) return;
    final safeIdx = index.clamp(0, imagePages.length - 1);
    unawaited(_loadComicPage(imagePages[safeIdx].name));
    if (safeIdx + 1 < imagePages.length) {
      unawaited(_loadComicPage(imagePages[safeIdx + 1].name));
    }
  }

  Future<void> _extractAndPreview(ArchiveItemView item) async {
    if (!_extractingEntries.add(item.name)) return;
    final serverId = widget.serverId ?? ref.read(activeServerIdProvider);
    if (serverId == null) {
      _extractingEntries.remove(item.name);
      return;
    }
    final generation = _loadGeneration;
    try {
      final bytes = await ref
          .read(coreRepositoryProvider)
          .extractArchiveEntry(
            serverId: serverId,
            remotePath: widget.remotePath,
            entryName: item.name,
          );
      if (generation != _loadGeneration || !mounted) return;
      await _showExtractedDialog(item, bytes);
    } catch (error) {
      if (generation != _loadGeneration || !mounted) return;
      final strings = ref.read(appLocalizationsProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.extractFailed(
              formatCoreError(
                error,
                strings,
                isLocal: serverId == kLocalServerId,
              ),
            ),
          ),
        ),
      );
    } finally {
      if (generation == _loadGeneration) {
        _extractingEntries.remove(item.name);
      }
    }
  }

  static const int _maxExtractedTextPreviewBytes = 256 * 1024;

  static bool _looksBinaryPayload(Uint8List bytes) {
    if (bytes.length >= 2 &&
        ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
            (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
      return false;
    }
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

  static String _decodeExtractedText(List<int> slice) {
    if (slice.length >= 2 && slice[0] == 0xFF && slice[1] == 0xFE) {
      final len = (slice.length - 2) ~/ 2;
      final units = List<int>.filled(len, 0);
      for (var i = 0; i < len; i++) {
        units[i] = slice[2 + i * 2] | (slice[3 + i * 2] << 8);
      }
      return String.fromCharCodes(units);
    }
    if (slice.length >= 2 && slice[0] == 0xFE && slice[1] == 0xFF) {
      final len = (slice.length - 2) ~/ 2;
      final units = List<int>.filled(len, 0);
      for (var i = 0; i < len; i++) {
        units[i] = (slice[2 + i * 2] << 8) | slice[3 + i * 2];
      }
      return String.fromCharCodes(units);
    }
    final start =
        (slice.length >= 3 &&
            slice[0] == 0xEF &&
            slice[1] == 0xBB &&
            slice[2] == 0xBF)
        ? 3
        : 0;
    return utf8.decode(
      start == 0 ? slice : slice.sublist(start),
      allowMalformed: true,
    );
  }

  Future<void> _showExtractedDialog(ArchiveItemView item, Uint8List bytes) {
    final strings = ref.read(appLocalizationsProvider);
    final isBinary = !item.isImage && _looksBinaryPayload(bytes);
    final isTruncatedText =
        !item.isImage &&
        !isBinary &&
        bytes.length > _maxExtractedTextPreviewBytes;
    final previewText = (item.isImage || isBinary)
        ? null
        : _decodeExtractedText(
            isTruncatedText
                ? bytes.sublist(0, _maxExtractedTextPreviewBytes)
                : bytes,
          );
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 480,
          child: item.isImage
              ? Image.memory(
                  bytes,
                  cacheWidth: 960,
                  fit: BoxFit.contain,
                  semanticLabel: item.name,
                  errorBuilder: (_, _, _) => Text(
                    strings.extractedImagePreviewUnavailable(
                      formatFileSize(bytes.length),
                    ),
                  ),
                )
              : isBinary
              ? Text(
                  strings.archiveBinaryEntryNotice(
                    formatFileSize(bytes.length),
                  ),
                )
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isTruncatedText)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            strings.showingFirst256KbOf(
                              formatFileSize(bytes.length),
                            ),
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                      SelectableText(previewText!),
                    ],
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(strings.close),
          ),
        ],
      ),
    );
  }

  Widget _wrapEsc(
    BuildContext context,
    List<ArchiveItemView> imagePages,
    Widget child,
  ) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_comicMode) {
            setState(() {
              _comicMode = false;
              _comicZoomed = false;
            });
          } else {
            Navigator.of(context).maybePop();
          }
        },
        if (_comicMode &&
            imagePages.isNotEmpty) ...<ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
            if (!_comicZoomed && _comicPageIndex > 0) {
              _goComicPage(_comicPageIndex - 1, imagePages);
            }
          },
          const SingleActivator(LogicalKeyboardKey.pageUp): () {
            if (_comicPageIndex > 0) {
              _goComicPage(_comicPageIndex - 1, imagePages);
            }
          },
          const SingleActivator(LogicalKeyboardKey.arrowRight): () {
            if (!_comicZoomed && _comicPageIndex + 1 < imagePages.length) {
              _goComicPage(_comicPageIndex + 1, imagePages);
            }
          },
          const SingleActivator(LogicalKeyboardKey.pageDown): () {
            if (_comicPageIndex + 1 < imagePages.length) {
              _goComicPage(_comicPageIndex + 1, imagePages);
            }
          },
        },
      },
      child: Focus(autofocus: true, child: child),
    );
  }

  Widget _buildComicScaffold(
    BuildContext context, {
    required String title,
    required AppLocalizations strings,
    required List<ArchiveItemView> imagePages,
  }) {
    final safeIdx = _comicPageIndex.clamp(0, imagePages.length - 1);
    final pageCtrl = _ensureComicController(safeIdx);
    return Scaffold(
      backgroundColor: CinemaPalette.backdrop,
      appBar: AppBar(
        title: Text('$title · ${safeIdx + 1}/${imagePages.length}'),
        actions: [
          IconButton(
            tooltip: strings.refresh,
            onPressed: () => unawaited(_loadEntries(clearCache: true)),
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: strings.archiveListView,
            onPressed: () => setState(() {
              _comicMode = false;
              _comicZoomed = false;
            }),
            icon: const Icon(Icons.view_list_outlined),
          ),
        ],
      ),
      body: Stack(
        children: [
          PageView.builder(
            controller: pageCtrl,
            physics: _comicZoomed
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            itemCount: imagePages.length,
            onPageChanged: (index) {
              setState(() {
                _comicPageIndex = index;
                _comicZoomed =
                    (_comicTransforms[index]?.value.getMaxScaleOnAxis() ??
                        1.0) >
                    1.01;
              });
              _ensureComicPageWindow(imagePages, index);
            },
            itemBuilder: (ctx, index) => _buildComicPageItem(
              ctx,
              index: index,
              imagePages: imagePages,
              strings: strings,
            ),
          ),
          if (imagePages.length > 1 && safeIdx > 0 && !_comicZoomed)
            Positioned(
              left: 12,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filledTonal(
                  tooltip: strings.previousPage,
                  onPressed: () => _goComicPage(safeIdx - 1, imagePages),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
              ),
            ),
          if (imagePages.length > 1 &&
              safeIdx + 1 < imagePages.length &&
              !_comicZoomed)
            Positioned(
              right: 12,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filledTonal(
                  tooltip: strings.nextPage,
                  onPressed: () => _goComicPage(safeIdx + 1, imagePages),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildComicPageItem(
    BuildContext context, {
    required int index,
    required List<ArchiveItemView> imagePages,
    required AppLocalizations strings,
  }) {
    final item = imagePages[index];
    final bytes = _pageCache[item.name];
    final err = _pageErrors[item.name];
    if (err != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              err,
              style: const TextStyle(color: CinemaPalette.textSecondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => unawaited(_loadComicPage(item.name)),
              child: Text(strings.retry),
            ),
          ],
        ),
      );
    }
    if (bytes == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final widthPx =
        MediaQuery.sizeOf(context).width *
        MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = widthPx.round().clamp(1080, 2560);
    return InteractiveViewer(
      transformationController: _comicTransformFor(index),
      minScale: 0.7,
      maxScale: 4,
      child: Center(
        child: Image.memory(
          bytes,
          cacheWidth: cacheWidth,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          semanticLabel: '${index + 1}/${imagePages.length} ${item.name}',
          errorBuilder: (_, _, _) => Text(
            strings.page(index + 1, item.name, formatFileSize(bytes.length)),
            style: const TextStyle(color: CinemaPalette.textSecondary),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final effectiveServerId =
        widget.serverId ?? ref.watch(activeServerIdProvider);
    final isLocal = effectiveServerId == kLocalServerId;
    final title = widget.displayName.isEmpty
        ? widget.remotePath
        : widget.displayName;
    final entries = _entries ?? const <ArchiveItemView>[];
    final imagePages = entries.where((e) => e.isImage).toList(growable: false);

    if (_loading) {
      return _wrapEsc(
        context,
        imagePages,
        Scaffold(
          appBar: AppBar(title: Text(title)),
          body: const Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (_error != null) {
      return _wrapEsc(
        context,
        imagePages,
        Scaffold(
          appBar: AppBar(title: Text(title)),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(_error!, textAlign: TextAlign.center),
            ),
          ),
        ),
      );
    }
    if (_comicMode && imagePages.isNotEmpty) {
      return _wrapEsc(
        context,
        imagePages,
        _buildComicScaffold(
          context,
          title: title,
          strings: strings,
          imagePages: imagePages,
        ),
      );
    }

    final computedTotal = widget.totalArchiveBytes > 0
        ? widget.totalArchiveBytes
        : entries.fold<int>(0, (acc, e) => acc + e.compressedSize);
    return _wrapEsc(
      context,
      imagePages,
      ArchivePreviewPage(
        archiveName: title,
        totalArchiveBytes: computedTotal,
        entries: entries,
        strings: strings,
        isLocal: isLocal,
        onExtractEntry: _extractAndPreview,
        onRefresh: () => unawaited(_loadEntries(clearCache: true)),
        onOpenComicReader: imagePages.isNotEmpty
            ? () {
                _comicPageController?.dispose();
                _comicPageController = PageController(initialPage: 0);
                setState(() {
                  _comicMode = true;
                  _comicPageIndex = 0;
                  _comicZoomed = false;
                });
                _ensureComicPageWindow(imagePages, 0);
              }
            : null,
      ),
    );
  }
}

/// Online HTTP Range ZIP / CBZ Archive Peeker screen.
///
/// Displays the Central Directory entries fetched via a single 64 KiB tail
/// Range request without downloading the whole archive.
class ArchivePreviewPage extends StatelessWidget {
  /// Creates the archive preview page.
  const ArchivePreviewPage({
    required this.archiveName,
    required this.totalArchiveBytes,
    required this.entries,
    this.tailBytesRead = 65536,
    this.strings,
    this.isLocal = false,
    this.onExtractEntry,
    this.onOpenComicReader,
    this.onRefresh,
    super.key,
  });

  /// Display name of the `.zip` / `.cbz` file.
  final String archiveName;

  /// Total remote size of the archive in bytes.
  final int totalArchiveBytes;

  /// Entries parsed from the ZIP Central Directory.
  final List<ArchiveItemView> entries;

  /// Number of tail bytes transferred to peek the index.
  final int tailBytesRead;

  /// Optional localized strings (falls back to ambient locale when omitted).
  final AppLocalizations? strings;

  /// Whether the archive is opened from local disk (hides network savings banner).
  final bool isLocal;

  /// Called when the user requests on-demand extraction of one entry.
  final ValueChanged<ArchiveItemView>? onExtractEntry;

  /// Optional callback to open continuous comic reader mode for image archives.
  final VoidCallback? onOpenComicReader;

  /// Optional callback bypassing archive cache and re-peeking the remote archive.
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final resolvedStrings = strings ?? context.l10n;
    final fileCount = entries.where((e) => !e.isDir).length;
    final savedRatio = totalArchiveBytes > tailBytesRead
        ? ((1 - (tailBytesRead / totalArchiveBytes)) * 100).clamp(0.0, 99.9)
        : 0.0;
    final savedPct = savedRatio.toStringAsFixed(1);
    final showNetworkSavingsBanner = !isLocal && savedRatio > 0.1;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(archiveName, style: theme.textTheme.titleMedium),
            Text(
              isLocal
                  ? resolvedStrings.localArchiveFiles(
                      fileCount,
                      formatFileSize(totalArchiveBytes),
                    )
                  : resolvedStrings.onlinePeekFiles(
                      fileCount,
                      formatFileSize(totalArchiveBytes),
                    ),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          if (onRefresh != null)
            IconButton(
              tooltip: resolvedStrings.refresh,
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          if (onOpenComicReader != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton.icon(
                onPressed: onOpenComicReader,
                icon: const Icon(Icons.auto_stories_outlined, size: 18),
                label: Text(resolvedStrings.comicMode),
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
              child: Column(
                children: [
                  if (showNetworkSavingsBanner) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      color: scheme.primaryContainer.withValues(alpha: 0.3),
                      child: Row(
                        children: [
                          Icon(Icons.bolt, size: 18, color: scheme.primary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              resolvedStrings
                                  .directoryIndexedUsingOnlyBandwidth(
                                    formatFileSize(tailBytesRead),
                                    savedPct,
                                  ),
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                  ],
                  Expanded(
                    child: ListView.builder(
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final item = entries[index];
                        final isImage = item.isImage;
                        final iconSpec = resolveFileIcon(
                          fileType: FileType.other,
                          fileName: item.name,
                          isDir: item.isDir,
                        );
                        return DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: theme.dividerColor,
                                width: 0.5,
                              ),
                            ),
                          ),
                          child: ListTile(
                            dense: true,
                            leading: Icon(
                              iconSpec.icon,
                              size: 20,
                              color: iconSpec.resolveColor(scheme),
                            ),
                            title: Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: item.isDir
                                ? null
                                : Text(
                                    '${formatFileSize(item.uncompressedSize)}  ·  '
                                    '${item.localizedMethodLabel(resolvedStrings)} (${formatFileSize(item.compressedSize)})',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                            trailing: item.isDir
                                ? null
                                : TextButton.icon(
                                    onPressed: () => onExtractEntry?.call(item),
                                    icon: Icon(
                                      isImage
                                          ? Icons.visibility_outlined
                                          : Icons.download,
                                      size: 16,
                                    ),
                                    label: Text(
                                      isImage
                                          ? resolvedStrings.peek
                                          : resolvedStrings.extract,
                                    ),
                                  ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
