import 'package:orbis/core/providers/browser_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/app.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

/// Wraps [child] in the same providers/theme the real app uses.
Widget _harness(
  FakeCoreRepository repository, {
  required Widget child,
  AppFormFactor? formFactor,
}) {
  return ProviderScope(
    overrides: [
      coreRepositoryProvider.overrideWithValue(repository),
      secretStoreProvider.overrideWithValue(MemorySecretStore()),
      formFactorOverrideProvider.overrideWithValue(formFactor),
    ],
    child: MaterialApp(theme: AppTheme.light(), home: child),
  );
}

void main() {
  late FakeCoreRepository repository;

  setUp(() {
    repository = FakeCoreRepository();
  });

  tearDown(() async {
    await repository.dispose();
  });

  testWidgets(
    'DesktopShell renders sidebar, breadcrumbs, files and drawer toggle',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repository),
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

      // Sidebar + Breadcrumb root crumb both display the active site name.
      expect(find.text('Orbis'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(DesktopSiteSidebar),
          matching: find.text('Living Room NAS'),
        ),
        findsOneWidget,
      );
      expect(find.text('Add site'), findsOneWidget);

      // File rows
      expect(find.text('Movies'), findsWidgets);
      expect(find.text('Music'), findsWidgets);
      expect(find.text('readme.txt'), findsOneWidget);

      // Sortable table header
      expect(find.text('Name'), findsOneWidget);
      expect(find.text('Size'), findsOneWidget);
      expect(find.text('Modified'), findsOneWidget);

      // Transfer drawer is closed initially, opens via unified sidebar Transfers entry.
      expect(find.byType(TransfersPanel), findsNothing);
      await tester.tap(find.text('Transfers'));
      await tester.pumpAndSettle();
      expect(find.byType(TransfersPanel), findsOneWidget);
      expect(find.text('No transfers yet'), findsOneWidget);
    },
  );

  testWidgets(
    'DesktopShell selects on single tap and enters a folder on double tap',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repository),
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

      // Single click selects without opening (Windows/macOS explorer convention).
      await tester.tap(find.text('Movies').last);
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsAtLeastNWidgets(1));
      expect(find.text('demo.mkv'), findsNothing);

      // Double click enters the folder.
      await tester.tap(find.text('Movies').last);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Movies').last);
      await tester.pumpAndSettle();

      expect(find.text('demo.mkv'), findsOneWidget);
      expect(find.text('poster.jpg'), findsOneWidget);
      expect(container.read(activeServerIdProvider), 'srv-openlist');
    },
  );

  testWidgets(
    'MobileShell renders the bottom NavigationBar and the file list',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repository),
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

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('Files'), findsWidgets);
      expect(find.text('Transfers'), findsWidgets);
      expect(find.text('Settings'), findsWidgets);
      expect(find.text('Movies'), findsWidgets);
      expect(find.text('readme.txt'), findsOneWidget);

      // Switching to the Transfers tab shows the queue.
      await tester.tap(find.text('Transfers').last);
      await tester.pumpAndSettle();
      expect(find.text('No transfers yet'), findsOneWidget);
    },
  );

  testWidgets(
    'TvShell renders the 10-foot grid and the QR pairing placeholder',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repository),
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

      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('Scan to pair'), findsOneWidget);
      expect(find.text('Movies'), findsWidgets);
      expect(find.text('Music'), findsOneWidget);
      // Media-only filter is ON by default on TV (hiding non-media readme.txt),
      // and toggling the top-bar Media pill reveals all files.
      expect(find.text('readme.txt'), findsNothing);
      await tester.tap(find.text('Media'));
      await tester.pumpAndSettle();
      expect(find.text('readme.txt'), findsOneWidget);
    },
  );

  testWidgets('the form factor override drives which shell the app mounts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final (formFactor, expected) in <(AppFormFactor, Type)>[
      (AppFormFactor.desktop, DesktopShell),
      (AppFormFactor.mobile, MobileShell),
      (AppFormFactor.tv, TvShell),
    ]) {
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repository),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          formFactorOverrideProvider.overrideWithValue(formFactor),
        ],
      );
      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const OrbisApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byType(expected),
        findsOneWidget,
        reason: 'override $formFactor must mount $expected',
      );
      container.dispose();
    }
  });

  testWidgets('the full app boots with the real router', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_harness(repository, child: const OrbisApp()));
    await tester.pumpAndSettle();

    expect(find.byType(DesktopShell), findsOneWidget);
  });

  testWidgets('the transfer drawer state provider toggles', (tester) async {
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repository),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(transferDrawerProvider), isFalse);
    container.read(transferDrawerProvider.notifier).toggle();
    expect(container.read(transferDrawerProvider), isTrue);
    container.read(transferDrawerProvider.notifier).setOpen(false);
    expect(container.read(transferDrawerProvider), isFalse);
  });

  testWidgets(
    'DesktopShell supports Ctrl+A multi-select, Escape clear, and Backspace goUp',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repository),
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

      // Ctrl+A selects all entries and reveals the selection action bar.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      final totalEntries = container.read(browserProvider).entries.length;
      expect(find.text('$totalEntries selected'), findsOneWidget);

      // Escape clears the selection.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('$totalEntries selected'), findsNothing);

      // Double-click Movies folder to enter, then press Backspace to return to root.
      await tester.tap(find.text('Movies'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Movies'));
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/Movies');

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/');
    },
  );

  testWidgets(
    'TvShell remembers focused index across directory enter and BACK navigation',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repository),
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

      // Enter Music (index 1 in sorted root listing) and verify focus memory restores index 1 on BACK.
      await tester.tap(find.text('Music'));
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/Music');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(container.read(browserProvider).path, '/');
      // Default TV media-only filter shows Movies & Music (2 items); focus restores to index 1 (2 / 2).
      expect(find.textContaining('2 / 2'), findsOneWidget);
    },
  );
}
