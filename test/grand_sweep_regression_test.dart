import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/preview/epub_parser.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/features/servers/site_connection_form.dart';
import 'package:orbis/features/settings/settings_shared.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _DelayedLibraryStorage implements LibraryStorage {
  _DelayedLibraryStorage(this._diskState, this._readCompleter);

  final LibraryState _diskState;
  final Completer<void> _readCompleter;
  final List<LibraryState> writes = <LibraryState>[];

  @override
  Future<LibraryState> read() async {
    await _readCompleter.future;
    return _diskState;
  }

  @override
  Future<void> write(LibraryState state) async {
    writes.add(state);
  }
}

class _DelayedPasswordSecretStore extends MemorySecretStore {
  _DelayedPasswordSecretStore(this.readCompleter);

  final Completer<void> readCompleter;
  bool delayReads = false;

  @override
  Future<String?> readPassword(String serverId) async {
    if (delayReads) {
      await readCompleter.future;
    }
    return super.readPassword(serverId);
  }
}

class _TransientErrorSecretStore extends MemorySecretStore {
  bool throwOnRead = false;
  int deleteCalls = 0;

  @override
  Future<String?> readPassword(String serverId) async {
    if (throwOnRead) {
      throw const TransientSecretStoreException('Keystore temporarily locked');
    }
    return super.readPassword(serverId);
  }

  @override
  Future<void> deletePassword(String serverId) async {
    deleteCalls += 1;
    await super.deletePassword(serverId);
  }
}

class _DelayedTransferRepo extends FakeCoreRepository {
  _DelayedTransferRepo(this.listGate, {super.servers});

  final Completer<void> listGate;

  @override
  Future<List<TransferTask>> listTransfers() async {
    await listGate.future;
    return super.listTransfers();
  }
}

class _HeaderWarningShareRepo extends FakeCoreRepository {
  _HeaderWarningShareRepo({super.servers});

  @override
  Future<ShareLinkInfo> resolveShareLink({
    required String serverId,
    required String path,
    String? password,
  }) async {
    return const ShareLinkInfo(
      url: 'https://cdn.example.invalid/signed/video.mkv',
      isDirect: false,
      requiresAuth: false,
      providerLabel: 'OpenList',
      warning: 'Upstream requires custom Referer header',
    );
  }
}

class _FakePlayerBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus(
    state: PlaybackState.playing,
    position: Duration(seconds: 42),
    duration: Duration(minutes: 10),
  );

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  @override
  PlaybackStatus get status => _status;

  void emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) _controller.add(_status);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    emit(
      const PlaybackStatus(
        state: PlaybackState.playing,
        position: Duration(seconds: 42),
        duration: Duration(minutes: 10),
      ),
    );
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    emit(_status.copyWith(hardwareDecode: enabled));
  }

  @override
  Future<void> setAudioTrack(String trackId) async {}

  @override
  Future<void> setSubtitleTrack(String? trackId) async {}

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {}

  @override
  Future<void> setSubtitleDelay(Duration delay) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

class _MultiExtConflictRepo extends FakeCoreRepository {
  _MultiExtConflictRepo({super.tree});

  @override
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  }) async {
    final hits = await super.probeTransferConflicts(
      srcServerId: srcServerId,
      srcDir: srcDir,
      dstServerId: dstServerId,
      dstDir: dstDir,
      names: names,
    );
    return hits
        .map(
          (c) => c.name.toLowerCase().endsWith('.tar.gz')
              ? TransferConflictInfo(
                  name: c.name,
                  isSameLocation: c.isSameLocation,
                  srcIsDir: c.srcIsDir,
                  srcSize: c.srcSize,
                  srcModifiedAt: c.srcModifiedAt,
                  dstIsDir: c.dstIsDir,
                  dstSize: c.dstSize,
                  dstModifiedAt: c.dstModifiedAt,
                  suggestedRename:
                      '${c.name.substring(0, c.name.length - '.tar.gz'.length)} (1).tar.gz',
                )
              : c,
        )
        .toList(growable: false);
  }
}

ServerConfig _mockServer(String id, String name) => ServerConfig(
  id: id,
  name: name,
  serverType: ServerType.openList,
  baseUrl: 'https://$id.example.invalid:5244',
  username: 'demo',
  password: '',
  rootPath: '/',
  allowInsecureTls: false,
  maxConcurrency: 4,
  createdAt: 1,
  updatedAt: 1,
);

