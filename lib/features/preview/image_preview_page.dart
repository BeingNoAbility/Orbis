import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Swipeable, zoomable image gallery preview served through the loopback proxy.
///
/// Features:
/// - Automatically discovers sibling images in the current directory.
/// - Disables outer [PageView] swiping while zoomed (`scale > 1.02`) so panning
///   a magnified image never conflicts with page flips.
/// - Double-tap anywhere to toggle between `1.0x` and `2.5x` centered on the tap.
/// - Adaptive high-resolution decoding (up to 3840px width while zoomed).
/// - Keyboard `Left`/`Right` flip, `+`/`-`/`0` zoom, `Esc` close.
/// - Direct Download and External Open / Share actions in the top bar.
class ImagePreviewPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const ImagePreviewPage({
    required this.remotePath,
    required this.displayName,
    this.serverId,
    super.key,
  });

  /// Virtual path of the initial image.
  final String remotePath;

  /// Name shown in the app bar.
  final String displayName;

  /// Optional explicit server ID (falls back to [activeServerIdProvider]).
  final String? serverId;

  @override
  ConsumerState<ImagePreviewPage> createState() => _ImagePreviewPageState();
}

class _ImagePreviewPageState extends ConsumerState<ImagePreviewPage> {
  static const double _doubleTapScale = 2.5;
  static const double _zoomThreshold = 1.02;

  List<FileEntry> _images = const <FileEntry>[];
  late PageController _pageController;
  final FocusNode _galleryFocusNode = FocusNode(debugLabel: 'image-gallery');
  final Map<int, String> _resolvedUrls = <int, String>{};
  final Map<int, String> _errors = <int, String>{};
  final Set<int> _inFlight = <int>{};
  final Map<int, TransformationController> _transformControllers =
      <int, TransformationController>{};
  int _currentIndex = 0;
  int _loadGeneration = 0;
  bool _isZoomed = false;
  Offset? _lastDoubleTapLocalPos;

  String? get _effectiveServerId =>
      widget.serverId ?? ref.read(activeServerIdProvider);

  @override
  void initState() {
    super.initState();
    _initGalleryItems();
    _pageController = PageController(initialPage: _currentIndex);
    _prefetchWindow(_currentIndex);
  }

