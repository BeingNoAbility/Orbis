import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/settings/tv_settings_view.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _ControllableListRepo extends FakeCoreRepository {
  _ControllableListRepo();

  final Map<String, Completer<DirPage>> pendingListByPath =
      <String, Completer<DirPage>>{};
  bool failMoveItems = false;

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) {
    final pending = pendingListByPath[path];
    if (pending != null) {
      return pending.future;
    }
    return super.listDirectory(
      serverId: serverId,
      path: path,
      page: page,
      perPage: perPage,
      refresh: refresh,
      password: password,
    );
  }

  @override
  Future<void> moveItems({
    required String serverId,
    required String srcDir,
    required String dstDir,
    required List<String> names,
  }) async {
    if (failMoveItems) {
      throw Exception('[UPSTREAM] 403 Forbidden move');
    }
    return super.moveItems(
      serverId: serverId,
      srcDir: srcDir,
      dstDir: dstDir,
      names: names,
    );
  }
}

class _InstantCompleteDownloadRepo extends FakeCoreRepository {
  @override
  Future<TransferTask> enqueueDownload({
    required String serverId,
    required String remotePath,
    required String localPath,
  }) async {
    final task = await super.enqueueDownload(
      serverId: serverId,
      remotePath: remotePath,
      localPath: localPath,
    );
    // Simulate a micro-file finishing BEFORE enqueueDownload returns to caller!
    File(localPath).writeAsBytesSync(const <int>[1, 2, 3, 4]);
    emitProgress(
      TransferProgressEvent(
        taskId: task.id,
        transferredBytes: 4,
        totalBytes: 4,
        speedBytesPerSec: 1024,
        status: TransferStatus.completed,
        errorMessage: null,
      ),
    );
    return task;
  }
}

class _TrackingArchiveRepo extends FakeCoreRepository {
  final List<String> extractedNames = <String>[];
  final Map<String, Completer<Uint8List>> gates =
      <String, Completer<Uint8List>>{};

  @override
  Future<Uint8List> extractArchiveEntry({
    required String serverId,
    required String remotePath,
    required String entryName,
    String? password,
  }) async {
    extractedNames.add(entryName);
    final gate = gates[entryName];
    if (gate != null) {
      return gate.future;
    }
    return Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]);
  }
}

class _DelayedArtworkRepo extends FakeCoreRepository {
  final Map<String, Completer<String>> passthroughGates =
      <String, Completer<String>>{};

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) {
    resolvePassthroughCalls += 1;
    final gate = passthroughGates[path];
    if (gate != null) return gate.future;
    return Future<String>.value('http://127.0.0.1:9999/pass?path=$path');
  }
}

