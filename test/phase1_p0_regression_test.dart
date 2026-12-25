import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/browser/shells/mobile/mobile_files_home.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/l10n/l10n_provider.dart';

ServerConfig _site(String id, String name) => ServerConfig(
  id: id,
  name: name,
  serverType: ServerType.openList,
  baseUrl: 'https://$id.example.com',
  username: 'user',
  password: '',
  rootPath: '/',
  allowInsecureTls: false,
  maxConcurrency: 4,
  createdAt: 1,
  updatedAt: 1,
);

void main() {
  test(
    'P1-03: search-mode delete groups entries by actual parent directory',
    () async {
      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);

      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-1');
      await container.read(browserProvider.notifier).load(path: '/Movies');

      final searchHits = <FileEntry>[
        const FileEntry(
          name: 'readme.txt',
          path: '/Movies/2024/readme.txt',
          isDir: false,
          size: 42,
          modifiedAt: 0,
          fileType: FileType.text,
        ),
        const FileEntry(
          name: 'note.txt',
          path: '/Docs/note.txt',
          isDir: false,
          size: 12,
          modifiedAt: 0,
          fileType: FileType.text,
        ),
      ];

      final ok = await container
          .read(browserProvider.notifier)
          .delete(searchHits);
      expect(ok, isTrue);
      expect(repo.deleteCalls, hasLength(2));
      expect(repo.deleteCalls[0].dirPath, '/Movies/2024');
      expect(repo.deleteCalls[0].names, ['readme.txt']);
      expect(repo.deleteCalls[1].dirPath, '/Docs');
      expect(repo.deleteCalls[1].names, ['note.txt']);
    },
  );

  test(
    'P1-09: adding a new site switches browser immediately to new site root',
    () async {
      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);

      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-1');
      await container.read(browserProvider.notifier).load(path: '/Movies');
      expect(container.read(browserProvider).path, '/Movies');

      final added = await container
          .read(serverListProvider.notifier)
          .save(_site('srv-new', 'Second Site'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(container.read(activeServerIdProvider), added.id);
      expect(container.read(browserProvider).path, '/');
    },
  );

  testWidgets(
    'P1-09: MobileServersView requires confirmation before deleting a site',
    (tester) async {
      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);

      final initialServers = await container.read(serverListProvider.future);
      expect(initialServers, isNotEmpty);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final servers =
                      ref.watch(serverListProvider).value ?? const [];
                  final strings = ref.watch(appLocalizationsProvider);
                  return MobileFilesHomeView(
                    servers: servers,
                    strings: strings,
                    reordering: false,
                    onToggleReordering: (_) {},
                    onOpenLocal: (_) {},
                    onOpenServer: (_) {},
                    onAddSite: () {},
                    onRefreshCapacities: () async {},
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open site `⋮` menu -> tap Delete -> confirmation dialog must appear; site still intact.
      await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        container.read(serverListProvider).value,
        hasLength(initialServers.length),
      );

      // Tap cancel -> site remains preserved.
      await tester.tap(find.byType(TextButton).first);
      await tester.pumpAndSettle();
      expect(
        container.read(serverListProvider).value,
        hasLength(initialServers.length),
      );

      // Open site `⋮` menu -> tap Delete again and confirm -> site is removed.
      await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        container.read(serverListProvider).value,
        hasLength(initialServers.length - 1),
      );
    },
  );

  test(
    'P1-07: ServerListNotifier hydrates 64-hex folder vault key on startup',
    () async {
      final repo = FakeCoreRepository();
      final secretStore = MemorySecretStore();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(secretStore),
        ],
      );
      addTearDown(container.dispose);

      await container.read(serverListProvider.future);
      expect(repo.folderVaultKey, isNotNull);
      expect(repo.folderVaultKey, hasLength(64));
    },
  );
}
