import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

FileEntry _file(
  String name, {
  String dir = '/',
  int size = 1024,
  int modifiedAt = 1714650000,
  FileType fileType = FileType.text,
}) {
  final path = dir == '/' ? '/$name' : '$dir/$name';
  return FileEntry(
    name: name,
    path: path,
    isDir: false,
    size: size,
    modifiedAt: modifiedAt,
    fileType: fileType,
  );
}

FileEntry _dir(String name, {String dir = '/'}) {
  final path = dir == '/' ? '/$name' : '$dir/$name';
  return FileEntry(
    name: name,
    path: path,
    isDir: true,
    size: 0,
    modifiedAt: 1714650000,
    fileType: FileType.directory,
  );
}

class _UndoTrackingFakeRepo extends FakeCoreRepository {
  _UndoTrackingFakeRepo({super.servers, super.tree});

  Completer<void>? transferGate;
  Completer<void>? renameGate;
  bool caseInsensitiveLocalProbe = false;
  String? failTransferOnDstDir;
  Completer<void>? failTransferGate;
  int transferResolvedCallCount = 0;
  final List<({String path, bool refresh})> listCalls =
      <({String path, bool refresh})>[];
  final List<({String path, String newName})> renameCalls =
      <({String path, String newName})>[];

  @override
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  }) async {
    if (caseInsensitiveLocalProbe && dstServerId == kLocalServerId) {
      final page = await super.listDirectory(
        serverId: dstServerId,
        path: dstDir,
        page: 1,
        perPage: 500,
        refresh: false,
      );
      final dstByLower = <String, FileEntry>{
        for (final e in page.entries) e.name.toLowerCase(): e,
      };
      final hits = <TransferConflictInfo>[];
      for (final name in names) {
        final dst = dstByLower[name.toLowerCase()];
        if (dst == null) continue;
        hits.add(
          TransferConflictInfo(
            name: name,
            isSameLocation: srcServerId == dstServerId && srcDir == dstDir,
            srcIsDir: dst.isDir,
            srcSize: dst.size,
            srcModifiedAt: dst.modifiedAt,
            dstIsDir: dst.isDir,
            dstSize: dst.size,
            dstModifiedAt: dst.modifiedAt,
            suggestedRename: '$name (1)',
          ),
        );
      }
      return hits;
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
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) async {
    listCalls.add((path: path, refresh: refresh));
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
  Future<List<TransferTask>> transferItemsResolved({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  }) async {
    transferResolvedCallCount += 1;
    if (failTransferOnDstDir != null && dstDir == failTransferOnDstDir) {
      final fGate = failTransferGate;
      if (fGate != null && !fGate.isCompleted) {
        await fGate.future;
      }
      throw Exception('[IO] simulated group failure on $dstDir');
    }
    final gate = transferGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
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
  Future<void> renameItem({
    required String serverId,
    required String path,
    required String newName,
  }) async {
    renameCalls.add((path: path, newName: newName));
    final gate = renameGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    return super.renameItem(serverId: serverId, path: path, newName: newName);
  }
}

Future<ProviderContainer> _makeMobileContainer(
  FakeCoreRepository fake, {
  bool isAndroid = false,
  String? selectServerId = 'srv-openlist',
  StartupLocationMode startupMode = StartupLocationMode.lastVisited,
  Locale locale = const Locale('en'),
}) async {
  final container = ProviderContainer(
    overrides: [
      coreRepositoryProvider.overrideWithValue(fake),
      secretStoreProvider.overrideWithValue(MemorySecretStore()),
      isAndroidHostProvider.overrideWithValue(isAndroid),
      settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
      libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
      initialAppSettingsProvider.overrideWithValue(
        AppSettingsState(startupLocationMode: startupMode),
      ),
      appLocalizationsProvider.overrideWithValue(l10nForLocale(locale)),
    ],
  );
  await container.read(serverListProvider.future);
  if (selectServerId != null) {
    container.read(activeServerIdProvider.notifier).select(selectServerId);
  }
  return container;
}

void _setPhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390 * 2, 844 * 2);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);
}

