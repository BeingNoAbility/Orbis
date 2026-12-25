import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';
import 'fakes/fake_player_backend.dart';

import 'package:orbis/features/preview/player_providers.dart';
import 'package:orbis/core/security/secret_store.dart';

FakePlayerBackend _createFullFakeBackend() => FakePlayerBackend(
  initialStatus: const PlaybackStatus(
    state: PlaybackState.idle,
    duration: Duration(minutes: 45),
    audioTracks: <MediaTrackInfo>[
      MediaTrackInfo(id: 'a1', title: 'Japanese', language: 'ja', codec: 'aac'),
      MediaTrackInfo(id: 'a2', title: 'Chinese', language: 'zh', codec: 'ac3'),
    ],
    activeAudioTrackId: 'a1',
    subtitleTracks: <MediaTrackInfo>[
      MediaTrackInfo(
        id: 's1',
        title: 'Embedded EN',
        language: 'en',
        codec: 'subrip',
      ),
    ],
  ),
  onOpen: (current, _, _, _) => current.copyWith(state: PlaybackState.playing),
);

FileEntry _entry(String path, FileType type) {
  final name = path.split('/').last;
  return FileEntry(
    name: name,
    path: path,
    isDir: type == FileType.directory,
    size: 1024,
    modifiedAt: 0,
    fileType: type,
  );
}

void main() {
  test('SidecarSubtitleMatcher ranks exact/ZH sidecars first and keeps other folder subs', () {
    final entries = <FileEntry>[
      _entry('/Anime/EP01.mkv', FileType.video),
      _entry('/Anime/EP02.mkv', FileType.video),
      _entry('/Anime/other.srt', FileType.text),
      _entry('/Anime/EP01.en.srt', FileType.text),
      _entry('/Anime/EP01.chs.ass', FileType.text),
      _entry('/Anime/EP01.srt', FileType.text),
    ];

    final ranked = SidecarSubtitleMatcher.findCandidates(
      videoFileName: 'EP01.mkv',
      directoryEntries: entries,
    );
    expect(ranked.length, 4);
    // Direct ZH .ass match (90 + 20 + 5 = 115) beats plain exact .srt (100 + 4 = 104).
    expect(ranked.first.entry.name, 'EP01.chs.ass');
    expect(ranked.first.isDirectMatch, isTrue);
    expect(ranked.first.languageHint, 'ZH');
    expect(ranked.last.entry.name, 'other.srt');
    expect(ranked.last.isDirectMatch, isFalse);

    final playlist = SidecarSubtitleMatcher.siblingMediaPlaylist(
      directoryEntries: entries,
      isAudio: false,
    );
    expect(playlist.map((e) => e.name).toList(), <String>[
      'EP01.mkv',
      'EP02.mkv',
    ]);
  });

  testWidgets(
    'MediaPlayerPage auto-loads sidecar subtitle, switches audio/speed, and advances episode',
    (tester) async {
      final repo = FakeCoreRepository(
        tree: <String, List<FileEntry>>{
          '/Anime': <FileEntry>[
            _entry('/Anime/EP01.mkv', FileType.video),
            _entry('/Anime/EP01.chs.ass', FileType.text),
            _entry('/Anime/EP02.mkv', FileType.video),
          ],
        },
      );
      final backend = _createFullFakeBackend();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          playerBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const MediaPlayerPage(
              remotePath: '/Anime/EP01.mkv',
              displayName: 'EP01.mkv',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Auto-loaded same-directory matching subtitle.
      expect(backend.externalSubtitles.length, 1);
      expect(backend.externalSubtitles.first, contains('/Anime/EP01.chs.ass'));

      // Open Subtitles sheet and verify both embedded and same-directory tracks appear.
      await tester.tap(find.text('Subtitles'));
      await tester.pumpAndSettle();
      expect(find.text('Embedded Tracks'), findsOneWidget);
      expect(find.text('Same-Directory Subtitles'), findsOneWidget);
      expect(find.text('EP01.chs.ass'), findsOneWidget);
      await tester.tap(find.text('Off'));
      await tester.pumpAndSettle();
      expect(backend.status.activeSubtitleTrackId, isNull);

      // Open Audio sheet and switch to Chinese track.
      await tester.tap(find.text('Audio'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Chinese'));
      await tester.pumpAndSettle();
      expect(backend.status.activeAudioTrackId, 'a2');

      // Open Speed sheet and select 1.5x.
      await tester.tap(find.text('1.0x'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();
      expect(backend.status.rate, 1.5);

      // Switch to next episode via Next button.
      await tester.tap(find.byTooltip('Next episode'));
      await tester.pumpAndSettle();
      expect(backend.openedUrls.last, contains('/Anime/EP02.mkv'));
    },
  );

  test('PlayerErrorClassifier picks same-language AC3 5.1 fallback on TrueHD BluRay REMUX', () {
    const tracks = <MediaTrackInfo>[
      MediaTrackInfo(
        id: '1',
        title: 'TrueHD 7.1 Atmos',
        language: 'eng',
        codec: 'truehd',
      ),
      MediaTrackInfo(
        id: '2',
        title: 'DTS-HD MA 7.1',
        language: 'eng',
        codec: 'dts',
      ),
      MediaTrackInfo(id: '3', title: 'DD 5.1', language: 'eng', codec: 'ac3'),
      MediaTrackInfo(id: '4', title: 'DDP 7.1', language: 'spa', codec: 'eac3'),
      MediaTrackInfo(id: '5', title: 'DDP 7.1', language: 'fre', codec: 'eac3'),
      MediaTrackInfo(id: '6', title: 'DD 2.0', language: 'eng', codec: 'ac3'),
    ];

    final fallback = PlayerErrorClassifier.pickFallbackAudioTrack(
      tracks,
      'truehd',
      preferredLanguage: 'eng',
    );
    expect(fallback, isNotNull);
    expect(fallback!.id, '3');
    expect(fallback.codec, 'ac3');
    expect(fallback.title, 'DD 5.1');
  });
}
