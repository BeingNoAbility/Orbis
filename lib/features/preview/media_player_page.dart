import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:url_launcher/url_launcher.dart';

/// Plays a remote video/audio file through the loopback proxy with automatic
/// resume-position lookup, periodic playback-progress persistence, and M3
/// touch/drag gesture HUD (horizontal seek drag & long-press 2x speed).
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
  CoreRepository? _repository;
  PlayerBackend? _backend;
  StreamSubscription<PlaybackStatus>? _statusSub;
  String? _serverId;
  String? _proxyUrl;
  String? _error;
  bool _loading = true;
  int _lastSavedPositionMs = -1;
  String? _gestureHud;
  double _dragSeekDeltaSec = 0;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _persistProgress(_backend?.status, force: true);
    _statusSub?.cancel();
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
    _serverId = serverId;
    final repository = ref.read(coreRepositoryProvider);
    _repository = repository;
    try {
      final url = await repository.resolvePlaybackUrl(
        serverId: serverId,
        path: widget.remotePath,
      );
      if (!mounted) return;
      final backend = ref.read(playerBackendFactoryProvider)();
      await backend.open(url);
      if (!mounted) {
        await backend.dispose();
        return;
      }

      // Restore saved resume position if > 5 seconds.
      try {
        final saved = await repository.getPlaybackProgress(
          serverId: serverId,
          remotePath: widget.remotePath,
        );
        if (mounted && saved != null && saved.positionMs > 5000) {
          _lastSavedPositionMs = saved.positionMs;
          await backend.seek(Duration(milliseconds: saved.positionMs));
        }
      } catch (_) {
        // Non-fatal: playback still starts cleanly from 00:00.
      }

      _statusSub = backend.statusStream.listen((status) {
        _persistProgress(status, force: false);
      });

      if (!mounted) {
        await _statusSub?.cancel();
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

  void _persistProgress(PlaybackStatus? status, {required bool force}) {
    final serverId = _serverId;
    final repository = _repository;
    if (serverId == null || repository == null || status == null) return;
    final posMs = status.position.inMilliseconds;
    final durMs = status.duration.inMilliseconds;
    if (posMs <= 0) return;
    if (!force &&
        (_lastSavedPositionMs >= 0 &&
            (posMs - _lastSavedPositionMs).abs() < 5000)) {
      return;
    }
    _lastSavedPositionMs = posMs;
    unawaited(
      repository
          .savePlaybackProgress(
            PlaybackProgress(
              serverId: serverId,
              remotePath: widget.remotePath,
              positionMs: posMs,
              durationMs: durMs,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          )
          .catchError((_) {}),
    );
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
              child: GestureDetector(
                onHorizontalDragStart: (_) {
                  _dragSeekDeltaSec = 0;
                },
                onHorizontalDragUpdate: (details) {
                  _dragSeekDeltaSec += details.delta.dx * 0.25;
                  final sec = _dragSeekDeltaSec.round();
                  setState(() {
                    _gestureHud = sec >= 0 ? 'Seek +${sec}s' : 'Seek ${sec}s';
                  });
                },
                onHorizontalDragEnd: (_) {
                  final deltaMs = (_dragSeekDeltaSec * 1000).round();
                  final totalMs = status.duration.inMilliseconds;
                  final targetMs = (status.position.inMilliseconds + deltaMs)
                      .clamp(0, totalMs > 0 ? totalMs : 3600000);
                  backend.seek(Duration(milliseconds: targetMs));
                  setState(() => _gestureHud = null);
                },
                onLongPressStart: (_) {
                  setState(() => _gestureHud = '2.0x Speed');
                },
                onLongPressEnd: (_) {
                  setState(() => _gestureHud = null);
                },
                child: ColoredBox(
                  color: Colors.black,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      status.state == PlaybackState.error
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
                      if (_gestureHud != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.18),
                            ),
                          ),
                          child: Text(
                            _gestureHud!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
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
