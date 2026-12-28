import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/player/player_backend.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/features/preview/player/media_player_controller.dart';
import 'package:orbis/features/preview/player/media_player_gestures.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player/player_stage_overlays.dart';

import 'fakes/fake_core_repository.dart';

const String _kPollutedTitle =
    'Movie.2019.2160p.UHD.BluRay.x265.10bit.HDR.DTS-HD.MA.TrueHD.7.1.Atmos-GRP';

const List<MediaTrackInfo> _kMovieBPollutedTracks = <MediaTrackInfo>[
  MediaTrackInfo(
    id: '1',
    title: _kPollutedTitle,
    language: 'eng',
    codec: 'truehd',
  ),
  MediaTrackInfo(
    id: '2',
    title: _kPollutedTitle,
    language: 'eng',
    codec: 'dts',
  ),
  MediaTrackInfo(
    id: '3',
    title: _kPollutedTitle,
    language: 'eng',
    codec: 'ac3',
  ),
];

const List<MediaTrackInfo> _kMovieACleanTracks = <MediaTrackInfo>[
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
];

void main() {
  final en = l10nForLocale(const Locale('en'));
  final zh = l10nForLocale(const Locale('zh'));

  group('Codec authority & normalization', () {
    test('normalizes hyphenated audio/true-hd, mlp, and distinguishes eac3 from ac3', () {
      expect(PlayerErrorClassifier.normalizeCodecFamily('truehd'), 'truehd');
      expect(
        PlayerErrorClassifier.normalizeCodecFamily('audio/true-hd'),
        'truehd',
      );
      expect(
        PlayerErrorClassifier.normalizeCodecFamily('audio/vnd.dolby.mlp'),
        'truehd',
      );
      expect(PlayerErrorClassifier.normalizeCodecFamily('mlpa'), 'truehd');
      expect(
        PlayerErrorClassifier.formatCodecDisplayName('audio/true-hd'),
        'TrueHD',
      );

      expect(PlayerErrorClassifier.normalizeCodecFamily('eac3'), 'eac3');
      expect(
        PlayerErrorClassifier.normalizeCodecFamily('audio/eac3-joc'),
        'eac3',
      );
      expect(PlayerErrorClassifier.normalizeCodecFamily('ec-3'), 'eac3');
      expect(PlayerErrorClassifier.normalizeCodecFamily('ac3'), 'ac3');
      expect(PlayerErrorClassifier.normalizeCodecFamily('audio/ac3'), 'ac3');
      expect(PlayerErrorClassifier.normalizeCodecFamily('ac-3'), 'ac3');
      expect(
        PlayerErrorClassifier.normalizeCodecFamily('audio/vnd.dts.hd'),
        'dts',
      );
      expect(PlayerErrorClassifier.normalizeCodecFamily('dca'), 'dts');

      expect(
        PlayerErrorClassifier.isTrueHdTrack(
          const MediaTrackInfo(id: '1', codec: 'audio/true-hd'),
        ),
        isTrue,
      );
    });

    test('blocking ac3 NEVER excludes eac3 tracks', () {
      const tracks = <MediaTrackInfo>[
        MediaTrackInfo(id: '1', title: 'DD 5.1', language: 'eng', codec: 'ac3'),
        MediaTrackInfo(
          id: '2',
          title: 'DD+ 5.1',
          language: 'eng',
          codec: 'eac3',
        ),
      ];
      final picked = PlayerErrorClassifier.pickFallbackAudioTrack(
        tracks,
        'ac3',
        preferredLanguage: 'eng',
        excludeTrackId: '1',
      );
      expect(picked, isNotNull);
      expect(picked!.id, '2');
      expect(picked.codec, 'eac3');
    });

    test('Movie B polluted release titles do NOT block authoritative ac3/dts fallbacks', () {
      expect(
        PlayerErrorClassifier.isTrueHdTrack(_kMovieBPollutedTracks[0]),
        isTrue,
      );
      expect(
        PlayerErrorClassifier.isTrueHdTrack(_kMovieBPollutedTracks[1]),
        isFalse,
      );
      expect(
        PlayerErrorClassifier.isTrueHdTrack(_kMovieBPollutedTracks[2]),
        isFalse,
      );

      final picked = PlayerErrorClassifier.pickFallbackAudioTrack(
        _kMovieBPollutedTracks,
        'truehd',
        preferredLanguage: 'eng',
        excludeTrackId: '1',
      );
      expect(picked, isNotNull);
      expect(picked!.id, '3');
      expect(picked.codec, 'ac3');
    });

    test('falls back to title heuristics ONLY when codec metadata is missing or unspecific', () {
      const unknownCodecTracks = <MediaTrackInfo>[
        MediaTrackInfo(
          id: '1',
          title: 'TrueHD 7.1 Atmos',
          language: 'eng',
          codec: 'unknown',
        ),
        MediaTrackInfo(
          id: '2',
          title: 'English DD+ 5.1 Atmos',
          language: 'eng',
          codec: '',
        ),
      ];
      expect(
        PlayerErrorClassifier.isTrueHdTrack(unknownCodecTracks[0]),
        isTrue,
      );
      expect(
        PlayerErrorClassifier.isTrueHdTrack(unknownCodecTracks[1]),
        isFalse,
      );
      final picked = PlayerErrorClassifier.pickFallbackAudioTrack(
        unknownCodecTracks,
        'truehd',
      );
      expect(picked, isNotNull);
      expect(picked!.id, '2');
    });

    test('short duplicate clean titles like Commentary stay intact and lose to main DTS audio', () {
      const tracks = <MediaTrackInfo>[
        MediaTrackInfo(
          id: '1',
          title: 'TrueHD 7.1 Atmos',
          language: 'eng',
          codec: 'truehd',
        ),
        MediaTrackInfo(
          id: '2',
          title: 'Commentary',
          language: 'eng',
          codec: 'ac3',
        ),
        MediaTrackInfo(
          id: '3',
          title: 'Commentary',
          language: 'eng',
          codec: 'ac3',
        ),
        MediaTrackInfo(
          id: '4',
          title: 'DTS-HD MA 7.1',
          language: 'eng',
          codec: 'dts',
        ),
      ];

      expect(
        PlayerErrorClassifier.isPollutedTrackTitle(
          tracks[1],
          siblingTracks: tracks,
        ),
        isFalse,
      );
      expect(
        friendlyTrackLabel(tracks[1], en, siblingTracks: tracks),
        'Commentary · ENG · AC-3',
      );
      expect(
        friendlyTrackLabel(tracks[2], en, siblingTracks: tracks),
        'Commentary · ENG · AC-3',
      );

      final picked = PlayerErrorClassifier.pickFallbackAudioTrack(
        tracks,
        'truehd',
        preferredLanguage: 'eng',
        excludeTrackId: '1',
      );
      expect(picked, isNotNull);
      expect(picked!.id, '4');
      expect(picked.codec, 'dts');
    });
  });

  group('AudioFallbackCoordinator state machine & timing races', () {
    testWidgets(
      'deferred error-before-tracks switches cleanly with ZERO audioUnsupported flash',
      (tester) async {
        final selected = <String>[];
        final warnings = <PlaybackWarning>[];
        var cleared = 0;

        final coordinator = AudioFallbackCoordinator(
          onSelectTrack: selected.add,
          onEmitWarning: (w, _) => warnings.add(w),
          onClearWarning: () => cleared++,
          isPassthroughEnabled: () => false,
          suggestMedia3: false,
        );

        coordinator.onDecoderError(
          failedCodec: 'truehd',
          rawMessage: "Failed to initialize a decoder for codec 'truehd'.",
          tracks: const <MediaTrackInfo>[],
          activeAudioTrackId: null,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(warnings, isEmpty);
        expect(selected, isEmpty);

        coordinator.onTracksUpdated(
          tracks: _kMovieBPollutedTracks,
          activeAudioTrackId: '1',
        );
        await tester.pump(const Duration(seconds: 2));

        expect(selected, <String>['3']);
        expect(warnings.length, 1);
        expect(warnings.single.code, PlaybackWarningCode.decoderFallback);
        expect(warnings.single.fallbackTrack?.id, '3');
        expect(cleared, 0);
        coordinator.dispose();
      },
    );

    testWidgets(
      'deferred error-before-tracks emits audioUnsupported after timeout when tracks never arrive',
      (tester) async {
        final warnings = <PlaybackWarning>[];
        final coordinator = AudioFallbackCoordinator(
          onSelectTrack: (_) {},
          onEmitWarning: (w, _) => warnings.add(w),
          onClearWarning: () {},
          isPassthroughEnabled: () => false,
          suggestMedia3: false,
        );

        coordinator.onDecoderError(
          failedCodec: 'truehd',
          rawMessage: "Failed to initialize a decoder for codec 'truehd'.",
          tracks: const <MediaTrackInfo>[],
          activeAudioTrackId: null,
        );
        await tester.pump(const Duration(milliseconds: 1100));
        expect(warnings, isEmpty);

        await tester.pump(const Duration(milliseconds: 200));
        expect(warnings.length, 1);
        expect(warnings.single.code, PlaybackWarningCode.audioUnsupported);
        expect(warnings.single.codec, 'TrueHD');
        expect(warnings.single.suggestExternal, isTrue);
        coordinator.dispose();
      },
    );

    test('activeAudioTrackId == null identifies TrueHD at Track 2 and falls back to AC-3 at Track 1', () {
      final selected = <String>[];
      final warnings = <PlaybackWarning>[];
      final coordinator = AudioFallbackCoordinator(
        onSelectTrack: selected.add,
        onEmitWarning: (w, _) => warnings.add(w),
        onClearWarning: () {},
        isPassthroughEnabled: () => false,
        suggestMedia3: false,
      );

      const tracks = <MediaTrackInfo>[
        MediaTrackInfo(id: '1', title: 'DD 5.1', language: 'eng', codec: 'ac3'),
        MediaTrackInfo(
          id: '2',
          title: 'TrueHD 7.1',
          language: 'eng',
          codec: 'truehd',
        ),
      ];
      coordinator.onDecoderError(
        failedCodec: 'truehd',
        rawMessage: "Failed to initialize a decoder for codec 'truehd'.",
        tracks: tracks,
        activeAudioTrackId: null,
      );

      expect(selected, <String>['1']);
      expect(warnings.single.code, PlaybackWarningCode.decoderFallback);
      expect(warnings.single.fallbackTrack?.id, '1');
      coordinator.dispose();
    });

    test('multi-step cascade truehd -> dts -> ac3 skips second truehd track without oscillation', () {
      final selected = <String>[];
      final warnings = <PlaybackWarning>[];
      final coordinator = AudioFallbackCoordinator(
        onSelectTrack: selected.add,
        onEmitWarning: (w, _) => warnings.add(w),
        onClearWarning: () {},
        isPassthroughEnabled: () => false,
        suggestMedia3: false,
      );

      const cascadeTracks = <MediaTrackInfo>[
        MediaTrackInfo(
          id: '1',
          title: 'EN TrueHD',
          language: 'eng',
          codec: 'truehd',
        ),
        MediaTrackInfo(
          id: '2',
          title: 'ZH TrueHD',
          language: 'chi',
          codec: 'truehd',
        ),
        MediaTrackInfo(id: '3', title: 'EN DTS', language: 'eng', codec: 'dts'),
        MediaTrackInfo(id: '4', title: 'ZH AC3', language: 'chi', codec: 'ac3'),
      ];
      // Step 1: Track 1 (eng truehd) fails -> Track 3 (eng dts = 70+50=120) beats Track 4 (chi ac3 = 95).
      coordinator.onDecoderError(
        failedCodec: 'truehd',
        rawMessage: "Failed to initialize a decoder for codec 'truehd'.",
        tracks: cascadeTracks,
        activeAudioTrackId: '1',
      );
      expect(selected, <String>['3']);
      expect(warnings.last.code, PlaybackWarningCode.decoderFallback);
      expect(warnings.last.fallbackTrack?.id, '3');

      // Step 2: Track 3 (dts) ALSO fails -> skips Track 1, Track 2 (still blocked by truehd!), Track 3 -> picks Track 4 (ac3).
      coordinator.onDecoderError(
        failedCodec: 'dts',
        rawMessage: "Failed to initialize a decoder for codec 'dts'.",
        tracks: cascadeTracks,
        activeAudioTrackId: null,
      );
      expect(selected, <String>['3', '4']);
      expect(warnings.last.code, PlaybackWarningCode.decoderFallback);
      expect(warnings.last.fallbackTrack?.id, '4');

      // Step 3: Track 4 (ac3) ALSO fails -> emits audioUnsupported with ZERO oscillation back to 1/2/3.
      coordinator.onDecoderError(
        failedCodec: 'ac3',
        rawMessage: "Failed to initialize a decoder for codec 'ac3'.",
        tracks: cascadeTracks,
        activeAudioTrackId: '4',
      );
      expect(selected, <String>['3', '4']);
      expect(warnings.last.code, PlaybackWarningCode.audioUnsupported);
      expect(warnings.last.codec, 'AC-3');
      coordinator.dispose();
    });

    testWidgets(
      'manual setAudioTrack cancels deferred timer and clears stale warning',
      (tester) async {
        final warnings = <PlaybackWarning>[];
        var cleared = 0;
        final coordinator = AudioFallbackCoordinator(
          onSelectTrack: (_) {},
          onEmitWarning: (w, _) => warnings.add(w),
          onClearWarning: () => cleared++,
          isPassthroughEnabled: () => false,
          suggestMedia3: false,
        );

        coordinator.onDecoderError(
          failedCodec: 'truehd',
          rawMessage: "Failed to initialize a decoder for codec 'truehd'.",
          tracks: const <MediaTrackInfo>[],
          activeAudioTrackId: null,
        );
        coordinator.onManualTrackSelected('2');
        await tester.pump(const Duration(seconds: 2));

        expect(warnings, isEmpty);
        expect(cleared, 1);
        coordinator.dispose();
      },
    );

    test('late duplicate truehd error after switching to working ac3 track is ignored cleanly', () {
      final selected = <String>[];
      final warnings = <PlaybackWarning>[];
      final coordinator = AudioFallbackCoordinator(
        onSelectTrack: selected.add,
        onEmitWarning: (w, _) => warnings.add(w),
        onClearWarning: () {},
        isPassthroughEnabled: () => false,
        suggestMedia3: false,
      );

      coordinator.onDecoderError(
        failedCodec: 'truehd',
        rawMessage: "Failed to initialize a decoder for codec 'truehd'.",
        tracks: _kMovieBPollutedTracks,
        activeAudioTrackId: '1',
      );
      expect(selected, <String>['3']);
      expect(warnings.length, 1);
      expect(warnings.single.code, PlaybackWarningCode.decoderFallback);

      // Late/duplicate 'truehd' decoder error arrives while Track 3 (ac3) is already active.
      coordinator.onDecoderError(
        failedCodec: 'truehd',
        rawMessage: "Failed to initialize a decoder for codec 'truehd'.",
        tracks: _kMovieBPollutedTracks,
        activeAudioTrackId: '3',
      );
      expect(selected, <String>['3']);
      expect(warnings.length, 1);
      expect(warnings.single.code, PlaybackWarningCode.decoderFallback);
      coordinator.dispose();
    });
  });

  group('Polluted release-title label UX (Banner & Audio Picker)', () {
    test('Movie B polluted titles collapse to crisp Track N · LANG · CODEC while Movie A stays clean', () {
      expect(
        friendlyTrackLabel(
          _kMovieBPollutedTracks[0],
          en,
          siblingTracks: _kMovieBPollutedTracks,
        ),
        'Track 1 · ENG · TrueHD',
      );
      expect(
        friendlyTrackLabel(
          _kMovieBPollutedTracks[1],
          en,
          siblingTracks: _kMovieBPollutedTracks,
        ),
        'Track 2 · ENG · DTS',
      );
      expect(
        friendlyTrackLabel(
          _kMovieBPollutedTracks[2],
          en,
          siblingTracks: _kMovieBPollutedTracks,
        ),
        'Track 3 · ENG · AC-3',
      );
      expect(
        friendlyTrackLabel(
          _kMovieBPollutedTracks[2],
          zh,
          siblingTracks: _kMovieBPollutedTracks,
        ),
        '轨道 3 · ENG · AC-3',
      );

      // Even without siblingTracks, scene filename & codec contradiction catch it!
      expect(
        friendlyTrackLabel(_kMovieBPollutedTracks[2], en),
        'Track 3 · ENG · AC-3',
      );

      // Movie A clean titles stay intact with beautified codec suffix.
      expect(
        friendlyTrackLabel(
          _kMovieACleanTracks[0],
          en,
          siblingTracks: _kMovieACleanTracks,
        ),
        'TrueHD 7.1 Atmos · ENG · TrueHD',
      );
      expect(
        friendlyTrackLabel(
          _kMovieACleanTracks[2],
          en,
          siblingTracks: _kMovieACleanTracks,
        ),
        'DD 5.1 · ENG · AC-3',
      );
    });

    test('long legitimate non-polluted title truncates title segment only so codec stays visible', () {
      const longClean = MediaTrackInfo(
        id: '4',
        title: 'Special Extended Cast Interview Commentary Track Number One',
        language: 'eng',
        codec: 'ac3',
      );
      final label = friendlyTrackLabel(longClean, en);
      expect(label, contains('…'));
      expect(label, endsWith('· ENG · AC-3'));

      expect(
        friendlyTrackLabel(
          const MediaTrackInfo(
            id: '5',
            language: 'eng',
            codec: 'audio/vnd.dolby.mlp',
          ),
          en,
        ),
        'ENG · Dolby TrueHD',
      );
      expect(
        friendlyTrackLabel(
          const MediaTrackInfo(
            id: '6',
            language: 'eng',
            codec: 'audio/eac3-joc',
          ),
          en,
        ),
        'ENG · Dolby Digital+',
      );
    });

    testWidgets(
      'PlayerAnomalyBanner shows clean Track 3 · ENG · AC-3 on Movie B fallback',
      (tester) async {
        final repo = FakeCoreRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(repo.dispose);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  final controller = MediaPlayerController(
                    ref: ref,
                    isMounted: () => true,
                    remotePath: '/Movies/demo.mkv',
                    displayName: 'demo.mkv',
                  );
                  addTearDown(controller.dispose);
                  controller.statusNotifier.value = const PlaybackStatus(
                    audioTracks: _kMovieBPollutedTracks,
                    activeAudioTrackId: '3',
                  );
                  final gestures = MediaPlayerGestureController(
                    controller: controller,
                    ref: ref,
                  );
                  return Scaffold(
                    body: Stack(
                      children: [
                        PlayerAnomalyBanner(
                          controller: controller,
                          gestures: gestures,
                          isTv: false,
                          warning: PlaybackWarning(
                            code: PlaybackWarningCode.decoderFallback,
                            codec: 'TrueHD',
                            fallbackTrack: _kMovieBPollutedTracks[2],
                            suggestMedia3: false,
                            suggestExternal: false,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Track 3 · ENG · AC-3'), findsOneWidget);
        expect(find.textContaining('2160p'), findsNothing);
      },
    );
  });
}
