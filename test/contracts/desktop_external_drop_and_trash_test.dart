import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/desktop_external_drop_bridge.dart';
import 'package:orbis/core/platform/os_shell_integration.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_external_drop_handler.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/src/rust/models.dart';

import '../fakes/fake_core_repository.dart';

void main() {
  group('External Drag-In URI security parser (backs D-DROP-01)', () {
    test('accepts file:// URIs with UTF-8 CJK, spaces, localhost, CRLF, and comments', () {
      final parsed = parseExternalDropUris(const <String>[
        '# comment line\r\nfile:///home/user/Movie%20%E4%B8%AD%E6%96%87.mkv\r\nfile://localhost/tmp/notes.txt\r\nfile:///tmp/notes.txt',
      ], isWindowsOverride: false);

      expect(parsed.rejectedCount, 0);
      expect(parsed.paths, const <String>[
        '/home/user/Movie 中文.mkv',
        '/tmp/notes.txt',
      ]);
    });

    test('normalizes Windows drive and UNC file:// URIs', () {
      final parsed = parseExternalDropUris(const <String>[
        'file:///C:/Users/Test%20User/demo.pdf',
        'file://nas-box/media/Series%2001/ep1.mkv',
      ], isWindowsOverride: true);

      expect(parsed.rejectedCount, 0);
      expect(parsed.paths, const <String>[
        r'C:\Users\Test User\demo.pdf',
        r'\\nas-box\media\Series 01\ep1.mkv',
      ]);
    });

    test('strictly rejects non-file:// schemes, remote POSIX hosts, bare paths, and NUL bytes', () {
      final parsed = parseExternalDropUris(const <String>[
        'gvfs://sftp:host=nas/home/a.txt',
        'gvfs:///home/a.txt',
        'mtp://usb-001/DCIM/photo.jpg',
        'smb://nas/share/movie.mkv',
        'http://evil.example/payload.sh',
        'http://localhost/payload.sh',
        'https://evil.example/payload.sh',
        'ftp://files.example/a.zip',
        'content://com.android.providers.media/1',
        '/etc/passwd',
        'file://remote-host/etc/passwd',
        'file:///tmp/bad\u0000name.txt',
        'file:///tmp/broken%ZZescape.txt',
      ], isWindowsOverride: false);

      expect(parsed.paths, isEmpty);
      expect(parsed.rejectedCount, 13);

      final winParsed = parseExternalDropUris(const <String>[
        'smb://nas/share/movie.mkv',
        'http://localhost/C:/payload.exe',
        'ftp://files.example/a.zip',
      ], isWindowsOverride: true);
      expect(winParsed.paths, isEmpty);
      expect(winParsed.rejectedCount, 3);
    });

    test('decodes native runner MethodCalls cleanly', () {
      final enter = DesktopExternalDropBridge.decodeNativeMethodCall(
        const MethodCall('onExternalDragEnter', <String, Object>{
          'x': 120.5,
          'y': 64.0,
        }),
      );
      expect(enter?.phase, ExternalDropPhase.enter);
      expect(enter?.position, const Offset(120.5, 64.0));

      final drop = DesktopExternalDropBridge.decodeNativeMethodCall(
        const MethodCall('onExternalDrop', <String, Object>{
          'x': 820.0,
          'y': 300.0,
          'uris': <String>['file:///tmp/demo.txt'],
        }),
      );
      expect(drop?.phase, ExternalDropPhase.drop);
      expect(drop?.rawUris, const <String>['file:///tmp/demo.txt']);

      final leave = DesktopExternalDropBridge.decodeNativeMethodCall(
        const MethodCall('onExternalDragLeave'),
      );
      expect(leave?.phase, ExternalDropPhase.leave);
    });

    test(
      'resolveExternalDropPane routes coordinates accurately across Split View',
      () {
        const left = Rect.fromLTWH(200, 0, 500, 800);
        const right = Rect.fromLTWH(712, 0, 500, 800);

        expect(
          resolveExternalDropPane(
            point: const Offset(350, 200),
            showSplit: true,
            primaryBounds: left,
            secondaryBounds: right,
          ),
          BrowserPaneId.primary,
        );
        expect(
          resolveExternalDropPane(
            point: const Offset(900, 200),
            showSplit: true,
            primaryBounds: left,
            secondaryBounds: right,
          ),
          BrowserPaneId.secondary,
        );
        expect(
          resolveExternalDropPane(
            point: const Offset(900, 200),
            showSplit: false,
            primaryBounds: left,
            secondaryBounds: right,
          ),
          BrowserPaneId.primary,
        );
      },
    );
  });

  group('Desktop External Drop & Fail-Closed OS Trash integration', () {
    Future<({FakeCoreRepository fake, ProviderContainer container})>
    mountDesktopLocal(
      WidgetTester tester, {
      required Future<void> Function(List<String> paths) trashHandler,
    }) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fake =
          FakeCoreRepository(
              tree: <String, List<FileEntry>>{
                '/home/demo': const <FileEntry>[
                  FileEntry(
                    name: 'victim.txt',
                    path: '/home/demo/victim.txt',
                    isDir: false,
                    size: 42,
                    modifiedAt: 0,
                    fileType: FileType.text,
                  ),
                ],
                '/tmp': const <FileEntry>[
                  FileEntry(
                    name: 'incoming.txt',
                    path: '/tmp/incoming.txt',
                    isDir: false,
                    size: 16,
                    modifiedAt: 0,
                    fileType: FileType.text,
                  ),
                ],
              },
            )
            ..localRoots = const <LocalRootEntry>[
              LocalRootEntry(name: 'Home', path: '/home/demo', kind: 'home'),
            ];
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
          osTrashHandlerProvider.overrideWithValue(trashHandler),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select(kLocalServerId);
      await container
          .read(browserProvider.notifier)
          .openLocation(kLocalServerId, '/home/demo');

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
      return (fake: fake, container: container);
    }

    testWidgets(
      'Desktop local Delete moves to OS Trash, invalidates Undo, and never calls deleteItems',
      (tester) async {
        final trashed = <String>[];
        final env = await mountDesktopLocal(
          tester,
          trashHandler: (paths) async {
            trashed.addAll(paths);
          },
        );

        env.container
            .read(desktopFileUndoProvider.notifier)
            .recordRename(
              serverId: kLocalServerId,
              parentDir: '/home/demo',
              oldName: 'old.txt',
              newName: 'victim.txt',
            );
        expect(
          env.container.read(desktopFileUndoProvider).undoStack,
          isNotEmpty,
        );

        await tester.tap(find.text('victim.txt'));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();

        expect(trashed, const <String>['/home/demo/victim.txt']);
        expect(env.fake.deleteCalls, isEmpty);
        expect(env.container.read(desktopFileUndoProvider).undoStack, isEmpty);
        expect(find.text('Moved 1 item to Trash'), findsOneWidget);
      },
    );

    testWidgets(
      'TRASH_UNAVAILABLE fails closed with explicit prompt and never silently deletes',
      (tester) async {
        final env = await mountDesktopLocal(
          tester,
          trashHandler: (_) async {
            throw const TrashUnavailableException('FAT32 mount has no Trash');
          },
        );

        await tester.tap(find.text('victim.txt'));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();

        // Must fail closed: file NOT deleted yet; explicit dialog is shown.
        expect(env.fake.deleteCalls, isEmpty);
        expect(find.text('Trash Unavailable'), findsOneWidget);

        // Cancel preserves the file.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(env.fake.deleteCalls, isEmpty);

        // Trigger again and explicitly confirm "Delete Permanently".
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete Permanently'));
        await tester.pumpAndSettle();
        expect(env.fake.deleteCalls, isNotEmpty);
      },
    );

    testWidgets(
      'Shift+Delete bypasses OS Trash and opens permanent delete confirmation',
      (tester) async {
        var trashCalls = 0;
        final env = await mountDesktopLocal(
          tester,
          trashHandler: (_) async {
            trashCalls += 1;
          },
        );

        await tester.tap(find.text('victim.txt'));
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();

        expect(trashCalls, 0);
        expect(find.text('Confirm Permanent Delete'), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
        await tester.pumpAndSettle();
        expect(trashCalls, 0);
        expect(env.fake.deleteCalls, isNotEmpty);
      },
    );

    testWidgets(
      'External OS drag hover shows overlay and rejects non-file:// drops cleanly',
      (tester) async {
        await mountDesktopLocal(tester, trashHandler: (_) async {});

        DesktopExternalDropBridge.debugDispatch(
          const ExternalDropEvent(
            phase: ExternalDropPhase.enter,
            position: Offset(600, 300),
          ),
        );
        await tester.pump();
        expect(
          find.text('Drop files or folders to copy to demo'),
          findsOneWidget,
        );

        DesktopExternalDropBridge.debugDispatch(
          const ExternalDropEvent(
            phase: ExternalDropPhase.drop,
            position: Offset(600, 300),
            rawUris: <String>['gvfs://sftp:host=nas/secret.txt'],
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Only local files and folders can be dropped into Orbis'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'External OS drop of valid file:// URI copies into Local Storage and routes Split-Pane right-side remote uploads',
      (tester) async {
        final env = await mountDesktopLocal(tester, trashHandler: (_) async {});

        // 1) Drop valid file:// URI onto primary Local Storage pane (/home/demo).
        DesktopExternalDropBridge.debugDispatch(
          const ExternalDropEvent(
            phase: ExternalDropPhase.drop,
            position: Offset(600, 300),
            rawUris: <String>['file:///tmp/incoming.txt'],
          ),
        );
        await tester.pumpAndSettle();

        expect(
          env.fake.lastResolvedTransferItems.map((i) => i.dstName),
          contains('incoming.txt'),
        );
        final localPage = await env.fake.listDirectory(
          serverId: kLocalServerId,
          path: '/home/demo',
          page: 1,
          perPage: 50,
          refresh: true,
        );
        expect(localPage.entries.any((e) => e.name == 'incoming.txt'), isTrue);

        // 2) Open Split View and point Secondary (right) pane at remote site /Movies.
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation('srv-openlist', '/Movies');
        await tester.pumpAndSettle();

        // Hover over the right pane (x = 1280 in 1440px viewport) -> shows remote upload banner!
        DesktopExternalDropBridge.debugDispatch(
          const ExternalDropEvent(
            phase: ExternalDropPhase.update,
            position: Offset(1280, 300),
          ),
        );
        await tester.pump();
        expect(
          find.text('Drop files or folders to upload to Movies'),
          findsOneWidget,
        );

        // Drop onto the right pane -> routes through remote upload queue!
        DesktopExternalDropBridge.debugDispatch(
          const ExternalDropEvent(
            phase: ExternalDropPhase.drop,
            position: Offset(1280, 300),
            rawUris: <String>['file:///tmp/incoming.txt'],
          ),
        );
        await tester.pumpAndSettle();

        final transfers = await env.fake.listTransfers();
        expect(
          transfers
              .map((t) => '${t.direction}:${t.serverId}:${t.remotePath}')
              .toList(),
          contains(
            'TransferDirection.upload:srv-openlist:/Movies/incoming.txt',
          ),
        );
      },
    );

    testWidgets(
      'Mixed external drop copies valid file:// URI and reports skipped unsupported URIs',
      (tester) async {
        final env = await mountDesktopLocal(tester, trashHandler: (_) async {});

        DesktopExternalDropBridge.debugDispatch(
          const ExternalDropEvent(
            phase: ExternalDropPhase.drop,
            position: Offset(600, 300),
            rawUris: <String>[
              'file:///tmp/incoming.txt',
              'gvfs://sftp:host=nas/ignored.txt',
            ],
          ),
        );
        await tester.pumpAndSettle();

        final localPage = await env.fake.listDirectory(
          serverId: kLocalServerId,
          path: '/home/demo',
          page: 1,
          perPage: 50,
          refresh: true,
        );
        expect(localPage.entries.any((e) => e.name == 'incoming.txt'), isTrue);
        expect(
          find.textContaining('Skipped 1 unsupported item'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Trashing a local folder clamps opposite Split Pane browsing inside it to parent instead of NotFound',
      (tester) async {
        final env = await mountDesktopLocal(
          tester,
          trashHandler: (paths) async {},
        );
        env.fake.setDirectoryEntries('/home/demo', const <FileEntry>[
          FileEntry(
            name: 'SubDir',
            path: '/home/demo/SubDir',
            isDir: true,
            size: 0,
            modifiedAt: 0,
            fileType: FileType.directory,
          ),
        ]);
        env.fake.setDirectoryEntries('/home/demo/SubDir', const <FileEntry>[
          FileEntry(
            name: 'Deep',
            path: '/home/demo/SubDir/Deep',
            isDir: true,
            size: 0,
            modifiedAt: 0,
            fileType: FileType.directory,
          ),
        ]);
        env.fake.setDirectoryEntries(
          '/home/demo/SubDir/Deep',
          const <FileEntry>[],
        );
        await env.container.read(browserProvider.notifier).refresh();
        await tester.pumpAndSettle();

        // Open Split View and navigate Secondary pane INSIDE /home/demo/SubDir/Deep.
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        await env.container
            .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
            .openLocation(kLocalServerId, '/home/demo/SubDir/Deep');
        await tester.pumpAndSettle();
        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/home/demo/SubDir/Deep',
        );

        // Trash /home/demo/SubDir from Primary pane -> Secondary MUST clamp to /home/demo!
        await tester.tap(find.text('SubDir').first);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();

        expect(
          env.container
              .read(directoryPaneProvider(BrowserPaneId.secondary))
              .path,
          '/home/demo',
        );
      },
    );

    testWidgets(
      'Partial batch TRASH_UNAVAILABLE -> Cancel invalidates Undo & refreshes for already-trashed items only',
      (tester) async {
        late FakeCoreRepository fakeRef;
        final env = await mountDesktopLocal(
          tester,
          trashHandler: (_) async {
            // Simulate partial batch: victim.txt was moved to OS Trash before
            // the next volume item threw TRASH_UNAVAILABLE.
            await fakeRef.deleteItems(
              serverId: kLocalServerId,
              dirPath: '/home/demo',
              names: const <String>['victim.txt'],
            );
            throw const TrashUnavailableException('second volume unsupported');
          },
        );
        fakeRef = env.fake;
        env.container
            .read(desktopFileUndoProvider.notifier)
            .recordRename(
              serverId: kLocalServerId,
              parentDir: '/home/demo',
              oldName: 'old.txt',
              newName: 'victim.txt',
            );
        expect(
          env.container.read(desktopFileUndoProvider).undoStack,
          isNotEmpty,
        );
        final callsBefore = env.fake.listDirectoryCalls;

        await tester.tap(find.text('victim.txt'));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.pumpAndSettle();

        expect(find.text('Trash Unavailable'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Permanent delete was NOT invoked (only the simulated partial trash).
        expect(env.fake.deleteCalls, hasLength(1));
        expect(env.container.read(desktopFileUndoProvider).undoStack, isEmpty);
        expect(env.fake.listDirectoryCalls, greaterThan(callsBefore));
      },
    );
  });
}
