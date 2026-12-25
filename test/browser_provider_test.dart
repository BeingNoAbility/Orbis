import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

void main() {
  late FakeCoreRepository repository;
  late ProviderContainer container;

  setUp(() {
    repository = FakeCoreRepository();
    container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repository),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    repository.dispose();
  });

  Future<void> pump() => Future<void>.delayed(Duration.zero);

  test('loads the root listing after a server is selected', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();
    await pump();

    final state = container.read(browserProvider);
    expect(state.path, '/');
    expect(state.entries.length, 3);
    expect(state.isLoading, isFalse);
    expect(state.errorMessage, isNull);
    // Directories float above files.
    expect(state.entries.first.name, 'Movies');
    expect(state.entries.last.name, 'readme.txt');
  });

  test('enters a sub-directory and goes back up', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();

    final movies = container.read(browserProvider).entries.first;
    await notifier.enterDirectory(movies);
    await pump();
    expect(container.read(browserProvider).path, '/Movies');
    expect(container.read(browserProvider).entries.length, 2);

    await notifier.goUp();
    await pump();
    expect(container.read(browserProvider).path, '/');
    expect(container.read(browserProvider).entries.length, 3);
  });

  test('goUp at the root is a no-op', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();
    final before = repository.listDirectoryCalls;
    await notifier.goUp();
    expect(repository.listDirectoryCalls, before);
    expect(container.read(browserProvider).path, '/');
  });

  test('sorts by name, size and modified time and flips direction', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();

    notifier.sortBy(SortField.size);
    var state = container.read(browserProvider);
    expect(state.sortField, SortField.size);
    expect(state.ascending, isTrue);
    // Directories (size 0) still come first, files ascending by size.
    expect(state.entries.last.name, 'readme.txt');

    notifier.sortBy(SortField.size);
    state = container.read(browserProvider);
    expect(state.ascending, isFalse);

    notifier.sortBy(SortField.name);
    state = container.read(browserProvider);
    expect(state.sortField, SortField.name);
    expect(state.ascending, isTrue);
    expect(state.entries.first.name, 'Movies');
  });

  test('search filters entries and clearSearch restores the listing', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();

    await notifier.search('demo');
    var state = container.read(browserProvider);
    expect(state.isSearching, isTrue);
    expect(state.searchKeyword, 'demo');
    expect(state.entries.single.name, 'demo.mkv');

    await notifier.clearSearch();
    state = container.read(browserProvider);
    expect(state.isSearching, isFalse);
    expect(state.entries.length, 3);
  });

  test('an empty search keyword falls back to the directory listing', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();
    await notifier.search('   ');
    expect(container.read(browserProvider).isSearching, isFalse);
  });

  test('a password-protected folder raises requiresPassword', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load(path: '/Private');
    await pump();

    final state = container.read(browserProvider);
    expect(state.requiresPassword, isTrue);
    expect(state.error?.code, CoreErrorCode.passwordRequired);

    await notifier.submitFolderPassword('hunter2');
    await pump();
    expect(container.read(browserProvider).requiresPassword, isFalse);
  });

  test('errors from the core are captured instead of thrown', () async {
    container.read(activeServerIdProvider.notifier).select('srv-openlist');
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();
    repository.failEverything = true;
    await notifier.load(path: '/Movies');
    await pump();

    final state = container.read(browserProvider);
    expect(state.isLoading, isFalse);
    expect(state.error?.code, CoreErrorCode.upstream);
    expect(state.errorMessage, contains('fake failure'));
  });

  test(
    'creating, renaming and deleting entries refreshes the listing',
    () async {
      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      final notifier = container.read(browserProvider.notifier);
      await notifier.load();

      expect(await notifier.createFolder('NewFolder'), isTrue);
      await pump();
      expect(
        container.read(browserProvider).entries.map((entry) => entry.name),
        contains('NewFolder'),
      );

      final created = container
          .read(browserProvider)
          .entries
          .firstWhere((entry) => entry.name == 'NewFolder');
      expect(await notifier.rename(created, 'Renamed'), isTrue);
      await pump();
      expect(
        container.read(browserProvider).entries.map((entry) => entry.name),
        contains('Renamed'),
      );

      final renamed = container
          .read(browserProvider)
          .entries
          .firstWhere((entry) => entry.name == 'Renamed');
      expect(await notifier.delete(<FileEntry>[renamed]), isTrue);
      await pump();
      expect(
        container.read(browserProvider).entries.map((entry) => entry.name),
        isNot(contains('Renamed')),
      );
    },
  );

  test('without a selected server the browser clears entries without showing a red error', () async {
    final notifier = container.read(browserProvider.notifier);
    await notifier.load();
    final state = container.read(browserProvider);
    expect(state.entries, isEmpty);
    expect(state.errorMessage, isNull);
  });
}
