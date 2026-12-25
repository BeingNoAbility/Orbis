import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/src/rust/frb_generated.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

const String _testServerUrl = String.fromEnvironment(
  'ORBIS_TEST_SERVER_URL',
  defaultValue: 'http://192.168.1.221:15244',
);

Future<bool> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  return predicate();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('Real Android hardware E2E: Rust core, Android Keystore, Media3 ExoPlayer GPU surface + SRT, pdfrx Range PDF, CBZ peek, and Foreground Service transfer', () async {
    // 1. Boot real Rust Core (librust_lib_orbis.so)
    await RustLib.init();
    final supportDir = await getApplicationSupportDirectory();
    final testDataDir = Directory('${supportDir.path}/orbis_e2e_verify');
    if (await testDataDir.exists()) {
      await testDataDir.delete(recursive: true);
    }
    await testDataDir.create(recursive: true);
    const repo = RustCoreRepository();
    await repo.initCore(testDataDir.path);

    // 2. Real Android TV detection + Android Keystore (FlutterSecureStorage)
    final isTv = await AndroidPlatformBridge.isAndroidTv();
    debugPrint('[E2E] AndroidPlatformBridge.isAndroidTv() = $isTv');

    final secretStore = PlatformKeychainSecretStore();
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(secretStore),
      ],
    );
    addTearDown(container.dispose);

    await container.read(serverListProvider.future);
    final saved = await container
        .read(serverListProvider.notifier)
        .save(
          ServerConfig(
            id: '',
            name: 'Live LAN OpenList E2E',
            serverType: ServerType.openList,
            baseUrl: _testServerUrl,
            username: 'admin',
            password: 'e2e-real-keystore-secret',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    debugPrint(
      '[E2E] Keychain isPersistent=${secretStore.isPersistent}, label=${secretStore.backendLabel}',
    );
    expect(secretStore.isPersistent, isTrue);
    expect(
      await secretStore.readPassword(saved.id),
      'e2e-real-keystore-secret',
    );
    // Verify SQLite plaintext was scrubbed!
    final rawInDb = await repo.listServers();
    expect(rawInDb.firstWhere((s) => s.id == saved.id).password, isEmpty);
    debugPrint('[E2E] PASS: Android Keystore + SQLite password scrub');

    // 3. Real OpenList directory listing over LAN via Rust reqwest
    final listing = await repo.listDirectory(
      serverId: saved.id,
      path: '/',
      page: 1,
      perPage: 50,
      refresh: true,
    );
    final names = listing.entries.map((e) => e.name).toList();
    debugPrint('[E2E] OpenList entries: $names');
    expect(names, contains('orbis_media3_demo.mp4'));
    expect(names, contains('orbis_media3_demo.srt'));
    expect(names, contains('orbis_range_demo.pdf'));
    expect(names, contains('orbis_comic_demo.cbz'));

    // 4. Real AndroidX Media3 (ExoPlayer 1.11.1) + SurfaceProducer GPU Texture + Sidecar SRT
    final videoUrl = await repo.resolvePlaybackUrl(
      serverId: saved.id,
      path: '/orbis_media3_demo.mp4',
    );
    final srtUrl = await repo.resolvePassthroughUrl(
      serverId: saved.id,
      path: '/orbis_media3_demo.srt',
    );
    debugPrint('[E2E] Video proxy URL: $videoUrl');
    debugPrint('[E2E] SRT passthrough URL: $srtUrl');

    final media3 = Media3Backend(
      engineConfig: const PlayerEngineConfig(bufferMb: 64),
    );
    try {
      await media3.open(videoUrl, autoPlay: true);
      final texId = media3.textureIdListenable.value;
      debugPrint('[E2E] Media3 SurfaceProducer textureId=$texId');
      expect(texId, isNotNull);

      final ready = await _waitFor(
        () =>
            media3.videoSizeListenable.value.width == 1280 &&
            media3.videoSizeListenable.value.height == 720 &&
            media3.status.duration.inSeconds >= 18 &&
            media3.status.position.inMilliseconds >= 500,
      );
      debugPrint(
        '[E2E] Media3 ready=$ready size=${media3.videoSizeListenable.value} '
        'state=${media3.status.state} pos=${media3.status.position} '
        'dur=${media3.status.duration} audioTracks=${media3.status.audioTracks.length} '
        'err=${media3.status.errorMessage}',
      );
      expect(ready, isTrue);
      expect(media3.status.audioTracks, isNotEmpty);

      // Attach external SRT subtitle and verify real ExoPlayer onCues stream!
      await media3.loadExternalSubtitle(
        srtUrl,
        title: 'orbis_media3_demo.srt',
        language: 'zh',
      );
      final gotCue = await _waitFor(
        () => media3.subtitleCueListenable.value.contains(
          'Orbis Real Media3 ExoPlayer',
        ),
      );
      debugPrint(
        '[E2E] Media3 live subtitle cue=$gotCue -> "${media3.subtitleCueListenable.value}"',
      );
      expect(gotCue, isTrue);

      // Exercise real ExoPlayer seek, speed rate, and HW/SW toggle!
      await media3.setRate(1.5);
      await media3.seek(const Duration(seconds: 12));
      final seeked = await _waitFor(
        () => media3.status.position.inSeconds >= 11,
        timeout: const Duration(seconds: 6),
      );
      debugPrint('[E2E] Media3 after seek(12s): pos=${media3.status.position}');
      expect(seeked, isTrue);

      await media3.setHardwareDecode(enabled: false);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(media3.textureIdListenable.value, isNotNull);
      await media3.setHardwareDecode(enabled: true);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      debugPrint('[E2E] PASS: Real Media3 ExoPlayer GPU + SRT + Seek + HW/SW');
    } finally {
      await media3.dispose();
    }

    // 5. Real pdfrx PDFium HTTP Range streaming over passthrough proxy
    final pdfUrl = await repo.resolvePassthroughUrl(
      serverId: saved.id,
      path: '/orbis_range_demo.pdf',
    );
    await pdfrxFlutterInitialize();
    final pdfDoc = await PdfDocument.openUri(
      Uri.parse(pdfUrl),
      preferRangeAccess: true,
    );
    try {
      debugPrint('[E2E] pdfrx opened PDF pages=${pdfDoc.pages.length}');
      expect(pdfDoc.pages.length, 3);
      final pageImg = await pdfDoc.pages[0].render(
        width: 300,
        height: 400,
        fullWidth: 300,
        fullHeight: 400,
      );
      expect(pageImg, isNotNull);
      expect(pageImg!.pixels.length, greaterThan(0));
      pageImg.dispose();
    } finally {
      await pdfDoc.dispose();
    }
    debugPrint('[E2E] PASS: Real pdfrx Range PDF rendering');

    // 6. Real HTTP Range ZIP/CBZ Peek + Extract
    final archiveEntries = await repo.peekArchive(
      serverId: saved.id,
      remotePath: '/orbis_comic_demo.cbz',
    );
    expect(archiveEntries.length, 3);
    final pngBytes = await repo.extractArchiveEntry(
      serverId: saved.id,
      remotePath: '/orbis_comic_demo.cbz',
      entryName: '001_red.png',
    );
    expect(pngBytes.length, greaterThan(20));
    expect(pngBytes[0], 0x89);
    expect(pngBytes[1], 0x50); // 'P'
    expect(pngBytes[2], 0x4E); // 'N'
    expect(pngBytes[3], 0x47); // 'G'
    debugPrint('[E2E] PASS: Real HTTP Range CBZ peek & extract');

    // 7. Real Android TransferForegroundService (dataSync) + Multi-thread Rust Download
    await AndroidPlatformBridge.updateTransferNotification(
      title: 'orbis_media3_demo.mp4',
      subtitle: '1 active · 25%',
      activeCount: 1,
      progress: 25,
    );
    final dlPath = '${testDataDir.path}/downloaded_demo.mp4';
    final doneCompleter = Completer<TransferStatus>();
    String? dlTaskId;
    final sub = repo.subscribeTransferProgress().listen((ev) {
      if (dlTaskId != null &&
          ev.taskId == dlTaskId &&
          (ev.status == TransferStatus.completed ||
              ev.status == TransferStatus.failed)) {
        if (!doneCompleter.isCompleted) doneCompleter.complete(ev.status);
      }
    });
    final task = await repo.enqueueDownload(
      serverId: saved.id,
      remotePath: '/orbis_media3_demo.mp4',
      localPath: dlPath,
    );
    dlTaskId = task.id;
    final listNow = await repo.listTransfers();
    final matchNow = listNow.where((t) => t.id == task.id).firstOrNull;
    if (matchNow != null && matchNow.status == TransferStatus.completed) {
      if (!doneCompleter.isCompleted) {
        doneCompleter.complete(TransferStatus.completed);
      }
    }
    final dlStatus = await doneCompleter.future.timeout(
      const Duration(seconds: 20),
    );
    await sub.cancel();
    await AndroidPlatformBridge.stopTransferNotification();

    expect(dlStatus, TransferStatus.completed);
    final dlFile = File(dlPath);
    expect(dlFile.existsSync(), isTrue);
    expect(dlFile.lengthSync(), greaterThan(800000));
    debugPrint(
      '[E2E] PASS: Real TransferForegroundService + Rust download (${dlFile.lengthSync()} bytes)',
    );

    // Clean up test site & temp data on device.
    await container.read(serverListProvider.notifier).remove(saved.id);
    expect(await secretStore.readPassword(saved.id), isNull);
    if (await testDataDir.exists()) {
      await testDataDir.delete(recursive: true);
    }
    debugPrint('[E2E] ALL REAL-HARDWARE CHECKS PASSED!');
  });
}
