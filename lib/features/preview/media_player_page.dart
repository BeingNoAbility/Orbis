import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:url_launcher/url_launcher.dart';

/// Plays a remote video/audio file through the loopback proxy.
class MediaPlayerPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const MediaPlayerPage({
    required this.remotePath,
    required this.displayName,
    super.key,
  });

  /// Virtual path of the media file.
  final String remotePath;

  /// Name shown in the app bar.
  final String displayName;

  @override
  ConsumerState<MediaPlayerPage> createState() => _MediaPlayerPageState();
}

class _MediaPlayerPageState extends ConsumerState<MediaPlayerPage> {
  PlayerBackend? _backend;
  String? _proxyUrl;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _backend?.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) {
      setState(() {
        _error = 'No server selected';
        _loading = false;
      });
      return;
    }
    try {
      final url = await ref
          .read(coreRepositoryProvider)
          .resolvePlaybackUrl(serverId: serverId, path: widget.remotePath);
      if (!mounted) return;
      final backend = ref.read(playerBackendFactoryProvider)();
      await backend.open(url);
      if (!mounted) {
        await backend.dispose();
        return;
      }
      setState(() {
        _backend = backend;
        _proxyUrl = url;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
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
        actions: [
          IconButton(
            tooltip: 'Open in external player',
            onPressed: _proxyUrl == null ? null : _openExternally,
            icon: const Icon(Icons.open_in_new),
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }
    final backend = _backend;
    if (backend == null) {
      return const Center(child: Text('No player available'));
    }
    return StreamBuilder<PlaybackStatus>(
      stream: backend.statusStream,
      initialData: backend.status,
      builder: (context, snapshot) {
        final status = snapshot.data ?? backend.status;
        return Column(
          children: [
            Expanded(
              child: ColoredBox(
                color: Colors.black,
                child: Center(
                  child: status.state == PlaybackState.error
                      ? Text(
                          status.errorMessage ?? 'Playback error',
                          style: const TextStyle(color: Colors.white),
                          textAlign: TextAlign.center,
                        )
                      : const Icon(
                          Icons.movie_filter_outlined,
                          size: 96,
                          color: Colors.white24,
                        ),
                ),
              ),
            ),
            _Controls(backend: backend, status: status),
          ],
        );
      },
    );
  }

  Future<void> _openExternally() async {
    final url = _proxyUrl;
    if (url == null) return;
    final uri = Uri.parse(url);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not launch an external player')),
      );
    }
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.backend, required this.status});

  final PlayerBackend backend;
  final PlaybackStatus status;

  @override
  Widget build(BuildContext context) {
    final total = status.duration.inMilliseconds;
    final position = status.position.inMilliseconds.clamp(
      0,
      total == 0 ? 1 : total,
    );
    final playing = status.state == PlaybackState.playing;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Slider(
            value: total == 0 ? 0 : position.toDouble(),
            max: total == 0 ? 1 : total.toDouble(),
            onChanged: (value) =>
                backend.seek(Duration(milliseconds: value.round())),
          ),
          Row(
            children: [
              IconButton(
                iconSize: 32,
                onPressed: playing ? backend.pause : backend.play,
                icon: Icon(playing ? Icons.pause_circle : Icons.play_circle),
              ),
              const SizedBox(width: 8),
              Text(
                '${_format(status.position)} / ${_format(status.duration)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const Spacer(),
              Switch(
                value: status.hardwareDecode,
                onChanged: (value) => backend.setHardwareDecode(enabled: value),
              ),
              const Text('HW decode'),
            ],
          ),
        ],
      ),
    );
  }

  static String _format(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }
}
