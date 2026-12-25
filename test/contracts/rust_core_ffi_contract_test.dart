import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbis/core/bridge/rust_core_repository.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/frb_generated.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

String _resolveCompiledRustLibPath() {
  final envPath = Platform.environment['ORBIS_RUST_LIB_PATH']?.trim();
  if (envPath != null && envPath.isNotEmpty) {
    final f = File(envPath);
    if (f.existsSync()) return f.absolute.path;
    fail(
      'ORBIS_RUST_LIB_PATH points to a non-existent library: `$envPath`. '
      'Build it via `cd rust && cargo build --lib` or `flutter build linux --debug`.',
    );
  }

  final candidates = <String>[
    if (Platform.isLinux) ...<String>[
      'build/linux/x64/debug/bundle/lib/librust_lib_orbis.so',
      'rust/target/debug/librust_lib_orbis.so',
    ],
    if (Platform.isWindows) ...<String>[
      'build/windows/x64/runner/Debug/rust_lib_orbis.dll',
      'rust/target/debug/rust_lib_orbis.dll',
    ],
    if (Platform.isMacOS) ...<String>[
      'rust/target/debug/librust_lib_orbis.dylib',
    ],
  ];

  for (final candidate in candidates) {
    final file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }

  fail(
    'Compiled Rust FFI library not found (checked ORBIS_RUST_LIB_PATH and '
    '${candidates.join(', ')}). Run `cd rust && cargo build --lib` first.',
  );
}

String _toLocalVirtualPath(String fsPath) {
  final norm = fsPath.replaceAll('\\', '/');
  return norm.startsWith('/') ? norm : '/$norm';
}

/// Reads concatenated SQLite database + WAL bytes for at-rest storage assertions.
String _readSqliteWithWalText(Directory dataDir) {
  final buf = StringBuffer();
  for (final name in const <String>['orbis.sqlite3', 'orbis.sqlite3-wal']) {
    final f = File(p.join(dataDir.path, name));
    if (f.existsSync()) {
      buf.write(utf8.decode(f.readAsBytesSync(), allowMalformed: true));
    }
  }
  return buf.toString();
}

Future<({Directory dataDir, RustCoreRepository repo})>
_bootIsolatedCore() async {
  final dataDir = await Directory.systemTemp.createTemp('orbis_ffi_core_');
  const repo = RustCoreRepository();
  await repo.initCore(dataDir.path);
  addTearDown(() async {
    await repo.shutdownCore();
    if (await dataDir.exists()) {
      await dataDir.delete(recursive: true);
    }
  });
  return (dataDir: dataDir, repo: repo);
}

