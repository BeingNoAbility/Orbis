import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/app.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_hub_views.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/sidecar_subtitle_matcher.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';
import 'package:orbis/core/security/secret_store.dart';

class _SwitchTrackingBackend implements PlayerBackend {
  _SwitchTrackingBackend({required this.name, this.stayOpeningOnOpen = false});

  final String name;
  final bool stayOpeningOnOpen;
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus();
  Duration? openedStartPosition;
  final List<Duration> seeks = <Duration>[];
  final List<String> audioTrackSelections = <String>[];

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  void emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    openedStartPosition = startPosition;
    if (stayOpeningOnOpen) {
      emit(
        PlaybackStatus(
          state: PlaybackState.opening,
          position: Duration.zero,
          duration: Duration.zero,
        ),
      );
      return;
    }
    emit(
      PlaybackStatus(
        state: autoPlay ? PlaybackState.playing : PlaybackState.paused,
        position: startPosition ?? Duration.zero,
        duration: const Duration(hours: 2),
      ),
    );
  }

  @override
  Future<void> play() async =>
      emit(_status.copyWith(state: PlaybackState.playing));

  @override
  Future<void> pause() async =>
      emit(_status.copyWith(state: PlaybackState.paused));

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    emit(_status.copyWith(position: position));
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {}

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setAudioTrack(String trackId) async {
    audioTrackSelections.add(trackId);
    emit(_status.copyWith(activeAudioTrackId: trackId));
  }

  @override
  Future<void> setSubtitleTrack(String? trackId) async {}

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {}

  @override
  Future<void> setSubtitleDelay(Duration delay) async {}

  @override
  Future<void> setFitMode(VideoFitMode mode) async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

