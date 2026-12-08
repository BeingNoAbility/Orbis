import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

void main() {
  group('P3-04 WCAG 2.1 AA Accessibility Suite', () {
    testWidgets(
      'PlayerCenterTransportOverlay passes androidTapTarget & labeledTapTarget guidelines',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.dark(),
              home: Scaffold(
                backgroundColor: Colors.black,
                body: PlayerCenterTransportOverlay(
                  playing: true,
                  seekSeconds: 15,
                  playlistLength: 3,
                  hasPrevEpisode: true,
                  hasNextEpisode: true,
                  onTogglePlayPause: () {},
                  onSeekBackward: () {},
                  onSeekForward: () {},
                  onPrevEpisode: () {},
                  onNextEpisode: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          expect(find.bySemanticsLabel('Pause'), findsOneWidget);
          expect(
            find.bySemanticsLabel('Seek backward 15 seconds'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Seek forward 15 seconds'),
            findsOneWidget,
          );
          expect(find.bySemanticsLabel('Previous episode'), findsOneWidget);
          expect(find.bySemanticsLabel('Next episode'), findsOneWidget);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'OrbisSegmentedPill is keyboard focusable and exposes selected semantics',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          var current = 'a';

          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: Center(
                  child: OrbisSegmentedPill<String>(
                    selected: current,
                    options: const <OrbisSegmentOption<String>>[
                      OrbisSegmentOption<String>(value: 'a', label: 'Option A'),
                      OrbisSegmentOption<String>(value: 'b', label: 'Option B'),
                    ],
                    onChanged: (v) => current = v,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          expect(find.byType(InkWell), findsNWidgets(2));
          expect(
            tester.getSemantics(find.text('Option A')),
            matchesSemantics(
              label: 'Option A',
              isButton: true,
              hasSelectedState: true,
              isSelected: true,
              isInMutuallyExclusiveGroup: true,
              hasTapAction: true,
              hasFocusAction: true,
              isFocusable: true,
            ),
          );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'AppTheme light and dark schemes satisfy WCAG AA textContrastGuideline',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          for (final theme in <ThemeData>[AppTheme.light(), AppTheme.dark()]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: Builder(
                  builder: (context) {
                    final t = Theme.of(context);
                    final s = t.colorScheme;
                    return Scaffold(
                      body: Center(
                        child: Container(
                          padding: const EdgeInsets.all(20),
                          color: s.surface,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Primary Heading',
                                style: t.textTheme.titleLarge,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Secondary muted body label',
                                style: t.textTheme.bodyMedium?.copyWith(
                                  color: s.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: () {},
                                child: const Text('Confirm Action'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            );
            await tester.pumpAndSettle();
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'MobileShell row actions and controls pass labeledTapTargetGuideline',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          tester.view.physicalSize = const Size(412, 860);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final fake = FakeCoreRepository();
          addTearDown(fake.dispose);
          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(fake),
              appStringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.en),
              ),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
            ],
          );
          addTearDown(container.dispose);
          container
              .read(activeServerIdProvider.notifier)
              .select('srv-openlist');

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

          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'TvShell empty subdirectory provides focusable Go Up action (no focus island)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository(
          tree: const <String, List<FileEntry>>{
            '/': <FileEntry>[
              FileEntry(
                name: 'EmptyDir',
                path: '/EmptyDir',
                isDir: true,
                size: 0,
                modifiedAt: 1700000000,
                fileType: FileType.directory,
              ),
            ],
            '/EmptyDir': <FileEntry>[],
          },
        );
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.zh),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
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

        await container.read(browserProvider.notifier).navigateTo('/EmptyDir');
        await tester.pumpAndSettle();

        expect(find.text('返回上级目录'), findsOneWidget);
        await tester.tap(find.text('返回上级目录'));
        await tester.pumpAndSettle();
        expect(container.read(browserProvider).path, '/');
      },
    );

    testWidgets(
      'P3-05 ImagePreviewPage locks PageView swiping when zoomed and exposes download/share actions',
      (tester) async {
        final fake = FakeCoreRepository(
          tree: const <String, List<FileEntry>>{
            '/': <FileEntry>[
              FileEntry(
                name: 'a.jpg',
                path: '/a.jpg',
                isDir: false,
                size: 1024,
                modifiedAt: 1700000000,
                fileType: FileType.image,
              ),
              FileEntry(
                name: 'b.jpg',
                path: '/b.jpg',
                isDir: false,
                size: 1024,
                modifiedAt: 1700000001,
                fileType: FileType.image,
              ),
            ],
          },
        );
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        await container.read(browserProvider.notifier).load(path: '/');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: ImagePreviewPage(
                remotePath: '/a.jpg',
                displayName: 'a.jpg',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially unzoomed -> PageView is swipeable (not NeverScrollableScrollPhysics)
        PageView pageView() => tester.widget<PageView>(find.byType(PageView));
        expect(pageView().physics, isNot(isA<NeverScrollableScrollPhysics>()));

        // Zoom in via AppBar zoom-in action -> PageView physics switches to NeverScrollableScrollPhysics
        await tester.tap(find.byIcon(Icons.zoom_in_rounded));
        await tester.pumpAndSettle();
        expect(pageView().physics, isA<NeverScrollableScrollPhysics>());

        // Reset zoom -> PageView becomes swipeable again
        await tester.tap(find.byIcon(Icons.fit_screen_rounded));
        await tester.pumpAndSettle();
        expect(pageView().physics, isNot(isA<NeverScrollableScrollPhysics>()));

        // Download and external open / share actions are present
        expect(find.byIcon(Icons.download_rounded), findsOneWidget);
        expect(find.byIcon(Icons.open_in_new_rounded), findsOneWidget);
      },
    );

    testWidgets(
      'PlayerBottomDock play/pause & dock pills expose semantic labels and pass labeledTapTargetGuideline',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          tester.view.physicalSize = const Size(1280, 720);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final container = ProviderContainer(
            overrides: [
              appStringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.en),
              ),
            ],
          );
          addTearDown(container.dispose);

          final dummyBackend = _DummyDockBackend();
          addTearDown(dummyBackend.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.dark(),
                home: Scaffold(
                  backgroundColor: Colors.black,
                  body: Align(
                    alignment: Alignment.bottomCenter,
                    child: PlayerBottomDock(
                      backend: dummyBackend,
                      status: const PlaybackStatus(
                        state: PlaybackState.playing,
                        position: Duration(minutes: 2),
                        duration: Duration(minutes: 10),
                      ),
                      isAudio: false,
                      isTv: false,
                      isFullscreen: false,
                      playlistLength: 1,
                      hasPrevEpisode: false,
                      hasNextEpisode: false,
                      switchingEngine: false,
                      seekSeconds: 15,
                      onTogglePlayPause: () {},
                      onPrevEpisode: () {},
                      onNextEpisode: () {},
                      onOpenPlaylist: () {},
                      onSeek: (_) {},
                      onStepSeek: (_) {},
                      onOpenAudio: () {},
                      onOpenSubtitles: () {},
                      onOpenSpeed: () {},
                      onOpenMore: () {},
                      onToggleFullscreen: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          expect(find.bySemanticsLabel('Pause'), findsOneWidget);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'TransfersPanel status badges satisfy textContrastGuideline on Light & Dark themes and survive 2.0x textScaler',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          for (final theme in <ThemeData>[AppTheme.light(), AppTheme.dark()]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: MediaQuery(
                  data: const MediaQueryData(
                    size: Size(600, 800),
                    textScaler: TextScaler.linear(2.0),
                  ),
                  child: Scaffold(
                    body: Builder(
                      builder: (context) {
                        final scheme = Theme.of(context).colorScheme;
                        return Container(
                          color: AppTheme.panelSurface(context),
                          padding: const EdgeInsets.all(16),
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              for (final st in TransferStatus.values)
                                Text(
                                  st.name.toUpperCase(),
                                  style: Theme.of(context).textTheme.labelMedium
                                      ?.copyWith(
                                        color: transferStatusColor(st, scheme),
                                        fontWeight: FontWeight.w700,
                                      ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }
        } finally {
          handle.dispose();
        }
      },
    );
  });
}

class _DummyDockBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _ctrl =
      StreamController<PlaybackStatus>.broadcast();

  @override
  PlaybackStatus get status => const PlaybackStatus();

  @override
  Stream<PlaybackStatus> get statusStream => _ctrl.stream;

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {}

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setAudioTrack(String trackId) async {}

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
  Future<void> dispose() async => _ctrl.close();
}
