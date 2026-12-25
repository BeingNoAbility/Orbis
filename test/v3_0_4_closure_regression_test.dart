import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/settings/desktop_settings_view.dart';
import 'package:orbis/features/settings/mobile_settings_view.dart';
import 'package:orbis/features/settings/tv_settings_view.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

import 'fakes/fake_core_repository.dart';

class _DelayedSettingsStorage implements SettingsStorage {
  _DelayedSettingsStorage(this._diskState, this._readCompleter);

  final AppSettingsState? _diskState;
  final Completer<void> _readCompleter;
  final List<AppSettingsState> writes = <AppSettingsState>[];

  @override
  Future<AppSettingsState?> read() async {
    await _readCompleter.future;
    return _diskState;
  }

  @override
  Future<void> write(AppSettingsState state) async {
    writes.add(state);
  }
}

class _DelayedMemorySettingsSubclass extends MemorySettingsStorage {
  _DelayedMemorySettingsSubclass(this._gate);

  final Completer<void> _gate;
  int readCalls = 0;

  @override
  Future<AppSettingsState?> read() async {
    readCalls += 1;
    await _gate.future;
    return super.read();
  }
}

class _ThrowingSettingsStorage implements SettingsStorage {
  final List<AppSettingsState> writes = <AppSettingsState>[];

  @override
  Future<AppSettingsState?> read() async {
    throw const FileSystemException('transient sharing lock');
  }

  @override
  Future<void> write(AppSettingsState state) async {
    writes.add(state);
  }
}

class _ThrowingLibraryStorage implements LibraryStorage {
  final List<LibraryState> writes = <LibraryState>[];

  @override
  Future<LibraryState?> read() async {
    throw const FileSystemException('transient sharing lock');
  }

  @override
  Future<void> write(LibraryState state) async {
    writes.add(state);
  }
}

class _RecordedProbe {
  const _RecordedProbe({
    required this.srcServerId,
    required this.srcDir,
    required this.dstServerId,
    required this.dstDir,
    required this.names,
  });

  final String srcServerId;
  final String srcDir;
  final String dstServerId;
  final String dstDir;
  final List<String> names;
}

class _RecordedUpload {
  const _RecordedUpload({
    required this.serverId,
    required this.localPath,
    required this.remotePath,
  });

  final String serverId;
  final String localPath;
  final String remotePath;
}

class _SpyTransferRepo extends FakeCoreRepository {
  _SpyTransferRepo({
    super.tree,
    this.scriptedConflicts = const <TransferConflictInfo>[],
  });

  final List<TransferConflictInfo> scriptedConflicts;
  final List<_RecordedProbe> probes = <_RecordedProbe>[];
  final List<_RecordedUpload> uploads = <_RecordedUpload>[];
  int resolvedCalls = 0;
  String? lastResolvedDstDir;

  @override
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  }) async {
    probes.add(
      _RecordedProbe(
        srcServerId: srcServerId,
        srcDir: srcDir,
        dstServerId: dstServerId,
        dstDir: dstDir,
        names: List<String>.unmodifiable(names),
      ),
    );
    if (scriptedConflicts.isNotEmpty) {
      return scriptedConflicts
          .where((c) => names.contains(c.name))
          .toList(growable: false);
    }
    return super.probeTransferConflicts(
      srcServerId: srcServerId,
      srcDir: srcDir,
      dstServerId: dstServerId,
      dstDir: dstDir,
      names: names,
    );
  }

  @override
  Future<List<TransferTask>> transferItemsResolved({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  }) async {
    resolvedCalls += 1;
    lastResolvedDstDir = dstDir;
    return super.transferItemsResolved(
      srcServerId: srcServerId,
      srcDir: srcDir,
      dstServerId: dstServerId,
      dstDir: dstDir,
      items: items,
      isMove: isMove,
    );
  }

  @override
  Future<TransferTask> enqueueUpload({
    required String serverId,
    required String localPath,
    required String remotePath,
  }) async {
    uploads.add(
      _RecordedUpload(
        serverId: serverId,
        localPath: localPath,
        remotePath: remotePath,
      ),
    );
    return super.enqueueUpload(
      serverId: serverId,
      localPath: localPath,
      remotePath: remotePath,
    );
  }
}

