import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/folder_password_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

FileEntry _dir(String path, {String? name}) {
  final norm = normalizeBoundaryPath(path);
  final resolvedName = name ?? norm.split('/').where((s) => s.isNotEmpty).last;
  return FileEntry(
    name: resolvedName,
    path: norm,
    isDir: true,
    size: 0,
    modifiedAt: 1714560000,
    fileType: FileType.directory,
  );
}

FileEntry _file(
  String path, {
  String? name,
  FileType fileType = FileType.video,
  int size = 1024,
}) {
  final norm = normalizeBoundaryPath(path);
  final resolvedName = name ?? norm.split('/').where((s) => s.isNotEmpty).last;
  return FileEntry(
    name: resolvedName,
    path: norm,
    isDir: false,
    size: size,
    modifiedAt: 1714560200,
    fileType: fileType,
  );
}

ServerConfig _site(
  String id,
  String name, {
  ServerType type = ServerType.openList,
}) {
  return ServerConfig(
    id: id,
    name: name,
    serverType: type,
    baseUrl: 'http://192.168.1.10:5244',
    username: 'orbis',
    password: 'secret',
    rootPath: '/',
    allowInsecureTls: false,
    maxConcurrency: 4,
    createdAt: 1700000000000,
    updatedAt: 1700000000000,
  );
}

class _CommitNavFakeRepo extends FakeCoreRepository {
  _CommitNavFakeRepo({
    super.servers,
    Map<String, Map<String, List<FileEntry>>>? serverTrees,
  }) : serverTrees = serverTrees ?? <String, Map<String, List<FileEntry>>>{};

  final Map<String, Map<String, List<FileEntry>>> serverTrees;
  final Map<(String, String), String> listErrors = <(String, String), String>{};
  final Set<String> offlineServers = <String>{};
  final Map<(String, String), String> requiredPasswords =
      <(String, String), String>{};
  final Set<(String, String)> unlockedPasswords = <(String, String)>{};
  final List<({String serverId, String path, bool refresh, String? password})>
  recordedListCalls =
      <({String serverId, String path, bool refresh, String? password})>[];

  final Set<String> paginatedPaths = <String>{};
  Completer<void>? Function(String serverId, String path)? gateFor;
  Completer<void>? searchGate;
  bool failCreateFolder = false;
  String createFolderError = '[PERMISSION_DENIED] cannot create folder';

  static CoreFfiError _parseFakeError(String raw) {
    if (raw.startsWith('[PERMISSION_DENIED]')) {
      return CoreFfiError(
        code: CoreErrorCode.permissionDenied,
        message: raw.substring('[PERMISSION_DENIED]'.length).trim(),
      );
    }
    if (raw.startsWith('[NOT_FOUND]')) {
      return CoreFfiError(
        code: CoreErrorCode.notFound,
        message: raw.substring('[NOT_FOUND]'.length).trim(),
      );
    }
    if (raw.startsWith('[PASSWORD_REQUIRED]')) {
      return CoreFfiError(
        code: CoreErrorCode.passwordRequired,
        message: raw.substring('[PASSWORD_REQUIRED]'.length).trim(),
      );
    }
    if (raw.startsWith('[TWO_FACTOR_REQUIRED]')) {
      return CoreFfiError(
        code: CoreErrorCode.twoFactorRequired,
        message: raw.substring('[TWO_FACTOR_REQUIRED]'.length).trim(),
      );
    }
    return CoreFfiError(code: CoreErrorCode.network, message: raw);
  }

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) async {
    final norm = normalizeBoundaryPath(path);
    recordedListCalls.add((
      serverId: serverId,
      path: norm,
      refresh: refresh,
      password: password,
    ));
    final gate = gateFor?.call(serverId, norm);
    if (gate != null) {
      await gate.future;
    }
    if (offlineServers.contains(serverId)) {
      throw const CoreFfiError(
        code: CoreErrorCode.network,
        message: 'connection failed: host unreachable',
      );
    }
    if (serversRequiring2fa.contains(serverId)) {
      throw const CoreFfiError(
        code: CoreErrorCode.twoFactorRequired,
        message: '2FA code required',
      );
    }
    final err = listErrors[(serverId, norm)];
    if (err != null) {
      throw _parseFakeError(err);
    }
    final expectedPwd = requiredPasswords[(serverId, norm)];
    if (expectedPwd != null && !unlockedPasswords.contains((serverId, norm))) {
      if (password == expectedPwd) {
        unlockedPasswords.add((serverId, norm));
      } else {
        throw CoreFfiError(code: CoreErrorCode.passwordRequired, message: norm);
      }
    }
    final customTree = serverTrees[serverId];
    if (customTree != null) {
      final all = customTree[norm] ?? const <FileEntry>[];
      final hasMore = page == 1 && paginatedPaths.contains(norm);
      return DirPage(
        path: norm,
        entries: page == 1 ? all : const <FileEntry>[],
        total: hasMore ? all.length + 100 : all.length,
        page: page < 1 ? 1 : page,
        perPage: perPage,
        hasMore: hasMore,
        fromCache: !refresh,
      );
    }
    return super.listDirectory(
      serverId: serverId,
      path: norm,
      page: page,
      perPage: perPage,
      refresh: refresh,
      password: password,
    );
  }

  @override
  Future<DirPage> searchFiles({
    required String serverId,
    required String parent,
    required String keyword,
    required int page,
    required int perPage,
  }) async {
    if (searchGate != null) {
      await searchGate!.future;
    }
    final customTree = serverTrees[serverId];
    if (customTree != null) {
      final needle = keyword.toLowerCase();
      final matches = <FileEntry>[
        for (final entries in customTree.values)
          for (final entry in entries)
            if (entry.path.startsWith(parent) &&
                entry.name.toLowerCase().contains(needle))
              entry,
      ];
      return DirPage(
        path: parent,
        entries: matches,
        total: matches.length,
        page: page,
        perPage: perPage,
        hasMore: false,
        fromCache: false,
      );
    }
    return super.searchFiles(
      serverId: serverId,
      parent: parent,
      keyword: keyword,
      page: page,
      perPage: perPage,
    );
  }

  @override
  Future<void> createFolder({
    required String serverId,
    required String path,
  }) async {
    if (failCreateFolder) {
      throw _parseFakeError(createFolderError);
    }
    await super.createFolder(serverId: serverId, path: path);
  }
}