void main() {
  test('AppSettingsState preserves tempCacheDir across JSON round-trip', () {
    const original = AppSettingsState(
      tempCacheDir: '/mnt/fast-nvme/orbis_cache',
      playerBufferMb: 256,
    );
    final restored = AppSettingsState.fromJsonString(original.toJsonString());
    expect(restored.tempCacheDir, '/mnt/fast-nvme/orbis_cache');
    expect(restored.playerBufferMb, 256);
  });

  test('BrowserNotifier auto-loads root directory when activeServerId hydrates after cold boot', () async {
    final repo = FakeCoreRepository();
    final vault = MemorySecretStore();
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(vault),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await repo.dispose();
    });

    // Keep browserProvider mounted before any server is selected (cold boot).
    final sub = container.listen(browserProvider, (_, _) {});
    addTearDown(sub.close);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(browserProvider).entries, isEmpty);

    // Now ServerListNotifier finishes loading and selects the saved site.
    await container.read(serverListProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(container.read(activeServerIdProvider), 'srv-openlist');
    expect(container.read(browserProvider).path, '/');
    expect(container.read(browserProvider).entries.length, 3);
    expect(container.read(browserProvider).errorMessage, isNull);
  });

  test(
    'BrowserNotifier ignores stale out-of-order directory responses',
    () async {
      final repo = _ControllableListRepo();
      final slowCompleter = Completer<DirPage>();
      repo.pendingListByPath['/Slow'] = slowCompleter;

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await repo.dispose();
      });

      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      final notifier = container.read(browserProvider.notifier);

      final slowFuture = notifier.load(path: '/Slow');
      await notifier.load(path: '/Movies');
      expect(container.read(browserProvider).path, '/Movies');
      expect(container.read(browserProvider).entries.length, 2);

      // Late response from /Slow arrives after /Movies already settled.
      slowCompleter.complete(
        const DirPage(
          path: '/Slow',
          entries: <FileEntry>[
            FileEntry(
              name: 'stale.txt',
              path: '/Slow/stale.txt',
              isDir: false,
              size: 10,
              modifiedAt: 0,
              fileType: FileType.text,
            ),
          ],
          total: 1,
          page: 1,
          perPage: 200,
          hasMore: false,
          fromCache: false,
        ),
      );
      await slowFuture;

      expect(container.read(browserProvider).path, '/Movies');
      expect(
        container
            .read(browserProvider)
            .entries
            .any((e) => e.name == 'stale.txt'),
        isFalse,
      );
    },
  );

  test('BrowserNotifier keeps Cut clipboard intact when moveItems fails and clears on success', () async {
    final repo = _ControllableListRepo()..failMoveItems = true;
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await repo.dispose();
    });

    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load(path: '/Music');

    container
        .read(remoteClipboardProvider.notifier)
        .setItems(
          serverId: 'srv-openlist',
          srcDir: '/Movies',
          names: const <String>['demo.mkv'],
          isCut: true,
        );

    final failed = await notifier.pasteFromClipboard();
    expect(failed, isFalse);
    // Cut clipboard MUST still be preserved after a failed move!
    expect(container.read(remoteClipboardProvider), isNotNull);
    expect(container.read(remoteClipboardProvider)!.names, ['demo.mkv']);

    repo.failMoveItems = false;
    final succeeded = await notifier.pasteFromClipboard();
    expect(succeeded, isTrue);
    expect(container.read(remoteClipboardProvider), isNull);
  });

  test('ServerListNotifier migrates legacy SQLite passwords to Keychain, hydrates Rust, and scrubs SQLite', () async {
    final repo = FakeCoreRepository();
    final vault = MemorySecretStore();
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(vault),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await repo.dispose();
    });

    final loaded = await container.read(serverListProvider.future);
    expect(loaded.length, 1);
    // Legacy password 'secret' migrated into OS Keychain & Rust RAM...
    expect(await vault.readPassword('srv-openlist'), 'secret');
    expect(repo.serverSecrets['srv-openlist'], 'secret');
    // ...and scrubbed from SQLite!
    final rawInSqlite = await repo.listServers();
    expect(rawInSqlite.first.password, isEmpty);

    // Saving a new site never writes plaintext into SQLite.
    final created = await container
        .read(serverListProvider.notifier)
        .save(
          const ServerConfig(
            id: '',
            name: 'New Secure NAS',
            serverType: ServerType.webDav,
            baseUrl: 'https://dav.example.com',
            username: 'alice',
            password: 'top-secret-password',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
        );
    expect(created.password, isEmpty);
    expect(await vault.readPassword(created.id), 'top-secret-password');
    expect(repo.serverSecrets[created.id], 'top-secret-password');
    final allRaw = await repo.listServers();
    expect(allRaw.firstWhere((s) => s.id == created.id).password, isEmpty);

    // Removing a site clears SQLite, Keychain, and Rust in-memory vault.
    await container.read(serverListProvider.notifier).remove(created.id);
    expect(await vault.readPassword(created.id), isNull);
    expect(repo.serverSecrets.containsKey(created.id), isFalse);
  });

  testWidgets(
    'NativeFileBridge.cacheViaTransferQueue does not hang when transfer finishes before enqueue returns',
    (tester) async {
      final tmpDir = Directory.systemTemp.createTempSync('orbis_cache_test_');
      addTearDown(() {
        if (tmpDir.existsSync()) {
          tmpDir.deleteSync(recursive: true);
        }
      });

      final repo = _InstantCompleteDownloadRepo();
      addTearDown(repo.dispose);

      WidgetRef? capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                capturedRef = ref;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      final cachedPath = await tester.runAsync(() async {
        capturedRef!
            .read(appSettingsProvider.notifier)
            .setTempCacheDir(tmpDir.path);
        return NativeFileBridge.cacheViaTransferQueue(
          ref: capturedRef!,
          serverId: 'srv-openlist',
          entry: const FileEntry(
            name: 'tiny.txt',
            path: '/tiny.txt',
            isDir: false,
            size: 4,
            modifiedAt: 0,
            fileType: FileType.text,
          ),
        );
      });

      expect(cachedPath, isNotNull);
      expect(File(cachedPath!).existsSync(), isTrue);
    },
  );

  testWidgets(
    'Media3Backend handles real MethodChannel textureId, native events, and renders Media3VideoSurface in MediaPlayerPage',
    (tester) async {
      const methodChannel = MethodChannel('com.orbis.orbis/media3_player');
      const eventChannel = EventChannel('com.orbis.orbis/media3_events');
      final recordedCalls = <MethodCall>[];

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        methodChannel,
        (call) async {
          recordedCalls.add(call);
          if (call.method == 'open') {
            return <String, Object>{'textureId': 42};
          }
          if (call.method == 'setHardwareDecode') {
            return <String, Object>{'textureId': 43};
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          methodChannel,
          null,
        );
      });

      final backend = Media3Backend(
        channel: methodChannel,
        eventChannel: eventChannel,
        engineConfig: const PlayerEngineConfig(bufferMb: 64),
      );

      final repo = FakeCoreRepository();
      addTearDown(repo.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          playerBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      );
      addTearDown(container.dispose);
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

      // MediaPlayerPage MUST render real Media3VideoSurface with GPU Texture(42).
      expect(find.byType(Media3VideoSurface), findsOneWidget);
      final texWidget = tester.widget<Texture>(find.byType(Texture));
      expect(texWidget.textureId, 42);

      final openCall = recordedCalls.firstWhere((c) => c.method == 'open');
      expect((openCall.arguments as Map)['bufferMb'], 64);

      // Push native events (videoSize, position, tracks, subtitleCue).
      backend.handleNativeEvent(<String, Object>{
        'type': 'videoSize',
        'width': 1920,
        'height': 1080,
      });
      backend.handleNativeEvent(<String, Object>{
        'type': 'position',
        'positionMs': 15000,
        'durationMs': 120000,
      });
      backend.handleNativeEvent(<String, Object?>{
        'type': 'tracks',
        'audioTracks': <Map<String, Object?>>[
          <String, Object?>{
            'id': '0:0',
            'title': 'English',
            'language': 'en',
            'codec': 'aac',
            'isExternal': false,
          },
        ],
        'subtitleTracks': <Map<String, Object?>>[
          <String, Object?>{
            'id': '1:0',
            'title': 'Chinese',
            'language': 'zh',
            'codec': 'subrip',
            'isExternal': false,
          },
        ],
        'activeAudioTrackId': '0:0',
        'activeSubtitleTrackId': '1:0',
      });
      backend.handleNativeEvent(<String, Object>{
        'type': 'subtitleCue',
        'text': 'Hello from real Media3 ExoPlayer!',
      });
      await tester.pump();

      expect(backend.videoSizeListenable.value, const Size(1920, 1080));
      expect(backend.status.position, const Duration(seconds: 15));
      expect(backend.status.duration, const Duration(seconds: 120));
      expect(backend.status.audioTracks.length, 1);
      expect(backend.status.subtitleTracks.length, 1);
      expect(find.text('Hello from real Media3 ExoPlayer!'), findsOneWidget);

      // Cleanly unmount so dispose() cancels timers and calls native dispose.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(recordedCalls.any((c) => c.method == 'dispose'), isTrue);
    },
  );

  testWidgets(
    'LiveArchivePreviewPage deduplicates in-flight comic loads and enforces 8-page LRU cap',
    (tester) async {
      final repo = _TrackingArchiveRepo();
      addTearDown(repo.dispose);
      repo.archiveEntries['/Comics/long.cbz'] = <ArchiveEntryInfo>[
        for (var i = 0; i < 12; i++)
          ArchiveEntryInfo(
            name: 'page_${i.toString().padLeft(2, '0')}.jpg',
            compressedSize: 10000,
            uncompressedSize: 10000,
            compressionMethod: 0,
            localHeaderOffset: i * 10000,
            isDir: false,
          ),
      ];
      final gate0 = Completer<Uint8List>();
      repo.gates['page_00.jpg'] = gate0;

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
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
              remotePath: '/Comics/long.cbz',
              displayName: 'long.cbz',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Comic Mode'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      // Even across repeated rebuild frames while page_00 is pending, it is
      // requested ONLY ONCE (never spawned from build()).
      expect(repo.extractedNames.where((n) => n == 'page_00.jpg').length, 1);

      gate0.complete(Uint8List.fromList(<int>[1, 2, 3, 4]));
      repo.gates.remove('page_00.jpg');
      await tester.pumpAndSettle();

      // Swipe forward through 10 pages to overflow the 8-page LRU cache.
      for (var i = 0; i < 10; i++) {
        await tester.fling(find.byType(PageView), const Offset(-500, 0), 1200);
        await tester.pumpAndSettle();
      }
      // Swipe back to page 0: since page_00 was evicted by the 8-page LRU,
      // returning to page 0 triggers a second extraction.
      for (var i = 0; i < 10; i++) {
        await tester.fling(find.byType(PageView), const Offset(500, 0), 1200);
        await tester.pumpAndSettle();
      }
      expect(
        repo.extractedNames.where((n) => n == 'page_00.jpg').length,
        greaterThanOrEqualTo(2),
      );
    },
  );

  testWidgets(
    'EntryArtwork uses passthrough pool and ignores stale response after widget recycle',
    (tester) async {
      clearFolderCoverCache();
      final repo = _DelayedArtworkRepo();
      addTearDown(repo.dispose);
      final gateA = Completer<String>();
      final gateB = Completer<String>();
      repo.passthroughGates['/Photos/a.jpg'] = gateA;
      repo.passthroughGates['/Photos/b.jpg'] = gateB;

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      const entryA = FileEntry(
        name: 'a.jpg',
        path: '/Photos/a.jpg',
        isDir: false,
        size: 1000,
        modifiedAt: 0,
        fileType: FileType.image,
      );
      const entryB = FileEntry(
        name: 'b.jpg',
        path: '/Photos/b.jpg',
        isDir: false,
        size: 1000,
        modifiedAt: 0,
        fileType: FileType.image,
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: EntryArtwork(entry: entryA)),
          ),
        ),
      );
      await tester.pump();

      // Recycle the same widget slot to entryB before entryA resolves.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: EntryArtwork(entry: entryB)),
          ),
        ),
      );
      await tester.pump();

      // Resolve stale entryA first.
      gateA.complete('http://127.0.0.1:9999/pass?path=/Photos/a.jpg');
      await tester.pump();

      // Must NOT render entryA's stale URL on entryB's tile!
      expect(find.byType(Image), findsNothing);

      // Now resolve entryB.
      gateB.complete('http://127.0.0.1:9999/pass?path=/Photos/b.jpg');
      await tester.pump();
      await tester.pump();

      final img = tester.widget<Image>(find.byType(Image));
      final provider = img.image is ResizeImage
          ? (img.image as ResizeImage).imageProvider
          : img.image;
      expect(
        (provider as NetworkImage).url,
        'http://127.0.0.1:9999/pass?path=/Photos/b.jpg',
      );
      // Passthrough pool was used; Media playback pool remained untouched!
      expect(repo.resolvePassthroughCalls, 2);
      expect(repo.resolvePlaybackCalls, 0);
    },
  );

  testWidgets(
    'DesktopShell tabs preserve isolated directory snapshot and selection without refetching',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository();
      addTearDown(repo.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: DesktopShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Navigate Tab 1 into /Movies and select demo.mkv.
      await container.read(browserProvider.notifier).navigateTo('/Movies');
      await tester.pumpAndSettle();
      await tester.tap(find.text('demo.mkv'));
      await tester.pump();
      expect(find.text('1 selected'), findsOneWidget);

      // Open Tab 2 (starts at Home '/').
      await tester.tap(find.byTooltip('New tab (Ctrl+T)'));
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/');
      expect(find.text('1 selected'), findsNothing);

      final callsBeforeSwitchBack = repo.listDirectoryCalls;

      // Switch back to Tab 1 ('Movies') — restores /Movies and selection with ZERO refetch!
      await tester.tap(find.text('Movies').first);
      await tester.pumpAndSettle();

      expect(container.read(browserProvider).path, '/Movies');
      expect(find.text('1 selected'), findsOneWidget);
      expect(repo.listDirectoryCalls, callsBeforeSwitchBack);
    },
  );

  testWidgets(
    'SettingsPage honors nativeAndroidTvProvider and TvSettingsView traverses with single D-pad press',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          nativeAndroidTvProvider.overrideWithValue(true),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Must render 10-foot Dark Cinema TvSettingsView even under system light theme.
      expect(find.byType(TvSettingsView), findsOneWidget);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, const Color(0xFF070C16));

      // Retired dual-engine Player Engine card must not appear on TV.
      expect(find.text('Player Engine'), findsNothing);

      // Single arrowRight from left rail reaches Hardware Decode Mode card (no double-focus InkWell trap).
      expect(container.read(appSettingsProvider).hwdecMode, HwdecMode.autoSafe);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).hwdecMode, HwdecMode.disabled);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).hwdecMode, HwdecMode.autoSafe);
    },
  );
}