void main() {
  const windowControlChannel = MethodChannel('com.orbis.orbis/window_control');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(windowControlChannel, null);
  });

  group('v3.0.4 Closure: AppSettingsNotifier Hydration Barrier & AtomicJsonStore', () {
    test('early cold-start mutations never wipe persisted orbis_settings.json before hydration completes', () async {
      final readCompleter = Completer<void>();
      final diskShortcuts = Map<String, String>.unmodifiable(<String, String>{
        ...defaultAppShortcuts,
        'copy': 'Ctrl+Alt+C',
      });
      final diskState = AppSettingsState(
        themeMode: ThemeMode.dark,
        onboardingCompleted: true,
        closeToTray: true,
        tvMediaOnlyFilter: false,
        lastActiveServerId: 'srv-nas',
        hiddenLocalRoots: const <String>['/tmp/hidden-root'],
        shortcuts: diskShortcuts,
      );
      final storage = _DelayedSettingsStorage(diskState, readCompleter);

      final container = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(appSettingsProvider.notifier);

      // Trigger multiple early cold-start mutations BEFORE disk read finishes,
      // including guarded mutators that appear to be no-ops against defaults.
      notifier.setLastVisitedPath('/Movies');
      notifier.setShortcut('paste', 'Ctrl+Alt+V');
      notifier.setTvMediaOnlyFilter(true);
      notifier.restoreLocalRoot('/tmp/hidden-root');

      // Critical invariant: zero writes may hit disk before hydration finishes.
      expect(storage.writes, isEmpty);

      // Complete disk hydration and drain microtasks.
      readCompleter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final merged = container.read(appSettingsProvider);
      expect(merged.themeMode, ThemeMode.dark);
      expect(merged.onboardingCompleted, isTrue);
      expect(merged.closeToTray, isTrue);
      expect(merged.lastActiveServerId, 'srv-nas');
      expect(merged.lastVisitedPath, '/Movies');
      expect(merged.shortcuts['copy'], 'Ctrl+Alt+C');
      expect(merged.shortcuts['paste'], 'Ctrl+Alt+V');
      expect(merged.tvMediaOnlyFilter, isTrue);
      expect(merged.hiddenLocalRoots, isEmpty);

      expect(storage.writes, hasLength(1));
      final persisted = storage.writes.single;
      expect(persisted.themeMode, ThemeMode.dark);
      expect(persisted.onboardingCompleted, isTrue);
      expect(persisted.lastActiveServerId, 'srv-nas');
      expect(persisted.lastVisitedPath, '/Movies');
      expect(persisted.shortcuts['copy'], 'Ctrl+Alt+C');
      expect(persisted.shortcuts['paste'], 'Ctrl+Alt+V');
      expect(persisted.tvMediaOnlyFilter, isTrue);
      expect(persisted.hiddenLocalRoots, isEmpty);
    });

    test('fresh install (null disk read) flushes early meaningful mutations after hydration without spurious no-op writes', () async {
      final readCompleter1 = Completer<void>();
      final storage1 = _DelayedSettingsStorage(null, readCompleter1);
      final c1 = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage1)],
      );
      addTearDown(c1.dispose);

      c1.read(appSettingsProvider.notifier).setThemeMode(ThemeMode.dark);
      expect(storage1.writes, isEmpty);

      readCompleter1.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(c1.read(appSettingsProvider).themeMode, ThemeMode.dark);
      expect(storage1.writes, hasLength(1));
      expect(storage1.writes.single.themeMode, ThemeMode.dark);

      // No-op-only call against defaults on a fresh install should not write.
      final readCompleter2 = Completer<void>();
      final storage2 = _DelayedSettingsStorage(null, readCompleter2);
      final c2 = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage2)],
      );
      addTearDown(c2.dispose);

      c2.read(appSettingsProvider.notifier).setOnboardingCompleted(false);
      readCompleter2.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage2.writes, isEmpty);
    });

    test('container disposed mid-hydration still merges queued mutations onto disk state without wiping', () async {
      final readCompleter = Completer<void>();
      final storage = _DelayedSettingsStorage(
        const AppSettingsState(
          themeMode: ThemeMode.dark,
          onboardingCompleted: true,
        ),
        readCompleter,
      );
      final container = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );

      container.read(appSettingsProvider.notifier).setLastVisitedPath('/Clips');
      expect(storage.writes, isEmpty);

      container.dispose();
      readCompleter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(storage.writes, hasLength(1));
      expect(storage.writes.single.themeMode, ThemeMode.dark);
      expect(storage.writes.single.onboardingCompleted, isTrue);
      expect(storage.writes.single.lastVisitedPath, '/Clips');
    });

    test('FileSettingsStorage and FileLibraryStorage coalesce rapid atomic writes with zero leftover .tmp files', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'orbis_atomic_store_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final settingsStore = FileSettingsStorage(supportDirectory: tempDir);
      final libraryStore = FileLibraryStorage(supportDirectory: tempDir);

      final futures = <Future<void>>[];
      for (var i = 1; i <= 20; i++) {
        futures.add(
          settingsStore.write(
            AppSettingsState(
              themeMode: i.isEven ? ThemeMode.dark : ThemeMode.light,
              playerSeekSeconds: i * 5,
            ),
          ),
        );
        futures.add(
          libraryStore.write(
            LibraryState(
              historyEnabled: i.isEven,
              favorites: <FavoriteItem>[
                FavoriteItem(
                  serverId: 'srv-1',
                  path: '/item-$i',
                  name: 'item-$i',
                  isDir: false,
                  fileType: FileType.video,
                  pinnedAt: i,
                ),
              ],
            ),
          ),
        );
      }
      await Future.wait(futures);

      final loadedSettings = await settingsStore.read();
      final loadedLibrary = await libraryStore.read();
      expect(loadedSettings?.themeMode, ThemeMode.dark);
      expect(loadedSettings?.playerSeekSeconds, 100);
      expect(loadedLibrary?.historyEnabled, isTrue);
      expect(loadedLibrary?.favorites.single.path, '/item-20');

      final names = await tempDir
          .list()
          .map((e) => p.basename(e.path))
          .toList();
      expect(names.where((n) => n.endsWith('.tmp')), isEmpty);
    });

    test('read failure on existing disk file preserves persisted settings and library instead of wiping with defaults', () async {
      final throwingSettings = _ThrowingSettingsStorage();
      final throwingLibrary = _ThrowingLibraryStorage();
      final cThrow = ProviderContainer(
        overrides: [
          settingsStorageProvider.overrideWithValue(throwingSettings),
          libraryStorageProvider.overrideWithValue(throwingLibrary),
        ],
      );
      addTearDown(cThrow.dispose);

      cThrow.read(appSettingsProvider.notifier).setLastVisitedPath('/Movies');
      cThrow.read(libraryProvider.notifier).setHistoryEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(throwingSettings.writes, isEmpty);
      expect(throwingLibrary.writes, isEmpty);

      // Verify real AtomicJsonStore on disk distinguishes FileSystemException
      // (unreadable existing file -> rethrows) from corrupt JSON (returns null).
      final tempDir = await Directory.systemTemp.createTemp(
        'orbis_read_guard_',
      );
      final settingsFile = File(p.join(tempDir.path, 'orbis_settings.json'));
      final libraryFile = File(p.join(tempDir.path, 'orbis_library.json'));
      addTearDown(() async {
        if (Platform.isLinux || Platform.isMacOS) {
          if (await settingsFile.exists()) {
            await Process.run('chmod', <String>['600', settingsFile.path]);
          }
          if (await libraryFile.exists()) {
            await Process.run('chmod', <String>['600', libraryFile.path]);
          }
        }
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final settingsStore = FileSettingsStorage(supportDirectory: tempDir);
      final libraryStore = FileLibraryStorage(supportDirectory: tempDir);
      await settingsStore.write(
        const AppSettingsState(
          themeMode: ThemeMode.dark,
          onboardingCompleted: true,
        ),
      );
      await libraryStore.write(const LibraryState(historyEnabled: false));

      if (Platform.isLinux || Platform.isMacOS) {
        final chmodSettings = await Process.run('chmod', <String>[
          '000',
          settingsFile.path,
        ]);
        final chmodLibrary = await Process.run('chmod', <String>[
          '000',
          libraryFile.path,
        ]);
        if (chmodSettings.exitCode == 0 && chmodLibrary.exitCode == 0) {
          // Only assert chmod enforcement when not running as root.
          var readBlocked = false;
          try {
            await settingsFile.readAsString();
          } on FileSystemException {
            readBlocked = true;
          }
          if (readBlocked) {
            await expectLater(
              settingsStore.read(),
              throwsA(isA<FileSystemException>()),
            );
            await expectLater(
              libraryStore.read(),
              throwsA(isA<FileSystemException>()),
            );

            final diskContainer = ProviderContainer(
              overrides: [
                settingsStorageProvider.overrideWithValue(settingsStore),
                libraryStorageProvider.overrideWithValue(libraryStore),
              ],
            );
            addTearDown(diskContainer.dispose);
            diskContainer
                .read(appSettingsProvider.notifier)
                .setLastVisitedPath('/ShouldNotWipe');
            diskContainer.read(libraryProvider.notifier).clearHistory();
            await Future<void>.delayed(const Duration(milliseconds: 25));

            // Restore read permissions and confirm original disk data is untouched.
            await Process.run('chmod', <String>['600', settingsFile.path]);
            await Process.run('chmod', <String>['600', libraryFile.path]);
            final intactSettings = await settingsStore.read();
            final intactLibrary = await libraryStore.read();
            expect(intactSettings?.themeMode, ThemeMode.dark);
            expect(intactSettings?.onboardingCompleted, isTrue);
            expect(intactSettings?.lastVisitedPath, '/');
            expect(intactLibrary?.historyEnabled, isFalse);
          }
        }
      }

      // Corrupt JSON still recovers cleanly to null instead of bricking storage.
      await settingsFile.writeAsString('{not valid json', flush: true);
      expect(await settingsStore.read(), isNull);
    });

    test(
      'MemorySettingsStorage subclass still obeys async hydration barrier',
      () async {
        final gate = Completer<void>();
        final sub = _DelayedMemorySettingsSubclass(gate);
        await sub.write(
          const AppSettingsState(
            themeMode: ThemeMode.dark,
            onboardingCompleted: true,
          ),
        );
        final container = ProviderContainer(
          overrides: [settingsStorageProvider.overrideWithValue(sub)],
        );
        addTearDown(container.dispose);

        // Subclass read() must be invoked asynchronously (not bypassed).
        expect(container.read(appSettingsProvider).themeMode, ThemeMode.system);
        expect(sub.readCalls, 1);

        container.read(appSettingsProvider.notifier).setLastVisitedPath('/Sub');
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final hydrated = container.read(appSettingsProvider);
        expect(hydrated.themeMode, ThemeMode.dark);
        expect(hydrated.onboardingCompleted, isTrue);
        expect(hydrated.lastVisitedPath, '/Sub');
      },
    );
  });

  group('v3.0.4 Closure: Windows UNC & Local Path Virtualization', () {
    test('localOsPathToVirtual & splitLocalPathForUpload preserve Windows UNC, extended UNC, drive, and POSIX paths', () {
      expect(
        BrowserEntryActions.localOsPathToVirtual(
          r'\\fileserver\media\Downloads',
        ),
        '/__unc__/fileserver/media/Downloads',
      );
      expect(
        BrowserEntryActions.localOsPathToVirtual(
          r'\\?\UNC\fileserver\media\Downloads',
        ),
        '/__unc__/fileserver/media/Downloads',
      );
      expect(
        BrowserEntryActions.localOsPathToVirtual(
          r'\\?\C:\Users\alice\Downloads',
        ),
        '/C:/Users/alice/Downloads',
      );
      expect(
        BrowserEntryActions.localOsPathToVirtual(
          '/__unc__/fileserver/media/Downloads',
        ),
        '/__unc__/fileserver/media/Downloads',
      );

      final uncNested = BrowserEntryActions.splitLocalPathForUpload(
        r'\\fileserver\media\docs\report.pdf',
      );
      expect(uncNested?.srcDir, '/__unc__/fileserver/media/docs');
      expect(uncNested?.name, 'report.pdf');

      final uncShareRoot = BrowserEntryActions.splitLocalPathForUpload(
        r'\\fileserver\media\report.pdf',
      );
      expect(uncShareRoot?.srcDir, '/__unc__/fileserver/media');
      expect(uncShareRoot?.name, 'report.pdf');

      final extUnc = BrowserEntryActions.splitLocalPathForUpload(
        r'\\?\unc\fileserver\media\docs\notes.txt',
      );
      expect(extUnc?.srcDir, '/__unc__/fileserver/media/docs');
      expect(extUnc?.name, 'notes.txt');

      final extDrive = BrowserEntryActions.splitLocalPathForUpload(
        r'\\?\C:\Users\alice\report.pdf',
      );
      expect(extDrive?.srcDir, '/C:/Users/alice');
      expect(extDrive?.name, 'report.pdf');

      final driveRootFile = BrowserEntryActions.splitLocalPathForUpload(
        r'C:\report.pdf',
      );
      expect(driveRootFile?.srcDir, '/C:');
      expect(driveRootFile?.name, 'report.pdf');

      final posix = BrowserEntryActions.splitLocalPathForUpload(
        '/home/alice/docs/report.pdf',
      );
      expect(posix?.srcDir, '/home/alice/docs');
      expect(posix?.name, 'report.pdf');

      final posixRootFile = BrowserEntryActions.splitLocalPathForUpload(
        '/report.pdf',
      );
      expect(posixRootFile?.srcDir, '/');
      expect(posixRootFile?.name, 'report.pdf');

      final bareRelative = BrowserEntryActions.splitLocalPathForUpload(
        'report.pdf',
      );
      expect(bareRelative?.srcDir, '/');
      expect(bareRelative?.name, 'report.pdf');

      final uncFolderTrailing = BrowserEntryActions.splitLocalPathForUpload(
        r'\\fileserver\media\Photos\',
        allowTrailingSeparator: true,
      );
      expect(uncFolderTrailing?.srcDir, '/__unc__/fileserver/media');
      expect(uncFolderTrailing?.name, 'Photos');

      // Invalid / non-entry root paths and trailing dot segments are rejected.
      expect(
        BrowserEntryActions.splitLocalPathForUpload(r'\\fileserver\media'),
        isNull,
      );
      expect(
        BrowserEntryActions.splitLocalPathForUpload(
          r'\\fileserver\media\',
          allowTrailingSeparator: true,
        ),
        isNull,
      );
      expect(BrowserEntryActions.splitLocalPathForUpload(r'C:\'), isNull);
      expect(BrowserEntryActions.splitLocalPathForUpload('C:'), isNull);
      expect(BrowserEntryActions.splitLocalPathForUpload('/'), isNull);
      expect(
        BrowserEntryActions.splitLocalPathForUpload('/tmp/folder/'),
        isNull,
      );
      expect(
        BrowserEntryActions.splitLocalPathForUpload('/tmp/folder/.'),
        isNull,
      );
      expect(
        BrowserEntryActions.splitLocalPathForUpload(
          '/tmp/folder/..',
          allowTrailingSeparator: true,
        ),
        isNull,
      );
      expect(
        BrowserEntryActions.splitLocalPathForUpload(
          r'\\fileserver\media\dir\..',
        ),
        isNull,
      );

      // Dot-segment normalization clamps cleanly at POSIX root, drive root,
      // and UNC `\\server\share` ceiling while preserving valid POSIX names.
      final uncSubCollapse = BrowserEntryActions.splitLocalPathForUpload(
        r'\\fileserver\media\sub\..\report.pdf',
      );
      expect(uncSubCollapse?.srcDir, '/__unc__/fileserver/media');
      expect(uncSubCollapse?.name, 'report.pdf');

      final uncShareClamp = BrowserEntryActions.splitLocalPathForUpload(
        r'\\fileserver\media\..\report.pdf',
      );
      expect(uncShareClamp?.srcDir, '/__unc__/fileserver/media');
      expect(uncShareClamp?.name, 'report.pdf');

      expect(
        BrowserEntryActions.localOsPathToVirtual(
          '/__unc__/fileserver/media/../report.pdf',
        ),
        '/__unc__/fileserver/media/report.pdf',
      );

      final driveClamp = BrowserEntryActions.splitLocalPathForUpload(
        r'C:\Users\..\..\report.pdf',
      );
      expect(driveClamp?.srcDir, '/C:');
      expect(driveClamp?.name, 'report.pdf');

      final posixDot = BrowserEntryActions.splitLocalPathForUpload(
        '/home/alice/./docs/report.pdf',
      );
      expect(posixDot?.srcDir, '/home/alice/docs');
      expect(posixDot?.name, 'report.pdf');

      final posixColonName = BrowserEntryActions.splitLocalPathForUpload('/1:');
      expect(posixColonName?.srcDir, '/');
      expect(posixColonName?.name, '1:');
    });

    testWidgets(
      'promptUpload probes UNC parent via /__unc__/ while enqueueing untouched raw UNC localPath',
      (tester) async {
        const uncPathA = r'\\fileserver\media\docs\report.pdf';
        const uncPathB = r'\\?\UNC\fileserver\media\docs\notes.txt';

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(windowControlChannel, (call) async {
              if (call.method == 'pickOpenFiles') {
                return <String>[uncPathA, uncPathB];
              }
              return null;
            });

        final repo = _SpyTransferRepo();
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

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Consumer(
                builder: (context, ref, _) => Scaffold(
                  body: FilledButton(
                    onPressed: () => BrowserEntryActions.promptUpload(
                      context,
                      ref,
                      currentDir: '/Uploads',
                    ),
                    child: const Text('Upload UNC'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Upload UNC'));
        await tester.pumpAndSettle();

        expect(repo.probes, hasLength(1));
        expect(repo.probes.single.srcServerId, kLocalServerId);
        expect(repo.probes.single.srcDir, '/__unc__/fileserver/media/docs');
        expect(repo.probes.single.dstServerId, 'srv-openlist');
        expect(repo.probes.single.dstDir, '/Uploads');
        expect(repo.probes.single.names, <String>['report.pdf', 'notes.txt']);

        expect(repo.uploads, hasLength(2));
        expect(repo.uploads[0].localPath, uncPathA);
        expect(repo.uploads[0].remotePath, '/Uploads/report.pdf');
        expect(repo.uploads[1].localPath, uncPathB);
        expect(repo.uploads[1].remotePath, '/Uploads/notes.txt');
      },
    );
  });

  group(
    'v3.0.4 Closure: Desktop Primary Pane _batchDownload Conflict Parity',
    () {
      testWidgets(
        'Primary DesktopShell _batchDownload probes conflicts, aborts cleanly on Cancel, and honors Keep Both',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(windowControlChannel, (call) async {
                if (call.method == 'pickDirectory') {
                  return r'\\nas01\public\Downloads';
                }
                return null;
              });

          final repo = _SpyTransferRepo(
            tree: <String, List<FileEntry>>{
              '/': const <FileEntry>[
                FileEntry(
                  name: 'alpha.txt',
                  path: '/alpha.txt',
                  isDir: false,
                  size: 2048,
                  modifiedAt: 1714560200,
                  fileType: FileType.text,
                ),
                FileEntry(
                  name: 'beta.txt',
                  path: '/beta.txt',
                  isDir: false,
                  size: 4096,
                  modifiedAt: 1714560300,
                  fileType: FileType.text,
                ),
              ],
            },
            scriptedConflicts: const <TransferConflictInfo>[
              TransferConflictInfo(
                name: 'alpha.txt',
                isSameLocation: false,
                srcIsDir: false,
                srcSize: 2048,
                srcModifiedAt: 1714560200,
                dstIsDir: false,
                dstSize: 1024,
                dstModifiedAt: 1714560000,
                suggestedRename: 'alpha (1).txt',
              ),
            ],
          );
          addTearDown(repo.dispose);

          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.en,
                  startupLocationMode: StartupLocationMode.lastVisited,
                ),
              ),
            ],
          );
          addTearDown(container.dispose);
          await container.read(serverListProvider.future);
          container
              .read(activeServerIdProvider.notifier)
              .select('srv-openlist');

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

          // Select both files via Ctrl+A so the selection bar offers batch Download.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();

          final downloadBtn = find.descendant(
            of: find.byType(DesktopSelectionBar),
            matching: find.text('Download'),
          );
          expect(downloadBtn, findsOneWidget);

          // 1. Trigger batch download -> Conflict dialog opens; Cancel queues 0 items.
          await tester.tap(downloadBtn);
          await tester.pumpAndSettle();

          expect(repo.probes, hasLength(1));
          expect(repo.probes.single.srcServerId, 'srv-openlist');
          expect(repo.probes.single.srcDir, '/');
          expect(repo.probes.single.dstServerId, kLocalServerId);
          expect(repo.probes.single.dstDir, '/__unc__/nas01/public/Downloads');
          expect(
            repo.probes.single.names,
            containsAll(<String>['alpha.txt', 'beta.txt']),
          );
          expect(find.text('Name Conflict (1 / 1)'), findsOneWidget);

          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(repo.resolvedCalls, 0);
          expect(await repo.listTransfers(), isEmpty);

          // 2. Trigger again and choose Keep both -> renames alpha.txt and queues both.
          await tester.tap(downloadBtn);
          await tester.pumpAndSettle();
          expect(find.text('Name Conflict (1 / 1)'), findsOneWidget);

          await tester.tap(find.text('Keep both'));
          await tester.pumpAndSettle();

          expect(repo.resolvedCalls, 1);
          expect(repo.lastResolvedDstDir, '/__unc__/nas01/public/Downloads');
          final resolved = repo.lastResolvedTransferItems;
          expect(resolved, isNotNull);
          expect(
            resolved
                .map((it) => '${it.srcName}->${it.dstName}:${it.overwrite}')
                .toList(),
            containsAll(<String>[
              'alpha.txt->alpha (1).txt:false',
              'beta.txt->beta.txt:false',
            ]),
          );
        },
      );
    },
  );

  group('v3.0.4 Closure: Single-Sourced Version Provider', () {
    test('kAppFallbackVersion matches pubspec.yaml and rust/Cargo.toml semantic versions', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final pubspecMatch = RegExp(
        r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
        multiLine: true,
      ).firstMatch(pubspec);
      expect(pubspecMatch, isNotNull);
      expect(kAppFallbackVersion, pubspecMatch!.group(1));

      final cargoToml = File('rust/Cargo.toml').readAsStringSync();
      final cargoMatch = RegExp(
        r'^version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"',
        multiLine: true,
      ).firstMatch(cargoToml);
      expect(cargoMatch, isNotNull);
      expect(kAppFallbackVersion, cargoMatch!.group(1));
    });

    test('formatAppVersionLabel normalizes inputs and falls back cleanly', () {
      expect(formatAppVersionLabel('3.0.4'), 'v3.0.4');
      expect(formatAppVersionLabel('v3.0.4'), 'v3.0.4');
      expect(formatAppVersionLabel('V3.1.2'), 'v3.1.2');
      expect(formatAppVersionLabel('  3.2.0  '), 'v3.2.0');
      expect(formatAppVersionLabel(''), 'v$kAppFallbackVersion');
      expect(formatAppVersionLabel('   '), 'v$kAppFallbackVersion');
      expect(formatAppVersionLabel('v'), 'v$kAppFallbackVersion');
      expect(formatAppVersionLabel(null), 'v$kAppFallbackVersion');
    });

    test(
      'appVersionProvider falls back to v$kAppFallbackVersion when platform channel is absent and reads live metadata when available',
      () async {
        // Default unmocked path in headless tests (no platform channel registered).
        final defaultContainer = ProviderContainer();
        addTearDown(defaultContainer.dispose);
        expect(
          defaultContainer.read(appVersionLabelProvider),
          'v$kAppFallbackVersion',
        );
        expect(
          await defaultContainer.read(appVersionProvider.future),
          'v$kAppFallbackVersion',
        );
        expect(
          defaultContainer.read(appVersionLabelProvider),
          'v$kAppFallbackVersion',
        );

        final fallbackContainer = ProviderContainer(
          overrides: [
            packageVersionReaderProvider.overrideWithValue(
              () async => throw MissingPluginException('no channel in tests'),
            ),
          ],
        );
        addTearDown(fallbackContainer.dispose);
        expect(
          fallbackContainer.read(appVersionLabelProvider),
          'v$kAppFallbackVersion',
        );
        expect(
          await fallbackContainer.read(appVersionProvider.future),
          'v$kAppFallbackVersion',
        );
        expect(
          fallbackContainer.read(appVersionLabelProvider),
          'v$kAppFallbackVersion',
        );

        final blankContainer = ProviderContainer(
          overrides: [
            packageVersionReaderProvider.overrideWithValue(() async => '  '),
          ],
        );
        addTearDown(blankContainer.dispose);
        expect(
          await blankContainer.read(appVersionProvider.future),
          'v$kAppFallbackVersion',
        );

        final liveContainer = ProviderContainer(
          overrides: [
            packageVersionReaderProvider.overrideWithValue(() async => '3.4.5'),
          ],
        );
        addTearDown(liveContainer.dispose);
        expect(await liveContainer.read(appVersionProvider.future), 'v3.4.5');
        expect(liveContainer.read(appVersionLabelProvider), 'v3.4.5');
      },
    );

    testWidgets(
      'Mobile, Desktop, and TV Settings views all render version from shared provider',
      (tester) async {
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        List<dynamic> buildOverrides(AppFormFactor formFactor) => [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
          packageVersionReaderProvider.overrideWithValue(() async => '3.9.9'),
          formFactorOverrideProvider.overrideWithValue(formFactor),
          nativeAndroidTvProvider.overrideWithValue(
            formFactor == AppFormFactor.tv,
          ),
          initialAppSettingsProvider.overrideWithValue(
            const AppSettingsState(
              languagePreference: AppLanguagePreference.en,
            ),
          ),
        ];

        // 1. Mobile Settings
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: buildOverrides(AppFormFactor.mobile).cast(),
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: MobileSettingsView(
                  capabilities: PlatformCapabilities.resolve(
                    formFactor: AppFormFactor.mobile,
                    platform: TargetPlatform.android,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('v3.9.9'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('v3.9.9'), findsOneWidget);

        // 2. Desktop Settings
        tester.view.physicalSize = const Size(1280, 900);
        await tester.pumpWidget(
          ProviderScope(
            overrides: buildOverrides(AppFormFactor.desktop).cast(),
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: DesktopSettingsView(
                  capabilities: PlatformCapabilities.resolve(
                    formFactor: AppFormFactor.desktop,
                    platform: TargetPlatform.linux,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.textContaining('Orbis v3.9.9'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.textContaining('Orbis v3.9.9'), findsOneWidget);

        // 3. TV Settings
        tester.view.physicalSize = const Size(960, 540);
        await tester.pumpWidget(
          ProviderScope(
            overrides: buildOverrides(AppFormFactor.tv).cast(),
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: const Scaffold(body: TvSettingsView()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('v3.9.9'), findsOneWidget);
      },
    );
  });
}
