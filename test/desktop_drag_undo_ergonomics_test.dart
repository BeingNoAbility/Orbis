import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/settings/desktop_settings_view.dart';
import 'package:orbis/features/settings/settings_shared.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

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

const AccountPermissions _rwPerms = AccountPermissions(
  canWrite: true,
  canRename: true,
  canMove: true,
  canCopy: true,
  canDelete: true,
  canOfflineDl: false,
  isReadOnly: false,
);

const AccountPermissions _roPerms = AccountPermissions(
  canWrite: false,
  canRename: false,
  canMove: false,
  canCopy: false,
  canDelete: false,
  canOfflineDl: false,
  isReadOnly: true,
);

class _ScopedPermissionsFakeRepo extends FakeCoreRepository {
  _ScopedPermissionsFakeRepo({super.tree});

  final Map<String, AccountPermissions> pathPermissions =
      <String, AccountPermissions>{};
  bool failProbe = false;

  @override
  Future<AccountPermissions> getServerPermissions(
    String serverId, {
    String? path,
  }) async {
    if (path != null && pathPermissions.containsKey('$serverId::$path')) {
      return pathPermissions['$serverId::$path']!;
    }
    if (pathPermissions.containsKey(serverId)) {
      return pathPermissions[serverId]!;
    }
    return super.getServerPermissions(serverId, path: path);
  }

  @override
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  }) async {
    if (failProbe) {
      throw Exception('[ERROR] probe failed');
    }
    return super.probeTransferConflicts(
      srcServerId: srcServerId,
      srcDir: srcDir,
      dstServerId: dstServerId,
      dstDir: dstDir,
      names: names,
    );
  }
}

