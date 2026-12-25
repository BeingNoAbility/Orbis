import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/file_info_preview_page.dart';
import 'package:orbis/features/preview/text_preview_page.dart';
import 'package:orbis/features/settings/settings_page.dart';

import 'fakes/fake_core_repository.dart';

class _BinaryFakeHttpClient implements TextPreviewHttpClient {
  @override
  Future<List<int>> getBytes(Uri uri, {required int maxBytes}) async {
    return <int>[0x25, 0x50, 0x44, 0x46, 0x00, 0x00, 0x01, 0x02];
  }
}

void main() {
  testWidgets(
    'SettingsPage switches ThemeMode and toggles English / Simplified Chinese',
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

      expect(find.text('Settings'), findsOneWidget);
      expect(container.read(themeModeProvider), ThemeMode.system);
      expect(container.read(appLocaleProvider), const Locale('en'));

      // Switch to Dark theme via mobile bottom sheet.
      await tester.tap(find.text('Theme Mode'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(container.read(themeModeProvider), ThemeMode.dark);

      // Switch language to Simplified Chinese via mobile bottom sheet.
      await tester.tap(find.text('Language'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('简体中文'));
      await tester.pumpAndSettle();
      expect(container.read(appLocaleProvider), const Locale('zh'));
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('外观与显示'), findsOneWidget);
    },
  );

  testWidgets(
    'FileInfoPreviewPage renders frosted info card for PDF without garbled text',
    (tester) async {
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
            theme: AppTheme.light(),
            home: const FileInfoPreviewPage(
              remotePath: '/Docs/Handbook.pdf',
              displayName: 'Handbook.pdf',
              fileSize: 4 * 1024 * 1024,
              fileTypeName: 'pdf',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Handbook.pdf'), findsWidgets);
      expect(find.textContaining('PDF Document'), findsOneWidget);
      expect(find.text('Open in External App'), findsOneWidget);
      expect(find.text('Copy Stream Link'), findsOneWidget);
    },
  );

  testWidgets(
    'TextPreviewPage blocks binary NUL bytes instead of garbled text',
    (tester) async {
      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      final previous = HttpClientFactory.instance();
      HttpClientFactory.override(_BinaryFakeHttpClient());
      addTearDown(() => HttpClientFactory.override(previous));

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const TextPreviewPage(
              remotePath: '/unknown.dat',
              displayName: 'unknown.dat',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Binary content detected'), findsOneWidget);
    },
  );
}
