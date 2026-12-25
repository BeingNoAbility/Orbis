import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

void main() {
  testWidgets('ServerFormDialog supports creating a WebDAV site', (
    tester,
  ) async {
    final repo = FakeCoreRepository();
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: ServerFormDialog()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('WebDAV'));
    await tester.pumpAndSettle();
    expect(find.text('Allow self-signed TLS'), findsOneWidget);

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Win11 LAN Share');
    await tester.enterText(fields.at(1), 'https://nas.local/dav');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await repo.listServers();
    expect(
      saved.any(
        (s) =>
            s.name == 'Win11 LAN Share' &&
            s.serverType == ServerType.webDav &&
            s.baseUrl == 'https://nas.local/dav',
      ),
      isTrue,
    );
  });

  testWidgets(
    'Desktop SettingsPage exposes Subtitle Encoding and CJK Font anti-garble selectors',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          platformCapabilitiesOverrideProvider.overrideWithValue(
            PlatformCapabilities.resolve(
              formFactor: AppFormFactor.desktop,
              platform: TargetPlatform.linux,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Subtitles & Anti-Garble'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Subtitles & Anti-Garble'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Subtitle Fallback Font'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Subtitle Encoding'), findsOneWidget);
      expect(find.text('Subtitle Fallback Font'), findsOneWidget);
      expect(
        container.read(subtitleCodepageProvider),
        SubtitleCodepagePreference.auto,
      );
      expect(container.read(subtitleFontProvider), 'Noto Sans CJK SC');
    },
  );

  testWidgets(
    'TvShell shows 1-based focus counter (1 / 3) and exposes Settings shortcut alongside DesktopShell',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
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

      // Default TV media-only whitelist shows 2 media/folder items; toggling to All shows 3.
      expect(find.textContaining('1 / 2'), findsOneWidget);
      await tester.tap(find.text('Media'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1 / 3'), findsOneWidget);
      expect(find.byTooltip('Settings'), findsOneWidget);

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
      expect(find.byTooltip('Settings'), findsOneWidget);
    },
  );
}
