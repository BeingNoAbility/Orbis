import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/external_app_launcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/atomic_json_store.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/browser/controllers/smart_external_opener.dart';
import 'package:orbis/features/preview/epub_parser.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

import '../fakes/fake_core_repository.dart';

class _ControllableSecureStorage extends FlutterSecureStorage {
  _ControllableSecureStorage() : super();

  final Map<String, String> backing = <String, String>{};
  Exception? readError;
  Exception? writeError;
  Exception? deleteError;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (writeError != null) throw writeError!;
    if (value == null) {
      backing.remove(key);
    } else {
      backing[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (readError != null) throw readError!;
    return backing[key];
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (deleteError != null) throw deleteError!;
    backing.remove(key);
  }
}

void main() {
  group('D-SEC-01..03: PlatformKeychainSecretStore symmetric error & fallback hygiene', () {
    test('readPassword throws TransientSecretStoreException on transient OS failure', () async {
      final storage = _ControllableSecureStorage()
        ..readError = PlatformException(code: 'KEYSTORE_LOCKED');
      final store = PlatformKeychainSecretStore(storage: storage);

      await expectLater(
        () => store.readPassword('srv-1'),
        throwsA(isA<TransientSecretStoreException>()),
      );
      expect(store.isPersistent, isTrue);
    });

    test('writePassword throws TransientSecretStoreException without poisoning fallback', () async {
      final storage = _ControllableSecureStorage()
        ..writeError = PlatformException(code: 'KEYCHAIN_BUSY');
      final store = PlatformKeychainSecretStore(storage: storage);

      await expectLater(
        () => store.writePassword('srv-2', 'super-secret'),
        throwsA(isA<TransientSecretStoreException>()),
      );
      expect(store.isPersistent, isTrue);

      storage.writeError = null;
      expect(await store.readPassword('srv-2'), isNull);
    });

    test(
      'deletePassword throws on transient error and evicts fallback on success',
      () async {
        final storage = _ControllableSecureStorage();
        final store = PlatformKeychainSecretStore(storage: storage);

        await store.writePassword('srv-3', 'pw-3');
        expect(await store.readPassword('srv-3'), 'pw-3');

        storage.deleteError = PlatformException(code: 'KEYSTORE_IO');
        await expectLater(
          () => store.deletePassword('srv-3'),
          throwsA(isA<TransientSecretStoreException>()),
        );

        storage.deleteError = null;
        await store.deletePassword('srv-3');
        // Even if native storage subsequently errors, fallback must NOT resurrect deleted secret.
        storage.readError = PlatformException(code: 'KEYSTORE_LOCKED');
        await expectLater(
          () => store.readPassword('srv-3'),
          throwsA(isA<TransientSecretStoreException>()),
        );
      },
    );
  });

  group(
    'D-PERS-01..02: AtomicJsonStore read error propagation & write coalescing',
    () {
      test(
        'read() rethrows FileSystemException instead of returning null',
        () async {
          final tmpDir = await Directory.systemTemp.createTemp(
            'orbis_atomic_read_',
          );
          addTearDown(() async {
            if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
          });

          // Write invalid UTF-8 bytes so file.exists() is true and file.readAsString()
          // throws FileSystemException across Linux, macOS, and Windows (even as root).
          final unreadable = File(p.join(tmpDir.path, 'settings.json'));
          await unreadable.writeAsBytes(const <int>[0xFF, 0xFE, 0x80, 0xFF]);

          final store = AtomicJsonStore<String>(
            fileName: 'settings.json',
            encode: (v) => v,
            decode: (raw) => raw,
            supportDirectory: tmpDir,
          );

          await expectLater(store.read, throwsA(isA<FileSystemException>()));
        },
      );

      test('concurrent write() calls coalesce and always persist the newest snapshot', () async {
        final tmpDir = await Directory.systemTemp.createTemp(
          'orbis_atomic_write_',
        );
        addTearDown(() async {
          if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
        });

        var encodeCount = 0;
        late final AtomicJsonStore<int> store;
        store = AtomicJsonStore<int>(
          fileName: 'state.json',
          encode: (v) {
            encodeCount += 1;
            // While writing the first value, enqueue a final value so _drainWrites must loop.
            if (v == 1) {
              unawaited(store.write(99));
            }
            return jsonEncode(<String, int>{'seq': v});
          },
          decode: (raw) =>
              ((jsonDecode(raw) as Map<String, Object?>)['seq']! as num)
                  .toInt(),
          supportDirectory: tmpDir,
        );

        final f1 = store.write(1);
        final f2 = store.write(2);
        final f3 = store.write(3);
        await Future.wait(<Future<void>>[f1, f2, f3]);
        expect(await store.read(), 99);
        // Enqueue one more after active drain settles to confirm fresh drain scheduling.
        await store.write(100);

        expect(encodeCount, greaterThanOrEqualTo(2));
        expect(await store.read(), 100);
      });
    },
  );

  group('D-SYNC-01..03: ConfigSyncService export redaction, local filter & scheme validation', () {
    test('exportBundle redacts passwords by default and omits local/sidecar servers', () async {
      final vault = MemorySecretStore();
      await vault.writePassword('srv-nas', 'top-secret-pw');

      const servers = <ServerConfig>[
        ServerConfig(
          id: 'srv-nas',
          name: 'Home NAS',
          serverType: ServerType.openList,
          baseUrl: 'https://nas.example.com',
          username: 'alice',
          password: 'inline-secret-must-not-leak',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        ),
        ServerConfig(
          id: kLocalServerId,
          name: 'Local Device',
          serverType: ServerType.webDav,
          baseUrl: 'http://127.0.0.1',
          username: '',
          password: '',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        ),
        ServerConfig(
          id: kLocalOpenListServerId,
          name: 'Local OpenList Sidecar',
          serverType: ServerType.openList,
          baseUrl: 'http://127.0.0.1:5244',
          username: 'admin',
          password: 'sidecar-pw',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        ),
      ];

      final redactedJson = await ConfigSyncService.exportBundle(
        servers: servers,
        secretStore: vault,
        settings: const AppSettingsState(),
      );
      final redacted = jsonDecode(redactedJson) as Map<String, Object?>;
      final exportedServers = (redacted['servers']! as List<Object?>)
          .cast<Map<String, Object?>>();

      expect(exportedServers, hasLength(1));
      expect(exportedServers.single['name'], 'Home NAS');
      expect(exportedServers.single['password'], isEmpty);
      expect(redactedJson, isNot(contains('top-secret-pw')));
      expect(redactedJson, isNot(contains('inline-secret-must-not-leak')));
      expect(redactedJson, isNot(contains('sidecar-pw')));

      // Explicit includePasswords: true reads from vault while still filtering local/sidecar.
      final withPwJson = await ConfigSyncService.exportBundle(
        servers: servers,
        secretStore: vault,
        settings: const AppSettingsState(),
        includePasswords: true,
      );
      final withPwServers =
          ((jsonDecode(withPwJson) as Map<String, Object?>)['servers']!
                  as List<Object?>)
              .cast<Map<String, Object?>>();
      expect(withPwServers, hasLength(1));
      expect(withPwServers.single['password'], 'top-secret-pw');
    });

    test('importBundle rejects non-http/https schemes and imports valid http/https sites', () async {
      final repo = FakeCoreRepository(servers: const <ServerConfig>[]);
      addTearDown(repo.dispose);
      final vault = MemorySecretStore();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(vault),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      await container.read(serverListProvider.future);
      final payload = jsonEncode(<String, Object?>{
        'format': kOrbisSyncFormat,
        'version': kOrbisSyncVersion,
        'servers': <Map<String, Object?>>[
          <String, Object?>{
            'name': 'Bad File',
            'serverType': 'webDav',
            'baseUrl': 'file:///etc/passwd',
          },
          <String, Object?>{
            'name': 'Bad JS',
            'serverType': 'openList',
            'baseUrl': 'javascript:alert(1)',
          },
          <String, Object?>{
            'name': 'Bad FTP',
            'serverType': 'webDav',
            'baseUrl': 'ftp://files.example.com/pub',
          },
          <String, Object?>{
            'name': 'Good HTTPS',
            'serverType': 'openList',
            'baseUrl': 'https://cloud.example.com:5244',
          },
        ],
      });

      final result = await ConfigSyncService.importBundle(
        payload,
        existingServers: const <ServerConfig>[],
        secretStore: vault,
        serverListNotifier: container.read(serverListProvider.notifier),
      );

      expect(result.added, 1);
      expect(result.skipped, 3);
      final servers = await repo.listServers();
      expect(servers, hasLength(1));
      expect(servers.single.baseUrl, 'https://cloud.example.com:5244');
    });
  });

  group(
    'D-EPUB-01..02: EPUB ZIP path normalization and fragment/query stripping',
    () {
      test('resolveEpubZipPath collapses .. traversal and strips #fragment and ?query', () {
        expect(
          resolveEpubZipPath('OEBPS/Text', '../Images/cover.jpg'),
          'OEBPS/Images/cover.jpg',
        );
        expect(
          resolveEpubZipPath('OEBPS/Text', '../../../../etc/passwd'),
          'etc/passwd',
        );
        expect(
          resolveEpubZipPath('OEBPS/Text', 'ch01.xhtml#sec-2'),
          'OEBPS/Text/ch01.xhtml',
        );
        expect(
          resolveEpubZipPath('OEBPS/Text', 'ch02.xhtml?ver=3#top'),
          'OEBPS/Text/ch02.xhtml',
        );
        expect(
          resolveEpubZipPath('OEBPS/Text', '../ch03.xhtml?lang=en#p1'),
          'OEBPS/ch03.xhtml',
        );
      });
    },
  );

  group('D-SUB-01: SidecarSubtitleMatcher stem boundary separation', () {
    test('rejects sibling stem prefixes without separator and matches delimited stems', () {
      const entries = <FileEntry>[
        FileEntry(
          name: 'Movie2.srt',
          path: '/Movies/Movie2.srt',
          isDir: false,
          size: 1024,
          modifiedAt: 1,
          fileType: FileType.text,
        ),
        FileEntry(
          name: 'MovieExtra.ass',
          path: '/Movies/MovieExtra.ass',
          isDir: false,
          size: 1024,
          modifiedAt: 1,
          fileType: FileType.text,
        ),
        FileEntry(
          name: 'Movie.zh.ass',
          path: '/Movies/Movie.zh.ass',
          isDir: false,
          size: 1024,
          modifiedAt: 1,
          fileType: FileType.text,
        ),
        FileEntry(
          name: 'Movie_en.srt',
          path: '/Movies/Movie_en.srt',
          isDir: false,
          size: 1024,
          modifiedAt: 1,
          fileType: FileType.text,
        ),
      ];

      final candidates = SidecarSubtitleMatcher.findCandidates(
        videoFileName: 'Movie.mkv',
        directoryEntries: entries,
      );
      final byName = <String, SidecarSubtitleCandidate>{
        for (final c in candidates) c.entry.name: c,
      };

      expect(byName['Movie2.srt']!.isDirectMatch, isFalse);
      expect(byName['MovieExtra.ass']!.isDirectMatch, isFalse);
      expect(byName['Movie.zh.ass']!.isDirectMatch, isTrue);
      expect(byName['Movie_en.srt']!.isDirectMatch, isTrue);
      expect(
        SidecarSubtitleMatcher.pickAutoSubtitle(
          videoFileName: 'Movie.mkv',
          directoryEntries: entries,
        )?.entry.name,
        'Movie.zh.ass',
      );
    });
  });

  group('D-ERR-01: Typed CoreFfiError formatting coverage', () {
    test('maps every CoreErrorCode including cancelled and twoFactorRequired distinctly', () {
      final l10nEn = l10nForLocale(const Locale('en'));
      final l10nZh = l10nForLocale(const Locale('zh'));

      final cancelledMsg = formatCoreError(
        const CoreFfiError(code: CoreErrorCode.cancelled, message: 'aborted'),
        l10nEn,
      );
      final twoFaMsg = formatCoreError(
        const CoreFfiError(
          code: CoreErrorCode.twoFactorRequired,
          message: 'otp needed',
        ),
        l10nEn,
      );
      final authMsg = formatCoreError(
        const CoreFfiError(code: CoreErrorCode.auth, message: '401'),
        l10nEn,
      );
      final genericMsg = l10nEn.operationFailedPleaseRetry;

      expect(cancelledMsg, l10nEn.operationCancelled);
      expect(cancelledMsg, isNot(genericMsg));
      expect(twoFaMsg, l10nEn.twoFactorRequiredError);
      expect(twoFaMsg, isNot(authMsg));
      expect(twoFaMsg, isNot(genericMsg));

      // Verify every single enum value produces non-empty localized copy in both EN and ZH.
      for (final code in CoreErrorCode.values) {
        final err = CoreFfiError(code: code, message: 'detail');
        expect(formatCoreError(err, l10nEn).trim(), isNotEmpty);
        expect(formatCoreError(err, l10nZh).trim(), isNotEmpty);
      }
    });
  });

  group('D-EXT-01: SmartExternalOpener protects auth-required targets and companions', () {
    testWidgets(
      'requiresAuth video target opens fallback dialog instead of direct external launch',
      (tester) async {
        final launchedUrls = <String>[];
        ExternalAppLauncher.debugExternalMediaResultLauncher =
            ({
              required url,
              required mimeType,
              title,
              headers = const <String, String>{},
              customPlayerPath,
              startPosition,
              required expectResult,
              required subtitleTracks,
              required audioTracks,
            }) async {
              launchedUrls.add(url);
              return const ExternalMediaLaunchResult(launched: true);
            };
        addTearDown(() {
          ExternalAppLauncher.debugExternalMediaResultLauncher = null;
        });

        final repo = FakeCoreRepository()
          ..externalLaunchTargetOverride =
              ({required serverId, required path, password}) =>
                  const ExternalLaunchTarget(
                    url: 'https://private-nas.example/dav/movie.mkv',
                    headers: <HeaderPair>[
                      HeaderPair(
                        name: 'Authorization',
                        value: 'Basic c2VjcmV0',
                      ),
                    ],
                    isLocal: false,
                    isDirectPassthrough: true,
                    requiresAuth: true,
                    mimeType: 'video/x-matroska',
                    fallbackProxyUrl: 'http://127.0.0.1:45678/stream/1',
                    size: 1024 * 1024,
                    providerLabel: 'WebDAV',
                  );
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => FilledButton(
                    onPressed: () {
                      unawaited(
                        SmartExternalOpener.open(
                          context: context,
                          ref: ref,
                          serverId: 'srv-openlist',
                          entry: const FileEntry(
                            name: 'movie.mkv',
                            path: '/Movies/movie.mkv',
                            isDir: false,
                            size: 1024 * 1024,
                            modifiedAt: 1,
                            fileType: FileType.video,
                          ),
                        ),
                      );
                    },
                    child: const Text('Launch'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Launch'));
        await tester.pumpAndSettle();

        // Must show fallback dialog instead of launching auth-gated URL directly.
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(launchedUrls, isEmpty);

        // Dismiss dialog cleanly.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'auth-gated companion audio/subtitle never pass raw upstream URL directly',
      (tester) async {
        final capturedSubs = <ExternalCompanionTrack>[];
        final capturedAudios = <ExternalCompanionTrack>[];
        ExternalAppLauncher.debugExternalMediaResultLauncher =
            ({
              required url,
              required mimeType,
              title,
              headers = const <String, String>{},
              customPlayerPath,
              startPosition,
              required expectResult,
              required subtitleTracks,
              required audioTracks,
            }) async {
              capturedSubs.addAll(subtitleTracks);
              capturedAudios.addAll(audioTracks);
              return const ExternalMediaLaunchResult(launched: true);
            };
        addTearDown(() {
          ExternalAppLauncher.debugExternalMediaResultLauncher = null;
        });

        final repo =
            FakeCoreRepository(
                tree: const <String, List<FileEntry>>{
                  '/Movies': <FileEntry>[
                    FileEntry(
                      name: 'film.mkv',
                      path: '/Movies/film.mkv',
                      isDir: false,
                      size: 1024 * 1024,
                      modifiedAt: 1,
                      fileType: FileType.video,
                    ),
                    FileEntry(
                      name: 'film.zh.srt',
                      path: '/Movies/film.zh.srt',
                      isDir: false,
                      size: 10 * 1024 * 1024, // > 5 MiB skips local staging, forcing proxy/drop decision
                      modifiedAt: 1,
                      fileType: FileType.text,
                    ),
                    FileEntry(
                      name: 'film.dts.mka',
                      path: '/Movies/film.dts.mka',
                      isDir: false,
                      size: 50 * 1024 * 1024,
                      modifiedAt: 1,
                      fileType: FileType.audio,
                    ),
                  ],
                },
              )
              ..externalLaunchTargetOverride =
                  ({required serverId, required path, password}) {
                    if (path.endsWith('.mkv')) {
                      return const ExternalLaunchTarget(
                        url: 'https://cdn.example/public/film.mkv',
                        headers: <HeaderPair>[],
                        isLocal: false,
                        isDirectPassthrough: true,
                        requiresAuth: false,
                        mimeType: 'video/x-matroska',
                        fallbackProxyUrl: null,
                        size: 1024 * 1024,
                        providerLabel: 'OpenList',
                      );
                    }
                    return ExternalLaunchTarget(
                      url: 'https://private-nas.example/secret$path',
                      headers: const <HeaderPair>[
                        HeaderPair(
                          name: 'Authorization',
                          value: 'Bearer secret',
                        ),
                      ],
                      isLocal: false,
                      isDirectPassthrough: true,
                      requiresAuth: true,
                      mimeType: path.endsWith('.mka')
                          ? 'audio/x-matroska'
                          : 'application/x-subrip',
                      fallbackProxyUrl: 'http://127.0.0.1:45678/proxy$path',
                      size: 10 * 1024 * 1024,
                      providerLabel: 'WebDAV',
                    );
                  };
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => FilledButton(
                    onPressed: () {
                      unawaited(
                        SmartExternalOpener.open(
                          context: context,
                          ref: ref,
                          serverId: 'srv-openlist',
                          entry: const FileEntry(
                            name: 'film.mkv',
                            path: '/Movies/film.mkv',
                            isDir: false,
                            size: 1024 * 1024,
                            modifiedAt: 1,
                            fileType: FileType.video,
                          ),
                        ),
                      );
                    },
                    child: const Text('LaunchDirect'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('LaunchDirect'));
        await tester.pumpAndSettle();

        // Auth-gated companion tracks must NEVER forward raw upstream `private-nas.example` URL.
        for (final sub in capturedSubs) {
          expect(sub.uriOrPath, isNot(contains('private-nas.example')));
        }
        expect(capturedAudios, hasLength(1));
        expect(
          capturedAudios.single.uriOrPath,
          'http://127.0.0.1:45678/proxy/Movies/film.dts.mka',
        );
      },
    );
  });
}