void main() {
  tearDown(() {
    FileUndoNotifier.caseInsensitiveLocalOverride = null;
  });

  group('1. Mobile Paste, Double-Tap Lock & Zero-Overlap Floating Toast', () {
    testWidgets(
      'Cut -> MobileRemotePasteBar paste locks against double-tap, survives bar unmount, and completes Undo -> Redo single-hop without loop',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies'), _file('readme.txt')],
            '/Movies': <FileEntry>[_file('demo.mkv', dir: '/Movies')],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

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

        // Multi-select readme.txt via long-press, then Cut from MobileSelectionBar.
        await tester.longPress(find.text('readme.txt'));
        await tester.pumpAndSettle();
        expect(find.byType(MobileSelectionBar), findsOneWidget);
        await tester.tap(find.byTooltip('Cut'));
        await tester.pumpAndSettle();

        // Enter /Movies; MobileRemotePasteBar appears.
        await tester.tap(find.text('Movies'));
        await tester.pumpAndSettle();
        expect(find.byType(MobileRemotePasteBar), findsOneWidget);

        // Gate the transfer RPC to test rapid double-tap lock.
        final gate = Completer<void>();
        fake.transferGate = gate;

        final pasteBtn = find.text('Paste');
        await tester.tap(pasteBtn);
        await tester.pump();
        // Rapid second tap while first paste is still running must be ignored.
        await tester.tap(pasteBtn, warnIfMissed: false);
        await tester.pump();
        expect(fake.transferResolvedCallCount, 1);

        // Release transfer: Cut clears clipboard -> MobileRemotePasteBar unmounts,
        // yet the 6-second [Undo] SnackBar MUST still appear!
        gate.complete();
        await tester.pumpAndSettle();

        expect(find.byType(MobileRemotePasteBar), findsNothing);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);
        expect(find.text('readme.txt'), findsOneWidget);
        expect(container.read(fileUndoProvider).undoStack.length, 1);

        // Tap [Undo]: restores readme.txt to '/' and shows 5-second [Redo] SnackBar.
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();

        expect(find.text('readme.txt'), findsNothing);
        expect(container.read(fileUndoProvider).undoStack, isEmpty);
        expect(container.read(fileUndoProvider).redoStack.length, 1);
        expect(find.text('Redo'), findsOneWidget);

        // Tap [Redo]: moves readme.txt back to '/Movies' and shows plain confirmation
        // SnackBar WITHOUT looping into another action button!
        await tester.tap(find.text('Redo'));
        await tester.pumpAndSettle();

        expect(find.text('readme.txt'), findsOneWidget);
        expect(container.read(fileUndoProvider).undoStack.length, 1);
        expect(container.read(fileUndoProvider).redoStack, isEmpty);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.byType(SnackBarAction), findsNothing);
      },
    );

    for (final (label, themeBuilder) in <(String, ThemeData Function())>[
      ('Light', AppTheme.light),
      ('Dark', AppTheme.dark),
    ]) {
      testWidgets(
        'Copy regular file -> Paste keeps MobileRemotePasteBar with ZERO SnackBar overlap ($label), undoes copy only, and NEVER records folder copy',
        (tester) async {
          _setPhoneViewport(tester);
          final fake = _UndoTrackingFakeRepo(
            tree: <String, List<FileEntry>>{
              '/': <FileEntry>[
                _dir('Movies'),
                _dir('Music'),
                _file('readme.txt', size: 2048, modifiedAt: 1714560200),
              ],
              '/Movies': <FileEntry>[],
              '/Music': <FileEntry>[_file('track.flac', dir: '/Music')],
            },
          );
          addTearDown(fake.dispose);

          final container = await _makeMobileContainer(fake);
          addTearDown(container.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: themeBuilder(),
                home: MobileShell(onOpenEntry: (_) {}),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Stage Copy of regular file readme.txt and enter /Movies.
          container
              .read(remoteClipboardProvider.notifier)
              .setItems(
                serverId: 'srv-openlist',
                srcDir: '/',
                names: const <String>['readme.txt'],
                isCut: false,
              );
          await tester.tap(find.text('Movies'));
          await tester.pumpAndSettle();

          expect(find.byType(MobileRemotePasteBar), findsOneWidget);
          await tester.tap(find.text('Paste'));
          await tester.pumpAndSettle();

          // Copy keeps MobileRemotePasteBar docked AND shows floating [Undo] SnackBar
          // strictly above it with ZERO Rect overlap.
          expect(find.byType(MobileRemotePasteBar), findsOneWidget);
          expect(find.byType(SnackBar), findsOneWidget);
          expect(find.text('Undo'), findsOneWidget);

          final snackRect = tester.getRect(find.byType(SnackBar));
          final pasteBarRect = tester.getRect(
            find.byType(MobileRemotePasteBar),
          );
          expect(
            snackRect.bottom,
            lessThanOrEqualTo(pasteBarRect.top + 0.5),
            reason:
                '$label theme: floating SnackBar ($snackRect) must sit above MobileRemotePasteBar ($pasteBarRect)',
          );

          // Tap [Undo]: deletes only copied /Movies/readme.txt; keeps original /readme.txt.
          await tester.tap(find.text('Undo'));
          await tester.pumpAndSettle();
          expect(find.text('readme.txt'), findsNothing);
          final rootPage = await fake.listDirectory(
            serverId: 'srv-openlist',
            path: '/',
            page: 1,
            perPage: 50,
            refresh: true,
          );
          expect(rootPage.entries.any((e) => e.name == 'readme.txt'), isTrue);

          // Now stage Copy of folder 'Music' -> Paste into /Movies MUST NOT enter undo stack.
          container
              .read(remoteClipboardProvider.notifier)
              .setItems(
                serverId: 'srv-openlist',
                srcDir: '/',
                names: const <String>['Music'],
                isCut: false,
              );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Paste'));
          await tester.pumpAndSettle();

          expect(container.read(fileUndoProvider).undoStack, isEmpty);
          expect(find.text('Undo'), findsNothing);
        },
      );
    }

    testWidgets(
      'Standalone MobileRemotePasteBar default fallback locks double-tap and triggers Undo toast',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies'), _file('readme.txt')],
            '/Movies': <FileEntry>[],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);
        await container.read(browserProvider.notifier).navigateTo('/Movies');
        container
            .read(remoteClipboardProvider.notifier)
            .setItems(
              serverId: 'srv-openlist',
              srcDir: '/',
              names: const <String>['readme.txt'],
              isCut: true,
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: const SizedBox.expand(),
                bottomNavigationBar: Consumer(
                  builder: (context, ref, _) {
                    final clip = ref.watch(remoteClipboardProvider);
                    if (clip == null) return const SizedBox.shrink();
                    return MobileRemotePasteBar(
                      strings: l10nForLocale(const Locale('en')),
                      clip: clip,
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gate = Completer<void>();
        fake.transferGate = gate;
        await tester.tap(find.text('Paste'));
        await tester.pump();
        await tester.tap(find.text('Paste'), warnIfMissed: false);
        await tester.pump();
        expect(fake.transferResolvedCallCount, 1);

        gate.complete();
        await tester.pumpAndSettle();
        expect(find.byType(MobileRemotePasteBar), findsNothing);
        expect(find.text('Undo'), findsOneWidget);
        expect(container.read(fileUndoProvider).undoStack.length, 1);
      },
    );
  });

  group('2. SnackBar.persist Timeout & Accessible Navigation Guard', () {
    testWidgets(
      'Action SnackBar auto-dismisses after duration in normal mode and persists under accessibleNavigation',
      (tester) async {
        final fake = _UndoTrackingFakeRepo();
        addTearDown(fake.dispose);
        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

        final action = container
            .read(fileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/',
              oldName: 'readme.txt',
              newName: 'notes.txt',
            );

        late BuildContext capturedCtx;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    capturedCtx = context;
                    return TextButton(
                      onPressed: () {
                        showUndoableActionSnackBar(
                          context: context,
                          ref: ref,
                          message: 'Renamed to notes.txt',
                          action: action,
                          duration: kMobileUndoSnackBarDuration,
                          allowRedoOnUndo: true,
                        );
                      },
                      child: const Text('Trigger'),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Normal mode (accessibleNavigation = false): stays visible at 5.5s,
        //    strictly dismissed after 6s + animation!
        await tester.tap(find.text('Trigger'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 5200));
        expect(find.byType(SnackBar), findsOneWidget);

        // Pass remaining timeout + exit animation.
        await tester.pump(const Duration(milliseconds: 1200));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);

        // 2) Accessible navigation mode (TalkBack/VoiceOver): SnackBar persists
        //    well beyond duration (WCAG 2.2.1).
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MediaQuery(
              data: const MediaQueryData(accessibleNavigation: true),
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Scaffold(
                  body: Consumer(
                    builder: (context, ref, _) {
                      capturedCtx = context;
                      return TextButton(
                        onPressed: () {
                          showUndoableActionSnackBar(
                            context: context,
                            ref: ref,
                            message: 'Accessible rename',
                            action: action,
                            duration: kMobileUndoSnackBarDuration,
                            allowRedoOnUndo: true,
                          );
                        },
                        child: const Text('TriggerA11y'),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(MediaQuery.accessibleNavigationOf(capturedCtx), isTrue);

        await tester.tap(find.text('TriggerA11y'));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        await tester.pump(const Duration(seconds: 15));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);
      },
    );
  });

  group('3. Move To / Copy To, Rename (Case-Only), New Folder & Auto-Exit', () {
    testWidgets(
      'Move To / Copy To records same-site reversible ops, skips cross-site queue, and invalidates history on overwrite',
      (tester) async {
        tester.view.physicalSize = const Size(412 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);
        const remoteA = ServerConfig(
          id: 'srv-openlist',
          name: 'Living Room NAS',
          serverType: ServerType.openList,
          baseUrl: 'https://site-a.example:5244',
          username: 'u',
          password: 'p',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        );
        const remoteB = ServerConfig(
          id: 'srv-b',
          name: 'Backup Cloud',
          serverType: ServerType.webDav,
          baseUrl: 'https://site-b.example:5244',
          username: 'u',
          password: 'p',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 2,
          updatedAt: 2,
        );
        final fake = _UndoTrackingFakeRepo(
          servers: const <ServerConfig>[remoteA, remoteB],
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[
              _dir('Movies'),
              _file('readme.txt', size: 100, modifiedAt: 1714560200),
              _file('dup.txt', size: 200, modifiedAt: 1714560300),
            ],
            '/Movies': <FileEntry>[
              _file(
                'dup.txt',
                dir: '/Movies',
                size: 50,
                modifiedAt: 1714560100,
              ),
            ],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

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

        // 1) Move readme.txt -> /Movies via entry popover -> Move to…
        await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move to…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Movies').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move Here'));
        await tester.pumpAndSettle();

        expect(container.read(fileUndoProvider).undoStack.length, 1);
        expect(find.text('Undo'), findsOneWidget);

        // Tap Undo -> readme.txt returns to '/'
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.text('readme.txt'), findsOneWidget);

        // 2) Copy To regular file readme.txt -> /Movies
        await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy to…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Movies').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy Here'));
        await tester.pumpAndSettle();

        expect(container.read(fileUndoProvider).undoStack.length, 1);
        expect(
          container.read(fileUndoProvider).undoStack.last,
          isA<UndoableCopyAction>(),
        );
        expect(find.text('Undo'), findsOneWidget);

        // 3) Seed a prior undo targeting /Movies/dup.txt, then Move /dup.txt -> /Movies
        //    choosing Overwrite -> old undo MUST be invalidated and overwrite MUST NOT push!
        container
            .read(fileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/Movies',
              oldName: 'old_dup.txt',
              newName: 'dup.txt',
            );
        expect(container.read(fileUndoProvider).undoStack.length, 2);

        // Open entry sheet on dup.txt via its FileListTile.
        final dupTile = find.ancestor(
          of: find.text('dup.txt'),
          matching: find.byType(FileListTile),
        );
        await tester.tap(
          find.descendant(
            of: dupTile,
            matching: find.byIcon(Icons.more_vert_rounded),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move to…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Movies').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move Here'));
        await tester.pumpAndSettle();

        // Conflict dialog appears -> choose Overwrite.
        await tester.tap(find.text('Overwrite'));
        await tester.pumpAndSettle();

        // Prior /Movies/dup.txt rename was invalidated; only the untouched readme.txt copy remains;
        // overwrite itself was NOT recorded and shows no [Undo] button.
        final remainingStack = container.read(fileUndoProvider).undoStack;
        expect(remainingStack.length, 1);
        expect(remainingStack.single, isA<UndoableCopyAction>());
        expect(find.text('Undo'), findsNothing);

        // 4) Cross-site Copy To (srv-openlist -> srv-b) queues transfer -> never enters undo stack.
        final readmeTile = find.ancestor(
          of: find.text('readme.txt'),
          matching: find.byType(FileListTile),
        );
        await tester.tap(
          find.descendant(
            of: readmeTile,
            matching: find.byIcon(Icons.more_vert_rounded),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy to…'));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.swap_horiz_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Backup Cloud').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy Here'));
        await tester.pumpAndSettle();

        expect(container.read(fileUndoProvider).undoStack.length, 1);
        expect(find.text('Undo'), findsNothing);
      },
    );

    testWidgets(
      'Mobile Rename records Undo/Redo and local Android/iOS case-only rename skips false Dart conflict',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_file('readme.txt')],
            '/storage/emulated/0': <FileEntry>[
              _file('Photo.jpg', dir: '/storage/emulated/0'),
            ],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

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

        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'notes.txt');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        expect(find.text('notes.txt'), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.text('readme.txt'), findsOneWidget);
        expect(find.text('Redo'), findsOneWidget);

        await tester.tap(find.text('Redo'));
        await tester.pumpAndSettle();
        expect(find.text('notes.txt'), findsOneWidget);

        // Local case-only rename on Android/iOS (case-insensitive local FS):
        // Simulate real case-insensitive probeTransferConflicts where probing
        // 'photo.jpg' reports 'Photo.jpg' exists.
        fake.caseInsensitiveLocalProbe = true;
        final probeHits = await fake.probeTransferConflicts(
          srcServerId: kLocalServerId,
          srcDir: '/storage/emulated/0',
          dstServerId: kLocalServerId,
          dstDir: '/storage/emulated/0',
          names: const <String>['photo.jpg'],
        );
        expect(probeHits, hasLength(1));

        // 1) Without case-insensitive local override, Dart flags a false Conflict.
        FileUndoNotifier.caseInsensitiveLocalOverride = false;
        container
            .read(fileUndoProvider.notifier)
            .recordRename(
              serverId: kLocalServerId,
              parentDir: '/storage/emulated/0',
              oldName: 'photo.jpg',
              newName: 'Photo.jpg',
            );
        final falseConflictRes = await container
            .read(fileUndoProvider.notifier)
            .undo();
        expect(falseConflictRes.status, UndoExecutionStatus.conflict);

        // 2) With Android/iOS case-insensitive local detection enabled, Dart
        //    skips the false conflict probe and delegates to Rust renameItem!
        FileUndoNotifier.caseInsensitiveLocalOverride = true;
        final undoRes = await container.read(fileUndoProvider.notifier).undo();
        expect(undoRes.status, UndoExecutionStatus.succeeded);
        expect(fake.renameCalls.last, (
          path: '/storage/emulated/0/Photo.jpg',
          newName: 'photo.jpg',
        ));
      },
    );

    testWidgets(
      '+ FAB New Folder pushes empty dir, steps back to parent with refresh:true when undone from inside /Temp, respects Android root clamp, and non-stack branches still bump epoch',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies'), _file('readme.txt')],
            '/Movies': <FileEntry>[],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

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

        // 1) Create new empty folder 'Temp' via + FAB.
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('New folder'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Temp');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        expect(find.text('Temp'), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);
        expect(container.read(fileUndoProvider).undoStack.length, 1);

        // 2) Step INTO '/Temp' BEFORE tapping [Undo]!
        await tester.tap(find.text('Temp'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Temp');
        expect(find.text('Undo'), findsOneWidget);

        fake.listCalls.clear();
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();

        // Must have exited '/Temp' back to '/' with `refresh: true` (bypassing cache)
        // and zero error banner!
        expect(container.read(browserProvider).path, '/');
        expect(container.read(browserProvider).errorMessage, isNull);
        expect(
          fake.listCalls.any((c) => c.path == '/' && c.refresh == true),
          isTrue,
        );
        expect(find.text('Temp'), findsNothing);

        // 3) Creating an already-existing folder ('Movies') MUST NOT push onto undo stack,
        //    yet MUST still bump lastMutationEpoch via notifyDirectoryMutation.
        final epochBefore = container.read(fileUndoProvider).lastMutationEpoch;
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('New folder'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Movies');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        expect(container.read(fileUndoProvider).undoStack, isEmpty);
        expect(
          container.read(fileUndoProvider).lastMutationEpoch,
          greaterThan(epochBefore),
        );

        // 4) Android volume root boundary clamping check.
        const androidRoots = <LocalRootEntry>[
          LocalRootEntry(
            name: 'Internal Storage',
            path: '/storage/emulated/0',
            kind: 'drive',
          ),
          LocalRootEntry(
            name: 'SDCard',
            path: '/storage/1234-5678',
            kind: 'volume',
          ),
        ];
        expect(
          FileUndoNotifier.clampParentForRemovedDir(
            serverId: kLocalServerId,
            removedDir: '/storage/emulated/0/Temp',
            localRoots: androidRoots,
            isAndroid: true,
          ),
          '/storage/emulated/0',
        );
        expect(
          FileUndoNotifier.clampParentForRemovedDir(
            serverId: kLocalServerId,
            removedDir: '/storage/emulated/0',
            localRoots: androidRoots,
            isAndroid: true,
          ),
          '/storage/emulated/0',
        );
        expect(
          FileUndoNotifier.clampParentForRemovedDir(
            serverId: kLocalServerId,
            removedDir: '/storage/1234-5678/Temp',
            localRoots: androidRoots,
            isAndroid: true,
          ),
          '/storage/1234-5678',
        );
        // Root '/' is strictly excluded from strict-dir containment & rewrite.
        expect(
          isSameOrInsideStrictDir('/Movies', '/', caseInsensitive: false),
          isFalse,
        );
        expect(
          rewritePathUnderRelocatedDir(
            '/Movies',
            oldDir: '/',
            newDir: '/Other',
            caseInsensitive: false,
          ),
          isNull,
        );
      },
    );

    testWidgets(
      'DesktopShell prunes navBackStack when Undo removes current folder and rewrites inactive tab path on directory rename',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies')],
            '/Movies': <FileEntry>[
              _dir('Temp', dir: '/Movies'),
              _file('demo.mkv', dir: '/Movies'),
            ],
            '/Movies/Temp': <FileEntry>[],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Navigate '/' -> '/Movies' -> '/Movies/Temp' so navBackStack has ['/', '/Movies'].
        await container.read(browserProvider.notifier).navigateTo('/Movies');
        await tester.pumpAndSettle();
        container
            .read(fileUndoProvider.notifier)
            .recordCreateFolder(
              serverId: 'srv-openlist',
              parentDir: '/Movies',
              folderName: 'Temp',
            );
        await container
            .read(browserProvider.notifier)
            .navigateTo('/Movies/Temp');
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies/Temp');

        // Undo New Folder via Ctrl+Z while inside '/Movies/Temp'.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(container.read(browserProvider).path, '/Movies');
        expect(container.read(browserProvider).errorMessage, isNull);

        // Pressing Alt+Left MUST go straight back to '/' (skipping deleted '/Movies/Temp'
        // AND without leaving a duplicate '/Movies' on navBackStack)!
        fake.listCalls.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
        expect(fake.listCalls.any((c) => c.path == '/Movies/Temp'), isFalse);

        // Now verify inactive tab path rewrite + active pane relocation on directory rename & undo!
        await container.read(browserProvider.notifier).navigateTo('/Movies');
        await tester.pumpAndSettle();
        // Open Tab 1 (Ctrl+T) on '/' while Tab 0 stays inactive on '/Movies'.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        // Rename /Movies -> /Films on disk and record via fileUndoProvider.
        await fake.renameItem(
          serverId: 'srv-openlist',
          path: '/Movies',
          newName: 'Films',
        );
        fake.setDirectoryEntries('/Films', <FileEntry>[
          _file('demo.mkv', dir: '/Films'),
        ]);
        container
            .read(fileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/',
              oldName: 'Movies',
              newName: 'Films',
            );
        await tester.pumpAndSettle();

        // Tab 0's label MUST have rewritten from 'Movies' to 'Films'!
        expect(find.text('Films'), findsWidgets);
        // Switch back to Tab 0 -> must load '/Films' (not deleted '/Movies')!
        await tester.tap(find.text('Films').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Films');

        // Undo Rename while actively browsing '/Films' -> must relocate active pane back to '/Movies' with refresh:true!
        fake.listCalls.clear();
        final undoRename = await container
            .read(fileUndoProvider.notifier)
            .undo();
        await tester.pumpAndSettle();
        expect(undoRename.status, UndoExecutionStatus.succeeded);
        expect(container.read(browserProvider).path, '/Movies');
        expect(
          fake.listCalls.any((c) => c.path == '/Movies' && c.refresh == true),
          isTrue,
        );
      },
    );

    testWidgets(
      'Mobile GridView rename/undo uses persistent shell context and FAB sits cleanly above docked MobileMiniTransferPill',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_file('poster.jpg', fileType: FileType.image)],
          },
        );
        fake.seedTransfers(const <TransferTask>[
          TransferTask(
            id: 'tx-running-1',
            serverId: 'srv-openlist',
            direction: TransferDirection.download,
            remotePath: '/poster.jpg',
            localPath: '/tmp/poster.jpg',
            fileName: 'poster.jpg',
            totalBytes: 1000,
            transferredBytes: 400,
            status: TransferStatus.running,
            errorMessage: null,
            etag: null,
            createdAt: 1,
            updatedAt: 2,
          ),
        ]);
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);
        container.read(browserGridViewProvider.notifier).setGrid(true);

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

        // FAB must sit strictly above MobileMiniTransferPill with zero overlap.
        expect(find.byType(MobileMiniTransferPill), findsOneWidget);
        expect(find.byType(FloatingActionButton), findsOneWidget);
        final fabRect = tester.getRect(find.byType(FloatingActionButton));
        final pillRect = tester.getRect(find.byType(MobileMiniTransferPill));
        expect(fabRect.bottom, lessThanOrEqualTo(pillRect.top + 0.5));

        // Open entry sheet from GridView card -> Rename -> Undo works cleanly.
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'cover.jpg');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        expect(find.text('cover.jpg'), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);

        final snackRect = tester.getRect(find.byType(SnackBar));
        expect(snackRect.bottom, lessThanOrEqualTo(pillRect.top + 0.5));

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.text('poster.jpg'), findsOneWidget);
      },
    );
  });

  group('4. Invalidation, Stale Guards, Race Safety, Cross-Shell & Keyboard', () {
    testWidgets(
      'Single delete, MobileSelectionBar batch delete, site delete, and opening file preview all invalidate/hide stale Undo SnackBar',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[
              _file('alpha.txt'),
              _file('beta.txt'),
              _file('gamma.txt'),
            ],
          },
        );
        addTearDown(fake.dispose);

        final openedFiles = <FileEntry>[];
        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: MobileShell(onOpenEntry: openedFiles.add),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Rename alpha.txt -> alpha2.txt (pushes undo + shows SnackBar),
        //    then tap beta.txt to open file preview -> SnackBar MUST hide immediately!
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'alpha2.txt');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);

        await tester.tap(find.text('beta.txt'));
        await tester.pumpAndSettle();
        expect(openedFiles.map((e) => e.name), contains('beta.txt'));
        expect(find.byType(SnackBar), findsNothing);

        // 2) Single delete alpha2.txt via entry sheet -> invalidates undoStack & hides SnackBar.
        final messenger = ScaffoldMessenger.of(
          tester.element(find.byType(MobileShell)),
        );
        showUndoableActionSnackBarWithMessenger(
          messenger: messenger,
          container: container,
          message: 'Renamed to alpha2.txt',
          action: container.read(fileUndoProvider).undoStack.last,
          duration: kMobileUndoSnackBarDuration,
          allowRedoOnUndo: true,
        );
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete').last);
        await tester.pumpAndSettle();

        expect(container.read(fileUndoProvider).undoStack, isEmpty);
        expect(find.byType(SnackBar), findsNothing);

        // 3) Rename beta.txt -> beta2.txt, then batch-delete via MobileSelectionBar ->
        //    invalidates undoStack & hides SnackBar!
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'beta2.txt');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(container.read(fileUndoProvider).undoStack.length, 1);
        expect(find.byType(SnackBar), findsOneWidget);

        await tester.longPress(find.text('beta2.txt'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(MobileSelectionBar),
            matching: find.text('Delete'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete').last);
        await tester.pumpAndSettle();

        expect(container.read(fileUndoProvider).undoStack, isEmpty);
        expect(find.byType(SnackBar), findsNothing);

        // 4) Rename gamma.txt -> gamma2.txt, return to Files Home, delete site ->
        //    clears site's undoStack AND hides SnackBar!
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'gamma2.txt');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(container.read(fileUndoProvider).undoStack.length, 1);
        expect(find.byType(SnackBar), findsOneWidget);

        // Tap bottom 'Files' tab while browsing to return to Files Home.
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();

        // Open site card menu -> Delete -> Confirm.
        await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete').last);
        await tester.pumpAndSettle();

        expect(container.read(fileUndoProvider).undoStack, isEmpty);
        expect(find.byType(SnackBar), findsNothing);
      },
    );

    test('undoIfTop / redoIfTop reject stale IDs and slow-network concurrent mutations never throw RangeError or clobber new stack top', () async {
      final fake = _UndoTrackingFakeRepo(
        tree: <String, List<FileEntry>>{
          '/': <FileEntry>[_file('a.txt'), _file('b.txt'), _file('c.txt')],
        },
      );
      addTearDown(fake.dispose);

      final container = await _makeMobileContainer(fake);
      addTearDown(container.dispose);
      final undo = container.read(fileUndoProvider.notifier);

      await fake.renameItem(
        serverId: 'srv-openlist',
        path: '/a.txt',
        newName: 'a2.txt',
      );
      final a1 = undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/',
        oldName: 'a.txt',
        newName: 'a2.txt',
      );
      await fake.renameItem(
        serverId: 'srv-openlist',
        path: '/b.txt',
        newName: 'b2.txt',
      );
      final a2 = undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/',
        oldName: 'b.txt',
        newName: 'b2.txt',
      );

      // Stale undoIfTop(a1.id) must be no-op while a2 is on top.
      final staleUndo = await undo.undoIfTop(a1.id);
      expect(staleUndo.status, UndoExecutionStatus.empty);
      expect(container.read(fileUndoProvider).undoStack.length, 2);

      // Undo a2, then undo a1 -> redoStack is [a2, a1].
      expect((await undo.undo()).status, UndoExecutionStatus.succeeded);
      expect((await undo.undo()).status, UndoExecutionStatus.succeeded);

      // Stale redoIfTop(a2.id) must be no-op while a1 is on top of redoStack.
      final staleRedo = await undo.redoIfTop(a2.id);
      expect(staleRedo.status, UndoExecutionStatus.empty);
      expect(container.read(fileUndoProvider).redoStack.last.id, a1.id);

      // Valid redoIfTop(a1.id) succeeds.
      expect(
        (await undo.redoIfTop(a1.id)).status,
        UndoExecutionStatus.succeeded,
      );

      // Slow-network race 1: invalidateDeletedPaths empties stack while undo() is in flight.
      final gate1 = Completer<void>();
      fake.renameGate = gate1;
      final inflightUndo1 = undo.undo();
      await Future<void>.delayed(Duration.zero);
      expect(container.read(fileUndoProvider).isExecuting, isTrue);

      undo.invalidateDeletedPaths('srv-openlist', const <String>['/a2.txt']);
      expect(container.read(fileUndoProvider).undoStack, isEmpty);

      gate1.complete();
      final res1 = await inflightUndo1;
      expect(res1.status, UndoExecutionStatus.succeeded);
      expect(container.read(fileUndoProvider).isExecuting, isFalse);
      // Invalidated action must NOT be resurrected onto redoStack.
      expect(
        container.read(fileUndoProvider).redoStack.any((a) => a.id == a1.id),
        isFalse,
      );

      // Slow-network race 2: new action pushed while undo() is in flight must stay intact!
      fake.renameGate = null;
      await fake.renameItem(
        serverId: 'srv-openlist',
        path: '/a.txt',
        newName: 'a3.txt',
      );
      final a3 = undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/',
        oldName: 'a.txt',
        newName: 'a3.txt',
      );
      final gate2 = Completer<void>();
      fake.renameGate = gate2;
      final inflightUndo2 = undo.undo();
      await Future<void>.delayed(Duration.zero);

      final a4 = undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/',
        oldName: 'c.txt',
        newName: 'c2.txt',
      );
      gate2.complete();
      final res2 = await inflightUndo2;
      expect(res2.status, UndoExecutionStatus.succeeded);
      expect(
        container.read(fileUndoProvider).undoStack.map((a) => a.id).toList(),
        <int>[a4.id],
      );
      expect(container.read(fileUndoProvider).redoStack.last.id, a3.id);
    });

    testWidgets(
      'Cross-shell continuity: move in DesktopShell (>=1080dp) then delete in MobileShell (<1080dp) invalidates shared fileUndoProvider stack',
      (tester) async {
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies'), _file('readme.txt')],
            '/Movies': <FileEntry>[],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

        // Phase 1: DesktopShell (>=1080dp) records a move of readme.txt -> /Movies.
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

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

        await fake.transferItemsResolved(
          srcServerId: 'srv-openlist',
          srcDir: '/',
          dstServerId: 'srv-openlist',
          dstDir: '/Movies',
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'readme.txt',
              dstName: 'readme.txt',
              overwrite: false,
            ),
          ],
          isMove: true,
        );
        container
            .read(desktopFileUndoProvider.notifier)
            .recordMove(
              serverId: 'srv-openlist',
              items: const <UndoMoveItem>[
                (
                  srcDir: '/',
                  srcName: 'readme.txt',
                  dstDir: '/Movies',
                  dstName: 'readme.txt',
                ),
              ],
            );
        expect(container.read(fileUndoProvider).undoStack.length, 1);

        // Phase 2: Rotate tablet (<1080dp) -> MobileShell deletes /Movies/readme.txt.
        tester.view.physicalSize = const Size(390 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;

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

        await tester.tap(find.text('Movies'));
        await tester.pumpAndSettle();
        expect(find.text('readme.txt'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete').last);
        await tester.pumpAndSettle();

        // Shared fileUndoProvider stack MUST now be empty (no stale dirty path!).
        expect(container.read(fileUndoProvider).undoStack, isEmpty);
        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);
      },
    );

    testWidgets(
      'External keyboard (HardwareKeyboard) handles Ctrl+Z / Ctrl+Y / Cmd+Shift+Z even after open+close search, stays silent in search/dialog/Home/Settings, and syncs _searching on browser fallback',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_file('readme.txt')],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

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

        // Rename readme.txt -> notes.txt so undo stack has 1 entry.
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'notes.txt');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text('notes.txt'), findsOneWidget);

        // 1) Open Search (TextField focused) -> Ctrl+Z MUST be ignored!
        await tester.tap(find.byIcon(Icons.search_rounded));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(fileUndoProvider).undoStack.length, 1);
        expect(find.text('notes.txt'), findsOneWidget);

        // Submit search so browserProvider.isSearching == true, then clear via
        // browserProvider.refresh() -> MobileShell._searching MUST sync back to false!
        await tester.enterText(find.byType(TextField).first, 'notes');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isTrue);
        await container.read(browserProvider.notifier).refresh();
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isFalse);
        expect(find.byIcon(Icons.search_rounded), findsOneWidget);

        // 2) Open Search and close via back button -> focus falls back to ModalRoute;
        //    Ctrl+Z MUST STILL WORK via HardwareKeyboard handler!
        await tester.tap(find.byIcon(Icons.search_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(find.text('readme.txt'), findsOneWidget);
        expect(container.read(fileUndoProvider).undoStack, isEmpty);
        expect(container.read(fileUndoProvider).redoStack.length, 1);
        expect(find.text('Redo'), findsOneWidget);

        // 3) Ctrl+Y redoes rename.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('notes.txt'), findsOneWidget);
        expect(container.read(fileUndoProvider).undoStack.length, 1);

        // 4) Undo again, then Cmd+Shift+Z redoes!
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.text('readme.txt'), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.text('notes.txt'), findsOneWidget);

        // 5) Modal dialog open (ModalRoute.isCurrent == false) -> Ctrl+Z MUST be silent.
        final shellCtx = tester.element(find.byType(MobileShell));
        unawaited(
          showDialog<void>(
            context: shellCtx,
            builder: (ctx) => const AlertDialog(title: Text('Blocking Dialog')),
          ),
        );
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(fileUndoProvider).undoStack.length, 1);
        Navigator.of(shellCtx).pop();
        await tester.pumpAndSettle();

        // 6) On Files Home -> Ctrl+Z MUST be silent.
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(fileUndoProvider).undoStack.length, 1);

        // 7) On Settings tab -> Ctrl+Z MUST be silent.
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(fileUndoProvider).undoStack.length, 1);
      },
    );

    test('Multi-group Move partial failure with concurrent record() updates failing action in-place by ID and keeps new top intact', () async {
      final fake = _UndoTrackingFakeRepo(
        tree: <String, List<FileEntry>>{
          '/': <FileEntry>[
            _dir('DirA'),
            _dir('DirB'),
            _dir('Dst'),
            _file('other.txt'),
          ],
          '/DirA': <FileEntry>[],
          '/DirB': <FileEntry>[],
          '/Dst': <FileEntry>[
            _file('a.txt', dir: '/Dst'),
            _file('b.txt', dir: '/Dst'),
          ],
        },
      );
      addTearDown(fake.dispose);

      final container = await _makeMobileContainer(fake);
      addTearDown(container.dispose);
      final undo = container.read(fileUndoProvider.notifier);

      final moveAction = undo.recordMove(
        serverId: 'srv-openlist',
        items: const <UndoMoveItem>[
          (srcDir: '/DirA', srcName: 'a.txt', dstDir: '/Dst', dstName: 'a.txt'),
          (srcDir: '/DirB', srcName: 'b.txt', dstDir: '/Dst', dstName: 'b.txt'),
        ],
      );

      // Let Group 1 (/Dst -> /DirA) succeed, pause Group 2 (/Dst -> /DirB)
      // so a brand-new action can be recorded mid-flight, then fail Group 2.
      final group2Gate = Completer<void>();
      fake.failTransferOnDstDir = '/DirB';
      fake.failTransferGate = group2Gate;

      final inflight = undo.undo();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final concurrentAction = undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/',
        oldName: 'other.txt',
        newName: 'other2.txt',
      );
      group2Gate.complete();
      final res = await inflight;

      expect(res.status, UndoExecutionStatus.failed);
      final stack = container.read(fileUndoProvider).undoStack;
      expect(stack.length, 2);
      // New concurrent top action is preserved undisturbed at index 1.
      expect(stack.last.id, concurrentAction.id);
      // Buried partial-failure action was updated IN-PLACE to only the un-moved item.
      final updatedMove = stack.first as UndoableMoveAction;
      expect(updatedMove.id, moveAction.id);
      expect(updatedMove.items.map((i) => i.srcName).toList(), <String>[
        'b.txt',
      ]);
      // Group 1's item ('a.txt') really moved back to '/DirA'.
      final dirAPage = await fake.listDirectory(
        serverId: 'srv-openlist',
        path: '/DirA',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(dirAPage.entries.any((e) => e.name == 'a.txt'), isTrue);
    });

    testWidgets(
      'DesktopShell syncs active tab & navForwardStack on non-Undo rename/delete without corrupting navBackStack, and resolves deepest relocation prefix',
      (tester) async {
        expect(
          resolveRelocatedPath('/A/B/C', const <UndoRelocatedDir>[
            (oldPath: '/A', newPath: '/X/A'),
            (oldPath: '/A/B', newPath: '/Y/B'),
          ], caseInsensitive: false),
          '/Y/B/C',
        );

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies')],
            '/Movies': <FileEntry>[_dir('Sub', dir: '/Movies')],
            '/Movies/Sub': <FileEntry>[_file('clip.mkv', dir: '/Movies/Sub')],
          },
        );
        addTearDown(fake.dispose);

        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Build history: '/' -> '/Movies' -> '/Movies/Sub', then Back to '/Movies'
        // so navBackStack = ['/'] and navForwardStack = ['/Movies/Sub'].
        await container.read(browserProvider.notifier).navigateTo('/Movies');
        await tester.pumpAndSettle();
        await container
            .read(browserProvider.notifier)
            .navigateTo('/Movies/Sub');
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');

        // Simulate a non-Undo rename from Split View Secondary Pane: '/Movies' -> '/Films'.
        await fake.renameItem(
          serverId: 'srv-openlist',
          path: '/Movies',
          newName: 'Films',
        );
        fake.setDirectoryEntries('/Films', <FileEntry>[
          _dir('Sub', dir: '/Films'),
        ]);
        fake.setDirectoryEntries('/Films/Sub', <FileEntry>[
          _file('clip.mkv', dir: '/Films/Sub'),
        ]);
        fake.listCalls.clear();

        container
            .read(fileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/',
              oldName: 'Movies',
              newName: 'Films',
            );
        await tester.pumpAndSettle();

        // Active primary pane MUST relocate to '/Films' with refresh:true!
        expect(container.read(browserProvider).path, '/Films');
        expect(
          fake.listCalls.any((c) => c.path == '/Films' && c.refresh == true),
          isTrue,
        );

        // Alt+Right MUST follow rewritten navForwardStack to '/Films/Sub'!
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Films/Sub');

        // Alt+Left goes back to '/Films', then second Alt+Left goes straight to '/'
        // (proving navBackStack was NOT corrupted with stale '/Movies' or duplicate '/Films')!
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Films');

        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        // Return to '/Films', then simulate a non-Undo Delete of '/Films' from Secondary Pane.
        await container.read(browserProvider.notifier).navigateTo('/Films');
        await tester.pumpAndSettle();
        await fake.deleteItems(
          serverId: 'srv-openlist',
          dirPath: '/',
          names: const <String>['Films'],
        );
        fake.listCalls.clear();
        container.read(fileUndoProvider.notifier).invalidateDeletedPaths(
          'srv-openlist',
          const <String>['/Films'],
        );
        await tester.pumpAndSettle();

        expect(container.read(browserProvider).path, '/');
        expect(
          fake.listCalls.any((c) => c.path == '/' && c.refresh == true),
          isTrue,
        );
      },
    );

    testWidgets(
      'Mobile Library Favorites/History file open hides active Undo SnackBar and _isPasting blocks HardwareKeyboard Ctrl+Z',
      (tester) async {
        _setPhoneViewport(tester);
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[
              _dir('Movies'),
              _file('fav.txt'),
              _file('hist.txt'),
              _file('move_me.txt'),
            ],
            '/Movies': <FileEntry>[],
          },
        );
        addTearDown(fake.dispose);

        final openedFiles = <FileEntry>[];
        final container = await _makeMobileContainer(fake);
        addTearDown(container.dispose);

        container
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: 'srv-openlist', entry: _file('fav.txt'));
        container
            .read(libraryProvider.notifier)
            .recordVisit(serverId: 'srv-openlist', entry: _file('hist.txt'));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: MobileShell(onOpenEntry: openedFiles.add),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final action = container
            .read(fileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/',
              oldName: 'old.txt',
              newName: 'fav.txt',
            );
        final messenger = ScaffoldMessenger.of(
          tester.element(find.byType(MobileShell)),
        );

        // 1) Active SnackBar hides when opening a Favorite file from Library tab.
        showUndoableActionSnackBarWithMessenger(
          messenger: messenger,
          container: container,
          message: 'Renamed to fav.txt',
          action: action,
          duration: kMobileUndoSnackBarDuration,
          allowRedoOnUndo: true,
        );
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        await tester.tap(find.text('Library'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('fav.txt'));
        await tester.pumpAndSettle();
        expect(openedFiles.map((e) => e.name), contains('fav.txt'));
        expect(find.byType(SnackBar), findsNothing);

        // 2) Active SnackBar hides when opening a History file from Library tab.
        showUndoableActionSnackBarWithMessenger(
          messenger: messenger,
          container: container,
          message: 'Renamed to fav.txt',
          action: action,
          duration: kMobileUndoSnackBarDuration,
          allowRedoOnUndo: true,
        );
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsOneWidget);

        await tester.tap(find.text('Library'));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Recent'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('hist.txt'));
        await tester.pumpAndSettle();
        expect(openedFiles.map((e) => e.name), contains('hist.txt'));
        expect(find.byType(SnackBar), findsNothing);

        // 3) While _isPasting is true (slow Cut-Paste in flight), Ctrl+Z MUST be ignored!
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();
        container
            .read(remoteClipboardProvider.notifier)
            .setItems(
              serverId: 'srv-openlist',
              srcDir: '/',
              names: const <String>['move_me.txt'],
              isCut: true,
            );
        await tester.tap(find.text('Movies'));
        await tester.pumpAndSettle();

        final pasteGate = Completer<void>();
        fake.transferGate = pasteGate;
        await tester.tap(find.text('Paste'));
        await tester.pump();

        final stackLenDuringPaste = container
            .read(fileUndoProvider)
            .undoStack
            .length;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(
          container.read(fileUndoProvider).undoStack.length,
          stackLenDuringPaste,
        );

        pasteGate.complete();
        await tester.pumpAndSettle();
        expect(find.text('move_me.txt'), findsOneWidget);
        expect(
          container.read(fileUndoProvider).undoStack.length,
          stackLenDuringPaste + 1,
        );
      },
    );

    testWidgets(
      'Desktop parity: Light Mode uses frosted-white SnackBarTheme, Desktop Undo Toast attaches single-hop Redo, and Desktop preview/delete hides stale Undo SnackBar',
      (tester) async {
        // 1) Verify Light Mode frosted-white SnackBar theme tokens
        final lightSnack = AppTheme.light().snackBarTheme;
        expect(lightSnack.behavior, SnackBarBehavior.floating);
        expect(lightSnack.backgroundColor, const Color(0xFFFAFCFF));
        expect(lightSnack.contentTextStyle?.color, const Color(0xFF0F172A));
        expect(lightSnack.actionTextColor, const Color(0xFF0B5ED7));

        // 2) Mount DesktopShell in Light Mode -> New Folder -> Undo -> Redo single-hop
        final fake = _UndoTrackingFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_file('note.txt')],
          },
        );
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                onboardingCompleted: true,
                themeMode: ThemeMode.light,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        FileEntry? opened;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              darkTheme: AppTheme.dark(),
              themeMode: ThemeMode.light,
              home: DesktopShell(onOpenEntry: (entry) => opened = entry),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.create_new_folder_outlined));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'DesktopNew');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text('DesktopNew'), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);

        // Tap Undo -> Desktop now shows single-hop Redo button just like Mobile!
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.text('DesktopNew'), findsNothing);
        expect(find.text('Redo'), findsOneWidget);

        // Tap Redo -> recreates folder with plain toast (no infinite Undo loop)
        await tester.tap(find.text('Redo'));
        await tester.pumpAndSettle();
        expect(find.text('DesktopNew'), findsOneWidget);
        expect(find.text('Undo'), findsNothing);

        // Opening a file preview on Desktop hides any active SnackBar
        await tester.tap(find.text('note.txt'));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text('note.txt'));
        await tester.pumpAndSettle();
        expect(opened?.name, 'note.txt');
        expect(find.byType(SnackBar), findsNothing);
      },
    );
  });
}