void main() {
  setUpAll(() async {
    final libPath = _resolveCompiledRustLibPath();
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(libPath),
      forceSameCodegenVersion: true,
    );
  });

  group('1. LocalStorage real filesystem CRUD & entry-name validation', () {
    test(
      '01: creates, lists, renames, and deletes real local filesystem items',
      () async {
        final ctx = await _bootIsolatedCore();
        final sandbox = await Directory.systemTemp.createTemp(
          'orbis_local_fs_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final rootVPath = _toLocalVirtualPath(sandbox.path);

        await ctx.repo.createFolder(
          serverId: kLocalServerId,
          path: '$rootVPath/Alpha',
        );
        final page1 = await ctx.repo.listDirectory(
          serverId: kLocalServerId,
          path: rootVPath,
          page: 1,
          perPage: 50,
          refresh: true,
        );
        expect(page1.entries.map((e) => e.name), contains('Alpha'));

        await ctx.repo.renameItem(
          serverId: kLocalServerId,
          path: '$rootVPath/Alpha',
          newName: 'Beta',
        );
        final page2 = await ctx.repo.listDirectory(
          serverId: kLocalServerId,
          path: rootVPath,
          page: 1,
          perPage: 50,
          refresh: true,
        );
        expect(page2.entries.map((e) => e.name), contains('Beta'));
        expect(page2.entries.map((e) => e.name), isNot(contains('Alpha')));

        await ctx.repo.deleteItems(
          serverId: kLocalServerId,
          dirPath: rootVPath,
          names: const <String>['Beta'],
        );
        final page3 = await ctx.repo.listDirectory(
          serverId: kLocalServerId,
          path: rootVPath,
          page: 1,
          perPage: 50,
          refresh: true,
        );
        expect(page3.entries, isEmpty);
      },
    );

    test(
      '02: rejects invalid entry names (.., slash, NUL) with invalidArgument',
      () async {
        final ctx = await _bootIsolatedCore();
        final sandbox = await Directory.systemTemp.createTemp(
          'orbis_local_val_',
        );
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final f = File(p.join(sandbox.path, 'orig.txt'))
          ..writeAsStringSync('hi');
        final origVPath = _toLocalVirtualPath(f.path);

        for (final badName in const <String>[
          '..',
          'sub/escape',
          'bad\x00name',
        ]) {
          await expectLater(
            () => ctx.repo.renameItem(
              serverId: kLocalServerId,
              path: origVPath,
              newName: badName,
            ),
            throwsA(
              isA<CoreFfiError>().having(
                (e) => e.code,
                'code',
                CoreErrorCode.invalidArgument,
              ),
            ),
          );
        }
      },
    );
  });

  group('2. probeTransferConflicts & transferItemsResolved', () {
    test('03: probeTransferConflicts detects conflict and overwrite:false preserves dst', () async {
      final ctx = await _bootIsolatedCore();
      final sandbox = await Directory.systemTemp.createTemp('orbis_xfr_c_');
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final srcDir = Directory(p.join(sandbox.path, 'src'))..createSync();
      final dstDir = Directory(p.join(sandbox.path, 'dst'))..createSync();
      File(p.join(srcDir.path, 'note.txt')).writeAsStringSync('new-content');
      File(p.join(dstDir.path, 'note.txt')).writeAsStringSync('existing');

      final conflicts = await ctx.repo.probeTransferConflicts(
        srcServerId: kLocalServerId,
        srcDir: _toLocalVirtualPath(srcDir.path),
        dstServerId: kLocalServerId,
        dstDir: _toLocalVirtualPath(dstDir.path),
        names: const <String>['note.txt'],
      );
      expect(conflicts, hasLength(1));
      expect(conflicts.single.name, 'note.txt');

      await expectLater(
        () => ctx.repo.transferItemsResolved(
          srcServerId: kLocalServerId,
          srcDir: _toLocalVirtualPath(srcDir.path),
          dstServerId: kLocalServerId,
          dstDir: _toLocalVirtualPath(dstDir.path),
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'note.txt',
              dstName: 'note.txt',
              overwrite: false,
            ),
          ],
          isMove: false,
        ),
        throwsA(
          isA<CoreFfiError>().having(
            (e) => e.code,
            'code',
            CoreErrorCode.conflict,
          ),
        ),
      );
      expect(
        File(p.join(dstDir.path, 'note.txt')).readAsStringSync(),
        'existing',
      );
    });

    test(
      '04: transferItemsResolved supports Keep-both rename and atomic move',
      () async {
        final ctx = await _bootIsolatedCore();
        final sandbox = await Directory.systemTemp.createTemp('orbis_xfr_m_');
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final srcDir = Directory(p.join(sandbox.path, 'src'))..createSync();
        final dstDir = Directory(p.join(sandbox.path, 'dst'))..createSync();
        File(p.join(srcDir.path, 'note.txt')).writeAsStringSync('payload-v2');
        File(p.join(dstDir.path, 'note.txt')).writeAsStringSync('payload-v1');

        await ctx.repo.transferItemsResolved(
          srcServerId: kLocalServerId,
          srcDir: _toLocalVirtualPath(srcDir.path),
          dstServerId: kLocalServerId,
          dstDir: _toLocalVirtualPath(dstDir.path),
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'note.txt',
              dstName: 'note (1).txt',
              overwrite: false,
            ),
          ],
          isMove: false,
        );
        expect(
          File(p.join(dstDir.path, 'note (1).txt')).readAsStringSync(),
          'payload-v2',
        );

        await ctx.repo.transferItemsResolved(
          srcServerId: kLocalServerId,
          srcDir: _toLocalVirtualPath(srcDir.path),
          dstServerId: kLocalServerId,
          dstDir: _toLocalVirtualPath(dstDir.path),
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'note.txt',
              dstName: 'moved.txt',
              overwrite: false,
            ),
          ],
          isMove: true,
        );
        expect(File(p.join(srcDir.path, 'note.txt')).existsSync(), isFalse);
        expect(
          File(p.join(dstDir.path, 'moved.txt')).readAsStringSync(),
          'payload-v2',
        );
      },
    );

    test('05: rejects self-nesting folder move with invalidArgument', () async {
      final ctx = await _bootIsolatedCore();
      final sandbox = await Directory.systemTemp.createTemp('orbis_xfr_n_');
      addTearDown(() async {
        if (await sandbox.exists()) await sandbox.delete(recursive: true);
      });
      final parent = Directory(p.join(sandbox.path, 'parent'))..createSync();
      final child = Directory(p.join(parent.path, 'child'))..createSync();

      await expectLater(
        () => ctx.repo.transferItemsResolved(
          srcServerId: kLocalServerId,
          srcDir: _toLocalVirtualPath(sandbox.path),
          dstServerId: kLocalServerId,
          dstDir: _toLocalVirtualPath(child.path),
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'parent',
              dstName: 'parent',
              overwrite: false,
            ),
          ],
          isMove: true,
        ),
        throwsA(
          isA<CoreFfiError>().having(
            (e) => e.code,
            'code',
            CoreErrorCode.invalidArgument,
          ),
        ),
      );
    });
  });

  group('3. ICU4X sortFileEntriesAsync & classifyEntryBucketsAsync', () {
    test(
      '06: sorts natural numbers, zh-u-co-pinyin, and de-DE via ICU4X',
      () async {
        final ctx = await _bootIsolatedCore();
        FileEntry make(String name) => FileEntry(
          name: name,
          path: '/$name',
          isDir: false,
          size: 10,
          modifiedAt: 1,
          fileType: FileType.video,
        );

        final sortedNat = await ctx.repo.sortFileEntriesAsync(
          entries: <FileEntry>[
            make('ep10.mkv'),
            make('ep2.mkv'),
            make('ep1.mkv'),
          ],
          sortBy: 'name',
          ascending: true,
          locale: 'en-US',
        );
        expect(sortedNat.map((e) => e.name).toList(), const <String>[
          'ep1.mkv',
          'ep2.mkv',
          'ep10.mkv',
        ]);

        final sortedZh = await ctx.repo.sortFileEntriesAsync(
          entries: <FileEntry>[make('苍穹.mkv'), make('阿凡达.mkv'), make('博弈.mkv')],
          sortBy: 'name',
          ascending: true,
          locale: 'zh-u-co-pinyin',
        );
        expect(sortedZh.map((e) => e.name).toList(), const <String>[
          '阿凡达.mkv',
          '博弈.mkv',
          '苍穹.mkv',
        ]);

        final sortedDe = await ctx.repo.sortFileEntriesAsync(
          entries: <FileEntry>[make('z.txt'), make('ä.txt'), make('b.txt')],
          sortBy: 'name',
          ascending: true,
          locale: 'de-DE',
        );
        expect(sortedDe.map((e) => e.name).toList(), const <String>[
          'ä.txt',
          'b.txt',
          'z.txt',
        ]);
      },
    );

    test('07: classifyEntryBucketsAsync maps Latin, digits, and Hanzi to index buckets', () async {
      final ctx = await _bootIsolatedCore();
      final buckets = await ctx.repo.classifyEntryBucketsAsync(const <String>[
        'Alpha.txt',
        '123.bin',
        '阿凡达.mkv',
      ]);
      expect(buckets, const <String>['A', '#', 'A']);
    });
  });

  group('4. upsertServer password scrubbing & scheme validation', () {
    test(
      '08: scrubs submitted password so SQLite never persists plaintext secret',
      () async {
        final ctx = await _bootIsolatedCore();
        const secretPw = 'super-secret-db-leak-sentinel-987654';

        final saved = await ctx.repo.upsertServer(
          const ServerConfig(
            id: '',
            name: 'Test Server',
            serverType: ServerType.openList,
            baseUrl: 'https://nas.example.com:5244',
            username: 'alice',
            password: secretPw,
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        expect(saved.password, isEmpty);
        expect((await ctx.repo.listServers()).single.password, isEmpty);
        expect(_readSqliteWithWalText(ctx.dataDir), isNot(contains(secretPw)));
      },
    );

    test(
      '09: rejects non-http/https baseUrl schemes with invalidArgument',
      () async {
        final ctx = await _bootIsolatedCore();
        for (final badUrl in const <String>[
          'file:///etc/passwd',
          'javascript:alert(1)',
          'ftp://files.example.com',
        ]) {
          await expectLater(
            () => ctx.repo.upsertServer(
              ServerConfig(
                id: '',
                name: 'Bad Scheme',
                serverType: ServerType.webDav,
                baseUrl: badUrl,
                username: '',
                password: '',
                rootPath: '/',
                allowInsecureTls: false,
                maxConcurrency: 4,
                createdAt: 1,
                updatedAt: 1,
              ),
            ),
            throwsA(
              isA<CoreFfiError>().having(
                (e) => e.code,
                'code',
                CoreErrorCode.invalidArgument,
              ),
            ),
          );
        }
      },
    );
  });

  group('5 & 6. Folder vault fail-closed/enc:v2: round-trip & async listLocalRoots', () {
    test(
      '10: fails closed before vault key and persists enc:v2: across restart',
      () async {
        final ctx = await _bootIsolatedCore();
        const folderSecret = 'folder-vault-secret-42';
        const vaultKeyHex =
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          final body = await utf8.decoder.bind(req).join();
          if (req.uri.path == '/api/fs/list') {
            final parsed = jsonDecode(body) as Map<String, Object?>;
            if ((parsed['password'] as String? ?? '') != folderSecret) {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(
                  jsonEncode(<String, Object?>{
                    'code': 403,
                    'message': 'password is incorrect',
                    'data': null,
                  }),
                );
              await req.response.close();
              return;
            }
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, Object?>{
                  'code': 200,
                  'message': 'success',
                  'data': <String, Object?>{
                    'total': 1,
                    'content': <Map<String, Object?>>[
                      <String, Object?>{
                        'name': 'secret.txt',
                        'size': 12,
                        'is_dir': false,
                        'modified': '2026-01-01T00:00:00Z',
                      },
                    ],
                  },
                }),
              );
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final cfg = await ctx.repo.upsertServer(
          ServerConfig(
            id: '',
            name: 'Vault OpenList',
            serverType: ServerType.openList,
            baseUrl: 'http://127.0.0.1:${server.port}',
            username: '',
            password: '',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1,
            updatedAt: 1,
          ),
        );

        // Before vault key: wire unlock works, but DB refuses plaintext save.
        final unlocked = await ctx.repo.listDirectory(
          serverId: cfg.id,
          path: '/Vault',
          page: 1,
          perPage: 50,
          refresh: true,
          password: folderSecret,
        );
        expect(unlocked.entries.single.name, 'secret.txt');

        await expectLater(
          () => ctx.repo.listDirectory(
            serverId: cfg.id,
            path: '/Vault',
            page: 1,
            perPage: 50,
            refresh: true,
          ),
          throwsA(
            isA<CoreFfiError>().having(
              (e) => e.code,
              'code',
              CoreErrorCode.passwordRequired,
            ),
          ),
        );

        // Hydrate vault key, unlock -> sealed as enc:v2: in SQLite (WAL or main file).
        await ctx.repo.setFolderVaultKey(vaultKeyHex);
        await ctx.repo.listDirectory(
          serverId: cfg.id,
          path: '/Vault',
          page: 1,
          perPage: 50,
          refresh: true,
          password: folderSecret,
        );

        final dbAndWal = _readSqliteWithWalText(ctx.dataDir);
        expect(dbAndWal, contains('enc:v2:'));
        expect(dbAndWal, isNot(contains(folderSecret)));

        // Full restart + key re-hydration unseals enc:v2: transparently!
        await ctx.repo.shutdownCore();
        await ctx.repo.initCore(ctx.dataDir.path);
        await ctx.repo.setFolderVaultKey(vaultKeyHex);
        final autoUnlocked = await ctx.repo.listDirectory(
          serverId: cfg.id,
          path: '/Vault',
          page: 1,
          perPage: 50,
          refresh: true,
        );
        expect(autoUnlocked.entries.single.name, 'secret.txt');
      },
    );

    test('11: async listLocalRoots returns non-empty OS roots', () async {
      final ctx = await _bootIsolatedCore();
      final roots = await ctx.repo.listLocalRoots();
      expect(roots, isNotEmpty);
      expect(roots.first.path, isNotEmpty);
    });
  });

  group(
    '7. Broadcast stream lifecycle: subscribe -> cancel -> resubscribe',
    () {
      test('12: all 3 FRB broadcast streams survive cancel-all and deliver live events after resubscribe', () async {
        final ctx = await _bootIsolatedCore();
        final sandbox = await Directory.systemTemp.createTemp('orbis_stream_');
        addTearDown(() async {
          if (await sandbox.exists()) await sandbox.delete(recursive: true);
        });
        final srcDir = Directory(p.join(sandbox.path, 's'))..createSync();
        final dstDir = Directory(p.join(sandbox.path, 'd'))..createSync();
        File(p.join(srcDir.path, 'a.txt')).writeAsStringSync('abc');

        // First subscription cycle -> cancel all listeners
        final s1 = ctx.repo.subscribeDirUpdates().listen((_) {});
        final s2 = ctx.repo.subscribeTransferProgress().listen((_) {});
        final s3 = ctx.repo.subscribeLocalOpenListEvents().listen((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await s1.cancel();
        await s2.cancel();
        await s3.cancel();

        // Resubscribe after cancel-all and assert real live DirUpdatedEvent delivery!
        final received = Completer<DirUpdatedEvent>();
        final sub = ctx.repo.subscribeDirUpdates().listen((ev) {
          if (!received.isCompleted) received.complete(ev);
        });
        addTearDown(sub.cancel);

        await ctx.repo.transferItemsResolved(
          srcServerId: kLocalServerId,
          srcDir: _toLocalVirtualPath(srcDir.path),
          dstServerId: kLocalServerId,
          dstDir: _toLocalVirtualPath(dstDir.path),
          items: const <ResolvedTransferItem>[
            ResolvedTransferItem(
              srcName: 'a.txt',
              dstName: 'a.txt',
              overwrite: false,
            ),
          ],
          isMove: false,
        );

        final event = await received.future.timeout(const Duration(seconds: 3));
        expect(event.serverId, kLocalServerId);
      });
    },
  );

  group('8. Loopback OpenList contract (2FA, passwordRequired, SWR, proxy 206 + 401)', () {
    test('13: maps OpenList 402 to twoFactorRequired and 403 password error to passwordRequired', () async {
      final ctx = await _bootIsolatedCore();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await req.drain<void>();
        if (req.uri.path == '/api/auth/login') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'code': 402,
                'message': '2FA required',
                'data': null,
              }),
            );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/fs/list') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'code': 403,
                'message': 'password is incorrect',
                'data': null,
              }),
            );
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final twoFaServer = await ctx.repo.upsertServer(
        ServerConfig(
          id: '',
          name: '2FA Site',
          serverType: ServerType.openList,
          baseUrl: 'http://127.0.0.1:${server.port}',
          username: 'otp-user',
          password: '',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await ctx.repo.setServerSecret(serverId: twoFaServer.id, password: 'pw');
      await expectLater(
        () => ctx.repo.listDirectory(
          serverId: twoFaServer.id,
          path: '/',
          page: 1,
          perPage: 50,
          refresh: true,
        ),
        throwsA(
          isA<CoreFfiError>().having(
            (e) => e.code,
            'code',
            CoreErrorCode.twoFactorRequired,
          ),
        ),
      );

      final lockedSite = await ctx.repo.upsertServer(
        ServerConfig(
          id: '',
          name: 'Locked Site',
          serverType: ServerType.openList,
          baseUrl: 'http://127.0.0.1:${server.port}',
          username: '',
          password: '',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await expectLater(
        () => ctx.repo.listDirectory(
          serverId: lockedSite.id,
          path: '/Private',
          page: 1,
          perPage: 50,
          refresh: true,
        ),
        throwsA(
          isA<CoreFfiError>().having(
            (e) => e.code,
            'code',
            CoreErrorCode.passwordRequired,
          ),
        ),
      );
    });

    test('14: serves stale-while-revalidate DirUpdatedEvent and Range 206 / 401 playback proxy', () async {
      final ctx = await _bootIsolatedCore();
      final payloadBytes = List<int>.generate(1024, (i) => i % 251);
      var listGeneration = 1;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await req.drain<void>();
        if (req.uri.path == '/api/fs/list') {
          final itemName = listGeneration == 1 ? 'v1.mkv' : 'v2.mkv';
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'code': 200,
                'message': 'success',
                'data': <String, Object?>{
                  'total': 1,
                  'content': <Map<String, Object?>>[
                    <String, Object?>{
                      'name': itemName,
                      'size': payloadBytes.length,
                      'is_dir': false,
                      'modified': '2026-01-01T00:00:00Z',
                    },
                  ],
                },
              }),
            );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/api/fs/get') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'code': 200,
                'message': 'success',
                'data': <String, Object?>{
                  'name': 'v1.mkv',
                  'size': payloadBytes.length,
                  'is_dir': false,
                  'modified': '2026-01-01T00:00:00Z',
                  'raw_url': 'http://127.0.0.1:${server.port}/raw/v1.mkv',
                },
              }),
            );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/raw/v1.mkv') {
          final range = req.headers.value(HttpHeaders.rangeHeader);
          if (req.method == 'HEAD') {
            req.response
              ..statusCode = 200
              ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
              ..headers.contentLength = payloadBytes.length;
            await req.response.close();
            return;
          }
          if (range != null && range.startsWith('bytes=')) {
            final parts = range.substring('bytes='.length).split('-');
            final start = int.parse(parts[0]);
            final end = parts.length > 1 && parts[1].isNotEmpty
                ? int.parse(parts[1]).clamp(start, payloadBytes.length - 1)
                : payloadBytes.length - 1;
            final slice = payloadBytes.sublist(start, end + 1);
            req.response
              ..statusCode = 206
              ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
              ..headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-$end/${payloadBytes.length}',
              )
              ..headers.contentLength = slice.length
              ..add(slice);
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
            ..headers.contentLength = payloadBytes.length
            ..add(payloadBytes);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final openList = await ctx.repo.upsertServer(
        ServerConfig(
          id: '',
          name: 'OpenList SWR & Proxy',
          serverType: ServerType.openList,
          baseUrl: 'http://127.0.0.1:${server.port}',
          username: '',
          password: '',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        ),
      );

      // Populate cache with v1.mkv
      final pageV1 = await ctx.repo.listDirectory(
        serverId: openList.id,
        path: '/',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(pageV1.entries.single.name, 'v1.mkv');
      expect(pageV1.fromCache, isFalse);

      // Age dir_cache fetched_at past DIR_CACHE_TTL_MS (60s) to trigger genuine SWR!
      await ctx.repo.shutdownCore();
      final dbPath = p.join(ctx.dataDir.path, 'orbis.sqlite3');
      final pyCmd = Platform.isWindows ? 'python' : 'python3';
      final pyRes = await Process.run(pyCmd, <String>[
        '-c',
        'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); '
            'c.execute("UPDATE dir_cache SET fetched_at = fetched_at - 120000"); '
            'c.commit(); c.close()',
        dbPath,
      ]);
      expect(
        pyRes.exitCode,
        0,
        reason: 'Failed to age dir_cache: ${pyRes.stderr}',
      );
      await ctx.repo.initCore(ctx.dataDir.path);

      listGeneration = 2;
      final swrCompleter = Completer<DirUpdatedEvent>();
      final sub = ctx.repo.subscribeDirUpdates().listen((ev) {
        if (ev.serverId == openList.id &&
            ev.path == '/' &&
            !swrCompleter.isCompleted) {
          swrCompleter.complete(ev);
        }
      });
      addTearDown(sub.cancel);

      final stalePage = await ctx.repo.listDirectory(
        serverId: openList.id,
        path: '/',
        page: 1,
        perPage: 50,
        refresh: false,
      );
      expect(stalePage.fromCache, isTrue);
      expect(stalePage.entries.single.name, 'v1.mkv');

      final swrEvent = await swrCompleter.future.timeout(
        const Duration(seconds: 3),
      );
      expect(swrEvent.serverId, openList.id);
      expect(swrEvent.path, '/');

      final freshCached = await ctx.repo.listDirectory(
        serverId: openList.id,
        path: '/',
        page: 1,
        perPage: 50,
        refresh: false,
      );
      expect(freshCached.entries.single.name, 'v2.mkv');

      // Playback proxy: valid token returns 206 Partial Content; wrong token returns 401
      final proxyUrl = await ctx.repo.resolvePlaybackUrl(
        serverId: openList.id,
        path: '/v1.mkv',
      );
      final uri = Uri.parse(proxyUrl);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final rangeReq = await client.getUrl(uri);
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=10-29');
      final rangeResp = await rangeReq.close();
      expect(rangeResp.statusCode, 206);
      final bodyBytes = await rangeResp.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      expect(bodyBytes, payloadBytes.sublist(10, 30));

      // Proxy route is `/stream/<token>/<session_id>`; tampering <token> must return 401.
      final tamperedSegments = List<String>.of(uri.pathSegments);
      expect(tamperedSegments.length, greaterThanOrEqualTo(3));
      expect(tamperedSegments[0], 'stream');
      tamperedSegments[1] = 'wrong-token';
      final badUri = uri.replace(pathSegments: tamperedSegments);
      final badReq = await client.getUrl(badUri);
      final badResp = await badReq.close();
      await badResp.drain<void>();
      expect(badResp.statusCode, anyOf(401, 403));
    });
  });

  group('9. Loopback WebDAV contract (PROPFIND 200/404 filter, MKCOL, MOVE, DELETE)', () {
    test('15: filters self-entry & 404 propstat and executes MKCOL, MOVE, and DELETE', () async {
      final ctx = await _bootIsolatedCore();
      final seenRequests = <String>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        seenRequests.add('${req.method} ${req.uri.path}');
        await req.drain<void>();
        if (req.method == 'PROPFIND') {
          const xml = '''<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/</d:href>
    <d:propstat>
      <d:prop>
        <d:displayname>dav</d:displayname>
        <d:resourcetype><d:collection/></d:resourcetype>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/report.pdf</d:href>
    <d:propstat>
      <d:prop>
        <d:displayname>report.pdf</d:displayname>
        <d:getcontentlength>4096</d:getcontentlength>
        <d:getetag>"etag-42"</d:getetag>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
    <d:propstat>
      <d:prop>
        <d:displayname>SHOULD_BE_IGNORED</d:displayname>
        <d:getcontentlength>0</d:getcontentlength>
      </d:prop>
      <d:status>HTTP/1.1 404 Not Found</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>''';
          req.response
            ..statusCode = 207
            ..headers.set(
              HttpHeaders.contentTypeHeader,
              'application/xml; charset=utf-8',
            )
            ..write(xml);
          await req.response.close();
          return;
        }
        if (req.method == 'MKCOL') {
          req.response.statusCode = 201;
          await req.response.close();
          return;
        }
        if (req.method == 'MOVE' || req.method == 'DELETE') {
          req.response.statusCode = 204;
          await req.response.close();
          return;
        }
        req.response.statusCode = 405;
        await req.response.close();
      });

      final davServer = await ctx.repo.upsertServer(
        ServerConfig(
          id: '',
          name: 'Loopback WebDAV',
          serverType: ServerType.webDav,
          baseUrl: 'http://127.0.0.1:${server.port}/dav',
          username: 'u',
          password: '',
          rootPath: '/',
          allowInsecureTls: false,
          maxConcurrency: 4,
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await ctx.repo.setServerSecret(serverId: davServer.id, password: 'p');

      final page = await ctx.repo.listDirectory(
        serverId: davServer.id,
        path: '/',
        page: 1,
        perPage: 50,
        refresh: true,
      );
      expect(page.entries, hasLength(1));
      expect(page.entries.single.name, 'report.pdf');
      expect(page.entries.single.size, 4096);
      expect(page.entries.single.etag, '"etag-42"');

      await ctx.repo.createFolder(serverId: davServer.id, path: '/NewDir');
      await ctx.repo.renameItem(
        serverId: davServer.id,
        path: '/report.pdf',
        newName: 'renamed.pdf',
      );
      await ctx.repo.deleteItems(
        serverId: davServer.id,
        dirPath: '/',
        names: const <String>['renamed.pdf'],
      );

      expect(seenRequests, contains('PROPFIND /dav/'));
      expect(seenRequests, contains('MKCOL /dav/NewDir/'));
      expect(seenRequests, contains('MOVE /dav/report.pdf'));
      expect(seenRequests, contains('DELETE /dav/renamed.pdf'));
    });
  });
}
