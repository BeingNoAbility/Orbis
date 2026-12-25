import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_files_home.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/widgets/openlist_2fa_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/storage_capacity_bar.dart';
import 'package:orbis/features/servers/site_connection_form.dart';
import 'package:orbis/features/settings/mobile_settings_view.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

class _FixedAllFilesPermissionNotifier extends AllFilesPermissionNotifier {
  _FixedAllFilesPermissionNotifier(this._granted);
  final bool _granted;

  @override
  Future<bool> build() async => _granted;
}

ServerConfig _site(
  String id,
  String name, {
  ServerType type = ServerType.openList,
}) {
  return ServerConfig(
    id: id,
    name: name,
    serverType: type,
    baseUrl: 'https://$id.example.com',
    username: 'admin',
    password: 'secret',
    rootPath: '/',
    allowInsecureTls: false,
    maxConcurrency: 4,
    createdAt: 1700000000000,
    updatedAt: 1700000000000,
  );
}

void main() {
  group('LocalPathBoundary (Android root clamping & breadcrumbs)', () {
    const androidRoots = <LocalRootEntry>[
      LocalRootEntry(
        name: 'Internal Storage',
        path: '/storage/emulated/0',
        kind: 'drive',
      ),
      LocalRootEntry(
        name: 'Download',
        path: '/storage/emulated/0/Download',
        kind: 'downloads',
      ),
      LocalRootEntry(
        name: '1234-ABCD',
        path: '/storage/1234-ABCD',
        kind: 'volume',
      ),
    ];

    test('clamps Android internal storage at /storage/emulated/0 and never enters /storage/emulated', () {
      expect(
        isAtEffectiveRootPath(
          serverId: kLocalServerId,
          currentPath: '/storage/emulated/0',
          localRoots: androidRoots,
          isAndroid: true,
        ),
        isTrue,
      );
      expect(
        resolveSafeParentPath(
          serverId: kLocalServerId,
          currentPath: '/storage/emulated/0',
          localRoots: androidRoots,
          isAndroid: true,
        ),
        isNull,
      );
      expect(
        resolveSafeParentPath(
          serverId: kLocalServerId,
          currentPath: '/storage/emulated/0/Download/Orbis',
          localRoots: androidRoots,
          isAndroid: true,
        ),
        '/storage/emulated/0/Download',
      );
      expect(
        resolveSafeParentPath(
          serverId: kLocalServerId,
          currentPath: '/storage/emulated/0/Download',
          localRoots: androidRoots,
          isAndroid: true,
        ),
        '/storage/emulated/0',
      );
      // External SD card volume clamps at /storage/1234-ABCD (never /storage).
      expect(
        resolveSafeParentPath(
          serverId: kLocalServerId,
          currentPath: '/storage/1234-ABCD',
          localRoots: androidRoots,
          isAndroid: true,
        ),
        isNull,
      );
      expect(
        resolveSafeParentPath(
          serverId: kLocalServerId,
          currentPath: '/storage/1234-ABCD/Movies',
          localRoots: androidRoots,
          isAndroid: true,
        ),
        '/storage/1234-ABCD',
      );
    });

    test(
      'decomposes Android breadcrumbs cleanly without storage/emulated/0 noise',
      () {
        final parts = resolveBreadcrumbParts(
          serverId: kLocalServerId,
          currentPath: '/storage/emulated/0/Download/Orbis',
          localRoots: androidRoots,
          isAndroid: true,
          l10n: l10nForLocale(const Locale('zh')),
        );
        expect(parts.rootPath, '/storage/emulated/0');
        expect(parts.rootLabel, '本机内部存储');
        expect(parts.relativeSegments, <String>['Download', 'Orbis']);
        expect(
          joinBreadcrumbTarget(parts.rootPath, <String>['Download']),
          '/storage/emulated/0/Download',
        );

        // Desktop local storage keeps `/` root semantics unchanged.
        expect(
          resolveSafeParentPath(
            serverId: kLocalServerId,
            currentPath: '/home/user',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ),
          '/home',
        );
      },
    );
  });

  group('Mobile Files Home, Swipe-Back, Tap-Tab-to-Home & Capacity', () {
    testWidgets(
      'Zero-site Mobile Files Home shows Local Storage + Add First Site, and back from Android local storage returns to Home (never /storage/emulated)',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository(
          servers: const <ServerConfig>[],
          tree: const <String, List<FileEntry>>{
            '/storage/emulated/0': <FileEntry>[
              FileEntry(
                name: 'Download',
                path: '/storage/emulated/0/Download',
                isDir: true,
                size: 0,
                modifiedAt: 0,
                fileType: FileType.directory,
              ),
            ],
            '/storage/emulated/0/Download': <FileEntry>[
              FileEntry(
                name: 'note.txt',
                path: '/storage/emulated/0/Download/note.txt',
                isDir: false,
                size: 128,
                modifiedAt: 0,
                fileType: FileType.text,
              ),
            ],
          },
        );
        repo.storageSpaces['$kLocalServerId::/storage/emulated/0'] =
            const StorageSpaceInfo(
              totalBytes: 256 * 1024 * 1024 * 1024,
              usedBytes: 128 * 1024 * 1024 * 1024,
              freeBytes: 128 * 1024 * 1024 * 1024,
              isAggregated: false,
              mountCount: 1,
            );
        addTearDown(repo.dispose);

        const androidRoots = <LocalRootEntry>[
          LocalRootEntry(
            name: 'Internal Storage',
            path: '/storage/emulated/0',
            kind: 'drive',
          ),
          LocalRootEntry(
            name: 'Download',
            path: '/storage/emulated/0/Download',
            kind: 'downloads',
          ),
        ];

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            isAndroidHostProvider.overrideWithValue(true),
            localRootsProvider.overrideWithValue(androidRoots),
            allFilesPermissionProvider.overrideWith(
              () => _FixedAllFilesPermissionNotifier(true),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);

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

        // Files Home shows BOTH Local Storage (with capacity bar) AND "添加第一个站点"!
        expect(find.byType(MobileFilesHomeView), findsOneWidget);
        expect(find.text('本机内部存储'), findsOneWidget);
        expect(find.byType(StorageCapacityBar), findsOneWidget);
        expect(find.text('添加第一个站点'), findsOneWidget);

        // Tap Internal Storage -> enters `/storage/emulated/0` (at logical root: no breadcrumb noise).
        await tester.tap(find.text('本机内部存储'));
        await tester.pumpAndSettle();
        expect(find.byType(MobileFilesHomeView), findsNothing);
        expect(container.read(browserProvider).path, '/storage/emulated/0');
        expect(find.text('emulated'), findsNothing);

        // Enter `/storage/emulated/0/Download` -> breadcrumb shows `本机内部存储` > `Download`.
        await tester.tap(find.text('Download'));
        await tester.pumpAndSettle();
        expect(
          container.read(browserProvider).path,
          '/storage/emulated/0/Download',
        );
        expect(find.text('note.txt'), findsOneWidget);
        expect(find.text('emulated'), findsNothing);

        // First system back -> goes up to `/storage/emulated/0`.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/storage/emulated/0');
        expect(find.byType(MobileFilesHomeView), findsNothing);

        // Second system back -> returns directly to Files Home (NEVER `/storage/emulated`, even with 0 sites!).
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(MobileFilesHomeView), findsOneWidget);
        expect(container.read(browserProvider).path, '/storage/emulated/0');
      },
    );

    testWidgets(
      'Mobile Files Home supports site reorder, bottom Files tab quick-return, no Manage Sites, and OpenList capacity bar',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository(
          servers: <ServerConfig>[
            _site('s1', 'Alpha OpenList'),
            _site('s2', 'Beta WebDAV', type: ServerType.webDav),
          ],
        );
        repo.storageSpaces['s1::/'] = const StorageSpaceInfo(
          totalBytes: 2 * 1024 * 1024 * 1024 * 1024,
          usedBytes: 512 * 1024 * 1024 * 1024,
          freeBytes: 1536 * 1024 * 1024 * 1024,
          isAggregated: true,
          mountCount: 2,
        );
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            allFilesPermissionProvider.overrideWith(
              () => _FixedAllFilesPermissionNotifier(true),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);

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

        // Both sites + OpenList aggregated capacity bar are visible on Home.
        expect(find.byType(MobileFilesHomeView), findsOneWidget);
        expect(find.text('Alpha OpenList'), findsOneWidget);
        expect(find.text('Beta WebDAV'), findsOneWidget);
        expect(find.byType(StorageCapacityBar), findsOneWidget);
        expect(find.textContaining('2 个存储'), findsOneWidget);

        // Toggle Reorder mode -> move Beta WebDAV up -> persisted in Rust order!
        await tester.tap(find.text('排序'));
        await tester.pumpAndSettle();
        expect(find.text('完成'), findsOneWidget);
        await tester.tap(find.byTooltip('上移').last);
        await tester.pumpAndSettle();
        expect(
          container.read(serverListProvider).value!.map((s) => s.id).toList(),
          <String>['s2', 's1'],
        );
        expect(repo.reorderCalls.last, <String>['s2', 's1']);
        await tester.tap(find.text('完成'));
        await tester.pumpAndSettle();

        // Enter Alpha OpenList -> enter /Movies -> tap bottom "文件" tab -> instantly back on Files Home!
        await tester.tap(find.text('Alpha OpenList'));
        await tester.pumpAndSettle();
        expect(find.byType(MobileFilesHomeView), findsNothing);
        await tester.tap(find.text('Movies'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');

        // Top-left dropdown keeps "添加站点" and removes "管理站点…".
        await tester.tap(find.byType(OrbisStorageSelector));
        await tester.pumpAndSettle();
        expect(find.text('添加站点'), findsOneWidget);
        expect(find.text('管理站点…'), findsNothing);
        // Dismiss dropdown by tapping outside.
        await tester.tapAt(const Offset(360, 400));
        await tester.pumpAndSettle();

        // Tap bottom NavigationBar "文件" -> immediately jumps back to Files Home!
        await tester.tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('文件'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MobileFilesHomeView), findsOneWidget);
      },
    );

    testWidgets(
      'Specific startup location boots directly into target directory and resets cleanly when site is deleted',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                startupLocationMode: StartupLocationMode.specific,
                startupServerId: 'srv-openlist',
                startupPath: '/Movies',
              ),
            ),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);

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

        // Directly opened on `/Movies` inside `srv-openlist` instead of Files Home!
        expect(find.byType(MobileFilesHomeView), findsNothing);
        expect(container.read(activeServerIdProvider), 'srv-openlist');
        expect(container.read(browserProvider).path, '/Movies');
        expect(find.text('demo.mkv'), findsOneWidget);

        // Deleting the pinned startup site automatically resets startup mode back to Files Home.
        await container
            .read(serverListProvider.notifier)
            .remove('srv-openlist');
        await tester.pumpAndSettle();
        expect(
          container.read(appSettingsProvider).startupLocationMode,
          StartupLocationMode.home,
        );
        expect(container.read(appSettingsProvider).startupServerId, isNull);
        expect(find.byType(MobileFilesHomeView), findsOneWidget);
      },
    );

    testWidgets('MobileSettingsView exposes Startup Location selector', (
      tester,
    ) async {
      final repo = FakeCoreRepository();
      addTearDown(repo.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('zh')),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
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

      expect(find.text('启动默认位置'), findsOneWidget);
      expect(find.text('文件首页（推荐）'), findsOneWidget);
      await tester.tap(find.text('启动默认位置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('上次访问的位置'));
      await tester.pumpAndSettle();
      expect(
        container.read(appSettingsProvider).startupLocationMode,
        StartupLocationMode.lastVisited,
      );
    });
  });

  group('OpenList 2FA Form & Runtime Dialog', () {
    testWidgets(
      'SiteConnectionForm reveals 6-digit 2FA input on [TWO_FACTOR_REQUIRED], verifies, and persists JWT on Save',
      (tester) async {
        final repo = FakeCoreRepository(servers: const <ServerConfig>[])
          ..testConnectionRequires2fa = true
          ..expected2faCode = '123456';
        addTearDown(repo.dispose);
        final vault = MemorySecretStore();

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(vault),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);

        ServerConfig? saved;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: SiteConnectionForm(onSaved: (cfg) => saved = cfg),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Fill URL, username, password -> tap Test Connection -> 2FA code input appears!
        final fields = find.byType(TextField);
        await tester.enterText(fields.at(1), 'https://openlist.example.com');
        await tester.enterText(fields.at(2), 'admin');
        await tester.enterText(fields.at(3), 'pw');
        await tester.tap(find.text('测试连接'));
        await tester.pumpAndSettle();

        expect(find.text('2FA 动态验证码'), findsOneWidget);

        // Enter 6-digit OTP -> Test Connection succeeds & caches verified JWT!
        await tester.enterText(
          find.widgetWithText(TextField, '2FA 动态验证码'),
          '123456',
        );
        await tester.ensureVisible(find.text('测试连接'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('测试连接'));
        await tester.pumpAndSettle();
        expect(find.textContaining('连接成功'), findsOneWidget);

        // Save immediately persists the verified JWT into OS Keychain & Rust RAM!
        await tester.ensureVisible(find.text('保存'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(saved, isNotNull);
        expect(await vault.readAuthToken(saved!.id), 'jwt-verified-123456');
        expect(repo.serverAuthTokens[saved!.id], 'jwt-verified-123456');
      },
    );

    testWidgets(
      'MobileShell opens OpenList2faDialog on [TWO_FACTOR_REQUIRED], verifies 6-digit code, persists JWT, and reloads entries',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository()
          ..serversRequiring2fa.add('srv-openlist')
          ..expected2faCode = '654321';
        addTearDown(repo.dispose);
        final vault = MemorySecretStore();

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(vault),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: MobileShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap site on Files Home -> server responds [TWO_FACTOR_REQUIRED] -> dialog pops up!
        await tester.tap(find.text('Living Room NAS'));
        await tester.pumpAndSettle();
        expect(find.byType(OpenList2faDialog), findsOneWidget);

        final dialogVerifyButton = find.descendant(
          of: find.byType(OpenList2faDialog),
          matching: find.text('验证并登录'),
        );
        final dialogOtpField = find.descendant(
          of: find.byType(OpenList2faDialog),
          matching: find.byType(TextField),
        );

        // Wrong code shows inline error and keeps dialog open.
        await tester.ensureVisible(dialogOtpField);
        await tester.pumpAndSettle();
        await tester.enterText(dialogOtpField, '000000');
        await tester.ensureVisible(dialogVerifyButton);
        await tester.pumpAndSettle();
        await tester.tap(dialogVerifyButton);
        await tester.pumpAndSettle();
        expect(find.byType(OpenList2faDialog), findsOneWidget);
        expect(find.textContaining('验证码错误'), findsOneWidget);

        // Valid code verifies, persists JWT in Keychain, closes dialog, and reloads folder!
        await tester.ensureVisible(dialogOtpField);
        await tester.pumpAndSettle();
        await tester.enterText(dialogOtpField, '654321');
        await tester.ensureVisible(dialogVerifyButton);
        await tester.pumpAndSettle();
        await tester.tap(dialogVerifyButton);
        await tester.pumpAndSettle();

        expect(find.byType(OpenList2faDialog), findsNothing);
        expect(
          await vault.readAuthToken('srv-openlist'),
          'jwt-srv-openlist-654321',
        );
        expect(find.text('Movies'), findsOneWidget);
      },
    );
  });
}
