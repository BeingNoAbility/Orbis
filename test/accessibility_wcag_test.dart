import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/features/preview/epub_preview_page.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';
import 'fakes/fake_player_backend.dart';

import 'package:orbis/core/security/secret_store.dart';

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
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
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
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('zh')),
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
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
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
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
          );
          addTearDown(container.dispose);

          final dummyBackend = FakePlayerBackend();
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
      'Real TransfersPanel with running/completed/failed/paused tasks satisfies textContrastGuideline and 1.5x textScaler without overflow',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          tester.view.physicalSize = const Size(520, 820);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          for (final theme in <ThemeData>[AppTheme.light(), AppTheme.dark()]) {
            final fake = FakeCoreRepository();
            addTearDown(fake.dispose);
            fake.seedTransfers(const <TransferTask>[
              TransferTask(
                id: 't-running',
                serverId: 'srv-openlist',
                direction: TransferDirection.download,
                remotePath: '/Movies/demo.mkv',
                localPath: '/tmp/demo.mkv',
                fileName: 'demo.mkv',
                totalBytes: 1000000,
                transferredBytes: 450000,
                status: TransferStatus.running,
                createdAt: 1714649400,
                updatedAt: 1714649401,
              ),
              TransferTask(
                id: 't-completed',
                serverId: 'srv-openlist',
                direction: TransferDirection.download,
                remotePath: '/Music/track.flac',
                localPath: '/tmp/track.flac',
                fileName: 'track.flac',
                totalBytes: 409600,
                transferredBytes: 409600,
                status: TransferStatus.completed,
                createdAt: 1714649402,
                updatedAt: 1714649403,
              ),
              TransferTask(
                id: 't-paused',
                serverId: 'srv-openlist',
                direction: TransferDirection.upload,
                remotePath: '/readme.txt',
                localPath: '/tmp/readme.txt',
                fileName: 'readme.txt',
                totalBytes: 20480,
                transferredBytes: 8192,
                status: TransferStatus.paused,
                createdAt: 1714649404,
                updatedAt: 1714649405,
              ),
              TransferTask(
                id: 't-failed',
                serverId: 'srv-openlist',
                direction: TransferDirection.download,
                remotePath: '/Movies/poster.jpg',
                localPath: '/tmp/poster.jpg',
                fileName: 'poster.jpg',
                totalBytes: 51200,
                transferredBytes: 12000,
                status: TransferStatus.failed,
                errorMessage: 'Connection timed out',
                createdAt: 1714649406,
                updatedAt: 1714649407,
              ),
            ]);
            final container = ProviderContainer(
              overrides: [
                coreRepositoryProvider.overrideWithValue(fake),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
              ],
            );
            addTearDown(container.dispose);

            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  theme: theme,
                  home: const MediaQuery(
                    data: MediaQueryData(
                      size: Size(520, 820),
                      textScaler: TextScaler.linear(1.5),
                    ),
                    child: Scaffold(body: TransfersPanel(showHeader: true)),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(find.text('demo.mkv'), findsOneWidget);
            expect(find.text('track.flac'), findsOneWidget);
            expect(find.text('readme.txt'), findsOneWidget);
            expect(find.text('poster.jpg'), findsOneWidget);
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'OrbisFrostedMenu supports keyboard traversal (Arrow/Home/End/Enter/Escape), focus restore, and checked semantics',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          final triggerFocus = FocusNode(debugLabel: 'menu-trigger');
          addTearDown(triggerFocus.dispose);
          String? picked;

          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: Center(
                  child: Builder(
                    builder: (context) => ElevatedButton(
                      focusNode: triggerFocus,
                      onPressed: () async {
                        picked = await showOrbisFrostedMenu(
                          context: context,
                          anchorPosition: const Offset(200, 140),
                          entries: const <OrbisMenuEntry>[
                            OrbisMenuAction(
                              OrbisMenuItem(id: 'alpha', label: 'Alpha Action'),
                            ),
                            OrbisMenuAction(
                              OrbisMenuItem(
                                id: 'beta',
                                label: 'Beta Checked',
                                checked: true,
                              ),
                            ),
                            OrbisMenuAction(
                              OrbisMenuItem(
                                id: 'disabled',
                                label: 'Disabled Action',
                                enabled: false,
                              ),
                            ),
                            OrbisMenuAction(
                              OrbisMenuItem(id: 'gamma', label: 'Gamma Action'),
                            ),
                          ],
                        );
                      },
                      child: const Text('Open Menu'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Focus trigger and open menu.
          triggerFocus.requestFocus();
          await tester.pumpAndSettle();
          await tester.tap(find.text('Open Menu'));
          await tester.pumpAndSettle();

          expect(find.text('Beta Checked'), findsOneWidget);
          expect(
            tester.getSemantics(find.text('Beta Checked')),
            matchesSemantics(
              label: 'Beta Checked',
              isButton: true,
              hasEnabledState: true,
              isEnabled: true,
              hasCheckedState: true,
              isChecked: true,
              hasSelectedState: true,
              isSelected: true,
              hasTapAction: true,
              hasFocusAction: true,
              isFocusable: true,
              isFocused: true,
            ),
          );

          // Press Escape -> closes menu and restores focus to trigger button.
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('Beta Checked'), findsNothing);
          expect(picked, isNull);
          expect(triggerFocus.hasFocus, isTrue);

          // Re-open, initial focus is on checked item ('beta'); ArrowDown skips
          // disabled item and lands on 'gamma', then Enter activates 'gamma'.
          await tester.tap(find.text('Open Menu'));
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(picked, 'gamma');

          // Re-open, press Home -> jumps to first enabled item ('alpha'),
          // press End -> jumps to last enabled item ('gamma'), then ArrowUp
          // skips disabled -> lands on 'beta', Space activates 'beta'.
          picked = null;
          await tester.tap(find.text('Open Menu'));
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.home);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.end);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(picked, 'beta');
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'DesktopFileViewport keyboard navigation (Arrow/Shift+Arrow/Enter/Shift+F10) and DesktopSidebar site Shift+F10 menu work cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final opened = <String>[];
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            isAndroidHostProvider.overrideWithValue(false),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: DesktopShell(onOpenEntry: (e) => opened.add(e.path)),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Focus the desktop viewport via tapping the first entry ('Movies').
        final viewportFinder = find.byType(DesktopFileViewport);
        expect(viewportFinder, findsOneWidget);
        await tester.tap(find.text('Movies'));
        await tester.pumpAndSettle();

        // Shift+ArrowDown extends selection from Movies -> Music.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();

        // Shift+F10 opens frosted context menu for the focused/selected entry.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.f10);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(find.text('Download'), findsWidgets);

        // Close context menu via Escape.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        // ArrowDown moves focus to 'readme.txt', Enter activates it.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(opened, contains('/readme.txt'));

        // Focus site row in DesktopSiteSidebar and press Shift+F10 to open site actions menu.
        final sidebarSiteFinder = find.descendant(
          of: find.byType(DesktopSiteSidebar),
          matching: find.text('Living Room NAS'),
        );
        expect(sidebarSiteFinder, findsOneWidget);
        Focus.of(tester.element(sidebarSiteFinder)).requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.f10);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(find.text('Edit site'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Mobile BreadcrumbBar & compact PlayerBottomDock satisfy androidTapTargetGuideline (48dp) while Desktop BreadcrumbBar stays compact',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          // 1. Mobile Android BreadcrumbBar -> >= 48x48dp touch targets
          tester.view.physicalSize = const Size(412, 820);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(8),
                  child: BreadcrumbBar(
                    path: '/Movies/Action',
                    rootLabel: 'NAS',
                    onNavigate: (_) {},
                    onRefresh: () {},
                    isFavorite: false,
                    onToggleFavorite: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

          // 2. Desktop Linux BreadcrumbBar -> compact 34px height preserved
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: BreadcrumbBar(
                    path: '/Movies/Action',
                    rootLabel: 'NAS',
                    onNavigate: (_) {},
                    onRefresh: () {},
                    isFavorite: false,
                    onToggleFavorite: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final desktopBarSize = tester.getSize(find.byType(BreadcrumbBar));
          expect(desktopBarSize.height, lessThanOrEqualTo(36.0));

          // 3. Mobile compact PlayerBottomDock -> >= 48x48dp touch targets & zero overflow
          final container = ProviderContainer(
            overrides: [
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
          );
          addTearDown(container.dispose);
          final dummyBackend = FakePlayerBackend();
          addTearDown(dummyBackend.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.dark().copyWith(
                  platform: TargetPlatform.android,
                ),
                home: Scaffold(
                  backgroundColor: Colors.black,
                  body: Align(
                    alignment: Alignment.bottomCenter,
                    child: PlayerBottomDock(
                      backend: dummyBackend,
                      status: const PlaybackStatus(
                        state: PlaybackState.playing,
                        position: Duration(minutes: 1),
                        duration: Duration(minutes: 5),
                      ),
                      isAudio: false,
                      isTv: false,
                      isFullscreen: false,
                      playlistLength: 2,
                      hasPrevEpisode: true,
                      hasNextEpisode: true,
                      onTogglePlayPause: () {},
                      onPrevEpisode: () {},
                      onNextEpisode: () {},
                      onOpenPlaylist: () {},
                      onSeek: (_) {},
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

          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'EPUB Sepia theme & PlayerTopChip(accent: true) satisfy textContrastGuideline at 1.5x text scale',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          const sepia = EpubReaderTheme.sepia;
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.dark(),
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(480, 720),
                  textScaler: TextScaler.linear(1.5),
                ),
                child: Scaffold(
                  body: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        color: sepia.bg,
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Chapter 1: Sepia Body',
                              style: TextStyle(color: sepia.text, fontSize: 16),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Calibrated Sepia Muted Caption',
                              style: TextStyle(
                                color: sepia.muted,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Sepia Accent Active Chapter',
                              style: TextStyle(
                                color: sepia.accent,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        color: const Color(0xFF0A101C),
                        padding: const EdgeInsets.all(16),
                        child: const Wrap(
                          spacing: 8,
                          children: [
                            PlayerTopChip(label: 'Media3', accent: true),
                            PlayerTopChip(label: 'SUB', accent: true),
                            PlayerTopChip(label: '1.5x', accent: true),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'showOrbisFrostedMenu exposes Semantics(enabled: false) on disabled items and enabled: true on active items',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.dark(),
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: FilledButton(
                      onPressed: () async {
                        await showOrbisFrostedMenu(
                          context: context,
                          anchorPosition: const Offset(120, 120),
                          entries: const <OrbisMenuEntry>[
                            OrbisMenuAction(
                              OrbisMenuItem(
                                id: 'paste',
                                icon: Icons.paste_rounded,
                                label: 'Paste here',
                                enabled: false,
                              ),
                            ),
                            OrbisMenuAction(
                              OrbisMenuItem(
                                id: 'copy',
                                icon: Icons.copy_rounded,
                                label: 'Copy item',
                                enabled: true,
                              ),
                            ),
                          ],
                        );
                      },
                      child: const Text('OpenMenu'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('OpenMenu'));
          await tester.pumpAndSettle();

          final disabledSemantics = tester.getSemantics(
            find.text('Paste here'),
          );
          expect(
            disabledSemantics.flagsCollection.isEnabled,
            isNot(Tristate.isTrue),
          );

          final enabledSemantics = tester.getSemantics(find.text('Copy item'));
          expect(enabledSemantics.flagsCollection.isEnabled, Tristate.isTrue);
        } finally {
          handle.dispose();
        }
      },
    );
  });
}
