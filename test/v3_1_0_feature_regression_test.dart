import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/features/preview/pdf_preview_page.dart';
import 'package:orbis/features/settings/mobile_settings_view.dart';
import 'package:orbis/features/settings/settings_shared.dart';
import 'package:orbis/features/settings/tv_settings_view.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

void main() {
  group('v3.1.0 Wave 1: Dual-Pane DirectoryPaneProvider Isolation & Sync', () {
    test('primary and secondary panes maintain independent server/path/sort/search state while browserProvider aliases primary', () async {
      final fake = FakeCoreRepository(
        servers: const <ServerConfig>[
          ServerConfig(
            id: 'srv-a',
            name: 'Site A',
            serverType: ServerType.openList,
            baseUrl: 'https://site-a.example.invalid',
            username: 'u',
            password: 'p',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1700000000000,
            updatedAt: 1700000000000,
          ),
          ServerConfig(
            id: 'srv-b',
            name: 'Site B',
            serverType: ServerType.webDav,
            baseUrl: 'https://site-b.example.invalid',
            username: 'u',
            password: 'p',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1700000000001,
            updatedAt: 1700000000001,
          ),
        ],
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      expect(
        browserProvider,
        equals(directoryPaneProvider(BrowserPaneId.primary)),
      );

      container.read(activeServerIdProvider.notifier).select('srv-a');
      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .load(path: '/Movies');

      await container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .openLocation('srv-b', '/Music');

      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .search('demo');
      container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .sortBy(SortField.size);

      final primary = container.read(browserProvider);
      final secondary = container.read(
        directoryPaneProvider(BrowserPaneId.secondary),
      );

      expect(container.read(activeServerIdProvider), 'srv-a');
      expect(container.read(secondaryPaneServerIdProvider), 'srv-b');
      expect(primary.path, '/Movies');
      expect(secondary.path, '/Music');
      expect(primary.searchKeyword, 'demo');
      expect(secondary.searchKeyword, isEmpty);
      expect(primary.sortField, SortField.name);
      expect(secondary.sortField, SortField.size);
    });

    test('transferResolvedItemsTo from primary pane automatically refreshes secondary pane showing destination directory', () async {
      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .load(path: '/Movies');
      await container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .openLocation('srv-openlist', '/Music');

      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .entries
            .map((e) => e.name),
        isNot(contains('poster.jpg')),
      );

      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .transferResolvedItemsTo(
            srcServerId: 'srv-openlist',
            srcDir: '/Movies',
            dstServerId: 'srv-openlist',
            dstDir: '/Music',
            items: const <ResolvedTransferItem>[
              ResolvedTransferItem(
                srcName: 'poster.jpg',
                dstName: 'poster.jpg',
                overwrite: false,
              ),
            ],
            isMove: false,
          );

      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .entries
            .map((e) => e.name),
        contains('poster.jpg'),
      );
    });

    test('createFolder, rename, and delete in primary pane automatically synchronize secondary pane viewing the same directory', () async {
      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .load(path: '/Movies');
      await container
          .read(directoryPaneProvider(BrowserPaneId.secondary).notifier)
          .openLocation('srv-openlist', '/Movies');

      // 1. Create folder -> secondary refreshes automatically.
      final created = await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .createFolder('NewSub');
      expect(created, isTrue);
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .entries
            .map((e) => e.name),
        contains('NewSub'),
      );

      // 2. Rename folder -> secondary updates automatically.
      final subEntry = container
          .read(directoryPaneProvider(BrowserPaneId.primary))
          .entries
          .firstWhere((e) => e.name == 'NewSub');
      final renamed = await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .rename(subEntry, 'RenamedSub');
      expect(renamed, isTrue);
      final afterRename = container
          .read(directoryPaneProvider(BrowserPaneId.secondary))
          .entries
          .map((e) => e.name)
          .toList();
      expect(afterRename, contains('RenamedSub'));
      expect(afterRename, isNot(contains('NewSub')));

      // 3. Delete folder -> secondary removes it automatically.
      final renamedEntry = container
          .read(directoryPaneProvider(BrowserPaneId.primary))
          .entries
          .firstWhere((e) => e.name == 'RenamedSub');
      final deleted = await container
          .read(directoryPaneProvider(BrowserPaneId.primary).notifier)
          .delete(<FileEntry>[renamedEntry]);
      expect(deleted, isTrue);
      expect(
        container
            .read(directoryPaneProvider(BrowserPaneId.secondary))
            .entries
            .map((e) => e.name),
        isNot(contains('RenamedSub')),
      );
    });
  });

  group('v3.1.0 Wave 2: Desktop In-App Drag & Drop Pure Decision Matrix', () {
    const rwPerms = AccountPermissions(
      canWrite: true,
      canRename: true,
      canMove: true,
      canCopy: true,
      canDelete: true,
      canOfflineDl: false,
      isReadOnly: false,
    );
    const roPerms = AccountPermissions(
      canWrite: false,
      canRename: false,
      canMove: false,
      canCopy: false,
      canDelete: false,
      canOfflineDl: false,
      isReadOnly: true,
    );

    const movieDir = FileEntry(
      name: 'Movies',
      path: '/Movies',
      isDir: true,
      size: 0,
      modifiedAt: 0,
      fileType: FileType.directory,
    );
    const demoFile = FileEntry(
      name: 'demo.mkv',
      path: '/Movies/demo.mkv',
      isDir: false,
      size: 1024,
      modifiedAt: 0,
      fileType: FileType.video,
    );

    test(
      'resolveDragLogicalVolumeKey isolates Windows drives and UNC shares',
      () {
        expect(
          resolveDragLogicalVolumeKey(
            serverId: kLocalServerId,
            path: '/C:/Users/a',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ),
          'drive:c:',
        );
        expect(
          resolveDragLogicalVolumeKey(
            serverId: kLocalServerId,
            path: '/D:/Media',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ),
          'drive:d:',
        );
        expect(
          resolveDragLogicalVolumeKey(
            serverId: kLocalServerId,
            path: '/__unc__/nas01/shareA/docs',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ),
          'unc:nas01/sharea',
        );
        expect(
          resolveDragLogicalVolumeKey(
            serverId: kLocalServerId,
            path: '/__unc__/nas01/shareB/docs',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ),
          'unc:nas01/shareb',
        );
        expect(
          resolveDragLogicalVolumeKey(
            serverId: 'srv-1',
            path: '/Movies',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ),
          'remote:srv-1',
        );
      },
    );

    test('same-volume default move, Ctrl/Alt copy, cross-site copy, cross-drive copy', () {
      const sameSitePayload = DesktopDragPayload(
        sourcePane: BrowserPaneId.primary,
        srcServerId: 'srv-a',
        fallbackSrcDir: '/Movies',
        entries: <FileEntry>[demoFile],
      );

      // Same site, different dir -> Move
      final moveRes = evaluateDesktopDrop(
        payload: sameSitePayload,
        dstServerId: 'srv-a',
        dstDir: '/Music',
        srcPerms: rwPerms,
        dstPerms: rwPerms,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        copyModifierPressed: false,
      );
      expect(moveRes.accepted, isTrue);
      expect(moveRes.isMove, isTrue);

      // Same site + copy modifier -> Copy
      final ctrlCopyRes = evaluateDesktopDrop(
        payload: sameSitePayload,
        dstServerId: 'srv-a',
        dstDir: '/Music',
        srcPerms: rwPerms,
        dstPerms: rwPerms,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        copyModifierPressed: true,
      );
      expect(ctrlCopyRes.accepted, isTrue);
      expect(ctrlCopyRes.isMove, isFalse);

      // Cross site -> always Copy even without modifier
      final crossSiteRes = evaluateDesktopDrop(
        payload: sameSitePayload,
        dstServerId: 'srv-b',
        dstDir: '/Music',
        srcPerms: rwPerms,
        dstPerms: rwPerms,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        copyModifierPressed: false,
      );
      expect(crossSiteRes.accepted, isTrue);
      expect(crossSiteRes.isMove, isFalse);

      // Local Windows cross-drive C: -> D: forces Copy; C: -> C: uses Move
      const winPayload = DesktopDragPayload(
        sourcePane: BrowserPaneId.primary,
        srcServerId: kLocalServerId,
        fallbackSrcDir: '/C:/Inbox',
        entries: <FileEntry>[
          FileEntry(
            name: 'note.txt',
            path: '/C:/Inbox/note.txt',
            isDir: false,
            size: 12,
            modifiedAt: 0,
            fileType: FileType.text,
          ),
        ],
      );
      final crossDrive = evaluateDesktopDrop(
        payload: winPayload,
        dstServerId: kLocalServerId,
        dstDir: '/D:/Archive',
        srcPerms: rwPerms,
        dstPerms: rwPerms,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        copyModifierPressed: false,
      );
      expect(crossDrive.accepted, isTrue);
      expect(crossDrive.isMove, isFalse);

      final sameDrive = evaluateDesktopDrop(
        payload: winPayload,
        dstServerId: kLocalServerId,
        dstDir: '/C:/Archive',
        srcPerms: rwPerms,
        dstPerms: rwPerms,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        copyModifierPressed: false,
      );
      expect(sameDrive.accepted, isTrue);
      expect(sameDrive.isMove, isTrue);
    });

    test('rejects self, descendant, read-only destination, same-dir no-op move; degrades read-only source move to copy', () {
      const dirPayload = DesktopDragPayload(
        sourcePane: BrowserPaneId.primary,
        srcServerId: 'srv-a',
        fallbackSrcDir: '/',
        entries: <FileEntry>[movieDir],
      );

      // Drop onto self
      expect(
        evaluateDesktopDrop(
          payload: dirPayload,
          dstServerId: 'srv-a',
          dstDir: '/Movies',
          srcPerms: rwPerms,
          dstPerms: rwPerms,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
          copyModifierPressed: false,
        ).accepted,
        isFalse,
      );

      // Drop into descendant
      expect(
        evaluateDesktopDrop(
          payload: dirPayload,
          dstServerId: 'srv-a',
          dstDir: '/Movies/Action/2025',
          srcPerms: rwPerms,
          dstPerms: rwPerms,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
          copyModifierPressed: false,
        ).accepted,
        isFalse,
      );

      // Drop onto read-only destination
      expect(
        evaluateDesktopDrop(
          payload: dirPayload,
          dstServerId: 'srv-a',
          dstDir: '/Music',
          srcPerms: rwPerms,
          dstPerms: roPerms,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
          copyModifierPressed: false,
        ).accepted,
        isFalse,
      );

      // Same-directory move without copy modifier is rejected (no-op)
      expect(
        evaluateDesktopDrop(
          payload: dirPayload,
          dstServerId: 'srv-a',
          dstDir: '/',
          srcPerms: rwPerms,
          dstPerms: rwPerms,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
          copyModifierPressed: false,
        ).accepted,
        isFalse,
      );

      // Same-directory WITH copy modifier is accepted (duplicate in place)
      final dup = evaluateDesktopDrop(
        payload: dirPayload,
        dstServerId: 'srv-a',
        dstDir: '/',
        srcPerms: rwPerms,
        dstPerms: rwPerms,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        copyModifierPressed: true,
      );
      expect(dup.accepted, isTrue);
      expect(dup.isMove, isFalse);

      // Read-only source on same volume degrades Move -> Copy safely
      const roSrcPayload = DesktopDragPayload(
        sourcePane: BrowserPaneId.primary,
        srcServerId: 'srv-a',
        fallbackSrcDir: '/Movies',
        entries: <FileEntry>[demoFile],
      );
      final degraded = evaluateDesktopDrop(
        payload: roSrcPayload,
        dstServerId: 'srv-a',
        dstDir: '/Music',
        srcPerms: roPerms,
        dstPerms: rwPerms,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
        copyModifierPressed: false,
      );
      expect(degraded.accepted, isTrue);
      expect(degraded.isMove, isFalse);
    });

    testWidgets(
      'DesktopAdaptiveDraggable mouse drag onto DesktopBreadcrumbDropTarget triggers onAcceptDrop',
      (tester) async {
        const payload = DesktopDragPayload(
          sourcePane: BrowserPaneId.primary,
          srcServerId: 'srv-a',
          fallbackSrcDir: '/Movies',
          entries: <FileEntry>[demoFile],
        );
        String? droppedTarget;
        bool? droppedMove;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
            home: Scaffold(
              body: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  DesktopBreadcrumbDropTarget(
                    dstServerId: 'srv-a',
                    targetPath: '/Music',
                    evaluateDrop: (data, targetPath) => evaluateDesktopDrop(
                      payload: data,
                      dstServerId: 'srv-a',
                      dstDir: targetPath,
                      srcPerms: rwPerms,
                      dstPerms: rwPerms,
                      localRoots: const <LocalRootEntry>[],
                      isAndroid: false,
                      copyModifierPressed: false,
                    ),
                    onAcceptDrop: (_, targetPath, isMove) {
                      droppedTarget = targetPath;
                      droppedMove = isMove;
                    },
                    child: const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Drop Crumb: Music'),
                    ),
                  ),
                  const DesktopAdaptiveDraggable<DesktopDragPayload>(
                    data: payload,
                    feedback: Material(child: Text('Dragging demo.mkv')),
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Drag Item: demo.mkv'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final start = tester.getCenter(find.text('Drag Item: demo.mkv'));
        final end = tester.getCenter(find.text('Drop Crumb: Music'));
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        // Exceed 6px drag slop then move over breadcrumb target.
        await gesture.moveBy(const Offset(0, -12));
        await tester.pump();
        await gesture.moveTo(end);
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(droppedTarget, '/Music');
        expect(droppedMove, isTrue);
      },
    );

    testWidgets(
      'mid-drag Ctrl toggle turns same-dir no-op drag into accepted Copy drop and hoverFeedback updates DesktopDragFeedbackPill',
      (tester) async {
        final hoverNotifier =
            ValueNotifier<({Object owner, DesktopDropDecision decision})?>(
              null,
            );
        addTearDown(hoverNotifier.dispose);
        final payload = DesktopDragPayload(
          sourcePane: BrowserPaneId.primary,
          srcServerId: 'srv-a',
          fallbackSrcDir: '/Movies',
          entries: const <FileEntry>[demoFile],
          hoverFeedback: hoverNotifier,
        );
        String? droppedTarget;
        bool? droppedMove;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
            home: Scaffold(
              body: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  DesktopBreadcrumbDropTarget(
                    dstServerId: 'srv-a',
                    targetPath: '/Movies',
                    evaluateDrop: (data, targetPath) => evaluateDesktopDrop(
                      payload: data,
                      dstServerId: 'srv-a',
                      dstDir: targetPath,
                      srcPerms: rwPerms,
                      dstPerms: rwPerms,
                      localRoots: const <LocalRootEntry>[],
                      isAndroid: false,
                      copyModifierPressed: isDesktopCopyModifierPressed(
                        platform: TargetPlatform.linux,
                      ),
                    ),
                    onAcceptDrop: (_, targetPath, isMove) {
                      droppedTarget = targetPath;
                      droppedMove = isMove;
                    },
                    child: const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Same Dir Crumb'),
                    ),
                  ),
                  DesktopAdaptiveDraggable<DesktopDragPayload>(
                    data: payload,
                    feedback: DesktopDragFeedbackPill(
                      payload: payload,
                      strings: l10nForLocale(const Locale('en')),
                      srcCanMove: true,
                    ),
                    child: const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Drag Source File'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final start = tester.getCenter(find.text('Drag Source File'));
        final end = tester.getCenter(find.text('Same Dir Crumb'));
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await gesture.moveBy(const Offset(0, -12));
        await tester.pump();
        await gesture.moveTo(end);
        await tester.pump();

        // Initially hovering same dir without Ctrl -> Move no-op, pill shows Move.
        expect(find.text('Move'), findsOneWidget);

        // Press Ctrl mid-drag without moving pointer -> pill switches to Copy and target accepts!
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(find.text('Copy'), findsOneWidget);

        await gesture.up();
        await tester.pumpAndSettle();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(droppedTarget, '/Movies');
        expect(droppedMove, isFalse);
      },
    );
  });

  group('v3.1.0 Wave 4: Configurable Default Download Directory & ImagePreview Download', () {
    tearDown(() {
      BrowserEntryActions.directoryWriteProbeOverride = null;
      NativeFileBridge.debugDirectoryPickerOutcome = null;
    });

    test('localVirtualPathToOs converts Windows drive and UNC virtual paths while preserving POSIX paths', () async {
      expect(
        BrowserEntryActions.localVirtualPathToOs(
          '/C:/Users/Alice/Downloads',
          isWindowsOverride: true,
        ),
        r'C:\Users\Alice\Downloads',
      );
      expect(
        BrowserEntryActions.localVirtualPathToOs(
          '/__unc__/nas01/media/Downloads',
          isWindowsOverride: true,
        ),
        r'\\nas01\media\Downloads',
      );
      expect(
        BrowserEntryActions.localVirtualPathToOs(
          '/storage/emulated/0/Download/Orbis',
          isWindowsOverride: false,
        ),
        '/storage/emulated/0/Download/Orbis',
      );

      final winDefault =
          await BrowserEntryActions.resolvePlatformDefaultDownloadDir(
            localRoots: const <LocalRootEntry>[
              LocalRootEntry(
                name: 'Downloads',
                path: '/C:/Users/Alice/Downloads',
                kind: 'downloads',
              ),
            ],
            isAndroid: false,
            hasAllFilesPermission: true,
            isWindowsOverride: true,
          );
      expect(winDefault, r'C:\Users\Alice\Downloads');

      final androidDefault =
          await BrowserEntryActions.resolvePlatformDefaultDownloadDir(
            localRoots: const <LocalRootEntry>[],
            isAndroid: true,
            hasAllFilesPermission: true,
          );
      expect(androidDefault, '/storage/emulated/0/Download/Orbis');
    });

    testWidgets(
      'DefaultDownloadDirSettingsTile survives narrow 360px phone at 1.5x and 2.0x textScaler and ignores native folder picker Cancel',
      (tester) async {
        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            isAndroidHostProvider.overrideWithValue(false),
          ],
        );
        addTearDown(container.dispose);

        // 1. Narrow mobile phone at 1.5x and 2.0x text scale.
        for (final scale in <double>[1.5, 2.0]) {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.light().copyWith(
                  platform: TargetPlatform.android,
                ),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: const Size(360, 780),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: const Scaffold(
                    body: SingleChildScrollView(
                      child: DefaultDownloadDirSettingsTile(),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Default Download Directory'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          // Collapse back for next iteration.
          await tester.tap(find.text('Default Download Directory'));
          await tester.pumpAndSettle();
        }

        // 2. Desktop native folder picker Cancel does NOT open manual text dialog.
        NativeFileBridge.debugDirectoryPickerOutcome =
            ({required String title, String? initialDirectory}) async =>
                const NativePickerOutcome(status: NativePickerStatus.cancelled);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: const Scaffold(body: DefaultDownloadDirSettingsTile()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Default Download Directory'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Change Folder'));
        await tester.pumpAndSettle();

        expect(find.byType(TextField), findsNothing);
        expect(container.read(appSettingsProvider).defaultDownloadDir, isEmpty);
      },
    );

    test('AppSettingsState persists download destination mode and resolves platform defaults', () {
      final storage = MemorySettingsStorage();
      final c1 = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(c1.dispose);

      final initial = c1.read(appSettingsProvider);
      expect(initial.downloadDestinationMode, DownloadDestinationMode.auto);
      expect(
        initial.effectiveDownloadMode(isMobile: false),
        DownloadDestinationMode.askEveryTime,
      );
      expect(
        initial.effectiveDownloadMode(isMobile: true),
        DownloadDestinationMode.defaultDirectory,
      );

      c1
          .read(appSettingsProvider.notifier)
          .setDownloadDestination(
            mode: DownloadDestinationMode.defaultDirectory,
            directory: '/data/custom_dl',
          );

      final c2 = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(c2.dispose);
      final reloaded = c2.read(appSettingsProvider);
      expect(
        reloaded.downloadDestinationMode,
        DownloadDestinationMode.defaultDirectory,
      );
      expect(reloaded.defaultDownloadDir, '/data/custom_dl');
    });

    testWidgets(
      'resolveDownloadDirectory falls back cleanly when configured directory is read-only/unavailable',
      (tester) async {
        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            isAndroidHostProvider.overrideWithValue(false),
          ],
        );
        addTearDown(container.dispose);

        container
            .read(appSettingsProvider.notifier)
            .setDownloadDestination(
              mode: DownloadDestinationMode.defaultDirectory,
              directory: '/unmounted/readonly',
            );

        BrowserEntryActions.directoryWriteProbeOverride = (dir) async =>
            dir != '/unmounted/readonly';

        late WidgetRef capturedRef;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Consumer(
                builder: (_, ref, _) {
                  capturedRef = ref;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        final resolved = await BrowserEntryActions.resolveDownloadDirectory(
          capturedRef,
          isAndroidOverride: false,
        );
        expect(resolved.usedFallback, isTrue);
        expect(resolved.configuredDir, '/unmounted/readonly');
        expect(resolved.dirPath, isNot('/unmounted/readonly'));
        expect(resolved.dirPath, isNotEmpty);

        BrowserEntryActions.directoryWriteProbeOverride = (_) async => true;
        final writableRes = await BrowserEntryActions.resolveDownloadDirectory(
          capturedRef,
          isAndroidOverride: false,
        );
        expect(writableRes.usedFallback, isFalse);
        expect(writableRes.dirPath, '/unmounted/readonly');
      },
    );

    testWidgets(
      'ImagePreviewPage download button enqueues transfer directly on Android via unified default download directory',
      (tester) async {
        BrowserEntryActions.directoryWriteProbeOverride = (_) async => true;
        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            isAndroidHostProvider.overrideWithValue(true),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        container
            .read(appSettingsProvider.notifier)
            .setDownloadDestination(
              mode: DownloadDestinationMode.defaultDirectory,
              directory: '/storage/emulated/0/Download/Orbis',
            );
        await container.read(browserProvider.notifier).load(path: '/Movies');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark().copyWith(platform: TargetPlatform.android),
              home: const ImagePreviewPage(
                remotePath: '/Movies/poster.jpg',
                displayName: 'poster.jpg',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.download_rounded));
        await tester.pumpAndSettle();

        final transfers = await container.read(transferListProvider.future);
        expect(transfers, hasLength(1));
        expect(transfers.first.direction, TransferDirection.download);
        expect(transfers.first.fileName, 'poster.jpg');
        expect(
          transfers.first.localPath,
          '/storage/emulated/0/Download/Orbis/poster.jpg',
        );
      },
    );
  });

  group('v3.1.0 Wave 5: Android Remember Default External Player', () {
    tearDown(() {
      NativeFileBridge.debugListAndroidExternalPlayers = null;
      NativeFileBridge.debugExternalTargetObserver = null;
      NativeFileBridge.debugExternalMediaResultLauncher = null;
    });

    test('AppSettingsState stores separate video and audio ExternalPlayerPreference slots', () {
      final storage = MemorySettingsStorage();
      final c1 = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(c1.dispose);

      const vlc = ExternalPlayerPreference(
        packageName: 'org.videolan.vlc',
        activityName: 'org.videolan.vlc.gui.video.VideoPlayerActivity',
        label: 'VLC',
      );
      const poweramp = ExternalPlayerPreference(
        packageName: 'com.maxmpz.audioplayer',
        activityName: 'com.maxmpz.audioplayer.PlayerUIActivity',
        label: 'Poweramp',
      );

      c1
          .read(appSettingsProvider.notifier)
          .setAndroidExternalPlayer(isAudio: false, pref: vlc);
      c1
          .read(appSettingsProvider.notifier)
          .setAndroidExternalPlayer(isAudio: true, pref: poweramp);

      final c2 = ProviderContainer(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(c2.dispose);
      final s = c2.read(appSettingsProvider);
      expect(s.androidExternalVideoPlayer, vlc);
      expect(s.androidExternalAudioPlayer, poweramp);

      c2
          .read(appSettingsProvider.notifier)
          .clearAndroidExternalPlayer(isAudio: false);
      expect(c2.read(appSettingsProvider).androidExternalVideoPlayer, isNull);
      expect(c2.read(appSettingsProvider).androidExternalAudioPlayer, poweramp);
    });

    testWidgets(
      'SmartExternalOpener forwards saved target and clears preference with notice when fallbackToChooser is true',
      (tester) async {
        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            isAndroidHostProvider.overrideWithValue(true),
          ],
        );
        addTearDown(container.dispose);

        container
            .read(appSettingsProvider.notifier)
            .setAndroidExternalPlayer(
              isAudio: false,
              pref: const ExternalPlayerPreference(
                packageName: 'org.videolan.vlc',
                activityName: 'org.videolan.vlc.gui.video.VideoPlayerActivity',
                label: 'VLC',
              ),
            );

        String? observedPkg;
        String? observedAct;
        NativeFileBridge.debugExternalTargetObserver =
            ({String? preferredPackage, String? preferredActivity}) {
              observedPkg = preferredPackage;
              observedAct = preferredActivity;
            };
        NativeFileBridge.debugExternalMediaResultLauncher =
            ({
              required String url,
              required String mimeType,
              String? title,
              Map<String, String> headers = const <String, String>{},
              String? customPlayerPath,
              Duration? startPosition,
              bool expectResult = false,
              List<ExternalCompanionTrack> subtitleTracks =
                  const <ExternalCompanionTrack>[],
              List<ExternalCompanionTrack> audioTracks =
                  const <ExternalCompanionTrack>[],
            }) async => const ExternalMediaLaunchResult(
              launched: true,
              fallbackToChooser: true,
            );

        late BuildContext capturedContext;
        late WidgetRef capturedRef;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    capturedContext = context;
                    capturedRef = ref;
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await SmartExternalOpener.open(
          context: capturedContext,
          ref: capturedRef,
          serverId: 'srv-openlist',
          entry: const FileEntry(
            name: 'demo.mkv',
            path: '/Movies/demo.mkv',
            isDir: false,
            size: 1024,
            modifiedAt: 0,
            fileType: FileType.video,
          ),
        );
        await tester.pumpAndSettle();

        expect(observedPkg, 'org.videolan.vlc');
        expect(observedAct, 'org.videolan.vlc.gui.video.VideoPlayerActivity');
        expect(
          container.read(appSettingsProvider).androidExternalVideoPlayer,
          isNull,
        );
        expect(find.textContaining('VLC'), findsOneWidget);
      },
    );

    testWidgets(
      'SmartExternalOpener clears stale preference on fallbackToChooser even if launching widget unmounts mid-playback',
      (tester) async {
        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            isAndroidHostProvider.overrideWithValue(true),
          ],
        );
        addTearDown(container.dispose);

        container
            .read(appSettingsProvider.notifier)
            .setAndroidExternalPlayer(
              isAudio: false,
              pref: const ExternalPlayerPreference(
                packageName: 'com.removed.player',
                label: 'RemovedPlayer',
              ),
            );

        final completer = Completer<ExternalMediaLaunchResult>();
        NativeFileBridge.debugExternalMediaResultLauncher = ({
          required String url,
          required String mimeType,
          String? title,
          Map<String, String> headers = const <String, String>{},
          String? customPlayerPath,
          Duration? startPosition,
          bool expectResult = false,
          List<ExternalCompanionTrack> subtitleTracks =
              const <ExternalCompanionTrack>[],
          List<ExternalCompanionTrack> audioTracks =
              const <ExternalCompanionTrack>[],
        }) => completer.future;

        late BuildContext capturedContext;
        late WidgetRef capturedRef;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    capturedContext = context;
                    capturedRef = ref;
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final openFuture = SmartExternalOpener.open(
          context: capturedContext,
          ref: capturedRef,
          serverId: 'srv-openlist',
          entry: const FileEntry(
            name: 'demo.mkv',
            path: '/Movies/demo.mkv',
            isDir: false,
            size: 1024,
            modifiedAt: 0,
            fileType: FileType.video,
          ),
        );
        await tester.pump();

        // Unmount the launching page before the external player returns.
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
          ),
        );
        await tester.pumpAndSettle();

        completer.complete(
          const ExternalMediaLaunchResult(
            launched: true,
            fallbackToChooser: true,
          ),
        );
        await openFuture;
        await tester.pumpAndSettle();

        expect(
          container.read(appSettingsProvider).androidExternalVideoPlayer,
          isNull,
        );
      },
    );

    test('ExternalMediaLaunchResult.fromMap preserves fallbackToChooser on superseded flush payloads', () {
      final flushed = ExternalMediaLaunchResult.fromMap(
        const <Object?, Object?>{'launched': true, 'fallbackToChooser': true},
      );
      expect(flushed.launched, isTrue);
      expect(flushed.fallbackToChooser, isTrue);
      expect(flushed.positionMs, isNull);
      expect(flushed.hasReturnedProgress, isFalse);

      final failedWithFallback = ExternalMediaLaunchResult.fromMap(
        const <Object?, Object?>{'launched': false, 'fallbackToChooser': true},
      );
      expect(failedWithFallback.launched, isFalse);
      expect(failedWithFallback.fallbackToChooser, isTrue);
    });

    testWidgets(
      'NativeFileBridge forwards trimmed initialDirectory on pickSaveFile and pickDirectory and omits blank values',
      (tester) async {
        const channel = MethodChannel('com.orbis.orbis/window_control');
        final recordedCalls = <MethodCall>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            recordedCalls.add(call);
            if (call.method == 'pickSaveFile') return '/tmp/out/movie.mkv';
            if (call.method == 'pickDirectory') return '/tmp/out';
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          );
        });

        final saveWithDir = await NativeFileBridge.pickSaveFileOutcome(
          suggestedName: 'movie.mkv',
          title: 'Save As',
          initialDirectory: '  /data/downloads  ',
        );
        expect(saveWithDir.status, NativePickerStatus.picked);
        expect(saveWithDir.singlePath, '/tmp/out/movie.mkv');

        await NativeFileBridge.pickSaveFileOutcome(
          suggestedName: 'movie.mkv',
          title: 'Save As',
          initialDirectory: '   ',
        );

        final dirWithInit = await NativeFileBridge.pickDirectoryOutcome(
          title: 'Choose Folder',
          initialDirectory: '  /data/downloads  ',
        );
        expect(dirWithInit.status, NativePickerStatus.picked);
        expect(dirWithInit.singlePath, '/tmp/out');

        await NativeFileBridge.pickDirectoryOutcome(
          title: 'Choose Folder',
          initialDirectory: null,
        );

        expect(recordedCalls, hasLength(4));
        expect(recordedCalls[0].method, 'pickSaveFile');
        expect(
          (recordedCalls[0].arguments
              as Map<Object?, Object?>)['initialDirectory'],
          '/data/downloads',
        );
        expect(recordedCalls[1].method, 'pickSaveFile');
        expect(
          (recordedCalls[1].arguments as Map<Object?, Object?>).containsKey(
            'initialDirectory',
          ),
          isFalse,
        );
        expect(recordedCalls[2].method, 'pickDirectory');
        expect(
          (recordedCalls[2].arguments
              as Map<Object?, Object?>)['initialDirectory'],
          '/data/downloads',
        );
        expect(recordedCalls[3].method, 'pickDirectory');
        expect(
          (recordedCalls[3].arguments as Map<Object?, Object?>).containsKey(
            'initialDirectory',
          ),
          isFalse,
        );
      },
    );

    testWidgets(
      'MobileSettingsView & TvSettingsView external player pickers list detected apps and persist selection',
      (tester) async {
        NativeFileBridge.debugListAndroidExternalPlayers =
            ({required bool isAudio}) async => isAudio
            ? const <ExternalPlayerPreference>[
                ExternalPlayerPreference(
                  packageName: 'com.maxmpz.audioplayer',
                  activityName: 'com.maxmpz.audioplayer.PlayerUIActivity',
                  label: 'Poweramp',
                ),
              ]
            : const <ExternalPlayerPreference>[
                ExternalPlayerPreference(
                  packageName: 'org.videolan.vlc',
                  activityName:
                      'org.videolan.vlc.gui.video.VideoPlayerActivity',
                  label: 'VLC',
                ),
                ExternalPlayerPreference(
                  packageName: 'is.xyz.mpv',
                  activityName: 'is.xyz.mpv.MPVActivity',
                  label: 'mpv-android',
                ),
              ];

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            isAndroidHostProvider.overrideWithValue(true),
          ],
        );
        addTearDown(container.dispose);

        tester.view.physicalSize = const Size(420, 880);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final androidCaps = PlatformCapabilities.resolve(
          formFactor: AppFormFactor.mobile,
          platform: TargetPlatform.android,
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: Scaffold(
                body: MobileSettingsView(capabilities: androidCaps),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final advTile = find.text('Advanced Playback Tuning');
        await tester.scrollUntilVisible(advTile, 200);
        await tester.tap(advTile);
        await tester.pumpAndSettle();

        final videoTile = find.text('Default External Video Player');
        await tester.scrollUntilVisible(videoTile, 200);
        await tester.tap(videoTile);
        await tester.pumpAndSettle();

        expect(find.text('VLC'), findsOneWidget);
        expect(find.text('mpv-android'), findsOneWidget);
        await tester.tap(find.text('VLC'));
        await tester.pumpAndSettle();
        expect(
          container
              .read(appSettingsProvider)
              .androidExternalVideoPlayer
              ?.packageName,
          'org.videolan.vlc',
        );

        // 2. TvSettingsView (10-foot D-pad dialog)
        tester.view.physicalSize = const Size(960, 540);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark().copyWith(platform: TargetPlatform.android),
              home: const Scaffold(body: TvSettingsView()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final tvAudioOpt = find.text('Default External Audio Player');
        await tester.scrollUntilVisible(
          tvAudioOpt,
          150,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(tvAudioOpt);
        await tester.pumpAndSettle();

        expect(find.text('Poweramp'), findsOneWidget);
        await tester.tap(find.text('Poweramp'));
        await tester.pumpAndSettle();
        expect(
          container
              .read(appSettingsProvider)
              .androidExternalAudioPlayer
              ?.packageName,
          'com.maxmpz.audioplayer',
        );
      },
    );
  });

  group(
    'v3.1.0 Wave 6: Desktop PDF Initial Zoom & Mobile Poster Grid Menu',
    () {
      test('computeDesktopPdfInitialScale calibrates A4, 16:9 slides, tall receipts, and mobile width', () {
        final a4Desktop = computeDesktopPdfInitialScale(
          viewSize: const Size(1440, 844),
          pageWidth: 595,
          pageHeight: 842,
        );
        expect(a4Desktop, inInclusiveRange(0.95, 1.05));

        final a4FourK = computeDesktopPdfInitialScale(
          viewSize: const Size(2560, 1380),
          pageWidth: 595,
          pageHeight: 842,
        );
        expect(a4FourK, closeTo(1.25, 0.001));

        final slideDesktop = computeDesktopPdfInitialScale(
          viewSize: const Size(1440, 844),
          pageWidth: 960,
          pageHeight: 540,
        );
        expect(slideDesktop, closeTo(1.25, 0.001));

        final tallStrip = computeDesktopPdfInitialScale(
          viewSize: const Size(1440, 844),
          pageWidth: 595,
          pageHeight: 2400,
        );
        expect(tallStrip, closeTo(1.20, 0.001));

        final mobileA4 = computeDesktopPdfInitialScale(
          viewSize: const Size(390, 780),
          pageWidth: 595,
          pageHeight: 842,
        );
        expect(mobileA4, closeTo(390 / (595 + 16), 0.001));
      });

      testWidgets(
        'MobileShell poster grid shows explicit more_vert button and hides it in multi-select mode',
        (tester) async {
          tester.view.physicalSize = const Size(412, 860);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final fake = FakeCoreRepository();
          addTearDown(fake.dispose);
          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(fake),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
          );
          addTearDown(container.dispose);
          container
              .read(activeServerIdProvider.notifier)
              .select('srv-openlist');
          await container.read(browserProvider.notifier).load(path: '/');
          container.read(browserGridViewProvider.notifier).setGrid(true);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.light().copyWith(
                  platform: TargetPlatform.android,
                ),
                home: MobileShell(onOpenEntry: (_) {}),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Enter the seeded site from Files Home if hub is currently shown.
          if (find.byType(GridView).evaluate().isEmpty &&
              find.text('Living Room NAS').evaluate().isNotEmpty) {
            await tester.tap(find.text('Living Room NAS'));
            await tester.pumpAndSettle();
          }

          final gridMoreBtns = find.descendant(
            of: find.byType(GridView),
            matching: find.byIcon(Icons.more_vert_rounded),
          );
          expect(gridMoreBtns, findsNWidgets(3));

          final firstMoreIconBtn = find.ancestor(
            of: gridMoreBtns.first,
            matching: find.byType(IconButton),
          );
          final moreSize = tester.getSize(firstMoreIconBtn);
          expect(moreSize.width, greaterThanOrEqualTo(44));
          expect(moreSize.height, greaterThanOrEqualTo(44));

          await tester.tap(gridMoreBtns.first);
          await tester.pumpAndSettle();
          expect(find.text('Rename'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();

          await tester.longPress(find.text('Movies'));
          await tester.pumpAndSettle();
          expect(gridMoreBtns, findsNothing);
        },
      );
    },
  );
}
