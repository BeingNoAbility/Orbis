import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/media/tv_poster_cache.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/tv/tv_continue_watching_card.dart';
import 'package:orbis/features/browser/shells/tv/tv_shell_widgets.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

/// Minimal valid 1x1 transparent PNG bytes for Image.file widget rendering.
final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  group('TvPosterCache canonical cover selection & bounded LRU eviction', () {
    test('pickCanonicalCoverPath prefers exact stem match, falls back to poster.jpg, and rejects URLs', () {
      const entries = <FileEntry>[
        FileEntry(
          name: 'Dune.mkv',
          path: '/Movies/Dune.mkv',
          isDir: false,
          size: 1000,
          modifiedAt: 0,
          fileType: FileType.video,
          thumbUrl: 'https://signed.example/expire-soon.jpg',
        ),
        FileEntry(
          name: 'poster.jpg',
          path: '/Movies/poster.jpg',
          isDir: false,
          size: 200,
          modifiedAt: 0,
          fileType: FileType.image,
        ),
        FileEntry(
          name: 'Dune.webp',
          path: '/Movies/Dune.webp',
          isDir: false,
          size: 220,
          modifiedAt: 0,
          fileType: FileType.image,
        ),
      ];

      expect(
        TvPosterCache.pickCanonicalCoverPath(
          directoryEntries: entries,
          mediaPath: '/Movies/Dune.mkv',
        ),
        '/Movies/Dune.webp',
      );
      expect(
        TvPosterCache.pickCanonicalCoverPath(
          directoryEntries: entries
              .where((e) => e.name != 'Dune.webp')
              .toList(),
          mediaPath: '/Movies/Dune.mkv',
        ),
        '/Movies/poster.jpg',
      );
      expect(
        TvPosterCache.sanitizeCoverPath('https://cdn.example/signed?exp=1'),
        isNull,
      );
      expect(
        TvPosterCache.sanitizeCoverPath('http://127.0.0.1:12345/stream'),
        isNull,
      );
      expect(
        TvPosterCache.sanitizeCoverPath('/Movies/poster.jpg'),
        '/Movies/poster.jpg',
      );
    });

    test(
      'enforces bounded LRU eviction when total cached bytes exceed maxBytes',
      () async {
        final tmp = await Directory.systemTemp.createTemp(
          'orbis_tv_poster_lru_',
        );
        addTearDown(() async {
          if (await tmp.exists()) {
            await tmp.delete(recursive: true);
          }
        });

        final cache = TvPosterCache(maxBytes: 900, cacheDirOverride: tmp.path);
        final payload = Uint8List.fromList(List<int>.filled(400, 0x2A));

        final f1 = await cache.putBytes(
          serverId: 's1',
          keyPath: '/a.mkv',
          bytes: payload,
        );
        expect(f1, isNotNull);
        // Set explicit older mtime on f1 so eviction ordering is deterministic.
        await f1!.setLastModified(DateTime(2025, 1, 1));

        final f2 = await cache.putBytes(
          serverId: 's1',
          keyPath: '/b.mkv',
          bytes: payload,
        );
        expect(f2, isNotNull);
        await f2!.setLastModified(DateTime(2025, 1, 2));

        // Inserting f3 (400B -> total 1200B > 900B) MUST evict oldest f1!
        final f3 = await cache.putBytes(
          serverId: 's1',
          keyPath: '/c.mkv',
          bytes: payload,
        );
        expect(f3, isNotNull);

        expect(await f1.exists(), isFalse);
        expect(await f2.exists(), isTrue);
        expect(await f3!.exists(), isTrue);
      },
    );

    test('snapshotForMedia caches live thumbUrl bytes and resolveForPlayback falls back to coverPath', () async {
      final tmp = await Directory.systemTemp.createTemp(
        'orbis_tv_poster_snap_',
      );
      addTearDown(() async {
        if (await tmp.exists()) {
          await tmp.delete(recursive: true);
        }
      });

      final fetchedUrls = <String>[];
      final cache = TvPosterCache(
        cacheDirOverride: tmp.path,
        urlFetcher: (url, _) async {
          fetchedUrls.add(url);
          return _kTinyPng;
        },
      );
      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);

      // 1) Video with live thumbUrl but NO sibling poster.jpg gets snapshotted.
      await cache.snapshotForMedia(
        repository: fake,
        serverId: 's1',
        mediaPath: '/Shows/ep1.mkv',
        directoryEntries: const <FileEntry>[
          FileEntry(
            name: 'ep1.mkv',
            path: '/Shows/ep1.mkv',
            isDir: false,
            size: 1000,
            modifiedAt: 0,
            fileType: FileType.video,
            thumbUrl: 'https://cdn.example/ep1_thumb.png',
          ),
        ],
      );
      expect(fetchedUrls, const <String>['https://cdn.example/ep1_thumb.png']);

      final hit = await cache.resolveForPlayback(
        repository: fake,
        serverId: 's1',
        remotePath: '/Shows/ep1.mkv',
      );
      expect(hit, isNotNull);
      expect(await hit!.exists(), isTrue);

      // 2) Cache miss with canonical coverPath lazily resolves via repository.
      final lazy = await cache.resolveForPlayback(
        repository: fake,
        serverId: 's1',
        remotePath: '/Movies/Interstellar.mkv',
        coverPath: '/Movies/poster.jpg',
      );
      expect(lazy, isNotNull);
      expect(fetchedUrls.length, 2);
    });
  });

  group('TvContinueWatchingCard & TvHomeShelf visual gradient & fallback', () {
    testWidgets(
      'renders cached poster with gradient scrim and gracefully falls back without artwork',
      (tester) async {
        late Directory tmp;
        late TvPosterCache cache;
        await tester.runAsync(() async {
          tmp = await Directory.systemTemp.createTemp('orbis_tv_card_ui_');
          cache = TvPosterCache(cacheDirOverride: tmp.path);
          await cache.putBytes(
            serverId: 's1',
            keyPath: '/Movies/Arrival.mkv',
            bytes: _kTinyPng,
          );
        });
        addTearDown(() async {
          if (tmp.existsSync()) {
            tmp.deleteSync(recursive: true);
          }
        });

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final nodes = <FocusNode>[FocusNode(), FocusNode()];
        addTearDown(() {
          for (final n in nodes) {
            n.dispose();
          }
        });

        const withPoster = PlaybackProgress(
          serverId: 's1',
          remotePath: '/Movies/Arrival.mkv',
          positionMs: 120000,
          durationMs: 600000,
          updatedAt: 1000,
          coverPath: '/Movies/poster.jpg',
        );
        const withoutPoster = PlaybackProgress(
          serverId: 's1',
          remotePath: '/Movies/NoCover.mkv',
          positionMs: 60000,
          durationMs: 300000,
          updatedAt: 900,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(fake),
              tvPosterCacheProvider.overrideWithValue(cache),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Scaffold(
                body: SizedBox(
                  width: 960,
                  height: 200,
                  child: TvHomeShelf(
                    continueItems: const <PlaybackProgress>[
                      withPoster,
                      withoutPoster,
                    ],
                    favoriteItems: const <FavoriteItem>[],
                    servers: const <ServerConfig>[],
                    nodes: nodes,
                    l10n: l10nForLocale(const Locale('en')),
                    onMoveUp: () {},
                    onMoveDown: () {},
                    onSelectContinue: (_) {},
                    onSelectFavorite: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 4; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }

        expect(find.byType(TvContinueWatchingCard), findsNWidgets(2));
        expect(find.text('Arrival.mkv'), findsOneWidget);
        expect(find.text('NoCover.mkv'), findsOneWidget);
        // Cached poster renders an Image widget; card without poster falls back cleanly.
        expect(find.byType(Image), findsOneWidget);
      },
    );
  });

  group('FakeCoreRepository SQLite v6 coverPath & subtree parity', () {
    test('preserves coverPath on save/list/get, rejects URLs, and migrates coverPath across subtree rename/move', () async {
      final fake = FakeCoreRepository();
      addTearDown(fake.dispose);

      await fake.savePlaybackProgress(
        const PlaybackProgress(
          serverId: 'srv-openlist',
          remotePath: '/Movies/demo.mkv',
          positionMs: 120000,
          durationMs: 600000,
          updatedAt: 1000,
          coverPath: '/Movies/poster.jpg',
        ),
      );

      // Saving updated position with coverPath: null MUST preserve existing coverPath.
      await fake.savePlaybackProgress(
        const PlaybackProgress(
          serverId: 'srv-openlist',
          remotePath: '/Movies/demo.mkv',
          positionMs: 240000,
          durationMs: 600000,
          updatedAt: 2000,
        ),
      );

      final got = await fake.getPlaybackProgress(
        serverId: 'srv-openlist',
        remotePath: '/Movies/demo.mkv',
      );
      expect(got?.positionMs, 240000);
      expect(got?.coverPath, '/Movies/poster.jpg');

      final recent = await fake.listRecentPlaybackProgress(
        serverId: 'srv-openlist',
      );
      expect(recent.single.coverPath, '/Movies/poster.jpg');

      // Reject ephemeral URLs in coverPath just like Rust SQLite v6.
      await expectLater(
        fake.savePlaybackProgress(
          const PlaybackProgress(
            serverId: 'srv-openlist',
            remotePath: '/Movies/demo.mkv',
            positionMs: 250000,
            durationMs: 600000,
            updatedAt: 2500,
            coverPath: 'https://signed.example/expire.jpg',
          ),
        ),
        throwsA(anything),
      );

      // Subtree rename rewrites both remotePath and coverPath inside the folder.
      await fake.renameItem(
        serverId: 'srv-openlist',
        path: '/Movies',
        newName: 'Cinema',
      );
      final renamed = await fake.getPlaybackProgress(
        serverId: 'srv-openlist',
        remotePath: '/Cinema/demo.mkv',
      );
      expect(renamed, isNotNull);
      expect(renamed?.coverPath, '/Cinema/poster.jpg');

      // Subtree move preserves and rewrites coverPath cleanly.
      await fake.createFolder(serverId: 'srv-openlist', path: '/Archive');
      await fake.moveItems(
        serverId: 'srv-openlist',
        srcDir: '/',
        dstDir: '/Archive',
        names: const <String>['Cinema'],
      );
      final moved = await fake.getPlaybackProgress(
        serverId: 'srv-openlist',
        remotePath: '/Archive/Cinema/demo.mkv',
      );
      expect(moved, isNotNull);
      expect(moved?.coverPath, '/Archive/Cinema/poster.jpg');

      // Deleting the cover clears dangling coverPath while keeping progress row.
      await fake.deleteItems(
        serverId: 'srv-openlist',
        dirPath: '/Archive/Cinema',
        names: const <String>['poster.jpg'],
      );
      final afterCoverDelete = await fake.getPlaybackProgress(
        serverId: 'srv-openlist',
        remotePath: '/Archive/Cinema/demo.mkv',
      );
      expect(afterCoverDelete, isNotNull);
      expect(afterCoverDelete?.coverPath, isNull);
    });
  });
}