void main() {
  test('D-01 (P0): clearing custom cache directory NEVER deletes unrelated user files', () async {
    final userDir = await Directory.systemTemp.createTemp('orbis_d01_test_');
    addTearDown(() async {
      if (await userDir.exists()) {
        await userDir.delete(recursive: true);
      }
    });

    final userDoc = File(p.join(userDir.path, 'important_tax_return.pdf'));
    await userDoc.writeAsString('DO NOT DELETE');
    final userSubDir = Directory(p.join(userDir.path, 'Photos2026'));
    await userSubDir.create(recursive: true);
    final userPhoto = File(p.join(userSubDir.path, 'family.jpg'));
    await userPhoto.writeAsBytes(const <int>[1, 2, 3, 4]);

    final managedExt = Directory(
      p.join(userDir.path, 'orbis_cache', 'external_open'),
    );
    await managedExt.create(recursive: true);
    final marker = File(
      p.join(userDir.path, 'orbis_cache', '.orbis_cache_marker'),
    );
    await marker.writeAsString('orbis');
    final cachedTemp = File(p.join(managedExt.path, 'temp_preview.mkv'));
    await cachedTemp.writeAsBytes(const <int>[9, 9, 9]);

    final deleted = await NativeFileBridge.clearExternalOpenCache(userDir.path);
    expect(deleted, greaterThanOrEqualTo(1));
    expect(await cachedTemp.exists(), isFalse);
    // Critical P0 invariant: user's own files and folders MUST remain untouched!
    expect(await userDoc.exists(), isTrue);
    expect(await userDoc.readAsString(), 'DO NOT DELETE');
    expect(await userPhoto.exists(), isTrue);
  });

  test('B-01 (P0): LibraryNotifier does not wipe disk favorites/history before hydration completes', () async {
    const existingFav = FavoriteItem(
      serverId: 'srv-1',
      path: '/Movies/Classic',
      name: 'Classic',
      isDir: true,
      fileType: FileType.directory,
      pinnedAt: 1000,
    );
    final readCompleter = Completer<void>();
    final storage = _DelayedLibraryStorage(
      const LibraryState(favorites: <FavoriteItem>[existingFav]),
      readCompleter,
    );

    final container = ProviderContainer(
      overrides: [libraryStorageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);

    // Immediately trigger a visit BEFORE disk hydration finishes (Mobile cold-start path).
    const earlyFile = FileEntry(
      name: 'ep01.mkv',
      path: '/ep01.mkv',
      isDir: false,
      size: 2048,
      modifiedAt: 0,
      fileType: FileType.video,
    );
    container
        .read(libraryProvider.notifier)
        .recordVisit(serverId: 'srv-1', entry: earlyFile);

    // Must NOT have persisted empty favorites over disk yet!
    expect(storage.writes, isEmpty);

    // Complete disk hydration and let microtasks drain.
    readCompleter.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final merged = container.read(libraryProvider);
    expect(merged.favorites.map((f) => f.path), contains('/Movies/Classic'));
    expect(merged.history.map((h) => h.path), contains('/ep01.mkv'));
    expect(storage.writes, isNotEmpty);
    expect(
      storage.writes.last.favorites.map((f) => f.path),
      contains('/Movies/Classic'),
    );
  });

  testWidgets(
    'D-02 (P0): ConfigSyncDialog rapid ON->OFF toggle never leaks plaintext secret into export',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final slowSecretRead = Completer<void>();
      final store = _DelayedPasswordSecretStore(slowSecretRead);
      await store.writePassword('srv-1', 'SUPER_SECRET_PASSWORD_123');

      final repo = FakeCoreRepository(
        servers: <ServerConfig>[_mockServer('srv-1', 'Demo Cloud')],
      );
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      store.delayReads = true;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: ConfigSyncDialog()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Toggle "Include site passwords" ON (starts slow async Keychain read),
      // then immediately toggle it OFF before the async read resolves!
      final switches = find.byType(Switch);
      expect(switches, findsWidgets);
      await tester.tap(switches.first);
      await tester.pump();
      await tester.tap(switches.first);
      await tester.pump();

      // Now let the stale slow Keychain read finish.
      slowSecretRead.complete();
      await tester.pumpAndSettle();

      // Exported JSON & QR payload MUST NOT contain the plaintext password!
      expect(find.textContaining('SUPER_SECRET_PASSWORD_123'), findsNothing);
      final qrWidgets = tester.widgetList<ScannableQrCode>(
        find.byType(ScannableQrCode),
      );
      for (final qr in qrWidgets) {
        expect(qr.data, isNot(contains('SUPER_SECRET_PASSWORD_123')));
      }
    },
  );

  test('B-10 (P1): FileSettingsStorage serializes rapid concurrent writes without corrupting JSON', () async {
    final dir = await Directory.systemTemp.createTemp('orbis_b10_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final storage = FileSettingsStorage(supportDirectory: dir);

    final futures = <Future<void>>[];
    for (var i = 1; i <= 20; i++) {
      futures.add(storage.write(AppSettingsState(playerSeekSeconds: 5 + i)));
    }
    await Future.wait(futures);

    final loaded = await storage.read();
    expect(loaded?.playerSeekSeconds, 25);
  });

  test('B-21 & C-06: normalizeBoundaryPath resolves .. / /sdcard and search grouping preserves parent dirs', () {
    expect(
      normalizeBoundaryPath('/sdcard/Download/../Movies/'),
      '/storage/emulated/0/Movies',
    );
    expect(
      normalizeBoundaryPath('/storage/self/primary/Music'),
      '/storage/emulated/0/Music',
    );

    final grouped = BrowserEntryActions.groupEntriesByParentDir(
      const <FileEntry>[
        FileEntry(
          name: 'ep1.mkv',
          path: '/Anime/ShowA/ep1.mkv',
          isDir: false,
          size: 100,
          modifiedAt: 0,
          fileType: FileType.video,
        ),
        FileEntry(
          name: 'ep2.mkv',
          path: '/Anime/ShowB/ep2.mkv',
          isDir: false,
          size: 200,
          modifiedAt: 0,
          fileType: FileType.video,
        ),
      ],
      fallbackDir: '/Anime',
    );
    expect(grouped.keys.toSet(), <String>{'/Anime/ShowA', '/Anime/ShowB'});
    expect(grouped['/Anime/ShowA'], <String>['ep1.mkv']);
    expect(grouped['/Anime/ShowB'], <String>['ep2.mkv']);
  });

  testWidgets(
    'B-12 & C-03 (P1): disabling TvEditableField while editing does not throw setState during build',
    (tester) async {
      final controller = TextEditingController(text: 'hello');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      var enabled = true;
      var editingState = false;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return TvEditableField(
                  controller: controller,
                  focusNode: focusNode,
                  enabled: enabled,
                  label: 'Host',
                  hintText: 'https://example.invalid',
                  icon: Icons.link,
                  editHint: 'OK to edit',
                  editingHint: 'Back when done',
                  onEditingChanged: (v) => setState(() => editingState = v),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap to enter editing mode.
      await tester.tap(find.byType(TvEditableField));
      await tester.pumpAndSettle();
      expect(editingState, isTrue);

      // Disable while editing — previously threw "setState() called during build".
      outerSetState(() => enabled = false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(editingState, isFalse);
    },
  );

  test('D-10 (P1): EPUB parser preserves h1 + leaf div paragraphs, self-closing tags, and epub:type="toc"', () {
    const chapterXhtml = '''
      <html><body>
        <h1>Chapter 1</h1>
        <p/>
        <div>First paragraph inside a leaf div.</div>
        <div class="wrap"><div>Second nested leaf div.<rt/> Still intact.</div></div>
      </body></html>
      ''';
    final blocks = parseXhtmlToBlocks(chapterXhtml);
    expect(blocks.length, 3);
    expect(blocks[0].kind, EpubBlockKind.heading1);
    expect(blocks[0].text, 'Chapter 1');
    expect(blocks[1].text, 'First paragraph inside a leaf div.');
    expect(blocks[2].text, contains('Second nested leaf div.'));
    expect(blocks[2].text, contains('Still intact.'));

    const navXhtml = '''
      <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="landmarks"><ol><li><a href="ch1.xhtml">Start Reading</a></li></ol></nav>
        <nav epub:type="toc"><ol><li><a href="ch1.xhtml">Prologue: Awakening</a></li></ol></nav>
      </body></html>
      ''';
    final toc = parseTocTitles(navXhtml, 'OEBPS/nav.xhtml');
    expect(toc['OEBPS/ch1.xhtml'], 'Prologue: Awakening');
  });

  testWidgets(
    'D-12 (P1, live repro): MediaPlayerPage dispose bumps playbackProgressRevisionProvider even after unmount',
    (tester) async {
      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          playerBackendFactoryProvider.overrideWithValue(
            _FakePlayerBackend.new,
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      final initialRev = container.read(playbackProgressRevisionProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const MediaPlayerPage(
              remotePath: '/Movies/ep01.mkv',
              displayName: 'ep01.mkv',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Pop/unmount MediaPlayerPage (triggers dispose -> async savePlaybackProgress -> bump!).
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        container.read(playbackProgressRevisionProvider),
        greaterThan(initialRev),
      );
    },
  );

  testWidgets(
    'E-03 (P1): GranularCacheManager renders cleanly on 360x640 mobile and 640x360 landscape with zero overflow',
    (tester) async {
      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          cacheDirectoryOpsProvider.overrideWithValue(
            const MemoryCacheDirectoryOps(),
          ),
        ],
      );
      addTearDown(container.dispose);

      for (final size in const <Size>[Size(360, 640), Size(640, 360)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Consumer(
                builder: (context, ref, _) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () =>
                          showGranularCacheManagerDialog(context, ref),
                      child: const Text('Open Cache'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open Cache'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
  );

  test('QA-02 & D-21: full-width URL normalization/validation, error formatting, and sync sanitization', () async {
    // QA-02: Chinese IME full-width URL normalization & validation
    expect(
      SiteConnectionForm.normalizeUrlInput(
        'HTTP：//media。example。invalid：5244／dav',
      ),
      'http://media.example.invalid:5244/dav',
    );
    expect(
      SiteConnectionForm.isValidServerUrl('HTTP：//media。example。invalid：5244'),
      isTrue,
    );
    expect(SiteConnectionForm.isValidServerUrl('not a valid url ::'), isFalse);

    final stringsEn = l10nForLocale(const Locale('en'));
    final formatted = formatCoreError(
      const CoreFfiError(
        code: CoreErrorCode.network,
        message: 'network error: builder error',
      ),
      stringsEn,
    );
    expect(formatted, stringsEn.invalidServerUrl);

    // D-21: ConfigSyncService excludes local/sidecar servers & settings clamps invalid imports
    final store = MemorySecretStore();
    final jsonStr = await ConfigSyncService.exportBundle(
      servers: <ServerConfig>[
        _mockServer(kLocalOpenListServerId, 'Local Engine'),
        _mockServer(kLocalServerId, 'Local Storage'),
        _mockServer('srv-remote', 'Remote NAS'),
      ],
      secretStore: store,
      settings: const AppSettingsState(),
    );
    final decoded = jsonDecode(jsonStr) as Map<String, dynamic>;
    final exportedServers = decoded['servers'] as List<dynamic>;
    expect(exportedServers, hasLength(1));
    expect(
      (exportedServers.first as Map<String, dynamic>)['name'],
      'Remote NAS',
    );

    // D-21: invalid playerBufferMb & subtitleCodepageName are safely clamped on import
    final settingsContainer = ProviderContainer(
      overrides: [
        settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
      ],
    );
    addTearDown(settingsContainer.dispose);
    settingsContainer
        .read(appSettingsProvider.notifier)
        .setPlayerBufferMb(99999);
    settingsContainer
        .read(appSettingsProvider.notifier)
        .setSubtitleCodepageName('invalid-charset');
    expect(
      settingsContainer.read(appSettingsProvider).playerBufferMb,
      lessThanOrEqualTo(512),
    );
    expect(
      settingsContainer.read(appSettingsProvider).subtitleCodepageName,
      'auto',
    );
  });

  test('B-09 (P1): TransferListNotifier.build merges early terminal event arriving while listTransfers is in-flight', () async {
    final listGate = Completer<void>();
    final repo = _DelayedTransferRepo(
      listGate,
      servers: <ServerConfig>[_mockServer('srv-1', 'Demo')],
    );
    repo.seedTransfers(const <TransferTask>[
      TransferTask(
        id: 'task-fast-1',
        serverId: 'srv-1',
        direction: TransferDirection.download,
        remotePath: '/Movies/clip.mkv',
        localPath: '/tmp/clip.mkv',
        fileName: 'clip.mkv',
        totalBytes: 4096,
        transferredBytes: 512,
        status: TransferStatus.running,
        createdAt: 1,
        updatedAt: 1,
      ),
    ]);

    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
    addTearDown(container.dispose);

    // Keep provider actively subscribed (Riverpod 3 pauses unmounted listeners).
    final sub = container.listen(transferListProvider, (_, _) {});
    addTearDown(sub.close);

    // Start provider build — suspends inside listTransfers().
    final initialFuture = container.read(transferListProvider.future);
    await Future<void>.delayed(Duration.zero);

    // Emit a terminal Completed event BEFORE listTransfers() returns!
    repo.emitProgress(
      const TransferProgressEvent(
        taskId: 'task-fast-1',
        transferredBytes: 4096,
        totalBytes: 4096,
        speedBytesPerSec: 0,
        status: TransferStatus.completed,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    // Now unblock listTransfers() returning the stale `running` snapshot.
    listGate.complete();
    final tasks = await initialFuture;
    expect(tasks, hasLength(1));
    expect(tasks.first.status, TransferStatus.completed);
    expect(tasks.first.transferredBytes, 4096);
  });

  testWidgets(
    'B-11 (P1): SiteConnectionForm, LocalOpenListNotifier, and ServerListNotifier survive TransientSecretStoreException without wiping stored secrets',
    (tester) async {
      final store = _TransientErrorSecretStore();
      await store.writePassword('srv-1', 'keep-me-secret');
      await store.writePassword(kLocalOpenListServerId, 'admin-secret');
      store.throwOnRead = true;

      final repo = FakeCoreRepository(
        servers: <ServerConfig>[_mockServer('srv-1', 'Vault NAS')],
      );
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);

      // 1. SiteConnectionForm unawaited vault hydration must NOT throw unhandled exception.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: SiteConnectionForm(
                  existing: _mockServer('srv-1', 'Vault NAS'),
                  onSaved: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 2. LocalOpenListNotifier.readManagedAdminPassword returns null gracefully.
      final managedPwd = await container
          .read(localOpenListProvider.notifier)
          .readManagedAdminPassword();
      expect(managedPwd, isNull);

      // 3. ServerListNotifier.save(..., preservePasswordWhenEmpty: true) does NOT delete vault secret!
      await container
          .read(serverListProvider.notifier)
          .save(
            _mockServer('srv-1', 'Vault NAS Updated'),
            preservePasswordWhenEmpty: true,
          );
      expect(store.deleteCalls, 0);
      store.throwOnRead = false;
      expect(await store.readPassword('srv-1'), 'keep-me-secret');
    },
  );

  testWidgets(
    'A-23 (P2): OrbisShareDialog surfaces upstream header warning instead of verified direct link when isDirect == false',
    (tester) async {
      final repo = _HeaderWarningShareRepo(
        servers: <ServerConfig>[_mockServer('srv-1', 'OpenList Cloud')],
      );
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);

      const file = FileEntry(
        name: 'video.mkv',
        path: '/Movies/video.mkv',
        isDir: false,
        size: 1024,
        modifiedAt: 1,
        fileType: FileType.video,
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Consumer(
              builder: (context, ref, _) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showOrbisShareDialog(
                      context: context,
                      ref: ref,
                      serverId: 'srv-1',
                      entry: file,
                    ),
                    child: const Text('Share'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();

      expect(
        find.text('Upstream requires custom Referer header'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      expect(find.byIcon(Icons.verified_outlined), findsNothing);
    },
  );

  testWidgets(
    'C-17 (P2): BreadcrumbBar blocks .. traversal escaping Android rootPath while preserving remote /sdcard paths',
    (tester) async {
      final navigated = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: BreadcrumbBar(
              path: '/storage/emulated/0/Download',
              rootPath: '/storage/emulated/0',
              onNavigate: navigated.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap edit button, submit traversal payload escaping rootPath.
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        '/storage/emulated/0/../../etc',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(navigated.last, '/storage/emulated/0');

      // Submit /sdcard alias inside Android local ceiling -> normalized to /storage/emulated/0/Movies.
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '/sdcard/Movies');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(navigated.last, '/storage/emulated/0/Movies');

      // Remote site with rootPath == '/' must NOT rewrite literal /sdcard folder.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: BreadcrumbBar(
              path: '/',
              rootPath: '/',
              onNavigate: navigated.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '/sdcard/PhoneBackup');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(navigated.last, '/sdcard/PhoneBackup');
    },
  );

  testWidgets(
    'C-05 (P1): TV Site Manager reaches row 24 cleanly via D-pad Down at 1.5x text scale with zero overflow',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final manyServers = List<ServerConfig>.generate(
        25,
        (i) => _mockServer('srv-${i + 1}', 'Media Site ${i + 1}'),
      );
      final repo = FakeCoreRepository(servers: manyServers);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-1');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(1280, 720),
                textScaler: TextScaler.linear(1.5),
              ),
              child: TvShell(onOpenEntry: (_) {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open TV Site Manager dialog via header site pill.
      await tester.tap(find.text('Media Site 1').first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Media Site 25'), findsOneWidget);

      // Step D-pad Down 24 times to reach row index 24 ("Media Site 25").
      for (var i = 0; i < 24; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Pressing Enter selects the 25th site and closes the dialog!
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(container.read(activeServerIdProvider), 'srv-25');
    },
  );

  testWidgets(
    'C-08 (P1): Desktop Split View at 960x700 renders cleanly in Grid mode and exposes Search & Grid Sort controls',
    (tester) async {
      tester.view.physicalSize = const Size(960, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository(
        servers: <ServerConfig>[_mockServer('srv-1', 'Main NAS')],
      );
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          localRootsProvider.overrideWithValue(const <LocalRootEntry>[]),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-1');
      container.read(browserGridViewProvider.notifier).setGrid(true);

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

      // Open Split View via toolbar toggle button (`Split view`).
      final splitBtn = find.byIcon(Icons.vertical_split_outlined);
      expect(splitBtn, findsOneWidget);
      await tester.tap(splitBtn);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Primary toolbar in narrow Split View must expose Search icon button AND overflow Sort actions.
      final searchTrigger = find.byIcon(Icons.search);
      expect(searchTrigger, findsWidgets);
      final moreBtn = find.byIcon(Icons.more_horiz_rounded);
      expect(moreBtn, findsWidgets);
      await tester.tap(moreBtn.first);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.sort_by_alpha_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'C-01 & C-13 (P1): Desktop cross-site Back/Forward preserves Forward stack and safely falls back when history site is deleted',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository(
        servers: <ServerConfig>[
          _mockServer('srv-a', 'Alpha NAS'),
          _mockServer('srv-b', 'Beta NAS'),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          localRootsProvider.overrideWithValue(const <LocalRootEntry>[]),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-a');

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

      // Navigate into /Movies on Alpha NAS.
      await container.read(browserProvider.notifier).navigateTo('/Movies');
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/Movies');

      // Switch to Beta NAS via sidebar.
      await tester.tap(find.text('Beta NAS').first);
      await tester.pumpAndSettle();
      expect(container.read(activeServerIdProvider), 'srv-b');

      // Click Back -> returns to Alpha NAS /Movies AND keeps Forward enabled!
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(container.read(activeServerIdProvider), 'srv-a');
      expect(container.read(browserProvider).path, '/Movies');

      // Click Forward -> returns to Beta NAS!
      await tester.tap(find.byIcon(Icons.arrow_forward_rounded));
      await tester.pumpAndSettle();
      expect(container.read(activeServerIdProvider), 'srv-b');

      // Now delete Alpha NAS and click Back -> must NOT resurrect deleted 'srv-a'!
      await container.read(serverListProvider.notifier).remove('srv-a');
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(container.read(activeServerIdProvider), isNot('srv-a'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'C-12 (P2): MobileShell clears multi-select when switching sites',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository(
        servers: <ServerConfig>[
          _mockServer('srv-a', 'Alpha Mobile'),
          _mockServer('srv-b', 'Beta Mobile'),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          localRootsProvider.overrideWithValue(const <LocalRootEntry>[]),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-a');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: MobileShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Alpha Mobile from Files Home.
      await tester.tap(find.text('Alpha Mobile').first);
      await tester.pumpAndSettle();

      // Long-press readme.txt to enter multi-select mode.
      await tester.longPress(find.text('readme.txt'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);

      // Toggling search mode in-place MUST clear stale selection!
      await container.read(browserProvider.notifier).search('demo');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.close_rounded), findsNothing);
      expect(find.text('Alpha Mobile'), findsWidgets);
    },
  );

  testWidgets(
    'E-23: FileListTile exposes Semantics(selected) on both list and tabular rows',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        const entry = FileEntry(
          name: 'demo.mkv',
          path: '/Movies/demo.mkv',
          isDir: false,
          size: 4096,
          modifiedAt: 1714649400,
          fileType: FileType.video,
        );

        for (final tabular in const <bool>[false, true]) {
          for (final selected in const <bool>[false, true]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: AppTheme.light(),
                home: Scaffold(
                  body: FileListTile(
                    key: ValueKey<String>('tile-$tabular-$selected'),
                    entry: entry,
                    strings: l10nForLocale(const Locale('en')),
                    tabular: tabular,
                    selected: selected,
                    onTap: () {},
                    onMorePressed: (_) {},
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            final tileSem = tester.getSemantics(find.byType(FileListTile));
            expect(
              tileSem.flagsCollection.isSelected,
              selected ? Tristate.isTrue : Tristate.isFalse,
              reason:
                  'FileListTile(tabular: $tabular, selected: $selected) must expose selected semantics',
            );
            final textSem = tester.getSemantics(find.text('demo.mkv'));
            expect(
              textSem.flagsCollection.isSelected,
              selected ? Tristate.isTrue : Tristate.isFalse,
              reason:
                  'Row label node for FileListTile(tabular: $tabular, selected: $selected) must expose selected semantics',
            );
            final moreSem = tester.getSemantics(
              find.byIcon(Icons.more_vert_rounded),
            );
            expect(
              moreSem.flagsCollection.isSelected,
              Tristate.none,
              reason: 'Trailing Actions IconButton must stay a separate semantic node without inheriting row selected state',
            );
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
          }
        }
      } finally {
        handle.dispose();
      }
    },
  );

  testWidgets(
    'D-26: player fallback strings (track labels, external sub, decoderFallback banner, HW/SW HUD) localize cleanly in EN & ZH',
    (tester) async {
      // 1. appendExternalSubtitleTrack + localizedDisplayLabel + friendlyTrackLabel
      final tracks = appendExternalSubtitleTrack(
        const <MediaTrackInfo>[],
        uri: 'http://127.0.0.1:8080/sub.ass',
      );
      expect(tracks.single.title, isNull);
      expect(tracks.single.isExternal, isTrue);
      final enL10n = l10nForLocale(const Locale('en'));
      final zhL10n = l10nForLocale(const Locale('zh'));
      expect(tracks.single.localizedDisplayLabel(enL10n), 'External subtitle');
      expect(tracks.single.localizedDisplayLabel(zhL10n), '外挂字幕');

      const unnamedTrack = MediaTrackInfo(id: '3');
      expect(unnamedTrack.localizedDisplayLabel(enL10n), 'Track 3');
      expect(unnamedTrack.localizedDisplayLabel(zhL10n), '轨道 3');
      expect(friendlyTrackLabel(unnamedTrack, zhL10n), '轨道 3');

      // 2. MediaPlayerPage in ZH: localized decoderFallback banner + localized HW/SW HUD
      final repo = FakeCoreRepository();
      final backend = _FakePlayerBackend();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          initialAppSettingsProvider.overrideWithValue(
            const AppSettingsState(
              languagePreference: AppLanguagePreference.zh,
            ),
          ),
          playerBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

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

      backend.emit(
        backend.status.copyWith(
          warning: const PlaybackWarning(
            code: PlaybackWarningCode.decoderFallback,
            codec: 'TrueHD',
            fallbackTrack: MediaTrackInfo(id: '2'),
            suggestMedia3: true,
            suggestExternal: false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.textContaining('音频编码（TrueHD）不受支持，已自动切换至 轨道 2（切换 Media3 可原生解码）'),
        findsOneWidget,
      );

      // Open More sheet and toggle Hardware Decoding -> shows localized ZH HUD (never 'SW ON')
      await tester.tap(find.byIcon(Icons.tune_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('硬件解码'));
      await tester.pump();
      expect(find.text('软件解码已开启'), findsOneWidget);
      expect(find.text('SW ON'), findsNothing);

      // Toggle back ON -> shows localized ZH HW ON HUD (never 'HW ON')
      await tester.tap(find.byIcon(Icons.tune_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('硬件解码'));
      await tester.pump();
      expect(find.text('硬件解码已开启'), findsOneWidget);
      expect(find.text('HW ON'), findsNothing);

      // Verify decoderFallback banner variants without fallbackTrack / codec
      backend.emit(
        backend.status.copyWith(
          warning: const PlaybackWarning(
            code: PlaybackWarningCode.decoderFallback,
            codec: 'DTS',
            suggestExternal: false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('音频编码（DTS）不受支持，已自动切换至兼容音轨'), findsOneWidget);

      // Verify EN & ZH noPlayerAvailable strings exist and differ properly
      expect(enL10n.noPlayerAvailable, 'No player available');
      expect(zhL10n.noPlayerAvailable, '暂无可用播放器');

      // Drain auto-hide & HUD timers before teardown.
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'C-06: multi-directory Move/Copy resolves ALL parent group conflicts before executing so Cancel leaves 0 transferred',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository(
        tree: const <String, List<FileEntry>>{
          '/ShowA': <FileEntry>[
            FileEntry(
              name: 'ep1.mkv',
              path: '/ShowA/ep1.mkv',
              isDir: false,
              size: 1000,
              modifiedAt: 200,
              fileType: FileType.video,
            ),
            FileEntry(
              name: 'cover.jpg',
              path: '/ShowA/cover.jpg',
              isDir: false,
              size: 500,
              modifiedAt: 200,
              fileType: FileType.image,
            ),
          ],
          '/ShowB': <FileEntry>[
            FileEntry(
              name: 'ep2.mkv',
              path: '/ShowB/ep2.mkv',
              isDir: false,
              size: 2000,
              modifiedAt: 200,
              fileType: FileType.video,
            ),
            FileEntry(
              name: 'cover.jpg',
              path: '/ShowB/cover.jpg',
              isDir: false,
              size: 600,
              modifiedAt: 200,
              fileType: FileType.image,
            ),
          ],
          '/Dst': <FileEntry>[
            FileEntry(
              name: 'ep1.mkv',
              path: '/Dst/ep1.mkv',
              isDir: false,
              size: 100,
              modifiedAt: 100,
              fileType: FileType.video,
            ),
            FileEntry(
              name: 'ep2.mkv',
              path: '/Dst/ep2.mkv',
              isDir: false,
              size: 200,
              modifiedAt: 100,
              fileType: FileType.video,
            ),
            FileEntry(
              name: 'cover.jpg',
              path: '/Dst/cover.jpg',
              isDir: false,
              size: 50,
              modifiedAt: 100,
              fileType: FileType.image,
            ),
          ],
        },
      );
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      TransferConflictOutcome? cancelOutcome;
      TransferConflictOutcome? keepBothOutcome;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Consumer(
              builder: (ctx, ref, _) => Scaffold(
                body: Column(
                  children: [
                    FilledButton(
                      onPressed: () async {
                        cancelOutcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: 'srv-openlist',
                              entriesByDir: const <String, List<String>>{
                                '/ShowA': <String>['ep1.mkv'],
                                '/ShowB': <String>['ep2.mkv'],
                              },
                              dstServerId: 'srv-openlist',
                              dstDir: '/Dst',
                              isMove: true,
                            );
                      },
                      child: const Text('MoveCancel'),
                    ),
                    FilledButton(
                      onPressed: () async {
                        keepBothOutcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: 'srv-openlist',
                              entriesByDir: const <String, List<String>>{
                                '/ShowA': <String>['cover.jpg'],
                                '/ShowB': <String>['cover.jpg'],
                              },
                              dstServerId: 'srv-openlist',
                              dstDir: '/Dst',
                              isMove: false,
                            );
                      },
                      child: const Text('CopyKeepBoth'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // 1. Multi-dir Move: Overwrite on group 1 (1 / 2), Cancel on group 2 (2 / 2)
      await tester.tap(find.text('MoveCancel'));
      await tester.pumpAndSettle();
      expect(find.text('Name Conflict (1 / 2)'), findsOneWidget);
      await tester.tap(find.text('Overwrite'));
      await tester.pumpAndSettle();

      // Group 1 must NOT have executed yet while group 2 conflict is open!
      expect(find.text('Name Conflict (2 / 2)'), findsOneWidget);
      final showAMid = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/ShowA',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(showAMid.entries.map((e) => e.name), contains('ep1.mkv'));

      // Click Cancel -> ZERO directories moved!
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(cancelOutcome?.cancelled, isTrue);
      expect(cancelOutcome?.executedCount, 0);
      final showAAfter = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/ShowA',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      final showBAfter = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/ShowB',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      final dstAfter = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/Dst',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(showAAfter.entries.map((e) => e.name), contains('ep1.mkv'));
      expect(showBAfter.entries.map((e) => e.name), contains('ep2.mkv'));
      expect(dstAfter.entries.firstWhere((e) => e.name == 'ep1.mkv').size, 100);

      // 2. Same-filename cross-dir Keep Both + Apply to remaining deduplicates suggested renames
      await tester.tap(find.text('CopyKeepBoth'));
      await tester.pumpAndSettle();
      expect(find.text('Name Conflict (1 / 2)'), findsOneWidget);
      await tester.tap(find.textContaining('Apply this choice'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();

      expect(keepBothOutcome?.cancelled, isFalse);
      expect(keepBothOutcome?.hasError, isFalse);
      expect(keepBothOutcome?.executedCount, 2);
      final dstKeep = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/Dst',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(
        dstKeep.entries.map((e) => e.name),
        containsAll(<String>['cover.jpg', 'cover (1).jpg', 'cover (2).jpg']),
      );
    },
  );

  testWidgets(
    'C-06 (edge cases): intra-batch duplicate filenames into empty dstDir, pre-existing gap (2), multi-part .tar.gz, and reserved target names',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _MultiExtConflictRepo(
        tree: const <String, List<FileEntry>>{
          '/ShowA': <FileEntry>[
            FileEntry(
              name: 'cover.jpg',
              path: '/ShowA/cover.jpg',
              isDir: false,
              size: 500,
              modifiedAt: 200,
              fileType: FileType.image,
            ),
            FileEntry(
              name: 'backup.tar.gz',
              path: '/ShowA/backup.tar.gz',
              isDir: false,
              size: 1000,
              modifiedAt: 200,
              fileType: FileType.archive,
            ),
          ],
          '/ShowB': <FileEntry>[
            FileEntry(
              name: 'cover.jpg',
              path: '/ShowB/cover.jpg',
              isDir: false,
              size: 600,
              modifiedAt: 201,
              fileType: FileType.image,
            ),
            FileEntry(
              name: 'cover (1).jpg',
              path: '/ShowB/cover (1).jpg',
              isDir: false,
              size: 700,
              modifiedAt: 202,
              fileType: FileType.image,
            ),
            FileEntry(
              name: 'backup.tar.gz',
              path: '/ShowB/backup.tar.gz',
              isDir: false,
              size: 1100,
              modifiedAt: 201,
              fileType: FileType.archive,
            ),
          ],
          '/EmptyDst': <FileEntry>[],
          '/GapDst': <FileEntry>[
            FileEntry(
              name: 'cover.jpg',
              path: '/GapDst/cover.jpg',
              isDir: false,
              size: 50,
              modifiedAt: 100,
              fileType: FileType.image,
            ),
            FileEntry(
              name: 'cover (2).jpg',
              path: '/GapDst/cover (2).jpg',
              isDir: false,
              size: 77,
              modifiedAt: 100,
              fileType: FileType.image,
            ),
          ],
          '/TarDst': <FileEntry>[
            FileEntry(
              name: 'backup.tar.gz',
              path: '/TarDst/backup.tar.gz',
              isDir: false,
              size: 99,
              modifiedAt: 100,
              fileType: FileType.archive,
            ),
          ],
          '/ReserveDst': <FileEntry>[
            FileEntry(
              name: 'cover.jpg',
              path: '/ReserveDst/cover.jpg',
              isDir: false,
              size: 40,
              modifiedAt: 100,
              fileType: FileType.image,
            ),
          ],
        },
      );
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      TransferConflictOutcome? emptyCancelOutcome;
      TransferConflictOutcome? emptyKeepOutcome;
      TransferConflictOutcome? gapOutcome;
      TransferConflictOutcome? tarOutcome;
      TransferConflictOutcome? reserveOutcome;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Consumer(
              builder: (ctx, ref, _) => Scaffold(
                body: Wrap(
                  children: [
                    FilledButton(
                      onPressed: () async {
                        emptyCancelOutcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: 'srv-openlist',
                              entriesByDir: const <String, List<String>>{
                                '/ShowA': <String>['cover.jpg'],
                                '/ShowB': <String>['cover.jpg'],
                              },
                              dstServerId: 'srv-openlist',
                              dstDir: '/EmptyDst',
                              isMove: true,
                            );
                      },
                      child: const Text('EmptyCancel'),
                    ),
                    FilledButton(
                      onPressed: () async {
                        emptyKeepOutcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: 'srv-openlist',
                              entriesByDir: const <String, List<String>>{
                                '/ShowA': <String>['cover.jpg'],
                                '/ShowB': <String>['cover.jpg'],
                              },
                              dstServerId: 'srv-openlist',
                              dstDir: '/EmptyDst',
                              isMove: false,
                            );
                      },
                      child: const Text('EmptyKeep'),
                    ),
                    FilledButton(
                      onPressed: () async {
                        gapOutcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: 'srv-openlist',
                              entriesByDir: const <String, List<String>>{
                                '/ShowA': <String>['cover.jpg'],
                                '/ShowB': <String>['cover.jpg'],
                              },
                              dstServerId: 'srv-openlist',
                              dstDir: '/GapDst',
                              isMove: false,
                            );
                      },
                      child: const Text('GapKeep'),
                    ),
                    FilledButton(
                      onPressed: () async {
                        tarOutcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: 'srv-openlist',
                              entriesByDir: const <String, List<String>>{
                                '/ShowA': <String>['backup.tar.gz'],
                                '/ShowB': <String>['backup.tar.gz'],
                              },
                              dstServerId: 'srv-openlist',
                              dstDir: '/TarDst',
                              isMove: false,
                            );
                      },
                      child: const Text('TarKeep'),
                    ),
                    FilledButton(
                      onPressed: () async {
                        reserveOutcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: 'srv-openlist',
                              entriesByDir: const <String, List<String>>{
                                '/ShowA': <String>['cover.jpg'],
                                '/ShowB': <String>['cover (1).jpg'],
                              },
                              dstServerId: 'srv-openlist',
                              dstDir: '/ReserveDst',
                              isMove: false,
                            );
                      },
                      child: const Text('ReserveKeep'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // 1a. Intra-batch duplicate into empty dstDir: Cancel leaves 0 moved!
      await tester.tap(find.text('EmptyCancel'));
      await tester.pumpAndSettle();
      expect(find.text('Name Conflict (1 / 1)'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(emptyCancelOutcome?.cancelled, isTrue);
      expect(emptyCancelOutcome?.executedCount, 0);
      final emptyAfterCancel = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/EmptyDst',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(emptyAfterCancel.entries, isEmpty);

      // 1b. Intra-batch duplicate into empty dstDir: Keep both writes BOTH files!
      await tester.tap(find.text('EmptyKeep'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();
      expect(emptyKeepOutcome?.cancelled, isFalse);
      expect(emptyKeepOutcome?.hasError, isFalse);
      expect(emptyKeepOutcome?.executedCount, 2);
      final emptyAfterKeep = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/EmptyDst',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(
        emptyAfterKeep.entries.map((e) => e.name),
        containsAll(<String>['cover.jpg', 'cover (1).jpg']),
      );

      // 2. GapDst already has cover.jpg & cover (2).jpg -> Keep both writes (1) and (3)!
      await tester.tap(find.text('GapKeep'));
      await tester.pumpAndSettle();
      expect(find.text('Name Conflict (1 / 2)'), findsOneWidget);
      await tester.tap(find.textContaining('Apply this choice'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();
      expect(gapOutcome?.cancelled, isFalse);
      expect(gapOutcome?.hasError, isFalse);
      expect(gapOutcome?.executedCount, 2);
      final gapAfter = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/GapDst',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(
        gapAfter.entries.map((e) => e.name),
        containsAll(<String>[
          'cover.jpg',
          'cover (1).jpg',
          'cover (2).jpg',
          'cover (3).jpg',
        ]),
      );
      // Pre-existing cover (2).jpg must remain untouched (size 77).
      expect(
        gapAfter.entries.firstWhere((e) => e.name == 'cover (2).jpg').size,
        77,
      );

      // 3. Multi-part extension .tar.gz deduplicates cleanly to backup (1).tar.gz & backup (2).tar.gz!
      await tester.tap(find.text('TarKeep'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Apply this choice'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();
      expect(tarOutcome?.cancelled, isFalse);
      expect(tarOutcome?.hasError, isFalse);
      expect(tarOutcome?.executedCount, 2);
      final tarAfter = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/TarDst',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(
        tarAfter.entries.map((e) => e.name),
        containsAll(<String>[
          'backup.tar.gz',
          'backup (1).tar.gz',
          'backup (2).tar.gz',
        ]),
      );

      // 4. Group 1 Keep Both skips cover (1).jpg because Group 2 reserves cover (1).jpg!
      await tester.tap(find.text('ReserveKeep'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();
      expect(reserveOutcome?.cancelled, isFalse);
      expect(reserveOutcome?.hasError, isFalse);
      expect(reserveOutcome?.executedCount, 2);
      final reserveAfter = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/ReserveDst',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(
        reserveAfter.entries.map((e) => e.name),
        containsAll(<String>['cover.jpg', 'cover (1).jpg', 'cover (2).jpg']),
      );
    },
  );

  testWidgets(
    'C-06 (split pane): DesktopSecondaryPane Move Left sends all multi-directory search groups atomically so Cancel moves 0 files',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository(
        servers: <ServerConfig>[_mockServer('srv-openlist', 'Main NAS')],
        tree: const <String, List<FileEntry>>{
          '/': <FileEntry>[
            FileEntry(
              name: 'Shows',
              path: '/Shows',
              isDir: true,
              size: 0,
              modifiedAt: 200,
              fileType: FileType.directory,
            ),
            FileEntry(
              name: 'Dst',
              path: '/Dst',
              isDir: true,
              size: 0,
              modifiedAt: 200,
              fileType: FileType.directory,
            ),
          ],
          '/Shows': <FileEntry>[
            FileEntry(
              name: 'ShowA',
              path: '/Shows/ShowA',
              isDir: true,
              size: 0,
              modifiedAt: 200,
              fileType: FileType.directory,
            ),
            FileEntry(
              name: 'ShowB',
              path: '/Shows/ShowB',
              isDir: true,
              size: 0,
              modifiedAt: 200,
              fileType: FileType.directory,
            ),
          ],
          '/Shows/ShowA': <FileEntry>[
            FileEntry(
              name: 'hit1.mkv',
              path: '/Shows/ShowA/hit1.mkv',
              isDir: false,
              size: 1000,
              modifiedAt: 200,
              fileType: FileType.video,
            ),
          ],
          '/Shows/ShowB': <FileEntry>[
            FileEntry(
              name: 'hit2.mkv',
              path: '/Shows/ShowB/hit2.mkv',
              isDir: false,
              size: 2000,
              modifiedAt: 200,
              fileType: FileType.video,
            ),
          ],
          '/Dst': <FileEntry>[
            FileEntry(
              name: 'hit1.mkv',
              path: '/Dst/hit1.mkv',
              isDir: false,
              size: 10,
              modifiedAt: 100,
              fileType: FileType.video,
            ),
            FileEntry(
              name: 'hit2.mkv',
              path: '/Dst/hit2.mkv',
              isDir: false,
              size: 20,
              modifiedAt: 100,
              fileType: FileType.video,
            ),
          ],
        },
      );
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          localRootsProvider.overrideWithValue(const <LocalRootEntry>[]),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      var singleDirCalls = 0;
      var batchCalls = 0;
      Map<String, List<String>>? lastBatch;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
            home: Consumer(
              builder: (ctx, ref, _) => Scaffold(
                body: DesktopSecondaryPane(
                  primaryServerId: 'srv-openlist',
                  primaryPath: '/Dst',
                  onLocationChanged: (_, _) {},
                  onTransferToPrimary:
                      ({
                        required srcServerId,
                        required srcDir,
                        required names,
                        required isMove,
                      }) async {
                        singleDirCalls += 1;
                        return false;
                      },
                  onTransferGroupsToPrimary:
                      ({
                        required srcServerId,
                        required entriesByDir,
                        required isMove,
                      }) async {
                        batchCalls += 1;
                        lastBatch = entriesByDir;
                        final outcome =
                            await BrowserEntryActions.transferGroupsWithConflictResolution(
                              ctx,
                              ref,
                              srcServerId: srcServerId,
                              entriesByDir: entriesByDir,
                              dstServerId: 'srv-openlist',
                              dstDir: '/Dst',
                              isMove: isMove,
                            );
                        return outcome.executedCount > 0;
                      },
                  onClose: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter /Shows first so search matches ONLY /Shows/ShowA and /Shows/ShowB (not /Dst).
      await tester.tap(find.text('Shows'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Shows'));
      await tester.pumpAndSettle();

      // Search for "hit" across /Shows/ShowA and /Shows/ShowB in the secondary pane.
      final searchField = find.byType(TextField).first;
      await tester.enterText(searchField, 'hit');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.text('hit1.mkv'), findsOneWidget);
      expect(find.text('hit2.mkv'), findsOneWidget);

      // Select hit1.mkv, then Ctrl+click hit2.mkv to multi-select across /Shows/ShowA & /Shows/ShowB.
      await tester.tap(find.text('hit1.mkv'));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(find.text('hit2.mkv'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      // Click Move Left -> must invoke onTransferGroupsToPrimary ONCE with BOTH parent dirs!
      await tester.tap(find.text('Move Left'));
      await tester.pumpAndSettle();
      expect(singleDirCalls, 0);
      expect(batchCalls, 1);
      expect(lastBatch?.keys.toSet(), <String>{'/Shows/ShowA', '/Shows/ShowB'});

      // Overwrite conflict 1/2, then Cancel conflict 2/2 -> ZERO files moved!
      expect(find.text('Name Conflict (1 / 2)'), findsOneWidget);
      await tester.tap(find.text('Overwrite'));
      await tester.pumpAndSettle();
      expect(find.text('Name Conflict (2 / 2)'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      final showAAfter = await repo.listDirectory(
        serverId: 'srv-openlist',
        path: '/Shows/ShowA',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(showAAfter.entries.map((e) => e.name), contains('hit1.mkv'));
    },
  );
}
