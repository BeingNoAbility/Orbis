import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

void main() {
  test('ServerListNotifier syncs passwords with OS Keychain SecretStore on save and remove', () async {
    final repo = FakeCoreRepository();
    final vault = MemorySecretStore();
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repo),
        secretStoreProvider.overrideWithValue(vault),
      ],
    );
    addTearDown(container.dispose);

    await container.read(serverListProvider.future);
    final saved = await container
        .read(serverListProvider.notifier)
        .save(
          const ServerConfig(
            id: 'srv-vault',
            name: 'Vault NAS',
            serverType: ServerType.openList,
            baseUrl: 'https://nas.local:5244',
            username: 'admin',
            password: 'super-secret-password',
            rootPath: '/',
            allowInsecureTls: true,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
        );

    expect(await vault.readPassword(saved.id), 'super-secret-password');

    await container.read(serverListProvider.notifier).remove(saved.id);
    expect(await vault.readPassword(saved.id), isNull);
  });

  test('Media3Backend handles MissingPluginException gracefully and preference switches factory', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(
      container.read(playerEnginePreferenceProvider),
      PlayerEnginePreference.auto,
    );
    container
        .read(playerEnginePreferenceProvider.notifier)
        .select(PlayerEnginePreference.media3);
    expect(
      container.read(playerEnginePreferenceProvider),
      PlayerEnginePreference.media3,
    );

    final backend = container.read(playerBackendFactoryProvider)();
    expect(backend, isA<Media3Backend>());
    await backend.open('http://127.0.0.1:9999/stream/tok/sess');
    expect(backend.status.state, PlaybackState.error);
    expect(backend.status.errorMessage, contains('Android'));
    await backend.dispose();
  });

  testWidgets('TvShell opens TvQrPairingDialog when pairing badge is tapped', (
    tester,
  ) async {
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

    await tester.tap(find.text('Scan to pair'));
    await tester.pumpAndSettle();

    expect(find.byType(TvQrPairingDialog), findsOneWidget);
    expect(find.text('Scan to Pair with Phone'), findsOneWidget);
    expect(find.text('ONE-TIME PIN'), findsOneWidget);
  });

  testWidgets('ArchivePreviewPage lists entries and fires extract callback', (
    tester,
  ) async {
    ArchiveItemView? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ArchivePreviewPage(
          archiveName: 'OnePiece_Vol01.cbz',
          totalArchiveBytes: 120 * 1024 * 1024,
          entries: const <ArchiveItemView>[
            ArchiveItemView(
              name: 'chapter01/',
              isDir: true,
              compressedSize: 0,
              uncompressedSize: 0,
              compressionMethod: 0,
            ),
            ArchiveItemView(
              name: 'chapter01/001.jpg',
              isDir: false,
              compressedSize: 420000,
              uncompressedSize: 420000,
              compressionMethod: 0,
            ),
            ArchiveItemView(
              name: 'chapter01/credits.txt',
              isDir: false,
              compressedSize: 512,
              uncompressedSize: 1240,
              compressionMethod: 8,
            ),
          ],
          onExtractEntry: (item) => picked = item,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('OnePiece_Vol01.cbz'), findsOneWidget);
    expect(find.text('chapter01/001.jpg'), findsOneWidget);
    expect(find.textContaining('99.9% bandwidth saved'), findsOneWidget);

    await tester.tap(find.text('Peek'));
    await tester.pumpAndSettle();
    expect(picked?.name, 'chapter01/001.jpg');
  });

  testWidgets(
    'SettingsPage shows Keychain status, hides retired Android Player Engine, and toggles HW decode',
    (tester) async {
      final repo = FakeCoreRepository();
      final vault = MemorySecretStore();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(vault),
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
        find.text('OS Keychain (Hardware-backed)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('OS Keychain (Hardware-backed)'), findsOneWidget);
      // Android unified onto Media3 + NextLib: dual-engine selector is retired.
      expect(find.text('Player Engine'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Hardware Decode Mode'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Hardware Decode Mode'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hardware Decode Mode'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Software (FFmpeg)'));
      await tester.pumpAndSettle();
      expect(container.read(appSettingsProvider).hwdecMode, HwdecMode.disabled);
    },
  );
}
