import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
  testWidgets(
    'ServerFormDialog supports creating an experimental SMB (Beta) site',
    (tester) async {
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

      await tester.tap(find.text('SMB (Beta)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Experimental SMB 3.1.1'), findsOneWidget);
      expect(find.text('SMB Share URL'), findsOneWidget);
      expect(find.text('Allow self-signed TLS'), findsNothing);

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'Win11 LAN Share');
      await tester.enterText(fields.at(1), 'smb://192.168.1.50/Movies');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final saved = await repo.listServers();
      expect(
        saved.any(
          (s) =>
              s.name == 'Win11 LAN Share' &&
              s.serverType == ServerType.smb &&
              s.baseUrl == 'smb://192.168.1.50/Movies',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'SettingsPage exposes Subtitle Encoding and CJK Font anti-garble selectors',
    (tester) async {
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
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Subtitle CJK Font (TV & Desktop)'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Subtitle Encoding (Anti-Garble)'), findsOneWidget);
      expect(find.text('Subtitle CJK Font (TV & Desktop)'), findsOneWidget);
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
        overrides: [coreRepositoryProvider.overrideWithValue(repo)],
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
