import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/adaptive_browser_page.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/onboarding/onboarding_wizard_page.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/site_connection_form.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _EmptyServerRepo extends FakeCoreRepository {
  @override
  Future<List<ServerConfig>> listServers() async =>
      List<ServerConfig>.unmodifiable(
        (await super.listServers()).where((s) => s.id != 'srv-openlist'),
      );
}

class _LargeLibraryRepo extends FakeCoreRepository {
  int maxRequestedPage = 0;

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) async {
    if (page > maxRequestedPage) {
      maxRequestedPage = page;
    }
    const total = 1888;
    const pageSize = 20;
    final start = (page - 1) * pageSize;
    final entries = <FileEntry>[
      for (var i = start; i < start + pageSize && i < total; i++)
        FileEntry(
          name: 'Anime_${i.toString().padLeft(4, '0')}',
          path: '/Anime/Anime_${i.toString().padLeft(4, '0')}',
          isDir: true,
          size: 0,
          modifiedAt: 0,
          fileType: FileType.directory,
        ),
    ];
    return DirPage(
      path: path,
      entries: entries,
      total: total,
      page: page,
      perPage: pageSize,
      hasMore: start + entries.length < total,
      fromCache: false,
    );
  }
}

void main() {
  test('Android unified Media3Backend runs on Android TV/Phone while Desktop uses MediaKit', () {
    expect(
      shouldUseMedia3Backend(
        preference: PlayerEnginePreference.auto,
        isAndroidTv: true,
        isAndroid: true,
      ),
      isTrue,
    );
    expect(
      shouldUseMedia3Backend(
        preference: PlayerEnginePreference.auto,
        isAndroidTv: false,
        isAndroid: true,
      ),
      isTrue,
    );
    // Even legacy saved mediaKit preferences safely resolve to Media3 on Android
    // since libmpv is no longer bundled in Android APKs.
    expect(
      shouldUseMedia3Backend(
        preference: PlayerEnginePreference.mediaKit,
        isAndroidTv: true,
        isAndroid: true,
      ),
      isTrue,
    );
    expect(
      shouldUseMedia3Backend(
        preference: PlayerEnginePreference.auto,
        isAndroidTv: false,
        isAndroid: false,
      ),
      isFalse,
    );

    final tvContainer = ProviderContainer(
      overrides: [
        nativeAndroidTvProvider.overrideWithValue(true),
        settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
      ],
    );
    addTearDown(tvContainer.dispose);
    final tvBackend = tvContainer.read(playerBackendFactoryProvider)();
    expect(tvBackend, isA<Media3Backend>());
  });

  testWidgets(
    'AdaptiveBrowserPage shows OnboardingWizardPage on clean install and skips for legacy users with saved servers',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. Clean install (0 servers, onboardingCompleted == false) -> shows OnboardingWizardPage.
      final emptyRepo = _EmptyServerRepo();
      addTearDown(emptyRepo.dispose);
      final cleanContainer = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(emptyRepo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
        ],
      );
      addTearDown(cleanContainer.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: cleanContainer,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const AdaptiveBrowserPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingWizardPage), findsOneWidget);
      expect(find.byType(DesktopShell), findsNothing);

      // 2. Legacy upgrade (already has saved servers) -> bypasses wizard silently.
      final legacyRepo = FakeCoreRepository();
      addTearDown(legacyRepo.dispose);
      final legacyContainer = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(legacyRepo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
        ],
      );
      addTearDown(legacyContainer.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: legacyContainer,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const AdaptiveBrowserPage(key: ValueKey<String>('legacy')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingWizardPage), findsNothing);
      expect(find.byType(DesktopShell), findsOneWidget);
      expect(
        legacyContainer.read(appSettingsProvider).onboardingCompleted,
        isTrue,
      );
    },
  );

  testWidgets(
    'Desktop OnboardingWizardPage completes 3 steps with SiteConnectionForm smart /dav detection & auto display name',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _EmptyServerRepo();
      addTearDown(repo.dispose);
      final storage = MemorySettingsStorage();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(storage),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
        ],
      );
      addTearDown(container.dispose);
      // Force English for deterministic labels.
      container
          .read(appSettingsProvider.notifier)
          .setLanguagePreference(AppLanguagePreference.en);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const AdaptiveBrowserPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Step 0: Switch theme live to Dark & proceed.
      expect(find.text('Welcome to Orbis'), findsOneWidget);
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).themeMode, ThemeMode.dark);
      await tester.tap(find.text('Next: Connect Server'));
      await tester.pumpAndSettle();

      // Step 1: Enter a /dav URL with blank display name -> smart chip appears & switches to WebDAV.
      expect(find.byType(SiteConnectionForm), findsOneWidget);
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(1), 'https://demo.nas.local/dav');
      await tester.pumpAndSettle();
      expect(
        find.text('Detected /dav path — switch to WebDAV'),
        findsOneWidget,
      );
      await tester.tap(find.text('Detected /dav path — switch to WebDAV'));
      await tester.pumpAndSettle();

      // Toggle password visibility icon works without error.
      await tester.tap(find.byIcon(Icons.visibility_outlined));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);

      // Test connection shows localized success diagnostics with latency.
      await tester.ensureVisible(find.text('Test connection'));
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Connected ('), findsOneWidget);

      // Save with empty display name -> auto-infers 'demo.nas.local' and advances to Step 2!
      await tester.ensureVisible(find.text('Connect & Continue'));
      await tester.tap(find.text('Connect & Continue'));
      await tester.pumpAndSettle();
      expect(find.text('You’re All Set!'), findsOneWidget);
      expect(find.textContaining('demo.nas.local'), findsOneWidget);

      // Step 2: Finish wizard -> marks onboardingCompleted and enters DesktopShell!
      await tester.tap(find.text('Start Using Orbis'));
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).onboardingCompleted, isTrue);
      expect(find.byType(DesktopShell), findsOneWidget);
    },
  );

  testWidgets(
    'TV OnboardingWizardPage renders 10-foot dark cinema welcome and real ScannableQrCode on step 1',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _EmptyServerRepo();
      addTearDown(repo.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          nativeAndroidTvProvider.overrideWithValue(true),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(appSettingsProvider.notifier)
          .setLanguagePreference(AppLanguagePreference.en);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const OnboardingWizardPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Welcome to Orbis TV'), findsOneWidget);
      // Autofocused primary button responds directly to D-pad SELECT!
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(find.byType(ScannableQrCode), findsOneWidget);
      expect(find.textContaining('Scan with Phone'), findsOneWidget);
    },
  );

  testWidgets(
    'TvShell displays accurate total count (1888) and auto-paginates when scrolling near bottom',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _LargeLibraryRepo();
      addTearDown(repo.dispose);
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          nativeAndroidTvProvider.overrideWithValue(true),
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

      // Must show full server total (1888) instead of truncated page length (20).
      expect(find.text('1 / 1888'), findsOneWidget);
      expect(repo.maxRequestedPage, 1);

      // Scroll down near the bottom of the GridView -> triggers automatic page 2 load!
      await tester.drag(find.byType(GridView), const Offset(0, -1800));
      await tester.pumpAndSettle();
      expect(repo.maxRequestedPage, greaterThanOrEqualTo(2));
    },
  );
}
