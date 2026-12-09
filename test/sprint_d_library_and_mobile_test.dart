import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

FileEntry _entry(String path, FileType type) => FileEntry(
  name: path.split('/').last,
  path: path,
  isDir: type == FileType.directory,
  size: type == FileType.directory ? 0 : 2048,
  modifiedAt: 0,
  fileType: type,
);

void main() {
  test(
    'LibraryNotifier persists favorites and respects historyEnabled toggle',
    () {
      final storage = MemoryLibraryStorage();
      final container = ProviderContainer(
        overrides: [libraryStorageProvider.overrideWithValue(storage)],
      );
      addTearDown(container.dispose);

      final notifier = container.read(libraryProvider.notifier);
      final movie = _entry('/Movies/Interstellar.mkv', FileType.video);
      final folder = _entry('/Movies', FileType.directory);

      notifier.toggleFavorite(serverId: 'srv-1', entry: folder);
      expect(
        container.read(libraryProvider).isFavorite('srv-1', '/Movies'),
        isTrue,
      );

      notifier.recordVisit(serverId: 'srv-1', entry: movie);
      expect(container.read(libraryProvider).history.length, 1);

      // Disable history recording -> new visits are ignored.
      notifier.setHistoryEnabled(false);
      notifier.recordVisit(
        serverId: 'srv-1',
        entry: _entry('/Movies/Second.mkv', FileType.video),
      );
      expect(container.read(libraryProvider).history.length, 1);

      notifier.clearHistory();
      expect(container.read(libraryProvider).history, isEmpty);
    },
  );

  testWidgets(
    'MobileShell renders 4-tab dock, poster grid toggle, and Library tab with favorites & history',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository();
      final storage = MemoryLibraryStorage();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          libraryStorageProvider.overrideWithValue(storage),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          initialAppSettingsProvider.overrideWithValue(
            const AppSettingsState(
              startupLocationMode: StartupLocationMode.lastVisited,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      container
          .read(libraryProvider.notifier)
          .recordVisit(
            serverId: 'srv-openlist',
            entry: _entry('/Movies/Demo.mkv', FileType.video),
          );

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

      // 4-tab NavigationBar
      expect(find.text('Files'), findsWidgets);
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('Transfers'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);

      // Toggle 2-column poster grid, then pin Movies via action sheet.
      await tester.tap(find.byTooltip('Switch to thumbnail grid'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Switch to details list'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Pin to Quick Access'));
      await tester.pumpAndSettle();

      // Switch to Library tab -> segmented pill shows Favorites & Recent History.
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Favorites'), findsOneWidget);
      expect(find.text('Movies'), findsOneWidget);
      await tester.tap(find.textContaining('Recent History'));
      await tester.pumpAndSettle();
      expect(find.text('Demo.mkv'), findsOneWidget);
    },
  );

  testWidgets('SettingsPage toggles historyEnabled off cleanly', (
    tester,
  ) async {
    final repo = FakeCoreRepository();
    final storage = MemoryLibraryStorage();
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        libraryStorageProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: AppTheme.light(), home: const SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(container.read(libraryProvider).historyEnabled, isTrue);
    await tester.scrollUntilVisible(
      find.text('Save Browsing & Playback History'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Save Browsing & Playback History'));
    await tester.pumpAndSettle();
    expect(container.read(libraryProvider).historyEnabled, isFalse);
  });
}
