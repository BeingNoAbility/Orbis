import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';
import 'package:orbis/core/security/secret_store.dart';

class _RecordingPlayerBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus(
    state: PlaybackState.idle,
    position: Duration.zero,
    duration: Duration(minutes: 10),
    hardwareDecode: true,
  );

  final List<Duration> seeks = <Duration>[];
  String? openedUrl;

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  void emitStatus(PlaybackStatus next) {
    _status = next;
    _controller.add(next);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    openedUrl = url;
    emitStatus(
      PlaybackStatus(
        state: PlaybackState.playing,
        position: Duration.zero,
        duration: const Duration(minutes: 10),
        hardwareDecode: _status.hardwareDecode,
      ),
    );
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    emitStatus(
      PlaybackStatus(
        state: _status.state,
        position: position,
        duration: _status.duration,
        hardwareDecode: _status.hardwareDecode,
      ),
    );
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {}

  @override
  Future<void> setRate(double rate) async {
    emitStatus(_status.copyWith(rate: rate));
  }

  @override
  Future<void> setVolume(double volume) async {
    emitStatus(_status.copyWith(volume: volume));
  }

  @override
  Future<void> setAudioTrack(String trackId) async {
    emitStatus(_status.copyWith(activeAudioTrackId: trackId));
  }

  @override
  Future<void> setSubtitleTrack(String? trackId) async {
    emitStatus(
      _status.copyWith(
        activeSubtitleTrackId: trackId,
        clearSubtitleTrack: trackId == null,
      ),
    );
  }

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {
    emitStatus(_status.copyWith(activeSubtitleTrackId: uri));
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    emitStatus(_status.copyWith(subtitleDelay: delay));
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    emitStatus(_status.copyWith(fitMode: mode));
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

void main() {
  test('BrowserNotifier supports incremental loadMore pagination', () async {
    final manyFiles = <FileEntry>[
      for (var i = 0; i < 250; i += 1)
        FileEntry(
          name: 'file_${i.toString().padLeft(3, '0')}.mkv',
          path: '/file_${i.toString().padLeft(3, '0')}.mkv',
          isDir: false,
          size: 1024 * (i + 1),
          modifiedAt: 1714649400 + i,
          fileType: FileType.video,
          thumbUrl: null,
          etag: null,
          sign: null,
        ),
    ];
    final fake = FakeCoreRepository(
      tree: <String, List<FileEntry>>{'/': manyFiles},
    );
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(fake),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await fake.dispose();
    });

    await container.read(serverListProvider.future);
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    await container.read(browserProvider.notifier).load(path: '/');

    final page1 = container.read(browserProvider);
    expect(page1.entries.length, 200);
    expect(page1.page, 1);
    expect(page1.total, 250);
    expect(page1.hasMore, isTrue);

    await container.read(browserProvider.notifier).loadMore();

    final page2 = container.read(browserProvider);
    expect(page2.entries.length, 250);
    expect(page2.page, 2);
    expect(page2.hasMore, isFalse);
  });

  test(
    'BrowserNotifier silently refreshes when SWR DirUpdatedEvent arrives',
    () async {
      final fake = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await fake.dispose();
      });

      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      final sub = container.listen(browserProvider, (_, _) {});
      addTearDown(sub.close);
      await container.read(browserProvider.notifier).load(path: '/Movies');
      expect(container.read(browserProvider).entries.length, 2);

      // Update backend tree and emit SWR DirUpdatedEvent.
      fake.setDirectoryEntries('/Movies', const <FileEntry>[
        FileEntry(
          name: 'fresh_swr_movie.mkv',
          path: '/Movies/fresh_swr_movie.mkv',
          isDir: false,
          size: 999999,
          modifiedAt: 1714650000,
          fileType: FileType.video,
          thumbUrl: null,
          etag: null,
          sign: null,
        ),
      ]);
      fake.emitDirUpdate(
        const DirUpdatedEvent(
          serverId: 'srv-openlist',
          path: '/Movies',
          total: 1,
          updatedAt: 1714650000000,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final updated = container.read(browserProvider);
      expect(updated.entries.map((e) => e.name), <String>[
        'fresh_swr_movie.mkv',
      ]);
    },
  );

  testWidgets(
    'TransfersPanel pause/resume buttons and upload/speedLimit work',
    (tester) async {
      final fake = FakeCoreRepository();
      fake.seedTransfers(const <TransferTask>[
        TransferTask(
          id: 't-run',
          serverId: 'srv-openlist',
          direction: TransferDirection.download,
          remotePath: '/Movies/demo.mkv',
          localPath: '/tmp/demo.mkv',
          fileName: 'demo.mkv',
          totalBytes: 1000,
          transferredBytes: 400,
          status: TransferStatus.running,
          errorMessage: null,
          etag: '"v1"',
          createdAt: 1,
          updatedAt: 1,
        ),
      ]);
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: TransfersPanel())),
        ),
      );
      await tester.pumpAndSettle();

      // Pause the running download.
      expect(find.byTooltip('Pause'), findsOneWidget);
      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expect(find.text('Paused'), findsOneWidget);

      // Resume button should now appear for the paused download.
      expect(find.byTooltip('Resume'), findsOneWidget);
      await tester.tap(find.byTooltip('Resume'));
      await tester.pumpAndSettle();
      expect(find.text('Running'), findsOneWidget);

      // Verify enqueueUpload and setSpeedLimit through TransferListNotifier.
      final upload = await container
          .read(transferListProvider.notifier)
          .enqueueUpload(
            serverId: 'srv-openlist',
            localPath: '/tmp/photo.jpg',
            remotePath: '/Uploads/photo.jpg',
          );
      expect(upload.direction, TransferDirection.upload);
      await container
          .read(transferListProvider.notifier)
          .setSpeedLimit(512 * 1024);
      expect(fake.lastTransferSpeedLimit, 512 * 1024);
    },
  );

  testWidgets('LiveArchivePreviewPage peeks archive and extracts entry', (
    tester,
  ) async {
    final fake = FakeCoreRepository();
    addTearDown(fake.dispose);

    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(fake),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
    addTearDown(container.dispose);
    container.read(activeServerIdProvider.notifier).select('srv-openlist');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: LiveArchivePreviewPage(
            remotePath: '/Comics/vol1.cbz',
            displayName: 'vol1.cbz',
            totalArchiveBytes: 2048000,
          ),
        ),
      ),
    );
    // Let serverListProvider and peekArchive resolve.
    await tester.pumpAndSettle();

    expect(find.text('vol1.cbz'), findsOneWidget);
    expect(find.text('001.jpg'), findsOneWidget);
    expect(find.text('readme.txt'), findsOneWidget);

    await tester.tap(find.text('Extract'));
    await tester.pumpAndSettle();

    expect(find.text('Extracted content of readme.txt'), findsOneWidget);
  });

  testWidgets('MediaPlayerPage auto-resumes saved progress and saves updates', (
    tester,
  ) async {
    final fake = FakeCoreRepository();
    await fake.savePlaybackProgress(
      const PlaybackProgress(
        serverId: 'srv-openlist',
        remotePath: '/Movies/demo.mkv',
        positionMs: 42000,
        durationMs: 600000,
        updatedAt: 1714650000000,
      ),
    );
    final backend = _RecordingPlayerBackend();
    addTearDown(fake.dispose);

    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(fake),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        playerBackendFactoryProvider.overrideWithValue(() => backend),
      ],
    );
    addTearDown(container.dispose);
    await container.read(serverListProvider.future);
    container.read(activeServerIdProvider.notifier).select('srv-openlist');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: MediaPlayerPage(
            remotePath: '/Movies/demo.mkv',
            displayName: 'demo.mkv',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Auto-resumed to 42s.
    expect(backend.seeks, contains(const Duration(milliseconds: 42000)));

    // Emit a new playback position > 5s later and verify persistence.
    backend.emitStatus(
      const PlaybackStatus(
        state: PlaybackState.playing,
        position: Duration(milliseconds: 60000),
        duration: Duration(minutes: 10),
        hardwareDecode: true,
      ),
    );
    await tester.pump();

    final persisted = await fake.getPlaybackProgress(
      serverId: 'srv-openlist',
      remotePath: '/Movies/demo.mkv',
    );
    expect(persisted?.positionMs, 60000);
  });

  testWidgets(
    'TvShell caps proxy memory to 16 MiB and uses live startTvPairing',
    (tester) async {
      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
          child: MaterialApp(home: TvShell(onOpenEntry: (_) {})),
        ),
      );
      await tester.pumpAndSettle();

      expect(fake.lastProxyMemoryCap, 16 * 1024 * 1024);

      await tester.tap(find.text('Scan to pair'));
      await tester.pumpAndSettle();

      expect(find.text('482 910'), findsOneWidget);
      expect(
        find.text('http://192.168.1.42:53210/pair?token=fake-token&lang=en'),
        findsOneWidget,
      );
    },
  );
}