  @override
  void didUpdateWidget(covariant ImagePreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.remotePath != widget.remotePath ||
        oldWidget.serverId != widget.serverId ||
        oldWidget.displayName != widget.displayName) {
      _loadGeneration += 1;
      _resolvedUrls.clear();
      _errors.clear();
      _inFlight.clear();
      for (final ctrl in _transformControllers.values) {
        ctrl.dispose();
      }
      _transformControllers.clear();
      _isZoomed = false;
      _lastDoubleTapLocalPos = null;
      _initGalleryItems();
      _pageController.dispose();
      _pageController = PageController(initialPage: _currentIndex);
      _prefetchWindow(_currentIndex);
    }
  }

  void _initGalleryItems() {
    final effectiveSid = _effectiveServerId;
    final primaryMatches =
        effectiveSid != null &&
        effectiveSid == ref.read(activeServerIdProvider);
    final secondaryMatches =
        effectiveSid != null &&
        effectiveSid == ref.read(secondaryPaneServerIdProvider);

    for (final entries in <List<FileEntry>>[
      if (primaryMatches) ref.read(browserProvider).entries,
      if (secondaryMatches)
        ref.read(directoryPaneProvider(BrowserPaneId.secondary)).entries,
    ]) {
      final siblings = entries
          .where((e) => !e.isDir && e.fileType == FileType.image)
          .toList(growable: false);
      final foundIdx = siblings.indexWhere((e) => e.path == widget.remotePath);
      if (foundIdx >= 0) {
        _images = siblings;
        _currentIndex = foundIdx;
        return;
      }
    }

    _images = <FileEntry>[
      FileEntry(
        name: widget.displayName.isEmpty
            ? widget.remotePath.split('/').last
            : widget.displayName,
        path: widget.remotePath,
        isDir: false,
        size: 0,
        modifiedAt: 0,
        fileType: FileType.image,
        thumbUrl: null,
        etag: null,
        sign: null,
      ),
    ];
    _currentIndex = 0;
    if (effectiveSid != null) {
      unawaited(_loadSiblingImagesFromRepository(effectiveSid));
    }
  }

  Future<void> _loadSiblingImagesFromRepository(String serverId) async {
    final generation = _loadGeneration;
    final rawParent = p.posix.dirname(widget.remotePath);
    final parentDir = (rawParent.isEmpty || rawParent == '.') ? '/' : rawParent;
    try {
      final page = await ref
          .read(coreRepositoryProvider)
          .listDirectory(
            serverId: serverId,
            path: parentDir,
            page: 1,
            perPage: 200,
            refresh: false,
          );
      if (generation != _loadGeneration || !mounted) return;
      final siblings = page.entries
          .where((e) => !e.isDir && e.fileType == FileType.image)
          .toList(growable: false);
      final foundIdx = siblings.indexWhere((e) => e.path == widget.remotePath);
      if (siblings.length <= 1 || foundIdx < 0) return;
      final prevUrl = _resolvedUrls[0];
      final prevErr = _errors[0];
      final nextGen = ++_loadGeneration;
      setState(() {
        _resolvedUrls.clear();
        _errors.clear();
        _inFlight.clear();
        if (prevUrl != null) _resolvedUrls[foundIdx] = prevUrl;
        if (prevErr != null) _errors[foundIdx] = prevErr;
        _images = siblings;
        _currentIndex = foundIdx;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (nextGen != _loadGeneration || !mounted) return;
        if (_pageController.hasClients) {
          _pageController.jumpToPage(foundIdx);
        }
      });
      _prefetchWindow(foundIdx);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('ImagePreviewPage sibling load failed: $error');
      }
    }
  }

  TransformationController _controllerFor(int index) {
    return _transformControllers.putIfAbsent(index, () {
      final ctrl = TransformationController();
      ctrl.addListener(() => _onTransformChanged(index, ctrl));
      return ctrl;
    });
  }

  void _onTransformChanged(int index, TransformationController ctrl) {
    if (index != _currentIndex || !mounted) return;
    final zoomed = ctrl.value.getMaxScaleOnAxis() > _zoomThreshold;
    if (zoomed != _isZoomed) {
      setState(() => _isZoomed = zoomed);
    }
  }

  void _prefetchWindow(int index) {
    unawaited(_resolveIndex(index));
    if (index + 1 < _images.length) unawaited(_resolveIndex(index + 1));
    if (index - 1 >= 0) unawaited(_resolveIndex(index - 1));
  }

  @override
  void dispose() {
    _galleryFocusNode.dispose();
    _pageController.dispose();
    for (final ctrl in _transformControllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _resolveIndex(int index) async {
    if (index < 0 || index >= _images.length) return;
    if (_resolvedUrls.containsKey(index) || _inFlight.contains(index)) return;
    final generation = _loadGeneration;
    final serverId = _effectiveServerId;
    if (serverId == null) {
      if (mounted) {
        setState(
          () => _errors[index] = ref
              .read(appLocalizationsProvider)
              .noServerSelectedError,
        );
      }
      return;
    }
    _inFlight.add(index);
    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolvePassthroughUrl(serverId: serverId, path: _images[index].path);
      if (generation != _loadGeneration || !mounted) return;
      setState(() {
        _resolvedUrls[index] = url;
        _errors.remove(index);
      });
    } catch (error) {
      if (generation != _loadGeneration || !mounted) return;
      final l10n = ref.read(appLocalizationsProvider);
      setState(
        () => _errors[index] = formatCoreError(
          error,
          l10n,
          isLocal: serverId == kLocalServerId,
        ),
      );
    } finally {
      if (generation == _loadGeneration) {
        _inFlight.remove(index);
      }
    }
  }

  void _goTo(int next) {
    if (next < 0 || next >= _images.length) return;
    _resetZoom(_currentIndex);
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(next);
    } else {
      unawaited(
        _pageController.animateToPage(
          next,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _resetZoom([int? index]) {
    final target = index ?? _currentIndex;
    final ctrl = _transformControllers[target];
    if (ctrl != null) {
      ctrl.value = Matrix4.identity();
    }
    if (target == _currentIndex && _isZoomed && mounted) {
      setState(() => _isZoomed = false);
    }
  }

  void _stepZoom(double factor) {
    final ctrl = _controllerFor(_currentIndex);
    final currentScale = ctrl.value.getMaxScaleOnAxis();
    final nextScale = (currentScale * factor).clamp(1.0, 6.0);
    if ((nextScale - 1.0).abs() < 0.02) {
      _resetZoom(_currentIndex);
      return;
    }
    final size = MediaQuery.sizeOf(context);
    final cx = size.width / 2;
    final cy = size.height / 2;
    ctrl.value = Matrix4.identity()
      ..translateByDouble(cx * (1 - nextScale), cy * (1 - nextScale), 0.0, 1.0)
      ..scaleByDouble(nextScale, nextScale, 1.0, 1.0);
  }

  void _handleDoubleTap(int index) {
    final ctrl = _controllerFor(index);
    final currentScale = ctrl.value.getMaxScaleOnAxis();
    if (currentScale > _zoomThreshold) {
      _resetZoom(index);
      return;
    }
    final tap = _lastDoubleTapLocalPos ?? Offset.zero;
    final tx = -tap.dx * (_doubleTapScale - 1);
    final ty = -tap.dy * (_doubleTapScale - 1);
    ctrl.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0.0, 1.0)
      ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1.0, 1.0);
  }

  Future<void> _downloadCurrent(FileEntry entry) async {
    final serverId = _effectiveServerId;
    if (serverId == null || !mounted) return;
    await BrowserEntryActions.downloadEntries(
      context,
      ref,
      entries: <FileEntry>[entry],
      serverIdOverride: serverId,
    );
  }

  Future<void> _shareOrOpenExternally(FileEntry entry) async {
    final serverId = _effectiveServerId;
    if (serverId == null || !mounted) return;
    await SmartExternalOpener.open(
      context: context,
      ref: ref,
      serverId: serverId,
      entry: entry,
    );
  }

  KeyEventResult _handleKeyEvent(
    BuildContext context,
    KeyEvent event, {
    required bool isTv,
  }) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (!_isZoomed && _currentIndex > 0) {
        _goTo(_currentIndex - 1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (!_isZoomed && _currentIndex < _images.length - 1) {
        _goTo(_currentIndex + 1);
      }
      return KeyEventResult.handled;
    }
    if (isTv && key == LogicalKeyboardKey.arrowUp) {
      _stepZoom(1.35);
      return KeyEventResult.handled;
    }
    if (isTv && key == LogicalKeyboardKey.arrowDown) {
      _stepZoom(0.74);
      return KeyEventResult.handled;
    }
    if (isTv && isTvSelectKey(key) && event is KeyDownEvent) {
      if (_isZoomed) {
        _resetZoom();
      } else {
        _stepZoom(2.0);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.equal) {
      _stepZoom(1.35);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.minus) {
      _stepZoom(0.74);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit0) {
      _resetZoom();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final current = _images[_currentIndex];
    final hasMultiple = _images.length > 1;
    final isLocal = _effectiveServerId == kLocalServerId;
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);

    return Focus(
      focusNode: _galleryFocusNode,
      autofocus: true,
      onKeyEvent: (_, event) => _handleKeyEvent(context, event, isTv: isTv),
      child: Scaffold(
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
            current.name.isEmpty ? current.path : current.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (hasMultiple)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '${_currentIndex + 1} / ${_images.length}',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ),
            ExcludeFocus(
              excluding: isTv,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: strings.zoomOutAction,
                    onPressed: () => _stepZoom(0.74),
                    icon: const Icon(Icons.zoom_out_rounded, size: 20),
                  ),
                  if (_isZoomed)
                    IconButton(
                      tooltip: strings.resetZoomAction,
                      onPressed: _resetZoom,
                      icon: const Icon(Icons.fit_screen_rounded, size: 19),
                    ),
                  IconButton(
                    tooltip: strings.zoomInAction,
                    onPressed: () => _stepZoom(1.35),
                    icon: const Icon(Icons.zoom_in_rounded, size: 20),
                  ),
                  if (!isLocal && !isTv)
                    IconButton(
                      tooltip: strings.downloadImageAction,
                      onPressed: () => unawaited(_downloadCurrent(current)),
                      icon: const Icon(Icons.download_rounded, size: 20),
                    ),
                  IconButton(
                    tooltip: strings.shareImageAction,
                    onPressed: () => unawaited(_shareOrOpenExternally(current)),
                    icon: const Icon(Icons.open_in_new_rounded, size: 20),
                  ),
                ],
              ),
            ),
          ],
        ),
        body: Stack(
          children: [
            PageView.builder(
              controller: _pageController,
              // Lock horizontal page swipe while zoomed so panning never conflicts.
              physics: _isZoomed
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(),
              itemCount: _images.length,
              onPageChanged: (index) {
                setState(() {
                  _currentIndex = index;
                  _isZoomed =
                      (_transformControllers[index]?.value
                              .getMaxScaleOnAxis() ??
                          1.0) >
                      _zoomThreshold;
                });
                _prefetchWindow(index);
              },
              itemBuilder: _buildPage,
            ),
            if (hasMultiple && _currentIndex > 0 && !_isZoomed)
              Positioned(
                left: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: ExcludeFocus(
                    excluding: isTv,
                    child: IconButton.filledTonal(
                      tooltip: strings.previousImage,
                      onPressed: () => _goTo(_currentIndex - 1),
                      icon: const Icon(Icons.chevron_left),
                    ),
                  ),
                ),
              ),
            if (hasMultiple && _currentIndex < _images.length - 1 && !_isZoomed)
              Positioned(
                right: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: ExcludeFocus(
                    excluding: isTv,
                    child: IconButton.filledTonal(
                      tooltip: strings.nextImage,
                      onPressed: () => _goTo(_currentIndex + 1),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPage(BuildContext context, int index) {
    final error = _errors[index];
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(error, textAlign: TextAlign.center),
        ),
      );
    }
    final url = _resolvedUrls[index];
    if (url == null) {
      if (!_inFlight.contains(index)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_resolveIndex(index));
        });
      }
      return const Center(child: CircularProgressIndicator());
    }
    final widthPx =
        MediaQuery.sizeOf(context).width *
        MediaQuery.devicePixelRatioOf(context);
    // Decode at higher resolution when zoomed so fine photo details stay crisp.
    final baseDecode = widthPx.round().clamp(1280, 2560);
    final cacheWidth = (_isZoomed && index == _currentIndex)
        ? (baseDecode * 2).clamp(2560, 3840)
        : baseDecode;
    final controller = _controllerFor(index);
    return GestureDetector(
      onDoubleTapDown: (details) =>
          _lastDoubleTapLocalPos = details.localPosition,
      onDoubleTap: () => _handleDoubleTap(index),
      child: InteractiveViewer(
        transformationController: controller,
        minScale: 0.8,
        maxScale: 6.0,
        child: Center(
          child: Image.network(
            url,
            cacheWidth: cacheWidth,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            semanticLabel: _images[index].name.isNotEmpty
                ? _images[index].name
                : _images[index].path,
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (wasSynchronouslyLoaded || frame != null) return child;
              return const Center(child: CircularProgressIndicator());
            },
            errorBuilder: (context, err, stack) {
              final l10n = ref.watch(appLocalizationsProvider);
              final isLocal = _effectiveServerId == kLocalServerId;
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n.failedToLoadImage(
                    formatCoreError(err, l10n, isLocal: isLocal),
                  ),
                  textAlign: TextAlign.center,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
