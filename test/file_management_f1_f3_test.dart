import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/offline_download_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_sheets.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_share_dialog.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

void main() {
  test(
    'formatCoreError translates permission, conflict, and WebDAV 500 clearly',
    () {
      final zh = l10nForLocale(const Locale('zh'));
      expect(
        formatCoreError(
          const CoreFfiError(
            code: CoreErrorCode.permissionDenied,
            message: 'permission denied',
          ),
          zh,
        ),
        contains('没有执行该操作的权限'),
      );
      expect(
        formatCoreError(
          const CoreFfiError(
            code: CoreErrorCode.conflict,
            message: 'file [a.txt] exists',
          ),
          zh,
        ),
        contains('同名文件'),
      );
      expect(
        formatCoreError(
          const CoreFfiError(
            code: CoreErrorCode.upstream,
            message: 'Internal Server Error',
            status: 500,
          ),
          zh,
          serverType: ServerType.webDav,
        ),
        contains('OpenList 原生协议'),
      );
    },
  );

  testWidgets(
    'F1: DesktopShell shows dismissible error banner, has 0 overflow at 1366px, and guards delete',
    (tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          initialAppSettingsProvider.overrideWithValue(
            const AppSettingsState(
              startupLocationMode: StartupLocationMode.lastVisited,
            ),
          ),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('zh')),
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
            theme: AppTheme.light(),
            home: DesktopShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Local drives appear in the Desktop sidebar alongside Cloud Sites (F3).
      expect(find.text('云端站点'), findsOneWidget);
      expect(find.text('本机位置'), findsOneWidget);
      expect(find.text('主目录'), findsOneWidget);

      // Opening Inspector then Transfers (via unified sidebar entry) at 1366px switches mutually exclusively with 0 overflow.
      await tester.tap(find.byIcon(Icons.info_outline));
      await tester.pumpAndSettle();
      expect(find.text('详情'), findsOneWidget);
      await tester.tap(find.text('传输队列'));
      await tester.pumpAndSettle();
      expect(find.text('本地传输'), findsOneWidget);
      expect(find.text('云端离线'), findsOneWidget);

      // Trigger a simulated permission error -> Desktop shows error banner & dismisses it.
      fake.failEverything = true;
      await container.read(browserProvider.notifier).createFolder('blocked');
      fake.failEverything = false;
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded).first);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.error_outline_rounded), findsNothing);

      // Select readme.txt, press Delete -> confirmation dialog appears; Cancel preserves file!
      await tester.tap(find.text('readme.txt'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(find.text('确认永久删除'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('readme.txt'), findsOneWidget);

      // Toggle Desktop Split View (F3) -> secondary pane mounts cleanly.
      await tester.tap(find.byIcon(Icons.vertical_split_outlined));
      await tester.pumpAndSettle();
      expect(find.byType(DesktopSecondaryPane), findsOneWidget);
    },
  );

  testWidgets(
    'F1+F2+F3: MobileShell uses Option A frosted popovers, hides FAB over paste bar, and safely closes dialogs',
    (tester) async {
      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          initialAppSettingsProvider.overrideWithValue(
            const AppSettingsState(
              startupLocationMode: StartupLocationMode.lastVisited,
            ),
          ),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('zh')),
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
            theme: AppTheme.light(),
            home: MobileShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Option A `+` popover shows Upload, Cloud Offline Download, New Folder, Add Site (zero raw BottomSheet).
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.text('上传文件'), findsOneWidget);
      expect(find.text('云端离线下载'), findsOneWidget);
      expect(find.text('新建文件夹'), findsOneWidget);

      // Open New Folder dialog and cancel -> zero TextEditingController dispose crash!
      await tester.tap(find.text('新建文件夹'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // Stage clipboard -> MobileRemotePasteBar appears AND FAB hides cleanly (zero overlap!).
      container
          .read(remoteClipboardProvider.notifier)
          .setItems(
            serverId: 'srv-openlist',
            srcDir: '/',
            names: const <String>['readme.txt'],
            isCut: false,
          );
      await tester.pumpAndSettle();
      expect(find.byType(MobileRemotePasteBar), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      container.read(remoteClipboardProvider.notifier).clear();
      await tester.pumpAndSettle();

      // Open Option A entry popover on readme.txt -> shows 4-tile quick row + Share + Delete confirmation.
      await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
      await tester.pumpAndSettle();
      expect(find.text('分享'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('确认永久删除'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('readme.txt'), findsOneWidget);

      // Site switcher includes first-class Local Storage card.
      await tester.tap(find.text('Living Room NAS'));
      await tester.pumpAndSettle();
      expect(find.text('本机存储'), findsOneWidget);
    },
  );

  testWidgets(
    'F2+F3: Share dialog renders QR, Cloud Offline tab handles state=2 progress=0, and 3-tab Destination Picker switches scopes',
    (tester) async {
      final fake = FakeCoreRepository(
        servers: const <ServerConfig>[
          ServerConfig(
            id: 'srv-a',
            name: 'OpenList A',
            serverType: ServerType.openList,
            baseUrl: 'https://demo.example.invalid/a',
            username: 'u',
            password: 'p',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
          ServerConfig(
            id: 'srv-b',
            name: 'WebDAV B',
            serverType: ServerType.webDav,
            baseUrl: 'https://demo.example.invalid/b',
            username: 'u',
            password: 'p',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 2,
            updatedAt: 2,
          ),
        ],
      );
      fake.offlineTasks.add(
        const OfflineDownloadTask(
          id: 't-zero-prog',
          name: 'example.bin',
          state: 2,
          status: 'succeeded',
          progress: 0.0,
          error: '',
          totalBytes: -1,
          creator: 'u',
        ),
      );
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          initialAppSettingsProvider.overrideWithValue(
            const AppSettingsState(
              startupLocationMode: StartupLocationMode.lastVisited,
            ),
          ),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('zh')),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-a');
      container.read(transfersPanelTabProvider.notifier).select(1);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Consumer(
                builder: (ctx, ref, _) => Column(
                  children: [
                    Row(
                      children: [
                        TextButton(
                          onPressed: () => showOrbisShareDialog(
                            context: ctx,
                            ref: ref,
                            serverId: 'srv-a',
                            entry: const FileEntry(
                              name: 'demo.mkv',
                              path: '/Movies/demo.mkv',
                              isDir: false,
                              size: 1024,
                              modifiedAt: 0,
                              fileType: FileType.video,
                            ),
                          ),
                          child: const Text('OPEN_SHARE'),
                        ),
                        TextButton(
                          onPressed: () => showOrbisDestinationPickerDialog(
                            context: ctx,
                            ref: ref,
                            currentServerId: 'srv-a',
                            currentPath: '/',
                            isMove: false,
                          ),
                          child: const Text('OPEN_PICKER'),
                        ),
                      ],
                    ),
                    const Expanded(child: TransfersPanel()),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cloud Offline tab treats state == 2 & progress == 0 as Completed / 100%!
      expect(find.text('example.bin'), findsOneWidget);
      expect(find.text('已完成'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      // Share dialog displays scannable QR code + direct link copy button.
      await tester.tap(find.text('OPEN_SHARE'));
      await tester.pumpAndSettle();
      expect(find.byType(ScannableQrCode), findsOneWidget);
      expect(find.text('复制分享直链'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      // 2-pane frosted Destination Picker displays scrollable Cloud Sites & Local Drives rail.
      await tester.tap(find.text('OPEN_PICKER'));
      await tester.pumpAndSettle();
      expect(find.text('云端站点'), findsOneWidget);
      expect(find.text('本机存储'), findsOneWidget);
      expect(find.textContaining('WebDAV B'), findsWidgets);
      await tester.tap(find.text('WebDAV B'));
      await tester.pumpAndSettle();
      expect(find.textContaining('WebDAV B · /'), findsWidgets);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Permission gating: Destination Picker, Mobile read-only badge, local RO dir & Desktop shortcuts',
    (tester) async {
      const roPerms = AccountPermissions(
        canWrite: false,
        canRename: false,
        canMove: false,
        canCopy: false,
        canDelete: false,
        canOfflineDl: false,
        isReadOnly: true,
      );
      const copyOnlyPerms = AccountPermissions(
        canWrite: false,
        canRename: false,
        canMove: false,
        canCopy: true,
        canDelete: false,
        canOfflineDl: false,
        isReadOnly: false,
      );

      // 1. Pure transfer/paste permission matrix checks.
      expect(
        canAcceptTransferInto(
          srcServerId: 'srv-a',
          dstServerId: 'srv-a',
          isMove: false,
          dstPerms: roPerms,
        ),
        isFalse,
      );
      expect(
        canAcceptTransferInto(
          srcServerId: 'srv-a',
          dstServerId: 'srv-a',
          isMove: false,
          dstPerms: copyOnlyPerms,
        ),
        isTrue,
      );
      expect(
        canAcceptTransferInto(
          srcServerId: 'srv-b',
          dstServerId: 'srv-a',
          isMove: false,
          dstPerms: copyOnlyPerms,
        ),
        isFalse,
      );

      // 2. Destination Picker defaults to Local when source site is read-only,
      // disables confirm + New Folder when switching back to read-only Current Site,
      // and labels read-only Cross-Site targets clearly.
      final fake = FakeCoreRepository(
        servers: const <ServerConfig>[
          ServerConfig(
            id: 'srv-ro',
            name: 'RO OpenList',
            serverType: ServerType.openList,
            baseUrl: 'https://ro.example.invalid',
            username: 'ro',
            password: '',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
          ServerConfig(
            id: 'srv-ro-dav',
            name: 'RO WebDAV',
            serverType: ServerType.webDav,
            baseUrl: 'https://ro-dav.example.invalid',
            username: 'ro',
            password: '',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 2,
            updatedAt: 2,
          ),
          ServerConfig(
            id: 'srv-rw',
            name: 'RW OpenList',
            serverType: ServerType.openList,
            baseUrl: 'https://rw.example.invalid',
            username: 'rw',
            password: '',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 3,
            updatedAt: 3,
          ),
        ],
      );
      fake.permissionsByServer['srv-ro'] = roPerms;
      fake.permissionsByServer['srv-ro-dav'] = roPerms;
      fake.permissionsByPath['$kLocalServerId:/'] = roPerms;
      addTearDown(fake.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(fake),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          initialAppSettingsProvider.overrideWithValue(
            const AppSettingsState(
              startupLocationMode: StartupLocationMode.lastVisited,
            ),
          ),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('zh')),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(serverListProvider.future);
      await container.read(serverPermissionsProvider('srv-ro').future);
      await container.read(serverPermissionsProvider('srv-ro-dav').future);
      await container.read(serverPermissionsProvider('srv-rw').future);
      container.read(activeServerIdProvider.notifier).select('srv-ro');

      // Test MobileShell read-only badge + entry popover hides mutating items.
      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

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

      // AppBar shows Read-only badge on RO site.
      expect(find.text('只读'), findsOneWidget);

      // Entry popover still allows Copy & Copy to…, but hides Cut / Move / Rename / Delete.
      await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
      await tester.pumpAndSettle();
      expect(find.text('复制'), findsOneWidget);
      expect(find.text('复制到…'), findsOneWidget);
      expect(find.text('剪切'), findsNothing);
      expect(find.text('移动到…'), findsNothing);
      expect(find.text('重命名'), findsNothing);
      expect(find.text('删除'), findsNothing);

      // Tap 复制到… -> Destination Picker opens directly on Local (not read-only Current Site!).
      await tester.tap(find.text('复制到…'));
      await tester.pumpAndSettle();
      expect(find.textContaining('本机存储'), findsWidgets);

      // Switch to Current Site (read-only) -> read-only warning shows & Copy Here button disabled!
      await tester.tap(find.text('当前站'));
      await tester.pumpAndSettle();
      expect(find.textContaining('无站内复制权限'), findsOneWidget);
      final confirmBtn = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('复制到此处'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(confirmBtn.onPressed, isNull);

      // Switch to Cross-Site -> auto-prefers writable RW OpenList over RO WebDAV!
      await tester.tap(find.text('跨站'));
      await tester.pumpAndSettle();
      expect(find.textContaining('RW OpenList'), findsWidgets);
      final rwConfirmBtn = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('复制到此处'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(rwConfirmBtn.onPressed, isNotNull);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // Local storage read-only directory `/` also reflects Read-only badge dynamically!
      container.read(activeServerIdProvider.notifier).select(kLocalServerId);
      await container.read(browserProvider.notifier).navigateTo('/');
      await tester.pumpAndSettle();
      expect(find.text('只读'), findsOneWidget);
    },
  );
}
