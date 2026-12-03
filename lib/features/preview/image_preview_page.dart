import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';

/// Zoomable image preview served through the loopback proxy.
class ImagePreviewPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const ImagePreviewPage({
    required this.remotePath,
    required this.displayName,
    super.key,
  });

  /// Virtual path of the image.
  final String remotePath;

  /// Name shown in the app bar.
  final String displayName;

  @override
  ConsumerState<ImagePreviewPage> createState() => _ImagePreviewPageState();
}

class _ImagePreviewPageState extends ConsumerState<ImagePreviewPage> {
  String? _url;
  String? _error;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(() => _error = 'No server selected');
      return;
    }
    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolvePlaybackUrl(serverId: serverId, path: widget.remotePath);
      if (!mounted) return;
      setState(() => _url = url);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.displayName.isEmpty ? widget.remotePath : widget.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }
    final url = _url;
    if (url == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return InteractiveViewer(
      minScale: 0.5,
      maxScale: 6,
      child: Center(
        child: Image.network(
          url,
          fit: BoxFit.contain,
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return const Center(child: CircularProgressIndicator());
          },
          errorBuilder: (context, error, stack) => Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Failed to load image: $error',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}
