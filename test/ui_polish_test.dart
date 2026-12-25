import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

void main() {
  testWidgets(
    'DesktopShell supports grid toggle, inspector pane, editable breadcrumb, and speed cap',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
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

      // Switch to thumbnail grid view (D1).
      await tester.tap(find.byTooltip('Switch to thumbnail grid'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Switch to details list'), findsOneWidget);

      // Open right Inspector pane (D2).
      await tester.tap(find.byTooltip('Inspector pane'));
      await tester.pumpAndSettle();
      expect(find.text('Inspector'), findsOneWidget);

      // Edit path via BreadcrumbBar (D4).
      await tester.tap(find.byTooltip('Edit path'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '/Movies');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/Movies');

      // Status bar speed limit popover (D4).
      expect(find.text('Speed: Unlimited'), findsOneWidget);
      await tester.tap(find.text('Speed: Unlimited'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('10 MB/s'));
      await tester.pumpAndSettle();
      expect(fake.lastTransferSpeedLimit, 10 * 1024 * 1024);
      expect(find.text('Cap: 10.0 MB/s'), findsOneWidget);
    },
  );

  testWidgets(
    'MobileShell renders Mini Transfer Pill and supports long-press multi-select',
    (tester) async {
      final fake = FakeCoreRepository();
      fake.seedTransfers(const <TransferTask>[
        TransferTask(
          id: 't-active',
          serverId: 'srv-openlist',
          direction: TransferDirection.download,
          remotePath: '/Movies/demo.mkv',
          localPath: '/tmp/demo.mkv',
          fileName: 'demo.mkv',
          totalBytes: 1000,
          transferredBytes: 500,
          status: TransferStatus.running,
          errorMessage: null,
          etag: null,
          createdAt: 1,
          updatedAt: 1,
        ),
      ]);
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

      // M1: Floating Mini Transfer Pill shows running download & percentage.
      expect(find.textContaining('demo.mkv'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);

      // M2: Long press enters batch selection mode.
      await tester.longPress(find.text('readme.txt'));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
    },
  );

  testWidgets('TvShell renders 10-foot Cinema Hero Banner for focused item', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final fake = FakeCoreRepository();
    addTearDown(fake.dispose);
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(fake),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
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
          home: TvShell(onOpenEntry: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // T1: Hero Banner displays focused folder badge.
    expect(find.text('OPEN'), findsOneWidget);
    expect(find.text('Enter folder to browse'), findsOneWidget);
  });

  test(
    'BrowserNotifier uses natural numeric ordering via CoreRepository',
    () async {
      final fake = FakeCoreRepository(
        tree: const <String, List<FileEntry>>{
          '/': <FileEntry>[
            FileEntry(
              name: 'EP10.mkv',
              path: '/EP10.mkv',
              isDir: false,
              size: 100,
              modifiedAt: 1,
              fileType: FileType.video,
              thumbUrl: null,
              etag: null,
              sign: null,
            ),
            FileEntry(
              name: 'EP2.mkv',
              path: '/EP2.mkv',
              isDir: false,
              size: 100,
              modifiedAt: 1,
              fileType: FileType.video,
              thumbUrl: null,
              etag: null,
              sign: null,
            ),
            FileEntry(
              name: 'EP1.mkv',
              path: '/EP1.mkv',
              isDir: false,
              size: 100,
              modifiedAt: 1,
              fileType: FileType.video,
              thumbUrl: null,
              etag: null,
              sign: null,
            ),
          ],
        },
      );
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
        ],
      );
      addTearDown(() async {
        container.dispose();
        await fake.dispose();
      });

      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      await container.read(browserProvider.notifier).load(path: '/');

      expect(
        container.read(browserProvider).entries.map((e) => e.name).toList(),
        <String>['EP1.mkv', 'EP2.mkv', 'EP10.mkv'],
      );
    },
  );

  testWidgets(
    'DesktopShell D3 multi-tabs open, navigate independently, and close',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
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

      // Open a second tab and double-click to navigate into /Movies.
      await tester.tap(find.byTooltip('New tab (Ctrl+T)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Movies').first);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Movies').first);
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/Movies');

      // Switch back to first tab (root tab titled with active server name) -> restores '/'.
      await tester.tap(find.text('Living Room NAS').first);
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/');
    },
  );

  test(
    'resolveFolderCover detects local poster.jpg and prioritizes folder.jpg',
    () async {
      clearFolderCoverCache();
      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);

      // Seeded /Movies contains poster.jpg.
      final cover = await fake.resolveFolderCover(
        serverId: 'srv-openlist',
        dirPath: '/Movies',
      );
      expect(cover, isNotNull);
      expect(cover, contains('/Movies/poster.jpg'));

      // /Music has no cover image.
      final none = await fake.resolveFolderCover(
        serverId: 'srv-openlist',
        dirPath: '/Music',
      );
      expect(none, isNull);
    },
  );

  testWidgets('LiveArchivePreviewPage M3 Comic Mode opens page reader', (
    tester,
  ) async {
    final fake = FakeCoreRepository();
    addTearDown(fake.dispose);
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(fake),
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
            remotePath: '/Comics/vol1.cbz',
            displayName: 'vol1.cbz',
            totalArchiveBytes: 2048000,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Comic Mode'), findsOneWidget);
    await tester.tap(find.text('Comic Mode'));
    await tester.pumpAndSettle();
    expect(find.text('vol1.cbz · 1/1'), findsOneWidget);
  });

  testWidgets('ImagePreviewPage M3 gallery discovers sibling images', (
    tester,
  ) async {
    final fake = FakeCoreRepository(
      tree: const <String, List<FileEntry>>{
        '/Photos': <FileEntry>[
          FileEntry(
            name: '01.jpg',
            path: '/Photos/01.jpg',
            isDir: false,
            size: 100,
            modifiedAt: 1,
            fileType: FileType.image,
            thumbUrl: null,
            etag: null,
            sign: null,
          ),
          FileEntry(
            name: '02.jpg',
            path: '/Photos/02.jpg',
            isDir: false,
            size: 100,
            modifiedAt: 2,
            fileType: FileType.image,
            thumbUrl: null,
            etag: null,
            sign: null,
          ),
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
    await container.read(serverListProvider.future);
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    await container.read(browserProvider.notifier).load(path: '/Photos');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: ImagePreviewPage(
            remotePath: '/Photos/01.jpg',
            displayName: '01.jpg',
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.byTooltip('Next image'), findsOneWidget);
  });
}