void main() {
  group('v3.0.0 Root-Cause Fixes & Re-Evaluation Closures (U1-U4, R1-R5)', () {
    testWidgets(
      'U1: All Locations Hub syncs local root removals & additions with Sidebar via visibleLocalRootsProvider',
      (tester) async {
        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: DesktopAllLocationsHubView(
                  onOpenSite: (_) {},
                  onOpenLocalRoot: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Add custom folder via settings -> immediately appears in All Locations Hub
        container
            .read(appSettingsProvider.notifier)
            .addCustomLocalRoot('/mnt/media_nas');
        await tester.pumpAndSettle();
        expect(find.text('media_nas'), findsOneWidget);

        // Remove the custom folder right inside All Locations Hub -> synced back to settings
        final removeButtons = find.byIcon(Icons.close_rounded);
        expect(removeButtons, findsWidgets);
        await tester.tap(removeButtons.last);
        await tester.pumpAndSettle();
        expect(
          container.read(appSettingsProvider).customLocalRoots,
          isNot(contains('/mnt/media_nas')),
        );
        expect(find.text('media_nas'), findsNothing);
      },
    );

    testWidgets(
      'U2: Mobile long-press folder selection enables Download and queues recursive Rust transfer',
      (tester) async {
        tester.view.physicalSize = const Size(412, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository(
          tree: const <String, List<FileEntry>>{
            '/': <FileEntry>[
              FileEntry(
                name: 'Movies',
                path: '/Movies',
                isDir: true,
                size: 0,
                modifiedAt: 1700000000,
                fileType: FileType.directory,
              ),
            ],
            '/Movies': <FileEntry>[
              FileEntry(
                name: 'Dune.mkv',
                path: '/Movies/Dune.mkv',
                isDir: false,
                size: 2048,
                modifiedAt: 1700000001,
                fileType: FileType.video,
              ),
            ],
          },
        );
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: MobileShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Long-press the pure folder "Movies" -> selection bar appears
        await tester.longPress(find.text('Movies'));
        await tester.pumpAndSettle();

        // Download button in MobileSelectionBar MUST be enabled even for folders!
        final downloadBtn = find.widgetWithText(OutlinedButton, '下载');
        expect(downloadBtn, findsOneWidget);
        expect(tester.widget<OutlinedButton>(downloadBtn).onPressed, isNotNull);

        await tester.tap(downloadBtn);
        await tester.pumpAndSettle();

        final transfers = await fake.listTransfers();
        expect(transfers, hasLength(1));
        expect(transfers.single.serverId, 'srv-openlist');
        expect(transfers.single.direction, TransferDirection.download);
        expect(transfers.single.fileName, 'Movies');
      },
    );

    testWidgets(
      'U3: Consecutive rapid engine switches preserve resume anchor even when intermediate engine is still opening at 00:00',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final created = <_SwitchTrackingBackend>[];
        var seq = 0;

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            nativeAndroidTvProvider.overrideWithValue(false),
            smartPlayerBackendFactoryProvider.overrideWithValue((useMedia3) {
              seq += 1;
              // 2nd backend simulates slow buffering (stays opening at 00:00),
              // 3rd backend completes opening cleanly.
              final b = _SwitchTrackingBackend(
                name: '${useMedia3 ? "media3" : "mpv"}#$seq',
                stayOpeningOnOpen: seq == 2,
              );
              created.add(b);
              return b;
            }),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: MediaPlayerPage(
                remotePath: '/Movies/1917.mkv',
                displayName: '1917.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Advance playback to 08:08 on initial engine
        const anchor = Duration(minutes: 8, seconds: 8);
        created.first.emit(
          const PlaybackStatus(
            state: PlaybackState.playing,
            position: anchor,
            duration: Duration(hours: 2),
          ),
        );
        await tester.pump();

        // Switch #1: initial (libmpv) -> slow buffering engine (Media3, position stays 00:00!)
        final switchToMedia3 = find.text('libmpv').last;
        await tester.tap(switchToMedia3);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(created, hasLength(2));
        expect(created[1].openedStartPosition, anchor);
        expect(created[1].status.position, Duration.zero);

        // Switch #2 immediately while #2 is STILL at 00:00 -> anchor MUST stay 08:08!
        final switchToMpv = find.text('Media3').last;
        await tester.tap(switchToMpv);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(created, hasLength(3));
        expect(created[2].openedStartPosition, anchor);
        expect(created[2].status.position, anchor);
      },
    );

    test('U4: PlayerErrorClassifier never picks Commentary/Description tracks over main feature audio', () {
      const tracks = <MediaTrackInfo>[
        MediaTrackInfo(
          id: '1',
          title: 'English TrueHD 7.1 Atmos',
          language: 'eng',
          codec: 'truehd',
        ),
        MediaTrackInfo(
          id: '2',
          title: "Director's Commentary (AC3 2.0)",
          language: 'eng',
          codec: 'ac3',
        ),
        MediaTrackInfo(
          id: '3',
          title: 'Audio Description (EAC3 2.0)',
          language: 'eng',
          codec: 'eac3',
        ),
        MediaTrackInfo(
          id: '4',
          title: 'English DTS 5.1 Main',
          language: 'eng',
          codec: 'dts',
        ),
        MediaTrackInfo(
          id: '5',
          title: '中文导评音轨',
          language: 'chi',
          codec: 'eac3',
        ),
      ];

      expect(
        PlayerErrorClassifier.isCommentaryOrSecondaryTrack(tracks[1]),
        isTrue,
      );
      expect(
        PlayerErrorClassifier.isCommentaryOrSecondaryTrack(tracks[2]),
        isTrue,
      );
      expect(
        PlayerErrorClassifier.isCommentaryOrSecondaryTrack(tracks[4]),
        isTrue,
      );
      expect(
        PlayerErrorClassifier.isCommentaryOrSecondaryTrack(tracks[3]),
        isFalse,
      );

      final picked = PlayerErrorClassifier.pickFallbackAudioTrack(
        tracks,
        'truehd',
        preferredLanguage: 'eng',
        excludeTrackId: '1',
      );
      expect(picked, isNotNull);
      expect(picked!.id, '4');
    });

    testWidgets(
      'U4: MediaPlayerPage does NOT proactively downgrade TrueHD when decoder emits no error',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final backend = _SwitchTrackingBackend(name: 'media3-nextlib');

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            playerBackendFactoryProvider.overrideWithValue(() => backend),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: MediaPlayerPage(
                remotePath: '/Movies/1917.mkv',
                displayName: '1917.mkv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        backend.emit(
          const PlaybackStatus(
            state: PlaybackState.playing,
            position: Duration(seconds: 20),
            duration: Duration(hours: 2),
            activeAudioTrackId: '1',
            audioTracks: <MediaTrackInfo>[
              MediaTrackInfo(
                id: '1',
                title: 'TrueHD 7.1 Atmos',
                language: 'eng',
                codec: 'truehd',
              ),
              MediaTrackInfo(
                id: '2',
                title: "Director's Commentary",
                language: 'eng',
                codec: 'ac3',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        // Zero proactive audio switches! TrueHD plays natively.
        expect(backend.audioTrackSelections, isEmpty);
      },
    );

    testWidgets(
      'R1+R2: Desktop single Enter opens focused file, Grid exposes Sort menu, and site switch clears search',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository(
          tree: const <String, List<FileEntry>>{
            '/': <FileEntry>[
              FileEntry(
                name: 'Readme.md',
                path: '/Readme.md',
                isDir: false,
                size: 512,
                modifiedAt: 1700000000,
                fileType: FileType.text,
              ),
            ],
          },
        );
        addTearDown(fake.dispose);
        final opened = <String>[];
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: DesktopShell(onOpenEntry: (e) => opened.add(e.path)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Focus a file row's own InkWell FocusNode and press Enter ONCE -> opens immediately
        final fileFinder = find.text('Readme.md');
        expect(fileFinder, findsOneWidget);
        Focus.of(tester.element(fileFinder)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(opened, contains('/Readme.md'));

        // Switch to Grid view -> Sort icon button becomes visible
        await tester.tap(find.byIcon(Icons.grid_view_outlined));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.sort_rounded), findsOneWidget);

        // Type search keyword, then switch server -> search box clears cleanly
        await tester.enterText(find.byType(TextField).first, '1917');
        await tester.pumpAndSettle();
        container.read(activeServerIdProvider.notifier).select('srv-webdav');
        await tester.pumpAndSettle();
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
      'R3: TV Continue Watching filters <15s noise & refreshes on playbackProgressRevisionProvider bump, and subtitle sheet avoids double checkmarks',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        // Save a noisy 5s accidental open (must be hidden)
        await fake.savePlaybackProgress(
          const PlaybackProgress(
            serverId: 'srv-openlist',
            remotePath: '/Movies/Accidental.mkv',
            positionMs: 5000,
            durationMs: 3600000,
            updatedAt: 1700000001,
          ),
        );

        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                startupLocationMode: StartupLocationMode.lastVisited,
              ),
            ),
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

        expect(find.text('Accidental.mkv'), findsNothing);

        // Now save a real 8-minute playback record and bump revision -> TV Home updates immediately
        await fake.savePlaybackProgress(
          const PlaybackProgress(
            serverId: 'srv-openlist',
            remotePath: '/Movies/Oppenheimer.mkv',
            positionMs: 488000,
            durationMs: 10800000,
            updatedAt: 1700000999,
          ),
        );
        container.read(playbackProgressRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        expect(find.text('Oppenheimer.mkv'), findsOneWidget);

        // Subtitle sheet deduplication & single-checkmark check
        final dummyBackend = _SwitchTrackingBackend(name: 'media3');
        unawaited(
          showPlayerSubtitleSheet(
            context: tester.element(find.byType(TvShell)),
            strings: l10nForLocale(const Locale('zh')),
            backend: dummyBackend,
            status: const PlaybackStatus(
              activeSubtitleTrackId: '0:0',
              subtitleTracks: <MediaTrackInfo>[
                MediaTrackInfo(
                  id: '0:0',
                  title: 'Oppenheimer.ass',
                  codec: 'text/x-ssa',
                ),
                MediaTrackInfo(
                  id: '1:0',
                  title: '原盘简中',
                  language: 'zh',
                  codec: 'application/pgs',
                ),
              ],
            ),
            sidecarSubtitles: const <SidecarSubtitleCandidate>[
              SidecarSubtitleCandidate(
                entry: FileEntry(
                  name: 'Oppenheimer.ass',
                  path: '/Movies/Oppenheimer.ass',
                  isDir: false,
                  size: 4096,
                  modifiedAt: 0,
                  fileType: FileType.text,
                ),
                score: 100,
                isDirectMatch: true,
              ),
            ],
            activeSidecarPath: '/Movies/Oppenheimer.ass',
            onClearSidecar: () {},
            onPickSidecar: (_) {},
            onShowHud: (_) {},
            isTv: true,
          ),
        );
        await tester.pumpAndSettle();

        // Only ONE Oppenheimer.ass row and only ONE check icon!
        expect(find.text('Oppenheimer.ass'), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      },
    );

    testWidgets(
      'R5: OrbisApp.localizationsDelegates resolves material_ui MaterialLocalizations & showDialog on zh locale',
      (tester) async {
        late BuildContext capturedContext;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: OrbisApp.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (ctx) {
                capturedContext = ctx;
                return const Scaffold(body: Text('ZH Host'));
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(MaterialLocalizations.of(capturedContext), isNotNull);
        expect(AppLocalizations.of(capturedContext).audioTrack, isNotEmpty);

        unawaited(
          showDialog<void>(
            context: capturedContext,
            builder: (_) => const AlertDialog(title: Text('Audio Sheet OK')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Audio Sheet OK'), findsOneWidget);
      },
    );

    test('Media3Backend.queueInitialExternalSubtitle bundles sidecar .sup into single open() invoke and clears after open', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const ch = MethodChannel('com.orbis.orbis/test_media3_initial_sub');
      const ev = EventChannel('com.orbis.orbis/test_media3_initial_sub_ev');
      final openCalls = <Map<Object?, Object?>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
            if (call.method == 'open') {
              openCalls.add(call.arguments as Map<Object?, Object?>);
              return <String, Object>{'textureId': 1, 'useSurfaceView': true};
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, null);
      });

      final backend = Media3Backend(channel: ch, eventChannel: ev);
      backend.queueInitialExternalSubtitle(
        'http://127.0.0.1:9999/sub.sup',
        title: 'Movie.sup',
        language: 'ZH',
      );
      await backend.open(
        'http://127.0.0.1:9999/movie.mkv',
        startPosition: const Duration(minutes: 11, seconds: 47),
      );
      expect(openCalls, hasLength(1));
      expect(openCalls.first['startPositionMs'], 707000);
      expect(openCalls.first['initialSubUri'], 'http://127.0.0.1:9999/sub.sup');
      expect(openCalls.first['initialSubTitle'], 'Movie.sup');
      expect(openCalls.first['initialSubLanguage'], 'ZH');

      // Second open without queuing must not leak the prior initial subtitle.
      await backend.open('http://127.0.0.1:9999/next.mkv');
      expect(openCalls, hasLength(2));
      expect(openCalls.last.containsKey('initialSubUri'), isFalse);

      await backend.dispose();
    });
  });
}