void main() {
  group('1. DirectoryPaneNotifier commit-on-success unit tests', () {
    test('keeps parent path & entries on [PERMISSION_DENIED] and [NOT_FOUND], records pendingTargetPath, and ignores unnormalized same-dir refresh', () async {
      final repo = _CommitNavFakeRepo(
        serverTrees: <String, Map<String, List<FileEntry>>>{
          'srv-openlist': <String, List<FileEntry>>{
            '/': <FileEntry>[
              _dir('/Movies'),
              _dir('/System Volume Information'),
              _file('/readme.txt', fileType: FileType.text),
            ],
            '/Movies': <FileEntry>[_file('/Movies/demo.mkv')],
          },
        },
      );
      repo.listErrors[('srv-openlist', '/System Volume Information')] =
          '[PERMISSION_DENIED] access denied';
      repo.listErrors[('srv-openlist', '/Ghost')] =
          '[NOT_FOUND] directory missing';
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      final notifier = container.read(browserProvider.notifier);
      expect(await notifier.load(path: '/'), isTrue);
      expect(container.read(browserProvider).hasLoaded, isTrue);
      expect(container.read(browserProvider).path, '/');
      expect(container.read(browserProvider).entries.length, 3);

      // Permission-denied child keeps parent path & entries intact.
      expect(await notifier.navigateTo('/System Volume Information'), isFalse);
      var st = container.read(browserProvider);
      expect(st.path, '/');
      expect(st.hasLoaded, isTrue);
      expect(st.entries.length, 3);
      expect(st.pendingTargetPath, '/System Volume Information');
      expect(st.effectiveErrorPath, '/System Volume Information');
      expect(st.error?.code, CoreErrorCode.permissionDenied);

      // Not-found target also keeps parent path & entries intact.
      expect(await notifier.navigateTo('/Ghost'), isFalse);
      st = container.read(browserProvider);
      expect(st.path, '/');
      expect(st.entries.length, 3);
      expect(st.pendingTargetPath, '/Ghost');
      expect(st.error?.code, CoreErrorCode.notFound);

      // Enter /Movies, then refresh `/Movies/` with trailing slash -> sameDir,
      // must NOT set pendingTargetPath even when that refresh fails.
      expect(await notifier.navigateTo('/Movies'), isTrue);
      expect(container.read(browserProvider).path, '/Movies');
      repo.listErrors[('srv-openlist', '/Movies')] =
          '[ERROR] temporary refresh timeout';
      expect(await notifier.load(path: '/Movies/', refresh: true), isFalse);
      st = container.read(browserProvider);
      expect(st.path, '/Movies');
      expect(st.pendingTargetPath, isNull);
      expect(st.entries.single.name, 'demo.mkv');
    });

    test('keeps parent path on [PASSWORD_REQUIRED], retries wrong -> right password, and dismissError clears all error flags', () async {
      final repo = _CommitNavFakeRepo(
        serverTrees: <String, Map<String, List<FileEntry>>>{
          'srv-openlist': <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('/Private'), _dir('/Movies')],
            '/Private': <FileEntry>[_file('/Private/vault.mkv')],
          },
        },
      );
      repo.requiredPasswords[('srv-openlist', '/Private')] = 'hunter2';
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      final notifier = container.read(browserProvider.notifier);
      expect(await notifier.load(path: '/'), isTrue);

      // Attempt entering /Private -> stays on '/' with pendingTargetPath.
      expect(await notifier.navigateTo('/Private'), isFalse);
      var st = container.read(browserProvider);
      expect(st.path, '/');
      expect(st.entries.length, 2);
      expect(st.requiresPassword, isTrue);
      expect(st.pendingTargetPath, '/Private');
      expect(st.effectiveErrorPath, '/Private');

      // Wrong password keeps parent path & pendingTargetPath.
      expect(await notifier.submitFolderPassword('wrong'), isFalse);
      st = container.read(browserProvider);
      expect(st.path, '/');
      expect(st.requiresPassword, isTrue);
      expect(st.pendingTargetPath, '/Private');

      // Dismissing clears all 4 fields cleanly.
      notifier.dismissError();
      st = container.read(browserProvider);
      expect(st.errorMessage, isNull);
      expect(st.requiresPassword, isFalse);
      expect(st.requires2fa, isFalse);
      expect(st.pendingTargetPath, isNull);
      expect(st.path, '/');

      // Re-attempt and submit correct password -> commits /Private!
      expect(await notifier.navigateTo('/Private'), isFalse);
      expect(await notifier.submitFolderPassword('hunter2'), isTrue);
      st = container.read(browserProvider);
      expect(st.path, '/Private');
      expect(st.entries.single.name, 'vault.mkv');
      expect(st.requiresPassword, isFalse);
      expect(st.pendingTargetPath, isNull);
      expect(st.errorMessage, isNull);
    });

    test('cross-site switch to offline site (including suppressNextServerAutoLoad path) never leaks old site entries', () async {
      final repo = _CommitNavFakeRepo(
        servers: <ServerConfig>[
          _site('srv-a', 'Site A'),
          _site('srv-b', 'Site B'),
        ],
        serverTrees: <String, Map<String, List<FileEntry>>>{
          'srv-a': <String, List<FileEntry>>{
            '/': <FileEntry>[_file('/site_a_secret.mkv')],
          },
          'srv-b': <String, List<FileEntry>>{},
        },
      );
      repo.offlineServers.add('srv-b');
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select('srv-a');
      final notifier = container.read(browserProvider.notifier);
      expect(await notifier.load(path: '/'), isTrue);
      expect(
        container.read(browserProvider).entries.single.name,
        'site_a_secret.mkv',
      );

      // Simulate tab/shell switch using suppressNextServerAutoLoad + navigateTo
      // without explicitly passing replaceCurrentListing: `_loadedServerId != serverId`
      // must STILL clear old entries so Site A files never leak under Site B.
      notifier.suppressNextServerAutoLoad();
      container.read(activeServerIdProvider.notifier).select('srv-b');
      expect(await notifier.navigateTo('/'), isFalse);

      final st = container.read(browserProvider);
      expect(st.hasLoaded, isFalse);
      expect(st.entries, isEmpty);
      expect(st.path, '/');
      expect(st.errorMessage, isNotNull);
      expect(st.pendingTargetPath, isNull);
    });

    test('failed mutation clears stale pendingTargetPath / auth flags from prior failed navigation, and SWR updates ignore in-flight loads', () async {
      final repo = _CommitNavFakeRepo(
        serverTrees: <String, Map<String, List<FileEntry>>>{
          'srv-openlist': <String, List<FileEntry>>{
            '/': <FileEntry>[_dir('/Private'), _dir('/Slow')],
            '/Slow': <FileEntry>[_file('/Slow/ok.mkv')],
          },
        },
      );
      repo.requiredPasswords[('srv-openlist', '/Private')] = 'hunter2';
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      final notifier = container.read(browserProvider.notifier);
      expect(await notifier.load(path: '/'), isTrue);

      // 1) Trigger password-required navigation failure -> leaves pendingTargetPath & requiresPassword.
      expect(await notifier.navigateTo('/Private'), isFalse);
      expect(container.read(browserProvider).requiresPassword, isTrue);
      expect(container.read(browserProvider).pendingTargetPath, '/Private');

      // 2) Now trigger createFolder failure -> stale auth/pending flags MUST clear!
      repo.failCreateFolder = true;
      expect(await notifier.createFolder('NewDir'), isFalse);
      final st = container.read(browserProvider);
      expect(st.error?.code, CoreErrorCode.permissionDenied);
      expect(st.pendingTargetPath, isNull);
      expect(st.requiresPassword, isFalse);
      expect(st.requires2fa, isFalse);

      // 3) In-flight navigation ignores SWR DirUpdatedEvent for old dir.
      final gate = Completer<void>();
      repo.gateFor = (_, p) => p == '/Slow' ? gate : null;
      final callsBefore = repo.recordedListCalls.length;
      final navFuture = notifier.navigateTo('/Slow');
      await Future<void>.delayed(Duration.zero);
      expect(container.read(browserProvider).isLoading, isTrue);

      repo.emitDirUpdate(
        const DirUpdatedEvent(
          serverId: 'srv-openlist',
          path: '/',
          total: 1,
          updatedAt: 1714560000,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      // Only the single `/Slow` call should have been issued (no SWR `/` reload).
      expect(repo.recordedListCalls.length, callsBefore + 1);

      gate.complete();
      expect(await navFuture, isTrue);
      expect(container.read(browserProvider).path, '/Slow');
    });

    test('in-flight search on site A is synchronously invalidated on server switch and never leaks into site B', () async {
      final gate = Completer<void>();
      final repo = _CommitNavFakeRepo(
        servers: <ServerConfig>[
          _site('srv-a', 'Site A'),
          _site('srv-b', 'Site B'),
        ],
        serverTrees: <String, Map<String, List<FileEntry>>>{
          'srv-a': <String, List<FileEntry>>{
            '/': <FileEntry>[_file('/site_a_secret.mkv')],
          },
          'srv-b': <String, List<FileEntry>>{
            '/': <FileEntry>[_file('/site_b_file.mkv')],
          },
        },
      );
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeServerIdProvider.notifier).select('srv-a');
      final notifier = container.read(browserProvider.notifier);
      expect(await notifier.load(path: '/'), isTrue);

      repo.searchGate = gate;
      final searchFuture = notifier.search('secret');

      // Switch server synchronously before auto-load microtask drains, then
      // resolve site A's stale search right away.
      container.read(activeServerIdProvider.notifier).select('srv-b');
      gate.complete();
      await searchFuture;

      final st = container.read(browserProvider);
      expect(
        st.entries.any((e) => e.name == 'site_a_secret.mkv'),
        isFalse,
        reason: 'Stale search results from srv-a must never leak into srv-b',
      );
      expect(st.isSearching, isFalse);
    });
  });

  group('2. DesktopShell commit-on-success regression tests', () {
    Future<ProviderContainer> makeDesktopContainer(
      _CommitNavFakeRepo repo, {
      Locale locale = const Locale('en'),
    }) async {
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
          localRootsProvider.overrideWithValue(const <LocalRootEntry>[
            LocalRootEntry(name: 'C:', path: '/C:', kind: 'drive'),
          ]),
          appLocalizationsProvider.overrideWithValue(l10nForLocale(locale)),
        ],
      );
      await container.read(serverListProvider.future);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      return container;
    }

    testWidgets(
      'double-click, address-bar edit, and pinned favorite to protected folder keep path, tab label, scroll, focus, and list on parent with target-named Retry banner',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final manyRootEntries = <FileEntry>[
          for (var i = 0; i < 15; i++)
            _dir('/Folder_${i.toString().padLeft(2, '0')}'),
          _dir('/M_System Volume Information'),
          for (var i = 15; i < 30; i++)
            _dir('/Z_Folder_${i.toString().padLeft(2, '0')}'),
          _dir('/Movies'),
        ];
        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': manyRootEntries,
              '/Movies': <FileEntry>[_file('/Movies/demo.mkv')],
            },
          },
        );
        repo.listErrors[('srv-openlist', '/M_System Volume Information')] =
            '[PERMISSION_DENIED] access denied';
        repo.listErrors[('srv-openlist', '/RestrictedFavorite')] =
            '[PERMISSION_DENIED] access denied';
        addTearDown(repo.dispose);

        final container = await makeDesktopContainer(repo);
        addTearDown(container.dispose);

        // Pin an inaccessible folder in the sidebar Quick Access list.
        container
            .read(libraryProvider.notifier)
            .toggleFavorite(
              serverId: 'srv-openlist',
              entry: _dir('/RestrictedFavorite'),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        // Scroll list down so `M_System Volume Information` sits in the middle
        // of the viewport (well clear of the bottom selection bar) and focus viewport.
        final listFinder = find.byType(ListView).last;
        final scrollable = tester.state<ScrollableState>(
          find
              .descendant(of: listFinder, matching: find.byType(Scrollable))
              .first,
        );
        scrollable.position.jumpTo(320);
        await tester.pumpAndSettle();
        final scrollBefore = scrollable.position.pixels;
        expect(scrollBefore, greaterThan(100));

        // 1) Double-click protected folder `M_System Volume Information`.
        final protectedFinder = find.text('M_System Volume Information').first;
        await tester.ensureVisible(protectedFinder);
        await tester.pumpAndSettle();
        await tester.tap(protectedFinder);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(protectedFinder);
        await tester.pumpAndSettle();

        expect(container.read(browserProvider).path, '/');
        expect(
          container.read(browserProvider).pendingTargetPath,
          '/M_System Volume Information',
        );
        // Error banner names the failed folder, uses updated English permission text, and offers Retry!
        expect(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.textContaining('M_System Volume Information:'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.textContaining(
              'you do not have access to this folder or operation',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.text('Retry'),
          ),
          findsOneWidget,
        );
        // Scroll position did NOT reset to 0 and viewport focus remained mounted.
        expect(scrollable.position.pixels, greaterThan(50));
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'desktop-primary-viewport',
        );

        // 2) Address bar typed path to another protected folder stays on '/'.
        await tester.tap(find.byTooltip('Edit path'));
        await tester.pumpAndSettle();
        final editField = find.byType(TextField).first;
        await tester.enterText(editField, '/RestrictedFavorite');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
        expect(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.textContaining('RestrictedFavorite:'),
          ),
          findsOneWidget,
        );

        // 3) Sidebar pinned favorite click also keeps path on '/'.
        await tester.tap(find.text('RestrictedFavorite').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
        expect(
          container.read(browserProvider).pendingTargetPath,
          '/RestrictedFavorite',
        );
      },
    );

    testWidgets(
      'rapid Back clicks and Back to newly denied folder preserve history stacks; middle-click new tab on denied folder does not inherit old files; search mode persists on denied folder click',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': <FileEntry>[
                _dir('/Movies'),
                _dir('/Locked'),
                _file('/root_only.mkv'),
              ],
              '/Movies': <FileEntry>[
                _dir('/Movies/Sub'),
                _file('/Movies/demo.mkv'),
              ],
              '/Movies/Sub': <FileEntry>[_file('/Movies/Sub/deep.mkv')],
            },
          },
        );
        repo.listErrors[('srv-openlist', '/Locked')] =
            '[PERMISSION_DENIED] access denied';
        addTearDown(repo.dispose);

        final container = await makeDesktopContainer(repo);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Build history: '/' -> '/Movies' -> '/Movies/Sub'.
        expect(
          await container.read(browserProvider.notifier).navigateTo('/Movies'),
          isTrue,
        );
        await tester.pumpAndSettle();
        expect(
          await container
              .read(browserProvider.notifier)
              .navigateTo('/Movies/Sub'),
          isTrue,
        );
        await tester.pumpAndSettle();

        // Revoke permission on '/Movies' before pressing Back!
        repo.listErrors[('srv-openlist', '/Movies')] =
            '[PERMISSION_DENIED] revoked';
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();

        // Stayed on '/Movies/Sub' and forward stack was NOT corrupted.
        expect(container.read(browserProvider).path, '/Movies/Sub');
        expect(container.read(browserProvider).pendingTargetPath, '/Movies');
        final forwardBtn = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.arrow_forward_rounded),
        );
        expect(forwardBtn.onPressed, isNull);

        // Restore '/Movies' and gate it to test rapid double-click Back!
        repo.listErrors.remove(('srv-openlist', '/Movies'));
        final backGate = Completer<void>();
        repo.gateFor = (_, p) => p == '/Movies' ? backGate : null;
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pump();
        // Second rapid Back tap while '/Movies' is still in flight.
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pump();
        backGate.complete();
        repo.gateFor = null;
        await tester.pumpAndSettle();

        // Should have cleanly landed on '/Movies' with Forward pointing to '/Movies/Sub'
        // and Back still pointing to '/'.
        expect(container.read(browserProvider).path, '/Movies');
        await tester.tap(find.byTooltip('Forward (Alt+Right)'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies/Sub');

        // Go back to '/Movies' then '/'.
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        // Middle-click '/Locked' to open in a new tab: must NOT inherit '/' files!
        final lockedCenter = tester.getCenter(find.text('Locked').first);
        final midGesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kMiddleMouseButton,
        );
        await midGesture.addPointer(location: lockedCenter);
        await midGesture.down(lockedCenter);
        await tester.pump();
        await midGesture.up();
        await midGesture.removePointer();
        await tester.pumpAndSettle();

        expect(container.read(browserProvider).path, '/Locked');
        expect(container.read(browserProvider).entries, isEmpty);
        expect(container.read(browserProvider).hasLoaded, isFalse);
        expect(find.text('root_only.mkv'), findsNothing);

        // Switch back to Tab 0 ('Living Room NAS' / '/') and test Search mode.
        await tester.tap(find.text('Living Room NAS').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        await container.read(browserProvider.notifier).search('Locked');
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isTrue);
        expect(container.read(browserProvider).entries.single.name, 'Locked');

        // Double-clicking '/Locked' inside search results fails -> search mode & results preserved!
        final searchHit = find.text('Locked').first;
        await tester.tap(searchHit);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(searchHit);
        await tester.pumpAndSettle();

        expect(container.read(browserProvider).isSearching, isTrue);
        expect(container.read(browserProvider).searchKeyword, 'Locked');
        expect(container.read(browserProvider).entries.single.name, 'Locked');
        expect(container.read(browserProvider).pendingTargetPath, '/Locked');
      },
    );

    testWidgets(
      'DesktopShell wrong folder password releases modal lock before RPC so retry dialog re-prompts immediately, and Cancel cleans parent banner',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': <FileEntry>[_dir('/Private')],
              '/Private': <FileEntry>[_file('/Private/secret.mkv')],
            },
          },
        );
        repo.requiredPasswords[('srv-openlist', '/Private')] = 'hunter2';
        addTearDown(repo.dispose);

        final container = await makeDesktopContainer(repo);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger password dialog for /Private.
        final privateTile = find.text('Private').first;
        await tester.tap(privateTile);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(privateTile);
        await tester.pumpAndSettle();
        expect(find.byType(FolderPasswordDialog), findsOneWidget);
        expect(container.read(browserProvider).path, '/');

        // Enter wrong password -> dialog MUST re-open immediately without lock blocking!
        await tester.enterText(
          find.descendant(
            of: find.byType(FolderPasswordDialog),
            matching: find.byType(TextField),
          ),
          'wrong-pass',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(FolderPasswordDialog),
            matching: find.text('Unlock'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FolderPasswordDialog), findsOneWidget);
        expect(container.read(browserProvider).path, '/');

        // Cancel -> dismisses error cleanly and stays on '/'.
        await tester.tap(
          find.descendant(
            of: find.byType(FolderPasswordDialog),
            matching: find.text('Cancel'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FolderPasswordDialog), findsNothing);
        expect(container.read(browserProvider).path, '/');
        expect(container.read(browserProvider).errorMessage, isNull);
        expect(container.read(browserProvider).pendingTargetPath, isNull);
      },
    );

    testWidgets(
      'scrolled directory -> paginated folder resets scroll safely post-frame, cached tab switch preserves scroll offset, pinned folder from Hub avoids phantom history, current breadcrumb clears deep search, and mid-flight Back + tab switch leaves history intact',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': <FileEntry>[
                for (var i = 0; i < 18; i++)
                  _dir('/Folder_${i.toString().padLeft(2, '0')}'),
                _dir('/Paginated'),
                _dir('/Movies'),
              ],
              '/Paginated': <FileEntry>[
                _file('/Paginated/a.mkv'),
                _file('/Paginated/b.mkv'),
              ],
              '/Movies': <FileEntry>[
                for (var i = 0; i < 30; i++)
                  _file('/Movies/clip_${i.toString().padLeft(2, '0')}.mkv'),
                _dir('/Movies/Sub'),
              ],
              '/Movies/Sub': <FileEntry>[_file('/Movies/Sub/deep.mkv')],
            },
          },
        )..paginatedPaths.add('/Paginated');
        addTearDown(repo.dispose);

        final container = await makeDesktopContainer(repo);
        addTearDown(container.dispose);
        container
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: 'srv-openlist', entry: _dir('/Movies'));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Scroll down past 0 with extentAfter < 500, then enter paginated
        // folder (hasMore: true) -> must NOT throw provider-modify-during-build!
        ScrollableState findPrimaryScrollable() =>
            tester.state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(ListView).last,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
        final rootScrollable = findPrimaryScrollable();
        expect(rootScrollable.position.maxScrollExtent, greaterThan(50));
        expect(rootScrollable.position.maxScrollExtent, lessThan(450));
        rootScrollable.position.jumpTo(rootScrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();

        expect(
          await container
              .read(browserProvider.notifier)
              .navigateTo('/Paginated'),
          isTrue,
        );
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Paginated');
        expect(findPrimaryScrollable().position.pixels, 0.0);

        // 2) Navigate to '/Movies', scroll down, open a second tab, switch back
        // to Tab 0 -> saved scroll offset MUST be preserved (not wiped to 0)!
        expect(
          await container.read(browserProvider.notifier).navigateTo('/Movies'),
          isTrue,
        );
        await tester.pumpAndSettle();
        final moviesScrollable = findPrimaryScrollable();
        moviesScrollable.position.jumpTo(260);
        await tester.pumpAndSettle();
        expect(moviesScrollable.position.pixels, closeTo(260, 1));

        await tester.tap(find.byTooltip('New tab (Ctrl+T)'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        // Switch back to Tab 0 ('Movies') in the tab strip.
        await tester.tap(
          find
              .descendant(
                of: find.byType(DesktopTabStrip),
                matching: find.text('Movies'),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');
        expect(findPrimaryScrollable().position.pixels, closeTo(260, 1));

        // 3) Deep search in '/Movies', then click 'Movies' breadcrumb -> exits
        // search AND clears the primary search text field!
        await tester.enterText(find.byType(TextField).first, 'clip_01');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isTrue);

        await tester.tap(
          find
              .descendant(
                of: find.byType(BreadcrumbBar),
                matching: find.text('Movies'),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isFalse);
        final primarySearchField = tester.widget<TextField>(
          find.byType(TextField).first,
        );
        expect(primarySearchField.controller?.text, isEmpty);

        // 4) Mid-flight Back + Tab switch race: enter '/Movies/Sub', start slow
        // Back to '/Movies', switch to Tab 1 before RPC resolves, complete RPC ->
        // switching back to Tab 0 must still be on '/Movies/Sub' with untouched stacks!
        expect(
          await container
              .read(browserProvider.notifier)
              .navigateTo('/Movies/Sub'),
          isTrue,
        );
        await tester.pumpAndSettle();
        final backGate = Completer<void>();
        repo.gateFor = (_, p) => p == '/Movies' ? backGate : null;
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pump();
        // Switch to Tab 1 ('Living Room NAS') while Back is still in flight.
        await tester.tap(
          find
              .descendant(
                of: find.byType(DesktopTabStrip),
                matching: find.text('Living Room NAS'),
              )
              .first,
        );
        await tester.pumpAndSettle();
        backGate.complete();
        repo.gateFor = null;
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        // Switch back to Tab 0 ('Sub'): still at '/Movies/Sub' and Forward is disabled!
        await tester.tap(
          find
              .descendant(
                of: find.byType(DesktopTabStrip),
                matching: find.text('Sub'),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies/Sub');
        expect(
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.arrow_forward_rounded),
              )
              .onPressed,
          isNull,
        );

        // 5) Hub -> Pinned folder 'Movies' in sidebar pushes only [Hub] (no phantom '/').
        await tester.tap(
          find.descendant(
            of: find.byType(DesktopSiteSidebar),
            matching: find.byIcon(Icons.apps_rounded),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Edit path'), findsNothing);
        await tester.tap(
          find
              .descendant(
                of: find.byType(DesktopSiteSidebar),
                matching: find.text('Movies'),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Edit path'), findsNothing);
      },
    );
  });

  group('3. DesktopSecondaryPane commit-on-success regression tests', () {
    testWidgets(
      'secondary pane isolates error banner, retry, password unlock & back history from primary pane, handles loaded empty dir without full-page wipe, and never deadlocks Back from offline site',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          servers: <ServerConfig>[
            _site('srv-a', 'Site A'),
            _site('srv-b', 'Offline Site'),
          ],
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-a': <String, List<FileEntry>>{
              '/': <FileEntry>[
                _dir('/Denied'),
                _dir('/Private'),
                _dir('/EmptyDir'),
                _file('/a_file.mkv'),
              ],
              '/Private': <FileEntry>[_file('/Private/vault.mkv')],
              '/EmptyDir': const <FileEntry>[],
            },
            kLocalServerId: <String, List<FileEntry>>{
              '/home/demo': <FileEntry>[_file('/home/demo/local_primary.txt')],
            },
          },
        );
        repo.listErrors[('srv-a', '/Denied')] =
            '[PERMISSION_DENIED] access denied';
        repo.requiredPasswords[('srv-a', '/Private')] = 'open123';
        repo.offlineServers.add('srv-b');
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            localRootsProvider.overrideWithValue(const <LocalRootEntry>[
              LocalRootEntry(name: 'Home', path: '/home/demo', kind: 'home'),
            ]),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        // Primary pane sits on Local Storage `/home/demo`; secondary initializes on `srv-a` `'/'`.
        container.read(activeServerIdProvider.notifier).select(kLocalServerId);
        await container.read(browserProvider.notifier).load(path: '/home/demo');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: DesktopSecondaryPane(
                  primaryServerId: kLocalServerId,
                  primaryPath: '/home/demo',
                  onLocationChanged: (_, _) {},
                  onTransferToPrimary: ({
                    required srcServerId,
                    required srcDir,
                    required names,
                    required isMove,
                  }) async => false,
                  onClose: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final secondaryProv = directoryPaneProvider(BrowserPaneId.secondary);
        expect(container.read(secondaryPaneServerIdProvider), 'srv-a');
        expect(container.read(secondaryProv).path, '/');
        expect(container.read(browserProvider).path, '/home/demo');

        // 1) Double-click /Denied in secondary pane -> stays on '/', shows secondary BrowserErrorBanner.
        final deniedTile = find.text('Denied').first;
        await tester.tap(deniedTile);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(deniedTile);
        await tester.pumpAndSettle();

        expect(container.read(secondaryProv).path, '/');
        expect(container.read(secondaryProv).pendingTargetPath, '/Denied');
        expect(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.textContaining('Denied:'),
          ),
          findsOneWidget,
        );
        // Back button must still be disabled at root (failed jump didn't push history).
        expect(
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.arrow_back_rounded),
              )
              .onPressed,
          isNull,
        );

        // 2) Grant permission on /Denied and click [Retry] on secondary banner -> affects ONLY secondary!
        repo.listErrors.remove(('srv-a', '/Denied'));
        repo.serverTrees['srv-a']!['/Denied'] = <FileEntry>[
          _file('/Denied/now_ok.mkv'),
        ];
        await tester.tap(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.text('Retry'),
          ),
        );
        await tester.pumpAndSettle();

        expect(container.read(secondaryProv).path, '/Denied');
        expect(container.read(secondaryProv).entries.single.name, 'now_ok.mkv');
        // Primary pane was NEVER touched!
        expect(container.read(browserProvider).path, '/home/demo');
        expect(
          container.read(browserProvider).entries.single.name,
          'local_primary.txt',
        );

        // Secondary Back returns to '/' (proving banner Retry committed history!).
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();
        expect(container.read(secondaryProv).path, '/');

        // 3) Password unlock in secondary pane affects ONLY secondary and records '/' in _backStack!
        final privTile = find.text('Private').first;
        await tester.tap(privTile);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(privTile);
        await tester.pumpAndSettle();
        expect(find.byType(FolderPasswordDialog), findsOneWidget);
        await tester.enterText(
          find.descendant(
            of: find.byType(FolderPasswordDialog),
            matching: find.byType(TextField),
          ),
          'open123',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(FolderPasswordDialog),
            matching: find.text('Unlock'),
          ),
        );
        await tester.pumpAndSettle();
        expect(container.read(secondaryProv).path, '/Private');
        expect(container.read(browserProvider).path, '/home/demo');

        // Back returns to '/'!
        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();
        expect(container.read(secondaryProv).path, '/');

        // 4) Enter loaded empty directory `/EmptyDir`, then fail `createFolder` ->
        // must render top BrowserErrorBanner and keep "This folder is empty" (NO full-page error card!).
        final emptyTile = find.text('EmptyDir').first;
        await tester.tap(emptyTile);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(emptyTile);
        await tester.pumpAndSettle();
        expect(container.read(secondaryProv).path, '/EmptyDir');
        expect(container.read(secondaryProv).hasLoaded, isTrue);

        repo.failCreateFolder = true;
        expect(
          await container.read(secondaryProv.notifier).createFolder('FailDir'),
          isFalse,
        );
        await tester.pumpAndSettle();
        expect(find.byType(BrowserErrorBanner), findsOneWidget);
        expect(find.text('This folder is empty'), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);

        // 5) Switch secondary pane to Offline Site -> shows centered inline error
        // (because !hasLoaded), and clicking Back MUST cleanly pop back to Site A /EmptyDir
        // without deadlocking at the top of _backStack!
        await tester.tap(find.text('Site A').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Offline Site').first);
        await tester.pumpAndSettle();
        expect(container.read(secondaryPaneServerIdProvider), 'srv-b');
        expect(container.read(secondaryProv).hasLoaded, isFalse);
        expect(find.text('Retry'), findsOneWidget);

        await tester.tap(find.byTooltip('Back (Alt+Left)'));
        await tester.pumpAndSettle();
        expect(container.read(secondaryPaneServerIdProvider), 'srv-a');
        expect(container.read(secondaryProv).path, '/EmptyDir');

        // 6) Deep search in secondary pane -> click current breadcrumb 'EmptyDir'
        // exits search AND clears secondary search TextField!
        final secSearch = find.byType(TextField).first;
        await tester.enterText(secSearch, 'demo');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(container.read(secondaryProv).isSearching, isTrue);

        await tester.tap(
          find
              .descendant(
                of: find.byType(BreadcrumbBar),
                matching: find.text('EmptyDir'),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(container.read(secondaryProv).isSearching, isFalse);
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller
              ?.text,
          isEmpty,
        );
      },
    );

    testWidgets(
      'secondary pane 2FA verification via BrowserErrorBanner verifies secondary site, retries pending target, and leaves primary pane untouched',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          servers: <ServerConfig>[_site('srv-a', 'Site A')],
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-a': <String, List<FileEntry>>{
              '/': <FileEntry>[_dir('/Need2fa')],
              '/Need2fa': <FileEntry>[_file('/Need2fa/secret2fa.mkv')],
            },
            kLocalServerId: <String, List<FileEntry>>{
              '/home/demo': <FileEntry>[_file('/home/demo/local_primary.txt')],
            },
          },
        );
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            localRootsProvider.overrideWithValue(const <LocalRootEntry>[
              LocalRootEntry(name: 'Home', path: '/home/demo', kind: 'home'),
            ]),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select(kLocalServerId);
        await container.read(browserProvider.notifier).load(path: '/home/demo');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: DesktopSecondaryPane(
                  primaryServerId: kLocalServerId,
                  primaryPath: '/home/demo',
                  onLocationChanged: (_, _) {},
                  onTransferToPrimary: ({
                    required srcServerId,
                    required srcDir,
                    required names,
                    required isMove,
                  }) async => false,
                  onClose: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final secondaryProv = directoryPaneProvider(BrowserPaneId.secondary);
        expect(container.read(secondaryPaneServerIdProvider), 'srv-a');
        expect(container.read(secondaryProv).path, '/');

        // Enable 2FA requirement on `srv-a` and double-click `/Need2fa`.
        repo.serversRequiring2fa.add('srv-a');
        final twoFaTile = find.text('Need2fa').first;
        await tester.tap(twoFaTile);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(twoFaTile);
        await tester.pumpAndSettle();

        // Cancel initial 2FA modal -> banner remains on secondary with Verify action.
        await tester.tap(find.text('取消').last);
        await tester.pumpAndSettle();
        expect(container.read(secondaryProv).path, '/');
        expect(container.read(secondaryProv).pendingTargetPath, '/Need2fa');
        expect(find.byType(BrowserErrorBanner), findsOneWidget);

        // Tap Verify on the secondary BrowserErrorBanner -> verifies `srv-a` (NOT primary)
        // and auto-retries `/Need2fa` on secondary!
        await tester.tap(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.text('验证并登录'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.byType(TextField),
          ),
          '123456',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text('验证并登录'),
          ),
        );
        await tester.pumpAndSettle();

        expect(container.read(secondaryProv).path, '/Need2fa');
        expect(
          container.read(secondaryProv).entries.single.name,
          'secret2fa.mkv',
        );
        expect(container.read(browserProvider).path, '/home/demo');
        expect(
          container.read(browserProvider).entries.single.name,
          'local_primary.txt',
        );
      },
    );
  });

  group('4. MobileShell commit-on-success regression tests', () {
    testWidgets(
      'keeps parent breadcrumb & system Back on denied folder, preserves search results on denied tap, and Files Home failed favorite does not leak prior folder',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': <FileEntry>[_dir('/Movies'), _file('/root_file.mkv')],
              '/Movies': <FileEntry>[
                _dir('/Movies/AndroidData'),
                _file('/Movies/good.mkv'),
              ],
            },
          },
        );
        repo.listErrors[('srv-openlist', '/Movies/AndroidData')] =
            '[PERMISSION_DENIED] access denied';
        repo.listErrors[('srv-openlist', '/BrokenFav')] =
            '[PERMISSION_DENIED] access denied';
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            allFilesPermissionProvider.overrideWith(
              () => _AlwaysGrantedAllFiles(),
            ),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container
            .read(libraryProvider.notifier)
            .toggleFavorite(
              serverId: 'srv-openlist',
              entry: _dir('/BrokenFav'),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: MobileShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter site from Files Home -> '/' -> '/Movies'.
        await tester.tap(find.text('Living Room NAS').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        await tester.tap(find.text('Movies').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');

        // Tap denied subfolder `AndroidData` -> breadcrumb & list stay on `/Movies`!
        await tester.tap(find.text('AndroidData').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/Movies');
        expect(
          container.read(browserProvider).pendingTargetPath,
          '/Movies/AndroidData',
        );
        expect(find.text('good.mkv'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(BrowserErrorBanner),
            matching: find.textContaining('AndroidData:'),
          ),
          findsOneWidget,
        );

        // Search mode: search for `AndroidData`, tap it -> stays in search mode with results!
        await tester.tap(find.byTooltip('Search this folder'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, 'AndroidData');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isTrue);

        await tester.tap(find.text('AndroidData').last);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isTrue);
        expect(
          container.read(browserProvider).entries.single.name,
          'AndroidData',
        );

        // Exit search, then simulate system Back -> jumps directly from '/Movies' to '/'!
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isFalse);

        final popScope = tester.widget<PopScope<dynamic>>(
          find.byWidgetPredicate((w) => w is PopScope).first,
        );
        popScope.onPopInvokedWithResult?.call(false, null);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');

        // Return to Files Home, switch to Library tab, tap failing favorite `/BrokenFav` ->
        // must NOT leak `'/'` entries (`root_file.mkv`)!
        popScope.onPopInvokedWithResult?.call(false, null);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Library'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('BrokenFav').first);
        await tester.pumpAndSettle();

        expect(container.read(browserProvider).path, '/BrokenFav');
        expect(container.read(browserProvider).entries, isEmpty);
        expect(container.read(browserProvider).hasLoaded, isFalse);
        expect(find.text('root_file.mkv'), findsNothing);
      },
    );

    testWidgets(
      'mobile preserves scroll offset on denied folder tap and resets scroll to 0.0 when entering a readable subfolder',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': <FileEntry>[
                for (var i = 0; i < 25; i++)
                  _dir('/A_Dir_${i.toString().padLeft(2, '0')}'),
                _dir('/DeniedChild'),
                _dir('/ReadableChild'),
                for (var i = 0; i < 20; i++)
                  _file('/Z_File_${i.toString().padLeft(2, '0')}.mkv'),
              ],
              '/ReadableChild': <FileEntry>[
                for (var i = 0; i < 25; i++)
                  _file(
                    '/ReadableChild/item_${i.toString().padLeft(2, '0')}.mkv',
                  ),
              ],
            },
          },
        );
        repo.listErrors[('srv-openlist', '/DeniedChild')] =
            '[PERMISSION_DENIED] access denied';
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            allFilesPermissionProvider.overrideWith(
              () => _AlwaysGrantedAllFiles(),
            ),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: MobileShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Living Room NAS').first);
        await tester.pumpAndSettle();

        // Scroll down until `DeniedChild` is visible well past 0.
        Finder mobileScrollableFinder() => find
            .descendant(
              of: find.byType(ListView).last,
              matching: find.byType(Scrollable),
            )
            .first;
        ScrollableState currentMobileScrollable() =>
            tester.state<ScrollableState>(mobileScrollableFinder());
        await tester.scrollUntilVisible(
          find.text('DeniedChild'),
          250,
          scrollable: mobileScrollableFinder(),
        );
        await tester.pumpAndSettle();
        final scrollBefore = currentMobileScrollable().position.pixels;
        expect(scrollBefore, greaterThan(400));

        // Tap denied child -> stays on '/' and preserves scroll position!
        await tester.tap(find.text('DeniedChild').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
        expect(currentMobileScrollable().position.pixels, greaterThan(400));

        // Tap readable child -> commits '/ReadableChild' and resets scroll to 0.0!
        await tester.scrollUntilVisible(
          find.text('ReadableChild'),
          120,
          scrollable: mobileScrollableFinder(),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('ReadableChild').first);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/ReadableChild');
        expect(currentMobileScrollable().position.pixels, 0.0);
      },
    );
  });

  group('5. TvShell commit-on-success & focus recovery regression tests', () {
    testWidgets(
      'denied folder shows target-named SnackBar, keeps parent grid, and restores exact D-pad card focus in normal, search, and A-Z bucket modes',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final entries = <FileEntry>[
          for (var i = 0; i < 48; i++)
            _dir('/A_Folder_${i.toString().padLeft(2, '0')}'),
          _dir('/B_Normal'),
          _dir('/B_Restricted'),
          _dir('/C_Folder'),
        ];
        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{'/': entries},
          },
        );
        repo.listErrors[('srv-openlist', '/B_Restricted')] =
            '[PERMISSION_DENIED] access denied';
        repo.listErrors[('srv-openlist', '/A_Folder_01')] =
            '[PERMISSION_DENIED] access denied';
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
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
              theme: AppTheme.dark(),
              home: TvShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');

        // 1) Normal mode: move to card 1 (`A_Folder_01`, denied) and press Select!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-1');

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
        expect(find.textContaining('A_Folder_01:'), findsOneWidget);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-1');

        // 2) A-Z bucket mode: move up to bucket strip, navigate to 'B', select,
        // move down to card 0 (`B_Normal`), right to card 1 (`B_Restricted`), press Select!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        // ALL -> A -> B (2 right presses; '#' sits at the end of kTvJumpBuckets)
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-bucket-B');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-1');

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
        expect(find.textContaining('B_Restricted:'), findsOneWidget);
        // Must return to `tv-card-1` inside bucket B (NOT card 0, NOT `tv-loading-anchor`)!
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-1');

        // 3) Search mode: search 'B_', focus card 1 (`B_Restricted`), press Select!
        await container.read(browserProvider.notifier).search('B_');
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isTrue);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-0');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-1');

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).isSearching, isTrue);
        expect(container.read(browserProvider).path, '/');
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-1');
      },
    );

    testWidgets(
      'cancelling FolderPasswordDialog on TV restores D-pad focus to tv-card-N instead of tv-loading-anchor',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': <FileEntry>[
                _dir('/Anime'),
                _dir('/Movies'),
                _dir('/Private'),
              ],
              '/Private': <FileEntry>[_file('/Private/vault.mkv')],
            },
          },
        );
        repo.requiredPasswords[('srv-openlist', '/Private')] = 'hunter2';
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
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
              theme: AppTheme.dark(),
              home: TvShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Move right twice to card 2 (`/Private`) and press Select.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-2');

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(FolderPasswordDialog), findsOneWidget);
        expect(container.read(browserProvider).path, '/');

        // Tap Cancel on FolderPasswordDialog.
        await tester.tap(
          find.descendant(
            of: find.byType(FolderPasswordDialog),
            matching: find.text('Cancel'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(FolderPasswordDialog), findsNothing);
        expect(container.read(browserProvider).path, '/');
        expect(container.read(browserProvider).errorMessage, isNull);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-card-2',
          reason: 'TV D-pad focus must return to tv-card-2 and NEVER stall on tv-loading-anchor',
        );
      },
    );

    testWidgets(
      'cancelling OpenList2faDialog on TV dismisses pending error and restores D-pad focus to tv-card-N instead of tv-loading-anchor',
      (tester) async {
        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-openlist': <String, List<FileEntry>>{
              '/': <FileEntry>[
                _dir('/Anime'),
                _dir('/Movies'),
                _dir('/Need2fa'),
              ],
              '/Need2fa': <FileEntry>[_file('/Need2fa/secret.mkv')],
            },
          },
        );
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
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
              theme: AppTheme.dark(),
              home: TvShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Focus card 2 (`/Need2fa`), then enable 2FA requirement and press Select.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-card-2');

        repo.serversRequiring2fa.add('srv-openlist');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        expect(container.read(browserProvider).path, '/');

        // Cancel 2FA dialog -> dismissOnCancel clears pending error & focus returns to tv-card-2!
        await tester.tap(find.text('取消').last);
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
        expect(container.read(browserProvider).path, '/');
        expect(container.read(browserProvider).errorMessage, isNull);
        expect(container.read(browserProvider).pendingTargetPath, isNull);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'tv-card-2',
          reason: 'TV D-pad focus must return to tv-card-2 after cancelling 2FA modal',
        );
      },
    );
  });

  group('6. OrbisDestinationPickerDialog commit-on-success regression tests', () {
    testWidgets(
      'clicking protected subfolder keeps breadcrumb & sibling list mounted with dismissible error banner and valid parent confirmation; offline site disables confirm/new-folder without false read-only banner',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _CommitNavFakeRepo(
          servers: <ServerConfig>[
            _site('srv-a', 'Site A'),
            _site('srv-offline', 'Offline NAS'),
          ],
          serverTrees: <String, Map<String, List<FileEntry>>>{
            'srv-a': <String, List<FileEntry>>{
              '/': <FileEntry>[_dir('/Protected'), _dir('/Sibling')],
            },
          },
        );
        repo.listErrors[('srv-a', '/Protected')] =
            '[PERMISSION_DENIED] access denied';
        repo.offlineServers.add('srv-offline');
        addTearDown(repo.dispose);

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            pathPermissionsProvider((serverId: 'srv-a', path: '/'))
                .overrideWith((ref) async => defaultAccountPermissions),
            pathPermissionsProvider((serverId: 'srv-offline', path: '/'))
                .overrideWith((ref) async => defaultAccountPermissions),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-a');

        OrbisDestinationChoice? pickedChoice;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Consumer(
                builder: (context, ref, _) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () async {
                        pickedChoice = await showOrbisDestinationPickerDialog(
                          context: context,
                          ref: ref,
                          currentServerId: 'srv-a',
                          currentPath: '/',
                          isMove: true,
                        );
                      },
                      child: const Text('Open Picker'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Picker'));
        await tester.pumpAndSettle();
        expect(find.text('Protected'), findsOneWidget);
        expect(find.text('Sibling'), findsOneWidget);

        // 1) Tap protected subfolder -> stays at '/', sibling list remains visible,
        // dismissible error banner appears above list.
        await tester.tap(find.text('Protected'));
        await tester.pumpAndSettle();

        expect(find.text('Sibling'), findsOneWidget);
        expect(find.textContaining('Protected:'), findsOneWidget);
        expect(find.text('Site A · /'), findsOneWidget);

        // Dismiss the inline error banner via its close button.
        final dismissIcons = find.descendant(
          of: find.byType(Dialog),
          matching: find.byIcon(Icons.close_rounded),
        );
        // Header close button is first; inline banner dismiss button is last.
        await tester.tap(dismissIcons.last);
        await tester.pumpAndSettle();
        expect(find.textContaining('Protected:'), findsNothing);

        // 2) Switch to offline site -> confirm & new folder buttons disabled,
        // Retry button visible, and NO misleading read-only banner shown!
        await tester.tap(find.text('Offline NAS'));
        await tester.pumpAndSettle();

        expect(find.text('Retry'), findsOneWidget);
        expect(find.textContaining('Destination is read-only'), findsNothing);
        final confirmBtn = tester.widget<FilledButton>(
          find.ancestor(
            of: find.text('Move Here'),
            matching: find.byWidgetPredicate((w) => w is FilledButton),
          ),
        );
        expect(confirmBtn.onPressed, isNull);

        final newFolderBtn = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.create_new_folder_outlined),
        );
        expect(newFolderBtn.onPressed, isNull);
        expect(newFolderBtn.tooltip, 'New folder');

        // Tapping Retry on offline site bypasses cache (`refresh: true`).
        repo.recordedListCalls.clear();
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(
          repo.recordedListCalls.any(
            (c) => c.serverId == 'srv-offline' && c.refresh,
          ),
          isTrue,
        );

        // 3) Switch back to Site A -> createSubfolder whose post-create listing
        // fails with [PERMISSION_DENIED] MUST keep `_targetPath` at `'/'`!
        await tester.tap(find.text('Site A').first);
        await tester.pumpAndSettle();
        repo.listErrors[('srv-a', '/UnreadableNew')] =
            '[PERMISSION_DENIED] cannot open newly created dir';
        await tester.tap(
          find.widgetWithIcon(IconButton, Icons.create_new_folder_outlined),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'UnreadableNew',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('OK'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Site A · /'), findsOneWidget);
        expect(find.textContaining('UnreadableNew:'), findsOneWidget);

        // Can still confirm valid parent directory `'/'`!
        await tester.tap(find.text('Move Here'));
        await tester.pumpAndSettle();

        expect(pickedChoice, isNotNull);
        expect(pickedChoice!.serverId, 'srv-a');
        expect(pickedChoice!.dirPath, '/');
      },
    );
  });
}

class _AlwaysGrantedAllFiles extends AllFilesPermissionNotifier {
  @override
  Future<bool> build() async => true;
}
