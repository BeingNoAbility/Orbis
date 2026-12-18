import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/smart_external_opener.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/src/rust/models.dart';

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

  late final List<FileEntry> _images;
  late final PageController _pageController;
  final FocusNode _galleryFocusNode = FocusNode(debugLabel: 'image-gallery');
  final Map<int, String> _resolvedUrls = <int, String>{};
  final Map<int, String> _errors = <int, String>{};
  final Set<int> _inFlight = <int>{};
  final Map<int, TransformationController> _transformControllers =
      <int, TransformationController>{};
  int _currentIndex = 0;
  bool _isZoomed = false;
  Offset? _lastDoubleTapLocalPos;

  String? get _effectiveServerId =>
      widget.serverId ?? ref.read(activeServerIdProvider);

  @override
  void initState() {
    super.initState();
    final sameServer =
        widget.serverId == null ||
        widget.serverId == ref.read(activeServerIdProvider);
    final browserEntries = sameServer
        ? ref.read(browserProvider).entries
        : const <FileEntry>[];
    final siblings = browserEntries
        .where((e) => !e.isDir && e.fileType == FileType.image)
        .toList();
    final foundIdx = siblings.indexWhere((e) => e.path == widget.remotePath);
    if (foundIdx >= 0) {
      _images = siblings;
      _currentIndex = foundIdx;
    } else {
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
    }
    _pageController = PageController(initialPage: _currentIndex);
    _prefetchWindow(_currentIndex);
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
    final serverId = _effectiveServerId;
    if (serverId == null) {
      if (mounted) {
        setState(
          () => _errors[index] = ref
              .read(appStringsProvider)
              .l10n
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
      if (!mounted) return;
      setState(() {
        _resolvedUrls[index] = url;
        _errors.remove(index);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _errors[index] = error.toString());
    } finally {
      _inFlight.remove(index);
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
    final strings = ref.read(appStringsProvider);
    final target = await NativeFileBridge.pickSaveFilePath(
      title: strings.download,
      suggestedName: entry.name,
    );
    if (target == null || target.trim().isEmpty || !mounted) return;
    await ref
        .read(transferListProvider.notifier)
        .enqueueDownload(
          serverId: serverId,
          remotePath: entry.path,
          localPath: target,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.l10n.queuedDownload(entry.name, target))),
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

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final current = _images[_currentIndex];
    final hasMultiple = _images.length > 1;
    final isLocal = _effectiveServerId == kLocalServerId;
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);

    KeyEventResult handleKeyEvent(FocusNode _, KeyEvent event) {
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

    return Focus(
      focusNode: _galleryFocusNode,
      autofocus: true,
      onKeyEvent: handleKeyEvent,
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
                    tooltip: strings.l10n.zoomOutAction,
                    onPressed: () => _stepZoom(0.74),
                    icon: const Icon(Icons.zoom_out_rounded, size: 20),
                  ),
                  if (_isZoomed)
                    IconButton(
                      tooltip: strings.l10n.resetZoomAction,
                      onPressed: _resetZoom,
                      icon: const Icon(Icons.fit_screen_rounded, size: 19),
                    ),
                  IconButton(
                    tooltip: strings.l10n.zoomInAction,
                    onPressed: () => _stepZoom(1.35),
                    icon: const Icon(Icons.zoom_in_rounded, size: 20),
                  ),
                  if (!isLocal && !isTv)
                    IconButton(
                      tooltip: strings.l10n.downloadImageAction,
                      onPressed: () => unawaited(_downloadCurrent(current)),
                      icon: const Icon(Icons.download_rounded, size: 20),
                    ),
                  IconButton(
                    tooltip: strings.l10n.shareImageAction,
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
              itemBuilder: (context, index) => _buildPage(context, index),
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
                      tooltip: strings.l10n.previousImage,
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
                      tooltip: strings.l10n.nextImage,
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
            errorBuilder: (context, err, stack) => Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                ref.watch(appStringsProvider).l10n.failedToLoadImage('$err'),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