void main() {
  tearDown(() {
    DesktopDragSession.reset();
    DesktopFileUndoNotifier.caseInsensitiveLocalOverride = null;
  });

  group('1. Desktop Drag-and-Drop Closure', () {
    testWidgets(
      'Escape cancels active drag cleanly without clearing multi-selection or search filter',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[
              _dir('Movies'),
              _file('alpha.txt'),
              _file('alpha_notes.txt'),
            ],
            '/Movies': <FileEntry>[],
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
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        // Enter local filter text and multi-select both alpha files.
        await tester.enterText(find.byType(TextField).first, 'alpha');
        await tester.pumpAndSettle();
        await tester.tap(find.text('alpha.txt'));
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.tap(find.text('alpha_notes.txt'));
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('2 selected'), findsOneWidget);

        // Start dragging alpha.txt (carrying 2 selected entries).
        final start = tester.getCenter(find.text('alpha.txt'));
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await gesture.moveBy(const Offset(0, 16));
        await tester.pump();

        expect(DesktopDragSession.isActive.value, isTrue);
        expect(find.byType(DesktopDragFeedbackPill), findsOneWidget);

        // Press Escape to cancel drag.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(DesktopDragSession.isActive.value, isFalse);
        expect(DesktopDragSession.globalPosition.value, isNull);
        expect(DesktopDragSession.activeHoverDecision.value, isNull);
        expect(find.byType(DesktopDragFeedbackPill), findsNothing);

        // Lift pointer after cancellation (must be idempotent, no crash).
        await gesture.up();
        await tester.pumpAndSettle();

        // Multi-selection AND search filter must still be intact!
        expect(find.text('2 selected'), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller
              ?.text,
          'alpha',
        );
        // Nothing was transferred.
        expect(fake.lastResolvedTransferItems, isEmpty);
      },
    );

    testWidgets(
      'left-hold + right-click PointerMoveEvent cancels drag without swallowing next normal right-click',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo();
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        final filePos = tester.getCenter(find.text('readme.txt'));
        final moviesPos = tester.getCenter(find.text('Movies'));
        const dragPointer = 101;
        final gesture = await tester.startGesture(
          filePos,
          pointer: dragPointer,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await gesture.moveBy(const Offset(0, -14));
        await tester.pump();
        await gesture.moveTo(moviesPos);
        await tester.pump();
        expect(DesktopDragSession.isActive.value, isTrue);

        // Desktop OS emits PointerMoveEvent with both left + right buttons pressed.
        tester.binding.handlePointerEvent(
          PointerMoveEvent(
            pointer: dragPointer,
            kind: PointerDeviceKind.mouse,
            position: moviesPos,
            buttons: kPrimaryMouseButton | kSecondaryMouseButton,
          ),
        );
        await tester.pumpAndSettle();

        expect(DesktopDragSession.isActive.value, isFalse);
        expect(DesktopDragCancelGuard.isSecondaryTapSuppressed, isFalse);
        expect(find.byType(DesktopDragFeedbackPill), findsNothing);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(fake.lastResolvedTransferItems, isEmpty);

        // Immediately right-click readme.txt -> normal context menu must open!
        final rightClick = await tester.startGesture(
          filePos,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pump();
        await rightClick.up();
        await tester.pumpAndSettle();
        expect(find.text('Rename'), findsOneWidget);
      },
    );

    testWidgets(
      'separate right-click PointerDownEvent cancels drag, suppresses its context menu, and clears on pointer up',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo();
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        final filePos = tester.getCenter(find.text('readme.txt'));
        final moviesPos = tester.getCenter(find.text('Movies'));
        final dragGesture = await tester.startGesture(
          filePos,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await dragGesture.moveBy(const Offset(0, -14));
        await tester.pump();
        await dragGesture.moveTo(moviesPos);
        await tester.pump();
        expect(DesktopDragSession.isActive.value, isTrue);

        // Separate secondary PointerDownEvent while dragging -> cancels drag & suppresses menu.
        const rightPointer = 202;
        final rightDown = await tester.startGesture(
          filePos,
          pointer: rightPointer,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pump();
        expect(DesktopDragSession.isActive.value, isFalse);
        expect(DesktopDragCancelGuard.isSuppressed(rightPointer), isTrue);

        await rightDown.up();
        await dragGesture.up();
        await tester.pumpAndSettle();

        // No bogus context menu opened, and guard cleared on PointerUpEvent.
        expect(find.text('Rename'), findsNothing);
        expect(DesktopDragCancelGuard.isSecondaryTapSuppressed, isFalse);

        // Next normal right-click works immediately.
        final nextRight = await tester.startGesture(
          filePos,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.pump();
        await nextRight.up();
        await tester.pumpAndSettle();
        expect(find.text('Rename'), findsOneWidget);
      },
    );

    testWidgets(
      'AppLifecycleState.inactive auto-cancels active drag and removes cursor overlay',
      (tester) async {
        final hoverNotifier =
            ValueNotifier<({Object owner, DesktopDropDecision decision})?>(
              null,
            );
        addTearDown(hoverNotifier.dispose);
        final payload = DesktopDragPayload(
          sourcePane: BrowserPaneId.primary,
          srcServerId: 'srv-a',
          fallbackSrcDir: '/',
          entries: <FileEntry>[_file('clip.mkv')],
          hoverFeedback: hoverNotifier,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
            home: Scaffold(
              body: Center(
                child: DesktopAdaptiveDraggable<DesktopDragPayload>(
                  data: payload,
                  feedback: DesktopDragFeedbackPill(
                    payload: payload,
                    strings: l10nForLocale(const Locale('en')),
                    srcCanMove: true,
                  ),
                  child: const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Drag Clip'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gesture = await tester.startGesture(
          tester.getCenter(find.text('Drag Clip')),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await gesture.moveBy(const Offset(14, 0));
        await tester.pump();
        expect(DesktopDragSession.isActive.value, isTrue);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pumpAndSettle();

        expect(DesktopDragSession.isActive.value, isFalse);
        expect(DesktopDragSession.globalPosition.value, isNull);
        expect(find.byType(DesktopDragFeedbackPill), findsNothing);

        await gesture.up();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'source row unmounted mid-drag (scrolled offscreen) still guarantees DesktopDragSession cleanup',
      (tester) async {
        final scrollCtrl = ScrollController();
        final focusNode = FocusNode();
        final otherFocus = FocusNode();
        addTearDown(scrollCtrl.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(otherFocus.dispose);

        final entries = List<FileEntry>.generate(
          80,
          (i) => _file('item_${i.toString().padLeft(2, '0')}.txt'),
        );
        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{'/': entries},
        );
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: SizedBox(
                  width: 600,
                  height: 280,
                  child: DesktopFileViewport(
                    paneId: BrowserPaneId.primary,
                    serverId: 'srv-openlist',
                    state: BrowserState(path: '/', entries: entries),
                    visibleEntries: entries,
                    selectedPaths: const <String>{},
                    viewMode: DesktopViewMode.details,
                    scrollController: scrollCtrl,
                    viewportFocusNode: focusNode,
                    gridTileExtent: 180,
                    onGridTileExtentChanged: (_) {},
                    onSort: (_) {},
                    onLoadMore: () {},
                    onItemTap: (_, _) {},
                    onItemActivate: (_) {},
                    onItemContextMenu: (_, _) {},
                    onBlankContextMenu: (_) {},
                    directoryPermissions: _rwPerms,
                    onAcceptDrop: (_, _, _) async {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gesture = await tester.startGesture(
          tester.getCenter(find.text('item_00.txt')),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await gesture.moveBy(const Offset(12, 0));
        await tester.pump();
        expect(DesktopDragSession.isActive.value, isTrue);

        // Scroll far down so item_00.txt's Draggable is recycled & unmounted!
        scrollCtrl.jumpTo(scrollCtrl.position.maxScrollExtent);
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(ListView),
            matching: find.text('item_00.txt'),
          ),
          findsNothing,
        );
        expect(DesktopDragSession.isActive.value, isTrue);

        // Release pointer -> session MUST still clean up completely!
        await gesture.up();
        await tester.pumpAndSettle();
        expect(DesktopDragSession.isActive.value, isFalse);
        expect(DesktopDragSession.globalPosition.value, isNull);
        expect(DesktopDragSession.activeHoverDecision.value, isNull);
      },
    );

    testWidgets(
      'hard rejections (self, readonly, offline) occlude outer viewport, show error badge, and set forbidden cursor',
      (tester) async {
        final scrollCtrl = ScrollController();
        final focusNode = FocusNode();
        final otherFocus = FocusNode();
        addTearDown(scrollCtrl.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(otherFocus.dispose);

        final entries = <FileEntry>[
          _dir('SelfDir', dir: '/home/demo'),
          _dir('LockedDir', dir: '/home/demo'),
          _file('doc.txt', dir: '/home/demo'),
        ];
        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/home/demo': entries,
            '/home/demo/SelfDir': <FileEntry>[],
            '/home/demo/LockedDir': <FileEntry>[],
          },
        );
        fake.pathPermissions['$kLocalServerId::/home/demo'] = _rwPerms;
        fake.pathPermissions['$kLocalServerId::/home/demo/SelfDir'] = _rwPerms;
        fake.pathPermissions['$kLocalServerId::/home/demo/LockedDir'] =
            _roPerms;
        addTearDown(fake.dispose);

        final drops = <String>[];
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select(kLocalServerId);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: Row(
                  children: [
                    SizedBox(
                      width: 220,
                      child: Column(
                        children: [
                          DesktopSidebarDropTarget(
                            dstServerId: kLocalOpenListServerId,
                            targetPath: '/',
                            onAcceptDrop: (_, dstSid, dstDir, _) =>
                                drops.add('$dstSid:$dstDir'),
                            child: const SizedBox(
                              height: 44,
                              child: Center(child: Text('Offline Sidecar')),
                            ),
                          ),
                          DesktopSidebarDropTarget(
                            dstServerId: kLocalServerId,
                            targetPath: '/',
                            isWindowsOverride: true,
                            onAcceptDrop: (_, dstSid, dstDir, _) =>
                                drops.add('$dstSid:$dstDir'),
                            child: const SizedBox(
                              height: 44,
                              child: Center(child: Text('Win Virtual Root')),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: DesktopFileViewport(
                        paneId: BrowserPaneId.primary,
                        serverId: kLocalServerId,
                        state: BrowserState(
                          path: '/home/demo',
                          entries: entries,
                        ),
                        visibleEntries: entries,
                        selectedPaths: const <String>{},
                        viewMode: DesktopViewMode.details,
                        scrollController: scrollCtrl,
                        viewportFocusNode: focusNode,
                        gridTileExtent: 180,
                        onGridTileExtentChanged: (_) {},
                        onSort: (_) {},
                        onLoadMore: () {},
                        onItemTap: (_, _) {},
                        onItemActivate: (_) {},
                        onItemContextMenu: (_, _) {},
                        onBlankContextMenu: (_) {},
                        directoryPermissions: _rwPerms,
                        onAcceptDrop: (_, dstDir, _) async =>
                            drops.add('viewport:$dstDir'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        bool hasForbiddenCursorRegion() {
          return tester
              .widgetList<MouseRegion>(find.byType(MouseRegion))
              .any((m) => m.cursor == SystemMouseCursors.forbidden);
        }

        // 1) Drag SelfDir over itself -> 'self' rejection + forbidden cursor + occluded drop.
        final selfPos = tester.getCenter(find.text('SelfDir'));
        final lockedPos = tester.getCenter(find.text('LockedDir'));
        final offlinePos = tester.getCenter(find.text('Offline Sidecar'));
        final winRootPos = tester.getCenter(find.text('Win Virtual Root'));

        final g1 = await tester.startGesture(
          selfPos,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await g1.moveBy(const Offset(10, 0));
        await tester.pump();
        expect(DesktopDragSession.activeHoverDecision.value?.reason, 'self');
        expect(find.text('Cannot move into itself'), findsOneWidget);
        expect(hasForbiddenCursorRegion(), isTrue);

        // 2) Move onto read-only LockedDir -> 'readonly' rejection + forbidden cursor.
        await g1.moveTo(lockedPos);
        await tester.pump();
        await tester.pump();
        expect(
          DesktopDragSession.activeHoverDecision.value?.reason,
          'readonly',
        );
        expect(find.text('Read-only'), findsOneWidget);
        expect(hasForbiddenCursorRegion(), isTrue);

        // 3) Move onto offline local OpenList sidebar item -> 'offline' rejection.
        await g1.moveTo(offlinePos);
        await tester.pump();
        expect(DesktopDragSession.activeHoverDecision.value?.reason, 'offline');
        expect(find.text('Local engine stopped'), findsOneWidget);
        expect(hasForbiddenCursorRegion(), isTrue);

        // 4) Move onto Windows virtual root '/' -> 'readonly' rejection.
        await g1.moveTo(winRootPos);
        await tester.pump();
        expect(
          DesktopDragSession.activeHoverDecision.value?.reason,
          'readonly',
        );

        // 5) Move back onto LockedDir and drop -> MUST NOT fall through to parent viewport!
        await g1.moveTo(lockedPos);
        await tester.pump();
        await g1.up();
        await tester.pumpAndSettle();
        expect(drops, isEmpty);
        expect(hasForbiddenCursorRegion(), isFalse);
      },
    );

    testWidgets(
      'cross-pane edge auto-scroll scrolls ONLY target pane and rehitTest updates drop folder',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 420);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final leftCtrl = ScrollController();
        final rightCtrl = ScrollController();
        final leftFocus = FocusNode();
        final rightFocus = FocusNode();
        addTearDown(leftCtrl.dispose);
        addTearDown(rightCtrl.dispose);
        addTearDown(leftFocus.dispose);
        addTearDown(rightFocus.dispose);

        final leftEntries = List<FileEntry>.generate(
          50,
          (i) => _file('left_${i.toString().padLeft(2, '0')}.txt', dir: '/L'),
        );
        final rightEntries = List<FileEntry>.generate(
          50,
          (i) => _dir('RightDir_${i.toString().padLeft(2, '0')}', dir: '/R'),
        );

        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/L': leftEntries,
            '/R': rightEntries,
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
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        container
            .read(secondaryPaneServerIdProvider.notifier)
            .select('srv-openlist');

        String? droppedIntoDir;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: Row(
                  children: [
                    Expanded(
                      child: DesktopFileViewport(
                        paneId: BrowserPaneId.primary,
                        serverId: 'srv-openlist',
                        state: BrowserState(path: '/L', entries: leftEntries),
                        visibleEntries: leftEntries,
                        selectedPaths: const <String>{},
                        viewMode: DesktopViewMode.details,
                        scrollController: leftCtrl,
                        viewportFocusNode: leftFocus,
                        gridTileExtent: 180,
                        onGridTileExtentChanged: (_) {},
                        onSort: (_) {},
                        onLoadMore: () {},
                        onItemTap: (_, _) {},
                        onItemActivate: (_) {},
                        onItemContextMenu: (_, _) {},
                        onBlankContextMenu: (_) {},
                        directoryPermissions: _rwPerms,
                        onAcceptDrop: (_, _, _) async {},
                      ),
                    ),
                    Expanded(
                      child: DesktopFileViewport(
                        paneId: BrowserPaneId.secondary,
                        serverId: 'srv-openlist',
                        state: BrowserState(path: '/R', entries: rightEntries),
                        visibleEntries: rightEntries,
                        selectedPaths: const <String>{},
                        viewMode: DesktopViewMode.details,
                        scrollController: rightCtrl,
                        viewportFocusNode: rightFocus,
                        gridTileExtent: 180,
                        onGridTileExtentChanged: (_) {},
                        onSort: (_) {},
                        onLoadMore: () {},
                        onItemTap: (_, _) {},
                        onItemActivate: (_) {},
                        onItemContextMenu: (_, _) {},
                        onBlankContextMenu: (_) {},
                        directoryPermissions: _rwPerms,
                        onAcceptDrop: (_, dstDir, _) async {
                          droppedIntoDir = dstDir;
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final start = tester.getCenter(find.text('left_00.txt'));
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await gesture.moveBy(const Offset(12, 0));
        await tester.pump();

        // Move into the RIGHT pane's bottom 48px edge auto-scroll zone (x=900, y=408).
        await gesture.moveTo(const Offset(900, 408));
        await tester.pump();
        for (var frame = 0; frame < 20; frame += 1) {
          await tester.pump(const Duration(milliseconds: 32));
        }

        // Right pane scrolled down significantly; left pane stayed at 0.0!
        expect(rightCtrl.offset, greaterThan(150));
        expect(leftCtrl.offset, 0.0);

        // Drop without moving pointer again -> rehitTest() must have landed on a scrolled-in folder!
        await gesture.up();
        await tester.pumpAndSettle();

        expect(droppedIntoDir, isNotNull);
        expect(droppedIntoDir, startsWith('/R/RightDir_'));
        final dirIndex = int.parse(droppedIntoDir!.split('_').last);
        // Initially only ~8 rows fit in 420px; after scrolling >150px, target index is deeper!
        expect(dirIndex, greaterThanOrEqualTo(10));
      },
    );

    testWidgets(
      'sidebar drop targets execute Move/Copy (with lazy local perms and mid-drag Ctrl toggle)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[
              _dir('Movies'),
              _dir('Music'),
              _file('readme.txt'),
            ],
            '/Movies': <FileEntry>[_file('demo.mkv', dir: '/Movies')],
            '/Music': <FileEntry>[],
            '/home/demo': <FileEntry>[],
          },
        );
        fake.pathPermissions['$kLocalServerId::/home/demo'] = _rwPerms;
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        // Pin /Music so it shows in sidebar Quick Access.
        container
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: 'srv-openlist', entry: _dir('Music'));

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

        // Find the pinned 'Music' ListTile inside DesktopSiteSidebar.
        final sidebarMusic = find.descendant(
          of: find.byType(DesktopSiteSidebar),
          matching: find.text('Music'),
        );
        expect(sidebarMusic, findsOneWidget);

        // 1) Drag readme.txt onto pinned Music in sidebar WITH Ctrl held -> Copy!
        final srcPos = tester.getCenter(find.text('readme.txt'));
        final dstPos = tester.getCenter(sidebarMusic);
        final g1 = await tester.startGesture(
          srcPos,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await g1.moveBy(const Offset(-12, 0));
        await tester.pump();
        await g1.moveTo(dstPos);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        await g1.up();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        // Original readme.txt remains in '/' AND copy exists in '/Music'.
        final rootAfterCopy = await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/',
          page: 1,
          perPage: 50,
          refresh: true,
        );
        final musicAfterCopy = await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/Music',
          page: 1,
          perPage: 50,
          refresh: true,
        );
        expect(
          rootAfterCopy.entries.any((e) => e.name == 'readme.txt'),
          isTrue,
        );
        expect(
          musicAfterCopy.entries.any((e) => e.name == 'readme.txt'),
          isTrue,
        );

        // 2) Drag readme.txt onto Local Drive 'Home Folder' in sidebar -> lazy pathPermissionsProvider resolves -> downloads!
        final sidebarHome = find.descendant(
          of: find.byType(DesktopSiteSidebar),
          matching: find.text('Home Folder'),
        );
        expect(sidebarHome, findsOneWidget);
        final g2 = await tester.startGesture(
          tester.getCenter(find.text('readme.txt')),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await g2.moveBy(const Offset(-12, 0));
        await tester.pump();
        await g2.moveTo(tester.getCenter(sidebarHome));
        await tester.pumpAndSettle();
        await g2.up();
        await tester.pumpAndSettle();

        final transfers = await fake.listTransfers();
        expect(transfers, isNotEmpty);
        expect(transfers.first.fileName, 'readme.txt');
      },
    );
  });

  group('2. Desktop File Undo/Redo Stack & Safety Redlines', () {
    test(
      'Move Undo/Redo supports Keep-Both renames & multi-parent search batches',
      () async {
        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/A': <FileEntry>[_file('dup.txt', dir: '/A')],
            '/B': <FileEntry>[_file('other.txt', dir: '/B')],
            '/Dst': <FileEntry>[_file('dup.txt', dir: '/Dst', size: 999)],
          },
        );
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(container.dispose);

        // Simulate completed Keep-Both multi-parent Move.
        await fake.transferItemsResolved(
          srcServerId: 'srv-openlist',
          srcDir: '/A',
          dstServerId: 'srv-openlist',
          dstDir: '/Dst',
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'dup.txt',
              dstName: 'dup (1).txt',
              overwrite: false,
            ),
          ],
          isMove: true,
        );
        await fake.transferItemsResolved(
          srcServerId: 'srv-openlist',
          srcDir: '/B',
          dstServerId: 'srv-openlist',
          dstDir: '/Dst',
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'other.txt',
              dstName: 'other.txt',
              overwrite: false,
            ),
          ],
          isMove: true,
        );

        final undo = container.read(desktopFileUndoProvider.notifier);
        undo.recordMove(
          serverId: 'srv-openlist',
          items: const <UndoMoveItem>[
            (
              srcDir: '/A',
              srcName: 'dup.txt',
              dstDir: '/Dst',
              dstName: 'dup (1).txt',
            ),
            (
              srcDir: '/B',
              srcName: 'other.txt',
              dstDir: '/Dst',
              dstName: 'other.txt',
            ),
          ],
        );

        final undoRes = await undo.undo();
        expect(undoRes.status, UndoExecutionStatus.succeeded);
        expect(
          (await fake.listDirectory(
            serverId: 'srv-openlist',
            path: '/A',
            page: 1,
            perPage: 50,
            refresh: true,
          )).entries.map((e) => e.name),
          contains('dup.txt'),
        );
        expect(
          (await fake.listDirectory(
            serverId: 'srv-openlist',
            path: '/B',
            page: 1,
            perPage: 50,
            refresh: true,
          )).entries.map((e) => e.name),
          contains('other.txt'),
        );
        expect(
          (await fake.listDirectory(
            serverId: 'srv-openlist',
            path: '/Dst',
            page: 1,
            perPage: 50,
            refresh: true,
          )).entries.map((e) => e.name),
          <String>['dup.txt'],
        );

        final redoRes = await undo.redo();
        expect(redoRes.status, UndoExecutionStatus.succeeded);
        expect(
          (await fake.listDirectory(
            serverId: 'srv-openlist',
            path: '/Dst',
            page: 1,
            perPage: 50,
            refresh: true,
          )).entries.map((e) => e.name),
          containsAll(<String>['dup.txt', 'dup (1).txt', 'other.txt']),
        );
      },
    );

    test('Rename Undo/Redo handles nested search rename and Win/macOS case-only rename', () async {
      final fake = _ScopedPermissionsFakeRepo(
        tree: <String, List<FileEntry>>{
          '/Movies': <FileEntry>[_file('renamed.mkv', dir: '/Movies')],
          '/home/demo': <FileEntry>[_file('NOTE.TXT', dir: '/home/demo')],
        },
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final undo = container.read(desktopFileUndoProvider.notifier);

      // 1) Cross-subfolder rename
      undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/Movies',
        oldName: 'demo.mkv',
        newName: 'renamed.mkv',
      );
      expect((await undo.undo()).status, UndoExecutionStatus.succeeded);
      expect(
        (await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/Movies',
          page: 1,
          perPage: 10,
          refresh: true,
        )).entries.first.name,
        'demo.mkv',
      );
      expect((await undo.redo()).status, UndoExecutionStatus.succeeded);
      expect(
        (await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/Movies',
          page: 1,
          perPage: 10,
          refresh: true,
        )).entries.first.name,
        'renamed.mkv',
      );

      // 2) Windows/macOS local case-only rename ('note.txt' -> 'NOTE.TXT')
      DesktopFileUndoNotifier.caseInsensitiveLocalOverride = true;
      undo.recordRename(
        serverId: kLocalServerId,
        parentDir: '/home/demo',
        oldName: 'note.txt',
        newName: 'NOTE.TXT',
      );
      expect((await undo.undo()).status, UndoExecutionStatus.succeeded);
      expect(
        (await fake.listDirectory(
          serverId: kLocalServerId,
          path: '/home/demo',
          page: 1,
          perPage: 10,
          refresh: true,
        )).entries.first.name,
        'note.txt',
      );
    });

    test('New Folder Undo removes empty folder, Redo recreates, and non-empty folder is safely refused', () async {
      final fake = _ScopedPermissionsFakeRepo(
        tree: <String, List<FileEntry>>{
          '/': <FileEntry>[_dir('NewDir')],
          '/NewDir': <FileEntry>[],
        },
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final undo = container.read(desktopFileUndoProvider.notifier);

      // Single-segment validator rejects nested & traversal names.
      expect(BrowserEntryActions.isSingleSegmentFolderName('NewDir'), isTrue);
      expect(BrowserEntryActions.isSingleSegmentFolderName('a/b'), isFalse);
      expect(BrowserEntryActions.isSingleSegmentFolderName(r'a\b'), isFalse);
      expect(BrowserEntryActions.isSingleSegmentFolderName('..'), isFalse);

      undo.recordCreateFolder(
        serverId: 'srv-openlist',
        parentDir: '/',
        folderName: 'NewDir',
      );

      // Put a file inside NewDir -> Undo MUST refuse with folderNotEmpty!
      fake.setDirectoryEntries('/NewDir', <FileEntry>[
        _file('important.doc', dir: '/NewDir'),
      ]);
      final refused = await undo.undo();
      expect(refused.status, UndoExecutionStatus.folderNotEmpty);
      expect(fake.deleteCalls, isEmpty);

      // Empty NewDir -> Undo succeeds, Redo recreates it!
      fake.setDirectoryEntries('/NewDir', const <FileEntry>[]);
      expect((await undo.undo()).status, UndoExecutionStatus.succeeded);
      expect(
        (await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/',
          page: 1,
          perPage: 10,
          refresh: true,
        )).entries,
        isEmpty,
      );
      expect((await undo.redo()).status, UndoExecutionStatus.succeeded);
      expect(
        (await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/',
          page: 1,
          perPage: 10,
          refresh: true,
        )).entries.any((e) => e.name == 'NewDir'),
        isTrue,
      );
    });

    testWidgets(
      'Copy Undo deletes unmodified regular file copy, refuses externally modified copy, and NEVER records folder copy / overwrite / probe-failed batches',
      (tester) async {
        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[
              _dir('Movies'),
              _file('readme.txt', size: 2048, modifiedAt: 1714650200),
            ],
            '/Music': <FileEntry>[
              _dir('Movies', dir: '/Music'),
              _file(
                'readme.txt',
                dir: '/Music',
                size: 2048,
                modifiedAt: 1714650200,
              ),
            ],
          },
        );
        addTearDown(fake.dispose);

        late WidgetRef capturedRef;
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

        // 1) Folder copy MUST NOT enter undo stack.
        final folderCopyAction = await recordUndoableDesktopTransfer(
          capturedRef,
          srcServerId: 'srv-openlist',
          dstServerId: 'srv-openlist',
          dstDir: '/Music',
          isMove: false,
          outcome: const TransferConflictOutcome(
            cancelled: false,
            executedCount: 1,
            skippedCount: 0,
            queuedTasks: 0,
            hasError: false,
            executedGroups:
                <({String srcDir, List<ResolvedTransferItem> items})>[
                  (
                    srcDir: '/',
                    items: <ResolvedTransferItem>[
                      ResolvedTransferItem(
                        srcName: 'Movies',
                        dstName: 'Movies',
                        overwrite: false,
                      ),
                    ],
                  ),
                ],
          ),
        );
        expect(folderCopyAction, isNull);
        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);

        // 2) Overwrite batch MUST NOT enter undo stack.
        final overwriteAction = await recordUndoableDesktopTransfer(
          capturedRef,
          srcServerId: 'srv-openlist',
          dstServerId: 'srv-openlist',
          dstDir: '/Music',
          isMove: true,
          outcome: const TransferConflictOutcome(
            cancelled: false,
            executedCount: 1,
            skippedCount: 0,
            queuedTasks: 0,
            hasError: false,
            executedGroups:
                <({String srcDir, List<ResolvedTransferItem> items})>[
                  (
                    srcDir: '/',
                    items: <ResolvedTransferItem>[
                      ResolvedTransferItem(
                        srcName: 'readme.txt',
                        dstName: 'readme.txt',
                        overwrite: true,
                      ),
                    ],
                  ),
                ],
          ),
        );
        expect(overwriteAction, isNull);

        // 3) preflightProbeFailed batch MUST NOT enter undo stack.
        final probeFailedAction = await recordUndoableDesktopTransfer(
          capturedRef,
          srcServerId: 'srv-openlist',
          dstServerId: 'srv-openlist',
          dstDir: '/Music',
          isMove: true,
          outcome: const TransferConflictOutcome(
            cancelled: false,
            executedCount: 1,
            skippedCount: 0,
            queuedTasks: 0,
            hasError: false,
            preflightProbeFailed: true,
            executedGroups:
                <({String srcDir, List<ResolvedTransferItem> items})>[
                  (
                    srcDir: '/',
                    items: <ResolvedTransferItem>[
                      ResolvedTransferItem(
                        srcName: 'readme.txt',
                        dstName: 'readme.txt',
                        overwrite: false,
                      ),
                    ],
                  ),
                ],
          ),
        );
        expect(probeFailedAction, isNull);

        // 4) Regular file copy DOES enter undo stack with exact metadata snapshot.
        final fileCopyAction = await recordUndoableDesktopTransfer(
          capturedRef,
          srcServerId: 'srv-openlist',
          dstServerId: 'srv-openlist',
          dstDir: '/Music',
          isMove: false,
          outcome: const TransferConflictOutcome(
            cancelled: false,
            executedCount: 1,
            skippedCount: 0,
            queuedTasks: 0,
            hasError: false,
            executedGroups:
                <({String srcDir, List<ResolvedTransferItem> items})>[
                  (
                    srcDir: '/',
                    items: <ResolvedTransferItem>[
                      ResolvedTransferItem(
                        srcName: 'readme.txt',
                        dstName: 'readme.txt',
                        overwrite: false,
                      ),
                    ],
                  ),
                ],
          ),
        );
        expect(fileCopyAction, isA<UndoableCopyAction>());

        // Modify copy size externally -> Undo MUST refuse with modifiedExternally!
        fake.setDirectoryEntries('/Music', <FileEntry>[
          _dir('Movies', dir: '/Music'),
          _file(
            'readme.txt',
            dir: '/Music',
            size: 9999,
            modifiedAt: 1714650999,
          ),
        ]);
        final undo = container.read(desktopFileUndoProvider.notifier);
        final tamperedRes = await undo.undo();
        expect(tamperedRes.status, UndoExecutionStatus.modifiedExternally);
        expect(fake.deleteCalls, isEmpty);

        // Restore unmodified metadata -> Undo deletes copy safely, Redo restores it.
        fake.setDirectoryEntries('/Music', <FileEntry>[
          _dir('Movies', dir: '/Music'),
          _file(
            'readme.txt',
            dir: '/Music',
            size: 2048,
            modifiedAt: 1714650200,
          ),
        ]);
        expect((await undo.undo()).status, UndoExecutionStatus.succeeded);
        expect(
          (await fake.listDirectory(
            serverId: 'srv-openlist',
            path: '/Music',
            page: 1,
            perPage: 10,
            refresh: true,
          )).entries.any((e) => e.name == 'readme.txt'),
          isFalse,
        );
        expect((await undo.redo()).status, UndoExecutionStatus.succeeded);
        expect(
          (await fake.listDirectory(
            serverId: 'srv-openlist',
            path: '/Music',
            page: 1,
            perPage: 10,
            refresh: true,
          )).entries.any((e) => e.name == 'readme.txt'),
          isTrue,
        );
      },
    );

    test('O(k) conflict probe catches collisions past 500 items, sourceMissing pops, Delete & Server deletion invalidate, stack caps at 20, and undoIfTop guards stale toasts', () async {
      // Seed a >500-item directory with blocker at index 580!
      final bigDir = <FileEntry>[
        for (var i = 0; i < 600; i += 1)
          _file('entry_${i.toString().padLeft(4, '0')}.txt', dir: '/Big'),
      ];
      bigDir[580] = _file('blocker.txt', dir: '/Big');

      final fake = _ScopedPermissionsFakeRepo(
        tree: <String, List<FileEntry>>{
          '/Big': bigDir,
          '/Dst': <FileEntry>[_file('blocker.txt', dir: '/Dst')],
          '/Movies': <FileEntry>[_file('keep.mkv', dir: '/Movies')],
        },
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      final undo = container.read(desktopFileUndoProvider.notifier);

      // 1) Collision past item 500 caught via probeTransferConflicts (keeps action on top).
      undo.recordMove(
        serverId: 'srv-openlist',
        items: const <UndoMoveItem>[
          (
            srcDir: '/Big',
            srcName: 'blocker.txt',
            dstDir: '/Dst',
            dstName: 'blocker.txt',
          ),
        ],
      );
      final conflictRes = await undo.undo();
      expect(conflictRes.status, UndoExecutionStatus.conflict);
      expect(container.read(desktopFileUndoProvider).undoStack.length, 1);

      // 2) sourceMissing pops stale top entry cleanly.
      undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/Movies',
        oldName: 'old_ghost.mkv',
        newName: 'ghost.mkv',
      );
      final missingRes = await undo.undo();
      expect(missingRes.status, UndoExecutionStatus.sourceMissing);
      // Stale ghost was popped; previous entry remains.
      expect(container.read(desktopFileUndoProvider).undoStack.length, 1);

      // 3) undoIfTop(staleId) refuses to undo a newer action.
      final a1 = undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/Movies',
        oldName: 'a.mkv',
        newName: 'keep.mkv',
      );
      final a2 = undo.recordCreateFolder(
        serverId: 'srv-openlist',
        parentDir: '/Movies',
        folderName: 'Sub',
      );
      final staleTap = await undo.undoIfTop(a1.id);
      expect(staleTap.status, UndoExecutionStatus.empty);
      expect(container.read(desktopFileUndoProvider).undoStack.last.id, a2.id);

      // 4) invalidateDeletedPaths purges matching path & subtree entries.
      undo.invalidateDeletedPaths('srv-openlist', <String>['/Movies']);
      expect(
        container
            .read(desktopFileUndoProvider)
            .undoStack
            .any((a) => a.id == a1.id || a.id == a2.id),
        isFalse,
      );

      // 5) Server deletion reactively clears all entries for that server while preserving local.
      undo.recordRename(
        serverId: kLocalServerId,
        parentDir: '/home/demo',
        oldName: 'x.txt',
        newName: 'y.txt',
      );
      await container.read(serverListProvider.notifier).remove('srv-openlist');
      final remaining = container.read(desktopFileUndoProvider).undoStack;
      expect(remaining.every((a) => a.serverId == kLocalServerId), isTrue);
      expect(remaining.length, 1);

      // 6) History cap strictly bounded to kMaxUndoHistory (20).
      for (var i = 0; i < 25; i += 1) {
        undo.recordCreateFolder(
          serverId: kLocalServerId,
          parentDir: '/home/demo',
          folderName: 'dir_$i',
        );
      }
      expect(
        container.read(desktopFileUndoProvider).undoStack.length,
        kMaxUndoHistory,
      );
    });

    testWidgets(
      'Ctrl+Z / Ctrl+Shift+Z isolates TextField, ModalDialog, Hub, handles Split Secondary once, and clears inactive tab snapshots',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies'), _file('renamed.txt')],
            '/Movies': <FileEntry>[_file('demo.mkv', dir: '/Movies')],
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
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        // Record a rename action on '/' ('readme.txt' -> 'renamed.txt').
        container
            .read(desktopFileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/',
              oldName: 'readme.txt',
              newName: 'renamed.txt',
            );

        // Open a 2nd tab on /Movies so Tab 0 ('/') holds a cached snapshot with 'renamed.txt'.
        final moviesPos = tester.getCenter(find.text('Movies'));
        final mid = await tester.startGesture(
          moviesPos,
          kind: PointerDeviceKind.mouse,
          buttons: kMiddleMouseButton,
        );
        await tester.pump();
        await mid.up();
        await tester.pumpAndSettle();
        expect(find.text('demo.mkv'), findsOneWidget);

        // 1) Focus search TextField -> Ctrl+Z MUST NOT undo file rename!
        await tester.tap(find.byType(TextField).first);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(desktopFileUndoProvider).undoStack.length, 1);

        // 2) Open a modal dialog -> Ctrl+Z MUST NOT undo file rename!
        final ctx = tester.element(find.byType(DesktopShell));
        unawaited(
          showDialog<void>(
            context: ctx,
            builder: (dCtx) => const AlertDialog(title: Text('Blocking Modal')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Blocking Modal'), findsOneWidget);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(desktopFileUndoProvider).undoStack.length, 1);
        Navigator.of(ctx).pop();
        await tester.pumpAndSettle();

        // 3) Switch to All Locations Hub -> Ctrl+Z MUST NOT undo file rename!
        await tester.tap(find.text('All Locations'));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(desktopFileUndoProvider).undoStack.length, 1);

        // Navigate back to Files (/Movies tab) and press Ctrl+Z!
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('demo.mkv'));
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);
        expect(container.read(desktopFileUndoProvider).redoStack.length, 1);

        // Switch back to Tab 0 ('/') -> its stale snapshot MUST have been invalidated so 'readme.txt' appears!
        final tab0 = find.descendant(
          of: find.byType(DesktopTabStrip),
          matching: find.text('Living Room NAS'),
        );
        await tester.tap(tab0);
        await tester.pumpAndSettle();
        expect(find.text('readme.txt'), findsOneWidget);
        expect(find.text('renamed.txt'), findsNothing);

        // 4) Ctrl+Shift+Z redoes back to 'renamed.txt'.
        await tester.tap(find.text('readme.txt'));
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('renamed.txt'), findsOneWidget);

        // Verify matchesDesktopRedoAlias disables Ctrl+Shift+Z when redo is rebound or conflicting.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        const zEvent = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyZ,
          logicalKey: LogicalKeyboardKey.keyZ,
          timeStamp: Duration.zero,
        );
        expect(matchesDesktopRedoAlias(zEvent, defaultAppShortcuts), isTrue);
        expect(
          matchesDesktopRedoAlias(zEvent, <String, String>{
            ...defaultAppShortcuts,
            'redo': 'Ctrl+R',
          }),
          isFalse,
        );
        expect(
          matchesDesktopRedoAlias(zEvent, <String, String>{
            ...defaultAppShortcuts,
            'rename': 'Ctrl+Shift+Z',
          }),
          isFalse,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

        // 5) Open Split View, focus secondary pane, press Ctrl+Z -> executes ONCE!
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        final secViewport = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.byType(DesktopFileViewport),
        );
        await tester.tap(secViewport);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);
        expect(find.text('readme.txt'), findsOneWidget);
      },
    );
  });

  group('3. Desktop High-Frequency Ergonomics', () {
    testWidgets(
      'middle-click opens folders in new tabs (primary, secondary preserving serverId, sidebar), ignores files, and closes tabs except last',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('Movies'), _file('readme.txt')],
            '/Movies': <FileEntry>[_file('demo.mkv', dir: '/Movies')],
            '/home/demo': <FileEntry>[
              _dir('LocalDocs', dir: '/home/demo'),
              _file('local.txt', dir: '/home/demo'),
            ],
            '/home/demo/LocalDocs': <FileEntry>[
              _file('spec.pdf', dir: '/home/demo/LocalDocs'),
            ],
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
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        Future<void> middleClick(Finder finder) async {
          final pos = tester.getCenter(finder);
          final g = await tester.startGesture(
            pos,
            kind: PointerDeviceKind.mouse,
            buttons: kMiddleMouseButton,
          );
          await tester.pump();
          await g.up();
          await tester.pumpAndSettle();
        }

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

        int tabCount() => tester
            .widget<DesktopTabStrip>(find.byType(DesktopTabStrip))
            .tabs
            .length;

        expect(tabCount(), 1);

        // Middle-clicking a regular file MUST be ignored.
        await middleClick(find.text('readme.txt'));
        expect(tabCount(), 1);

        // Middle-clicking a folder in Primary opens new tab on /Movies with clean back stack.
        await middleClick(find.text('Movies'));
        expect(tabCount(), 2);
        expect(container.read(browserProvider).path, '/Movies');
        final newTab = tester
            .widget<DesktopTabStrip>(find.byType(DesktopTabStrip))
            .tabs
            .last;
        expect(newTab.navBackStack, isEmpty);

        // Open Split View (defaults to kLocalServerId '/home/demo') and middle-click 'LocalDocs'.
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        final secFolder = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.text('LocalDocs'),
        );
        expect(secFolder, findsOneWidget);
        await middleClick(secFolder);
        expect(tabCount(), 3);
        expect(container.read(activeServerIdProvider), kLocalServerId);
        expect(container.read(browserProvider).path, '/home/demo/LocalDocs');

        // Middle-click sidebar Cloud Site -> opens Tab 4 on (srv-openlist, '/').
        final sidebarSite = find.descendant(
          of: find.byType(DesktopSiteSidebar),
          matching: find.text('Living Room NAS'),
        );
        await middleClick(sidebarSite);
        expect(tabCount(), 4);
        expect(container.read(activeServerIdProvider), 'srv-openlist');
        expect(container.read(browserProvider).path, '/');

        // Close Split View so all 4 tabs sit visibly in DesktopTabStrip, then middle-click to close down to 1.
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        for (final label in <String>[
          'LocalDocs',
          'Movies',
          'Living Room NAS',
        ]) {
          final tabFinder = find.descendant(
            of: find.byType(DesktopTabStrip),
            matching: find.text(label),
          );
          await middleClick(tabFinder.first);
        }
        expect(tabCount(), 1);
        final lastTabFinder = find.descendant(
          of: find.byType(DesktopTabStrip),
          matching: find.text('Living Room NAS'),
        );
        await middleClick(lastTabFinder.first);
        expect(tabCount(), 1);
      },
    );

    testWidgets(
      'draggable split resize handle resizes smoothly, resets on double-click, survives narrow 960px without deadzone, and preserves primary viewport state on toggle',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': List<FileEntry>.generate(
              40,
              (i) => _file('f_${i.toString().padLeft(2, '0')}.txt'),
            ),
            '/home/demo': <FileEntry>[],
          },
        );
        addTearDown(fake.dispose);

        final storage = MemorySettingsStorage();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(storage),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        // Capture primary DesktopFileViewportState identity + scroll offset before Split toggle.
        final primaryViewportFinder = find.byType(DesktopFileViewport).first;
        final initialState = tester.state<DesktopFileViewportState>(
          primaryViewportFinder,
        );
        initialState.widget.scrollController.jumpTo(120);
        await tester.pump();

        // Toggle Split View ON -> primary viewport State MUST be identical (zero unmount!).
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        final afterOpenState = tester.state<DesktopFileViewportState>(
          find.byType(DesktopFileViewport).first,
        );
        expect(identical(initialState, afterOpenState), isTrue);
        expect(afterOpenState.widget.scrollController.offset, 120.0);

        final handleFinder = find.byType(DesktopSplitResizeHandle);
        expect(handleFinder, findsOneWidget);
        final initialPrimaryW = tester
            .getSize(find.byType(DesktopFileViewport).first)
            .width;

        // Drag split handle right by +100px.
        await tester.drag(handleFinder, const Offset(100, 0));
        await tester.pump(const Duration(milliseconds: 300));
        final widenedPrimaryW = tester
            .getSize(find.byType(DesktopFileViewport).first)
            .width;
        expect(widenedPrimaryW, greaterThan(initialPrimaryW + 60));
        expect(
          container.read(appSettingsProvider).desktopSplitRatio,
          greaterThan(0.55),
        );

        // Double-click handle -> resets to 0.50.
        final center = tester.getCenter(handleFinder);
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(center);
        await tester.pumpAndSettle();
        expect(
          container.read(appSettingsProvider).desktopSplitRatio,
          closeTo(0.5, 0.001),
        );

        // Narrow 960px window with persisted extreme 0.25 ratio -> zero clamp error & zero deadzone!
        container.read(appSettingsProvider.notifier).setDesktopSplitRatio(0.25);
        tester.view.physicalSize = const Size(960, 800);
        await tester.pumpAndSettle();
        final narrowPrimaryBefore = tester
            .getSize(find.byType(DesktopFileViewport).first)
            .width;
        // Clamped right to effectiveMin (280px), NOT stuck at 50% (341px)!
        expect(narrowPrimaryBefore, inInclusiveRange(278.0, 285.0));

        // Dragging right +60px must move immediately from clamped rendered width (no deadzone!).
        await tester.drag(handleFinder, const Offset(60, 0));
        await tester.pump(const Duration(milliseconds: 300));
        final narrowPrimaryAfter = tester
            .getSize(find.byType(DesktopFileViewport).first)
            .width;
        expect(narrowPrimaryAfter, greaterThan(narrowPrimaryBefore + 20));

        // Toggle Split View OFF -> primary viewport State STILL identical!
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        expect(
          identical(
            initialState,
            tester.state<DesktopFileViewportState>(
              find.byType(DesktopFileViewport).first,
            ),
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'type-ahead quick jump prefers double-letter prefix before single-char cycling, yields to custom file shortcuts, clears on Esc/blur/path change',
      (tester) async {
        final scrollCtrl = ScrollController();
        final focusNode = FocusNode();
        final otherFocus = FocusNode();
        addTearDown(scrollCtrl.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(otherFocus.dispose);

        var currentPath = '/';
        var entries = <FileEntry>[
          _file('aardvark.txt'),
          _file('alpha.txt'),
          _file('apple.txt'),
          _file('beta.txt'),
          _file('music.mp3'),
          _file('readme.txt'),
        ];
        int? focusedIdx;
        final currentShortcuts = <String, String>{
          ...defaultAppShortcuts,
          // Rebind a File Manager shortcut to single key 'R' to test yield!
          'rename': 'R',
        };
        var unhandledRCount = 0;

        final container = ProviderContainer(
          overrides: [
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              AppSettingsState(shortcuts: currentShortcuts),
            ),
          ],
        );
        addTearDown(container.dispose);

        late StateSetter rebuildHost;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: Focus(
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.keyR) {
                      unhandledRCount += 1;
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: StatefulBuilder(
                    builder: (context, setState) {
                      rebuildHost = setState;
                      return Column(
                        children: [
                          Focus(
                            focusNode: otherFocus,
                            child: const SizedBox(height: 16),
                          ),
                          Expanded(
                            child: DesktopFileViewport(
                              paneId: BrowserPaneId.primary,
                              serverId: 'srv-openlist',
                              state: BrowserState(
                                path: currentPath,
                                entries: entries,
                              ),
                              visibleEntries: entries,
                              selectedPaths: focusedIdx == null
                                  ? const <String>{}
                                  : <String>{entries[focusedIdx!].path},
                              focusedIndex: focusedIdx,
                              viewMode: DesktopViewMode.details,
                              scrollController: scrollCtrl,
                              viewportFocusNode: focusNode,
                              autofocusViewport: true,
                              gridTileExtent: 180,
                              onGridTileExtentChanged: (_) {},
                              onSort: (_) {},
                              onLoadMore: () {},
                              onItemTap: (_, _) {},
                              onItemActivate: (_) {},
                              onItemContextMenu: (_, _) {},
                              onBlankContextMenu: (_) {},
                              onKeyboardMoveFocus:
                                  (nextIdx, {required extendSelection}) {
                                    setState(() => focusedIdx = nextIdx);
                                  },
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        focusNode.requestFocus();
        await tester.pump();

        // 1) 'm' (Player mute shortcut) MUST NOT block type-ahead -> jumps to 'music.mp3' (idx 4).
        await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
        await tester.pump();
        expect(focusedIdx, 4);
        expect(find.byIcon(Icons.keyboard_rounded), findsOneWidget);

        // 2) Escape clears type-ahead pill immediately.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byIcon(Icons.keyboard_rounded), findsNothing);

        // 3) Double-letter prefix 'aa' prefers 'aardvark.txt' (idx 0) over cycling to 'alpha.txt'!
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(focusedIdx, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(focusedIdx, 0);
        expect(find.text('aa'), findsOneWidget);

        // Wait 850ms for sliding window timeout -> buffer clears.
        await tester.pump(const Duration(milliseconds: 850));
        expect(find.byIcon(Icons.keyboard_rounded), findsNothing);

        // 4) Custom single-key File Manager shortcut 'R' yields to parent shell!
        await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
        await tester.pump();
        expect(unhandledRCount, 1);
        expect(focusedIdx, 0); // did NOT jump to 'readme.txt' (idx 5)!

        // 5) Without an 'aa...' entry, pressing 'a' repeatedly cycles alpha -> apple -> alpha!
        rebuildHost(() {
          currentPath = '/Sub';
          entries = <FileEntry>[
            _file('alpha.txt', dir: '/Sub'),
            _file('apple.txt', dir: '/Sub'),
            _file('beta.txt', dir: '/Sub'),
          ];
          focusedIdx = null;
        });
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(focusedIdx, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(focusedIdx, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(focusedIdx, 0);

        // 6) Focus loss resets type-ahead buffer immediately.
        otherFocus.requestFocus();
        await tester.pump();
        await tester.pump();
        expect(find.byIcon(Icons.keyboard_rounded), findsNothing);
      },
    );

    testWidgets(
      'end-to-end Toast Undo button reverts drag move, stale Toast button never undoes newer action, and existing folder creation does not push undo',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[
              _dir('Movies'),
              _file('readme.txt'),
              _file('second.txt'),
            ],
            '/Movies': <FileEntry>[],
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
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        // 1) Drag readme.txt onto Movies -> moves & displays Toast with Undo button!
        final srcPos = tester.getCenter(find.text('readme.txt'));
        final dstPos = tester.getCenter(find.text('Movies'));
        final g = await tester.startGesture(
          srcPos,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await g.moveBy(const Offset(0, -12));
        await tester.pump();
        await g.moveTo(dstPos);
        await tester.pump();
        await g.up();
        await tester.pumpAndSettle();

        expect(find.text('readme.txt'), findsNothing);
        expect(find.text('Undo'), findsOneWidget);

        // Tap the SnackBar Undo button -> readme.txt returns to '/'!
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(find.text('readme.txt'), findsOneWidget);
        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);

        // 2) Creating a folder whose name already exists ('Movies') MUST NOT push onto undoStack!
        await tester.tap(find.byIcon(Icons.create_new_folder_outlined));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Movies');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);

        // 3) Creating a brand-new folder ('FreshDir') pushes undo and shows Toast Undo!
        await tester.tap(find.byIcon(Icons.create_new_folder_outlined));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'FreshDir');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text('FreshDir'), findsOneWidget);
        expect(container.read(desktopFileUndoProvider).undoStack.length, 1);

        // Record a newer action on top, then tap the older Toast's Undo button -> MUST NOT undo newer action!
        final newerAction = container
            .read(desktopFileUndoProvider.notifier)
            .recordRename(
              serverId: 'srv-openlist',
              parentDir: '/',
              oldName: 'a.txt',
              newName: 'second.txt',
            );
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(
          container.read(desktopFileUndoProvider).undoStack.last.id,
          newerAction.id,
        );
        expect(find.text('FreshDir'), findsOneWidget);
      },
    );

    testWidgets(
      'touchPrimary DesktopAdaptiveDraggable also cancels cleanly on Escape and preflightProbeFailed blocks undo recording',
      (tester) async {
        final fake = _ScopedPermissionsFakeRepo(
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_file('note.txt'), _dir('Movies')],
            '/Movies': <FileEntry>[],
          },
        );
        fake.failProbe = true;
        addTearDown(fake.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        late BuildContext capturedCtx;
        late WidgetRef capturedRef;
        final payload = DesktopDragPayload(
          sourcePane: BrowserPaneId.primary,
          srcServerId: 'srv-openlist',
          fallbackSrcDir: '/',
          entries: <FileEntry>[_file('note.txt')],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    capturedCtx = context;
                    capturedRef = ref;
                    return Center(
                      child: DesktopAdaptiveDraggable<DesktopDragPayload>(
                        data: payload,
                        touchPrimary: true,
                        feedback: const Material(child: Text('Touch Pill')),
                        child: const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('Touch Drag Source'),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Long-press start on touchPrimary branch.
        final g = await tester.startGesture(
          tester.getCenter(find.text('Touch Drag Source')),
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        expect(DesktopDragSession.isActive.value, isTrue);

        // Escape cancels touchPrimary drag too.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(DesktopDragSession.isActive.value, isFalse);
        await g.up();
        await tester.pumpAndSettle();

        // Verify BrowserEntryActions.transferGroupsWithConflictResolution flags preflightProbeFailed.
        final outcome =
            await BrowserEntryActions.transferGroupsWithConflictResolution(
              capturedCtx,
              capturedRef,
              srcServerId: 'srv-openlist',
              entriesByDir: const <String, List<String>>{
                '/': <String>['note.txt'],
              },
              dstServerId: 'srv-openlist',
              dstDir: '/Movies',
              isMove: true,
            );
        expect(outcome.preflightProbeFailed, isTrue);
        final recorded = await recordUndoableDesktopTransfer(
          capturedRef,
          srcServerId: 'srv-openlist',
          dstServerId: 'srv-openlist',
          dstDir: '/Movies',
          isMove: true,
          outcome: outcome,
        );
        expect(recorded, isNull);
        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);
      },
    );

    test('AppSettingsState persists clamped desktopSplitRatio and merges undo/redo default shortcuts', () {
      final raw = const AppSettingsState(desktopSplitRatio: 0.62)
          .toJsonString();
      final restored = AppSettingsState.fromJsonString(raw);
      expect(restored.desktopSplitRatio, closeTo(0.62, 0.0001));
      expect(restored.shortcuts['undo'], 'Ctrl+Z');
      expect(restored.shortcuts['redo'], 'Ctrl+Y');

      // Out-of-range ratios clamp cleanly to [0.25, 0.75].
      final low = AppSettingsState.fromJsonString(
        '{"desktopSplitRatio": 0.05}',
      );
      final high = AppSettingsState.fromJsonString(
        '{"desktopSplitRatio": 0.99}',
      );
      expect(low.desktopSplitRatio, 0.25);
      expect(high.desktopSplitRatio, 0.75);
      expect(low.shortcuts['undo'], 'Ctrl+Z');
      expect(low.shortcuts['redo'], 'Ctrl+Y');
    });
  });

  group('4. Adversarial Edge Cases & Hardening Regressions', () {
    test('Copy same-path no-op is NEVER recorded and manual same-path Copy Undo refuses to delete source', () async {
      final fake = _ScopedPermissionsFakeRepo(
        tree: <String, List<FileEntry>>{
          '/': <FileEntry>[
            _file('precious.txt', size: 512, modifiedAt: 1714650300),
          ],
        },
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final undo = container.read(desktopFileUndoProvider.notifier);

      // 1) Same-path Copy outcome MUST NOT enter undo stack.
      final recorded = await recordUndoableDesktopTransferWith(
        undoNotifier: undo,
        repo: fake,
        srcServerId: 'srv-openlist',
        dstServerId: 'srv-openlist',
        dstDir: '/',
        isMove: false,
        outcome: const TransferConflictOutcome(
          cancelled: false,
          executedCount: 1,
          skippedCount: 0,
          queuedTasks: 0,
          hasError: false,
          executedGroups: <({String srcDir, List<ResolvedTransferItem> items})>[
            (
              srcDir: '/',
              items: <ResolvedTransferItem>[
                ResolvedTransferItem(
                  srcName: 'precious.txt',
                  dstName: 'precious.txt',
                  overwrite: false,
                ),
              ],
            ),
          ],
        ),
      );
      expect(recorded, isNull);
      expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);

      // 2) Even if a same-path Copy action is manually injected, undo MUST refuse delete!
      undo.recordCopy(
        serverId: 'srv-openlist',
        items: const <UndoCopyItem>[
          (
            srcDir: '/',
            srcName: 'precious.txt',
            dstDir: '/',
            dstName: 'precious.txt',
            size: 512,
            modifiedAt: 1714650300,
          ),
        ],
      );
      final res = await undo.undo();
      expect(res.status, UndoExecutionStatus.modifiedExternally);
      expect(fake.deleteCalls, isEmpty);
    });

    test('Overwrite transfer invalidates prior Undo/Redo entries targeting overwritten destination path', () async {
      final fake = _ScopedPermissionsFakeRepo(
        tree: <String, List<FileEntry>>{
          '/Src': <FileEntry>[],
          '/Other': <FileEntry>[_file('doc.txt', dir: '/Other', size: 999)],
          '/Dst': <FileEntry>[_file('doc.txt', dir: '/Dst', size: 999)],
        },
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final undo = container.read(desktopFileUndoProvider.notifier);

      // Record an earlier Move (/Src/doc.txt -> /Dst/doc.txt) and an unrelated Rename.
      final moved = undo.recordMove(
        serverId: 'srv-openlist',
        items: const <UndoMoveItem>[
          (
            srcDir: '/Src',
            srcName: 'doc.txt',
            dstDir: '/Dst',
            dstName: 'doc.txt',
          ),
        ],
      );
      final unrelated = undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/Other',
        oldName: 'a.txt',
        newName: 'b.txt',
      );

      // Now overwrite /Dst/doc.txt with another file -> old Move must be purged!
      final overwriteRecorded = await recordUndoableDesktopTransferWith(
        undoNotifier: undo,
        repo: fake,
        srcServerId: 'srv-openlist',
        dstServerId: 'srv-openlist',
        dstDir: '/Dst',
        isMove: false,
        outcome: const TransferConflictOutcome(
          cancelled: false,
          executedCount: 1,
          skippedCount: 0,
          queuedTasks: 0,
          hasError: false,
          executedGroups: <({String srcDir, List<ResolvedTransferItem> items})>[
            (
              srcDir: '/Other',
              items: <ResolvedTransferItem>[
                ResolvedTransferItem(
                  srcName: 'doc.txt',
                  dstName: 'doc.txt',
                  overwrite: true,
                ),
              ],
            ),
          ],
        ),
      );
      expect(overwriteRecorded, isNull);
      final stack = container.read(desktopFileUndoProvider).undoStack;
      expect(stack.any((a) => a.id == moved.id), isFalse);
      expect(stack.any((a) => a.id == unrelated.id), isTrue);
    });

    test('Partial multi-group Move Undo failure keeps ONLY remaining group on stack and retries cleanly', () async {
      final fake = _FailingMultiGroupFakeRepo(
        tree: <String, List<FileEntry>>{
          '/A': <FileEntry>[],
          '/B': <FileEntry>[],
          '/Dst': <FileEntry>[
            _file('one.txt', dir: '/Dst'),
            _file('two.txt', dir: '/Dst'),
          ],
        },
      );
      fake.failDstDir = '/B';
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final undo = container.read(desktopFileUndoProvider.notifier);

      undo.recordMove(
        serverId: 'srv-openlist',
        items: const <UndoMoveItem>[
          (
            srcDir: '/A',
            srcName: 'one.txt',
            dstDir: '/Dst',
            dstName: 'one.txt',
          ),
          (
            srcDir: '/B',
            srcName: 'two.txt',
            dstDir: '/Dst',
            dstName: 'two.txt',
          ),
        ],
      );

      // First Undo: Group 1 (/Dst -> /A) succeeds, Group 2 (/Dst -> /B) fails!
      final first = await undo.undo();
      expect(first.status, UndoExecutionStatus.permissionDenied);
      // Group 1 moved to /A; stack top now holds ONLY Group 2!
      final remaining = container.read(desktopFileUndoProvider).undoStack;
      expect(remaining.length, 1);
      expect((remaining.first as UndoableMoveAction).items.length, 1);
      expect((remaining.first as UndoableMoveAction).items.first.srcDir, '/B');
      expect(
        (await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/A',
          page: 1,
          perPage: 10,
          refresh: true,
        )).entries.any((e) => e.name == 'one.txt'),
        isTrue,
      );

      // Fix /B permission and retry Ctrl+Z -> Group 2 succeeds cleanly!
      fake.failDstDir = null;
      final retry = await undo.undo();
      expect(retry.status, UndoExecutionStatus.succeeded);
      expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);
      expect(
        (await fake.listDirectory(
          serverId: 'srv-openlist',
          path: '/B',
          page: 1,
          perPage: 10,
          refresh: true,
        )).entries.any((e) => e.name == 'two.txt'),
        isTrue,
      );
    });

    test('Concurrent Ctrl+Z while slow preflight probe is in flight returns UndoExecutionStatus.busy', () async {
      final gate = Completer<void>();
      final fake = _SlowProbeFakeRepo(
        probeGate: gate,
        tree: <String, List<FileEntry>>{
          '/': <FileEntry>[_file('renamed.txt')],
        },
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      final undo = container.read(desktopFileUndoProvider.notifier);

      undo.recordRename(
        serverId: 'srv-openlist',
        parentDir: '/',
        oldName: 'orig.txt',
        newName: 'renamed.txt',
      );

      final firstFuture = undo.undo();
      // Second call immediately while first is suspended in probeTransferConflicts!
      final secondRes = await undo.undo();
      expect(secondRes.status, UndoExecutionStatus.busy);

      gate.complete();
      final firstRes = await firstFuture;
      expect(firstRes.status, UndoExecutionStatus.succeeded);
    });

    testWidgets(
      'Fast flick-drop onto delayed read-only local subfolder is blocked, and read-only local ancestor breadcrumb rejects drop',
      (tester) async {
        final scrollCtrl = ScrollController();
        final focusNode = FocusNode();
        addTearDown(scrollCtrl.dispose);
        addTearDown(focusNode.dispose);

        final permGate = Completer<void>();
        final entries = <FileEntry>[
          _dir('LockedSub', dir: '/home/demo'),
          _file('note.txt', dir: '/home/demo'),
        ];
        final fake = _DelayedLocalPermFakeRepo(
          permGate: permGate,
          delayedPaths: <String>{'/home/demo/LockedSub'},
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('home')],
            '/home': <FileEntry>[_dir('demo', dir: '/home')],
            '/home/demo': entries,
            '/home/demo/LockedSub': <FileEntry>[],
          },
        );
        fake.pathPermissions['$kLocalServerId::/'] = _roPerms;
        fake.pathPermissions['$kLocalServerId::/home/demo'] = _rwPerms;
        fake.pathPermissions['$kLocalServerId::/home/demo/LockedSub'] =
            _roPerms;
        addTearDown(fake.dispose);

        final drops = <String>[];
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select(kLocalServerId);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => Column(
                    children: [
                      DesktopBreadcrumbDropTarget(
                        dstServerId: kLocalServerId,
                        targetPath: '/',
                        evaluateDrop: (payload, dstDir) {
                          final dstPerms =
                              ref
                                  .read(
                                    pathPermissionsProvider((
                                      serverId: kLocalServerId,
                                      path: dstDir,
                                    )),
                                  )
                                  .value ??
                              _rwPerms;
                          return evaluateDesktopDrop(
                            payload: payload,
                            dstServerId: kLocalServerId,
                            dstDir: dstDir,
                            srcPerms: _rwPerms,
                            dstPerms: dstPerms,
                            localRoots: const <LocalRootEntry>[],
                            isAndroid: false,
                          );
                        },
                        onAcceptDrop: (_, dstDir, _) =>
                            drops.add('crumb:$dstDir'),
                        child: const SizedBox(
                          height: 36,
                          width: 120,
                          child: Center(child: Text('Root Crumb')),
                        ),
                      ),
                      Expanded(
                        child: DesktopFileViewport(
                          paneId: BrowserPaneId.primary,
                          serverId: kLocalServerId,
                          state: BrowserState(
                            path: '/home/demo',
                            entries: entries,
                          ),
                          visibleEntries: entries,
                          selectedPaths: const <String>{},
                          viewMode: DesktopViewMode.details,
                          scrollController: scrollCtrl,
                          viewportFocusNode: focusNode,
                          gridTileExtent: 180,
                          onGridTileExtentChanged: (_) {},
                          onSort: (_) {},
                          onLoadMore: () {},
                          onItemTap: (_, _) {},
                          onItemActivate: (_) {},
                          onItemContextMenu: (_, _) {},
                          onBlankContextMenu: (_) {},
                          directoryPermissions: _rwPerms,
                          onAcceptDrop: (_, dstDir, _) async =>
                              drops.add('viewport:$dstDir'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Drag note.txt onto read-only local root breadcrumb -> lazy watch resolves readonly!
        final notePos = tester.getCenter(find.text('note.txt'));
        final crumbPos = tester.getCenter(find.text('Root Crumb'));
        final lockedPos = tester.getCenter(find.text('LockedSub'));

        final g1 = await tester.startGesture(
          notePos,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await g1.moveBy(const Offset(10, 0));
        await tester.pump();
        await g1.moveTo(crumbPos);
        await tester.pumpAndSettle();
        expect(
          DesktopDragSession.activeHoverDecision.value?.reason,
          'readonly',
        );
        await g1.up();
        await tester.pumpAndSettle();
        expect(drops, isEmpty);

        // 2) Fast flick-drop onto LockedSub BEFORE its async pathPermissionsProvider resolves!
        final g2 = await tester.startGesture(
          notePos,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await g2.moveBy(const Offset(10, 0));
        await tester.pump();
        await g2.moveTo(lockedPos);
        await tester.pump();
        // Release immediately while permGate is still incomplete!
        await g2.up();
        await tester.pump();
        expect(drops, isEmpty);

        // Now resolve LockedSub's read-only permission -> drop MUST remain blocked!
        permGate.complete();
        await tester.pumpAndSettle();
        expect(drops, isEmpty);
      },
    );

    testWidgets(
      'GridView supports middle-click folder open, bottom edge auto-scroll pagination trigger, and type-ahead after child button focus',
      (tester) async {
        tester.view.physicalSize = const Size(800, 420);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final scrollCtrl = ScrollController();
        final focusNode = FocusNode();
        addTearDown(scrollCtrl.dispose);
        addTearDown(focusNode.dispose);

        final entries = <FileEntry>[
          _dir('AlphaDir'),
          _file('beta.txt'),
          for (var i = 0; i < 20; i += 1)
            _file('item_${i.toString().padLeft(2, '0')}.txt'),
          _file('zebra.txt'),
        ];

        final middleClicked = <String>[];
        var loadMoreCalls = 0;
        int? focusedIdx;

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(FakeCoreRepository()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setState) => DesktopFileViewport(
                    paneId: BrowserPaneId.primary,
                    serverId: 'srv-openlist',
                    state: BrowserState(
                      path: '/',
                      entries: entries,
                      hasMore: true,
                    ),
                    visibleEntries: entries,
                    selectedPaths: focusedIdx == null
                        ? const <String>{}
                        : <String>{entries[focusedIdx!].path},
                    focusedIndex: focusedIdx,
                    viewMode: DesktopViewMode.grid,
                    scrollController: scrollCtrl,
                    viewportFocusNode: focusNode,
                    gridTileExtent: 160,
                    showLoadMore: true,
                    onGridTileExtentChanged: (_) {},
                    onSort: (_) {},
                    onLoadMore: () => loadMoreCalls += 1,
                    onItemTap: (idx, _) => setState(() => focusedIdx = idx),
                    onItemActivate: (_) {},
                    onItemMiddleClick: (e) => middleClicked.add(e.path),
                    onItemContextMenu: (_, _) {},
                    onBlankContextMenu: (_) {},
                    directoryPermissions: _rwPerms,
                    onKeyboardMoveFocus: (idx, {required extendSelection}) =>
                        setState(() => focusedIdx = idx),
                    onAcceptDrop: (_, _, _) async {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Middle-click folder card in GridView works; regular file card is ignored.
        final midDir = await tester.startGesture(
          tester.getCenter(find.text('AlphaDir')),
          kind: PointerDeviceKind.mouse,
          buttons: kMiddleMouseButton,
        );
        await tester.pump();
        await midDir.up();
        await tester.pump();
        expect(middleClicked, <String>['/AlphaDir']);

        final midFile = await tester.startGesture(
          tester.getCenter(find.text('beta.txt')),
          kind: PointerDeviceKind.mouse,
          buttons: kMiddleMouseButton,
        );
        await tester.pump();
        await midFile.up();
        await tester.pump();
        expect(middleClicked, <String>['/AlphaDir']);

        // 2) Scroll to bottom, focus Load More button (child of viewportFocusNode),
        // then scroll back up, tap a card, and type 'z' -> primary focus MUST restore!
        scrollCtrl.jumpTo(scrollCtrl.position.maxScrollExtent);
        await tester.pumpAndSettle();
        final loadMoreBtn = find.widgetWithText(OutlinedButton, 'Load more');
        expect(loadMoreBtn, findsOneWidget);
        // Focus the button's own internal FocusNode (a descendant of focusNode).
        Focus.of(
          tester.element(
            find.descendant(of: loadMoreBtn, matching: find.text('Load more')),
          ),
        ).requestFocus();
        await tester.pump();
        expect(focusNode.hasFocus, isTrue);
        expect(focusNode.hasPrimaryFocus, isFalse);

        // Edge auto-scroll at bottom with showLoadMore == true triggers onLoadMore!
        final prevLoadMore = loadMoreCalls;
        final dragStart = tester.getCenter(find.text('zebra.txt'));
        final g = await tester.startGesture(
          dragStart,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        await g.moveBy(const Offset(0, -10));
        await tester.pump();
        await g.moveTo(const Offset(400, 412));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));
        await tester.pump(const Duration(milliseconds: 32));
        expect(loadMoreCalls, greaterThan(prevLoadMore));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await g.up();
        await tester.pumpAndSettle();

        // Tap zebra.txt card -> must restore viewport primary focus so type-ahead works!
        await tester.tap(find.text('zebra.txt'));
        await tester.pump();
        expect(focusNode.hasPrimaryFocus, isTrue);

        // Type 'a' -> jumps to AlphaDir (index 0) and scrolls back up!
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.pump();
        expect(focusedIdx, 0);
        expect(scrollCtrl.offset, lessThan(100));
      },
    );

    testWidgets(
      'Split handle accumulates multiple drag deltas within the same frame without dropping movement and matchesDesktopRedoAlias checks normalized spellings',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // Verify matchesDesktopRedoAlias catches alternative modifier spellings like Shift+Ctrl+Z.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        const zEvent = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyZ,
          logicalKey: LogicalKeyboardKey.keyZ,
          timeStamp: Duration.zero,
        );
        expect(
          matchesDesktopRedoAlias(zEvent, <String, String>{
            ...defaultAppShortcuts,
            'rename': 'Shift+Ctrl+Z',
          }),
          isFalse,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

        final fake = _ScopedPermissionsFakeRepo();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();

        final handleWidget = tester.widget<DesktopSplitResizeHandle>(
          find.byType(DesktopSplitResizeHandle),
        );
        final beforeW = tester
            .getSize(find.byType(DesktopFileViewport).first)
            .width;

        // Fire 5 rapid delta callbacks synchronously BEFORE any frame rebuild!
        for (var i = 0; i < 5; i += 1) {
          handleWidget.onDragDelta(20.0);
        }
        await tester.pump();
        final afterW = tester
            .getSize(find.byType(DesktopFileViewport).first)
            .width;
        // All 5 * 20 = +100px must accumulate (not just +20px from stale closure!).
        expect(afterW - beforeW, closeTo(100.0, 2.0));
        await tester.pump(const Duration(milliseconds: 260));
      },
    );

    testWidgets(
      'Closing Split View mid-delete in Secondary Pane never throws StateError and still invalidates Undo stack',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final deleteGate = Completer<void>();
        final fake = _GatedDeleteFakeRepo(
          deleteGate: deleteGate,
          tree: <String, List<FileEntry>>{
            '/': <FileEntry>[_file('root.txt')],
            '/home/demo': <FileEntry>[_file('victim.txt', dir: '/home/demo')],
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
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        // Seed an undo entry referencing /home/demo/victim.txt on local storage.
        container
            .read(desktopFileUndoProvider.notifier)
            .recordRename(
              serverId: kLocalServerId,
              parentDir: '/home/demo',
              oldName: 'old.txt',
              newName: 'victim.txt',
            );
        expect(container.read(desktopFileUndoProvider).undoStack.length, 1);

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

        // Open Split View (defaults to kLocalServerId '/home/demo'), select victim.txt, press Shift+Delete for permanent delete.
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        final secVictim = find.descendant(
          of: find.byType(DesktopSecondaryPane),
          matching: find.text('victim.txt'),
        );
        expect(secVictim, findsOneWidget);
        await tester.tap(secVictim);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();

        // Confirm delete dialog -> deleteItems suspends on deleteGate.
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Delete'),
          ),
        );
        await tester.pump();
        await tester.pump();

        // Immediately close Split View while delete RPC is STILL in flight!
        await tester.tap(find.byIcon(Icons.vertical_split_outlined));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopSecondaryPane), findsNothing);

        // Complete the in-flight delete RPC -> MUST NOT throw StateError AND MUST invalidate undo entry!
        deleteGate.complete();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(container.read(desktopFileUndoProvider).undoStack, isEmpty);
      },
    );

    testWidgets(
      'DesktopSettingsView displays dynamic shortcut counts (18 File Manager · 14 Player), matches registry invariants, rebinds undo/redo, and renders updated mouse gestures summary in EN and ZH',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final desktopCaps = PlatformCapabilities.resolve(
          formFactor: AppFormFactor.desktop,
          platform: TargetPlatform.linux,
        );

        for (final lang in const <Locale>[Locale('en'), Locale('zh')]) {
          final strings = l10nForLocale(lang);
          final fmMap = fileManagerShortcutLabels(strings);
          final playerMap = playerShortcutLabels(strings);
          final fmKeys = fmMap.keys.toSet();
          final playerKeys = playerMap.keys.toSet();
          expect(fmMap.length, 18);
          expect(playerMap.length, 14);
          expect(fmKeys, kFileManagerShortcutIds);
          expect(fmKeys.intersection(playerKeys), isEmpty);
          expect(fmKeys.union(playerKeys), defaultAppShortcuts.keys.toSet());
          for (final key in fmKeys.union(playerKeys)) {
            expect(defaultAppShortcuts[key], isNotNull);
            expect(defaultAppShortcuts[key]!.isNotEmpty, isTrue);
          }

          final container = ProviderContainer(
            overrides: [
              appLocalizationsProvider.overrideWithValue(strings),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
            ],
          );
          addTearDown(container.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              key: ValueKey<Locale>(lang),
              container: container,
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Scaffold(
                  body: DesktopSettingsView(capabilities: desktopCaps),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final expectedSubtitle = strings.shortcutsCountSummary(
            fmMap.length,
            playerMap.length,
          );
          await tester.scrollUntilVisible(
            find.text(expectedSubtitle),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(find.text(strings.shortcutsSection));
          await tester.pumpAndSettle();
          expect(find.text(expectedSubtitle), findsOneWidget);
          if (lang.languageCode == 'en') {
            expect(
              find.textContaining('18 File Manager · 14 Player'),
              findsOneWidget,
            );
          } else {
            expect(find.textContaining('文件管理 18 项 · 播放器 14 项'), findsOneWidget);
          }

          // Collapsed initially: Mouse Gestures summary should not be visible yet.
          expect(find.text(strings.mouseShortcutsSummary), findsNothing);

          // Expand the Shortcuts card and verify updated Mouse Gestures + all 32 shortcut rows.
          await tester.tap(find.text(strings.shortcutsSection));
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.text(strings.mouseShortcutsSummary),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          final mouseSummaryFinder = find.text(strings.mouseShortcutsSummary);
          expect(mouseSummaryFinder, findsOneWidget);
          final renderedMouseText = tester
              .widget<Text>(mouseSummaryFinder)
              .data!;
          if (lang.languageCode == 'en') {
            expect(
              renderedMouseText,
              allOf(
                contains('Middle-click'),
                contains('Open folder in new tab'),
                contains('Close tab'),
                contains('Esc/Right-click while dragging'),
                contains('Cancel drag'),
              ),
            );
          } else {
            expect(
              renderedMouseText,
              allOf(
                contains('中键'),
                contains('新标签页打开目录'),
                contains('关闭标签页'),
                contains('Esc/右键'),
                contains('取消拖拽'),
              ),
            );
          }

          final shortcutsCardFinder = find.ancestor(
            of: find.text(strings.shortcutsSection),
            matching: find.byType(CollapsibleSettingsCard),
          );
          final shortcutButtons = find.descendant(
            of: shortcutsCardFinder,
            matching: find.byType(OutlinedButton),
          );
          expect(
            shortcutButtons,
            findsNWidgets(fmMap.length + playerMap.length),
          );

          await tester.scrollUntilVisible(
            find.text(strings.shortcutUndo),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text(strings.shortcutUndo), findsOneWidget);
          expect(find.text(strings.shortcutRedo), findsOneWidget);
          expect(find.text('Ctrl+Z'), findsOneWidget);
          expect(find.text('Ctrl+Y'), findsOneWidget);

          if (lang.languageCode == 'en') {
            // Rebind Undo -> Ctrl+U, trigger conflict warning with Redo (Ctrl+Y), then Reset Defaults.
            await tester.ensureVisible(find.text('Ctrl+Z'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Ctrl+Z'));
            await tester.pumpAndSettle();
            expect(find.text(strings.pressNewKeyHint), findsOneWidget);
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyDownEvent(LogicalKeyboardKey.keyU);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.keyU);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
            await tester.pumpAndSettle();
            expect(
              container.read(appSettingsProvider).shortcuts['undo'],
              'Ctrl+U',
            );
            expect(find.text('Ctrl+U'), findsOneWidget);

            // Rebinding Undo to Ctrl+Y warns about conflict with Redo in the File Manager group.
            await tester.tap(find.text('Ctrl+U'));
            await tester.pumpAndSettle();
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyDownEvent(LogicalKeyboardKey.keyY);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.keyY);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
            await tester.pumpAndSettle();
            expect(
              find.text(
                strings.noteIsAlsoAssignedTo('Ctrl+Y', strings.shortcutRedo),
              ),
              findsOneWidget,
            );

            // Reset Defaults restores Ctrl+Z cleanly.
            await tester.scrollUntilVisible(
              find.text(strings.resetShortcuts),
              250,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.ensureVisible(find.text(strings.resetShortcuts));
            await tester.pumpAndSettle();
            await tester.tap(find.text(strings.resetShortcuts));
            await tester.pumpAndSettle();
            expect(
              container.read(appSettingsProvider).shortcuts['undo'],
              'Ctrl+Z',
            );
            expect(
              container.read(appSettingsProvider).shortcuts['redo'],
              'Ctrl+Y',
            );
          }
        }
      },
    );

    testWidgets(
      'DesktopSettingsView shortcuts header and mouse gestures wrap cleanly at narrow widths & high text scales without overflow, and stay hidden when supportsDesktopShortcuts is false',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final desktopCaps = PlatformCapabilities.resolve(
          formFactor: AppFormFactor.desktop,
          platform: TargetPlatform.linux,
        );

        final layoutCases =
            <
              (
                double width,
                double scale,
                Locale lang,
                bool expectNoSubtitleClip,
              )
            >[
              (800, 1.0, const Locale('en'), true),
              (800, 1.0, const Locale('zh'), true),
              (640, 1.25, const Locale('en'), false),
              (640, 1.25, const Locale('zh'), true),
              (800, 1.5, const Locale('en'), false),
              (800, 1.5, const Locale('zh'), true),
              (800, 2.0, const Locale('en'), false),
              (800, 2.0, const Locale('zh'), true),
            ];

        for (final (width, scale, lang, expectNoSubtitleClip) in layoutCases) {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1.0;

          final strings = l10nForLocale(lang);
          final container = ProviderContainer(
            overrides: [
              appLocalizationsProvider.overrideWithValue(strings),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
            ],
          );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              key: ValueKey<String>(
                'settings_layout_${width}_${scale}_${lang.languageCode}',
              ),
              container: container,
              child: MaterialApp(
                theme: AppTheme.light(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: Scaffold(
                  body: DesktopSettingsView(capabilities: desktopCaps),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final subtitleText = strings.shortcutsCountSummary(18, 14);
          await tester.scrollUntilVisible(
            find.text(subtitleText),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();

          final subtitleParagraph = tester.renderObject<RenderParagraph>(
            find.text(subtitleText),
          );
          expect(subtitleParagraph.maxLines, 2);
          if (expectNoSubtitleClip) {
            expect(
              subtitleParagraph.didExceedMaxLines,
              isFalse,
              reason:
                  'shortcutsCountSummary clipped at width=$width scale=$scale lang=${lang.languageCode}',
            );
          }

          await tester.tap(find.text(strings.shortcutsSection));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text(strings.mouseShortcutsSummary),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();

          final mouseParagraph = tester.renderObject<RenderParagraph>(
            find.text(strings.mouseShortcutsSummary),
          );
          expect(
            mouseParagraph.didExceedMaxLines,
            isFalse,
            reason:
                'mouseShortcutsSummary clipped at width=$width scale=$scale lang=${lang.languageCode}',
          );
          expect(tester.takeException(), isNull);
          container.dispose();
        }

        // Verify wide Android tablet capabilities (supportsDesktopShortcuts == false)
        // never render the desktop Shortcuts card or empty 0/0 counts.
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        final tabletCaps = PlatformCapabilities.resolve(
          formFactor: AppFormFactor.desktop,
          platform: TargetPlatform.android,
        );
        expect(tabletCaps.supportsDesktopShortcuts, isFalse);
        final tabletContainer = ProviderContainer(
          overrides: [
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(tabletContainer.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            key: const ValueKey<String>('settings_tablet_no_shortcuts'),
            container: tabletContainer,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: DesktopSettingsView(capabilities: tabletCaps),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Shortcuts & Mouse Controls'), findsNothing);
        expect(find.textContaining('0 File Manager'), findsNothing);
      },
    );
  });
}

class _GatedDeleteFakeRepo extends _ScopedPermissionsFakeRepo {
  _GatedDeleteFakeRepo({required this.deleteGate, super.tree});

  final Completer<void> deleteGate;

  @override
  Future<void> deleteItems({
    required String serverId,
    required String dirPath,
    required List<String> names,
  }) async {
    await deleteGate.future;
    return super.deleteItems(
      serverId: serverId,
      dirPath: dirPath,
      names: names,
    );
  }
}

class _FailingMultiGroupFakeRepo extends _ScopedPermissionsFakeRepo {
  _FailingMultiGroupFakeRepo({super.tree});

  String? failDstDir;

  @override
  Future<List<TransferTask>> transferItemsResolved({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  }) async {
    if (failDstDir != null && dstDir == failDstDir) {
      throw CoreFfiError(
        code: CoreErrorCode.permissionDenied,
        message: 'cannot write to $dstDir',
      );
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
}

class _SlowProbeFakeRepo extends _ScopedPermissionsFakeRepo {
  _SlowProbeFakeRepo({required this.probeGate, super.tree});

  final Completer<void> probeGate;

  @override
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  }) async {
    await probeGate.future;
    return super.probeTransferConflicts(
      srcServerId: srcServerId,
      srcDir: srcDir,
      dstServerId: dstServerId,
      dstDir: dstDir,
      names: names,
    );
  }
}

class _DelayedLocalPermFakeRepo extends _ScopedPermissionsFakeRepo {
  _DelayedLocalPermFakeRepo({
    required this.permGate,
    required this.delayedPaths,
    super.tree,
  });

  final Completer<void> permGate;
  final Set<String> delayedPaths;

  @override
  Future<AccountPermissions> getServerPermissions(
    String serverId, {
    String? path,
  }) async {
    if (serverId == kLocalServerId &&
        path != null &&
        delayedPaths.contains(path)) {
      await permGate.future;
    }
    return super.getServerPermissions(serverId, path: path);
  }
}
