import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';

/// Swipeable, zoomable image gallery preview served through the loopback proxy.
/// Automatically discovers sibling images in the current directory so users
/// can swipe left/right (or tap arrows on desktop) without going back.
class ImagePreviewPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const ImagePreviewPage({
    required this.remotePath,
    required this.displayName,
    super.key,
  });

  /// Virtual path of the initial image.
  final String remotePath;

  /// Name shown in the app bar.
  final String displayName;

  @override
  ConsumerState<ImagePreviewPage> createState() => _ImagePreviewPageState();
}

class _ImagePreviewPageState extends ConsumerState<ImagePreviewPage> {
  late final List<FileEntry> _images;
  late final PageController _pageController;
  final Map<int, String> _resolvedUrls = <int, String>{};
  final Map<int, String> _errors = <int, String>{};
  final Set<int> _inFlight = <int>{};
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    final browserEntries = ref.read(browserProvider).entries;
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

  void _prefetchWindow(int index) {
    unawaited(_resolveIndex(index));
    if (index + 1 < _images.length) unawaited(_resolveIndex(index + 1));
    if (index - 1 >= 0) unawaited(_resolveIndex(index - 1));
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _resolveIndex(int index) async {
    if (index < 0 || index >= _images.length) return;
    if (_resolvedUrls.containsKey(index) || _inFlight.contains(index)) return;
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) {
      if (mounted) {
        setState(() => _errors[index] = 'No server selected');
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
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = _images[_currentIndex];
    final hasMultiple = _images.length > 1;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          current.name.isEmpty ? current.path : current.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (hasMultiple)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  '${_currentIndex + 1} / ${_images.length}',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ),
        ],
      ),
      body: Stack(
        children: [
          PageView.builder(
            controller: _pageController,
            itemCount: _images.length,
            onPageChanged: (index) {
              setState(() => _currentIndex = index);
              _prefetchWindow(index);
            },
            itemBuilder: (context, index) => _buildPage(context, index),
          ),
          if (hasMultiple && _currentIndex > 0)
            Positioned(
              left: 12,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filledTonal(
                  tooltip: 'Previous image',
                  onPressed: () => _goTo(_currentIndex - 1),
                  icon: const Icon(Icons.chevron_left),
                ),
              ),
            ),
          if (hasMultiple && _currentIndex < _images.length - 1)
            Positioned(
              right: 12,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filledTonal(
                  tooltip: 'Next image',
                  onPressed: () => _goTo(_currentIndex + 1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ),
            ),
        ],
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
    final cacheWidth = widthPx.round().clamp(1080, 2560);
    return InteractiveViewer(
      minScale: 0.5,
      maxScale: 6,
      child: Center(
        child: Image.network(
          url,
          cacheWidth: cacheWidth,
          fit: BoxFit.contain,
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return const Center(child: CircularProgressIndicator());
          },
          errorBuilder: (context, err, stack) => Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Failed to load image: $err',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}
