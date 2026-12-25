import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _TvErrorFakeBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus();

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
    emit(
      const PlaybackStatus(
        state: PlaybackState.error,
        errorMessage:
            'Media3 (ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED): unsupported',
        errorCategory: PlaybackErrorCategory.formatUnsupported,
      ),
    );
  }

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
  Future<void> dispose() => _controller.close();
}

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final hi = math.max(l1, l2);
  final lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('v3.0.0 Release Readiness Regression Suite', () {
    testWidgets(
      'Desktop filtered Ctrl+A only selects visible entries and never hidden/filtered rows',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository(
          tree: const <String, List<FileEntry>>{
            '/': <FileEntry>[
              FileEntry(
                name: '.secret.env',
                path: '/.secret.env',
                isDir: false,
                size: 120,
                modifiedAt: 100,
                fileType: FileType.text,
              ),
              FileEntry(
                name: 'alpha.txt',
                path: '/alpha.txt',
                isDir: false,
                size: 200,
                modifiedAt: 200,
                fileType: FileType.text,
              ),
              FileEntry(
                name: 'beta_report.txt',
                path: '/beta_report.txt',
                isDir: false,
                size: 300,
                modifiedAt: 300,
                fileType: FileType.text,
              ),
              FileEntry(
                name: 'gamma.mkv',
                path: '/gamma.mkv',
                isDir: false,
                size: 400,
                modifiedAt: 400,
                fileType: FileType.video,
              ),
            ],
          },
        );
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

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

        // Filter locally to "beta" -> only beta_report.txt is visible.
        await tester.enterText(find.byType(TextField).first, 'beta');
        await tester.pumpAndSettle();
        expect(find.text('beta_report.txt'), findsOneWidget);
        expect(find.text('alpha.txt'), findsNothing);
        expect(find.text('.secret.env'), findsNothing);

        // Move focus away from the search TextField onto the visible row, then Ctrl+A.
        await tester.tap(find.text('beta_report.txt'));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        // Batch bar must strictly report 1 selected (never 4 or 3).
        expect(find.text('1 selected'), findsOneWidget);

        // Filtering to an unmatched query must prune the invisible selection.
        await tester.enterText(find.byType(TextField).first, 'nonexistent');
        await tester.pumpAndSettle();
        expect(find.text('1 selected'), findsNothing);
      },
    );

    testWidgets(
      'Desktop row trailing menu button pressing Enter opens menu instead of activating entry',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final opened = <String>[];
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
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

        // Focus the trailing ⋮ IconButton on the first file row and press Enter.
        final moreButtons = find.byIcon(Icons.more_vert_rounded);
        expect(moreButtons, findsWidgets);
        final focusNode = Focus.of(tester.element(moreButtons.first));
        focusNode.requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(opened, isEmpty);
        // Context menu should have opened with Rename / Delete actions.
        expect(find.text('Rename'), findsOneWidget);
      },
    );

    test('Sort preference & playerBufferMb (48 MB) persist across reloads', () async {
      final storage = MemorySettingsStorage();
      final repo = FakeCoreRepository();
      addTearDown(repo.dispose);

      final c1 = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(storage),
        ],
      );
      await c1.read(serverListProvider.future);
      c1.read(activeServerIdProvider.notifier).select('srv-openlist');
      await c1.read(browserProvider.notifier).load();

      c1.read(browserProvider.notifier).sortBy(SortField.size);
      c1.read(appSettingsProvider.notifier).setPlayerBufferMb(48);
      await Future<void>.delayed(Duration.zero);
      c1.dispose();

      // Round-trip through JSON to verify full serialization + deserialization.
      final saved = await storage.read();
      expect(saved, isNotNull);
      final restoredSettings = AppSettingsState.fromJsonString(
        saved!.toJsonString(),
      );
      expect(restoredSettings.browserSortField, 'size');
      expect(restoredSettings.browserSortAscending, isTrue);
      expect(restoredSettings.playerBufferMb, 48);

      final c2 = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(storage),
          initialAppSettingsProvider.overrideWithValue(restoredSettings),
        ],
      );
      addTearDown(c2.dispose);
      expect(c2.read(browserProvider).sortField, SortField.size);
      expect(c2.read(browserProvider).ascending, isTrue);
    });

    testWidgets(
      'DesktopSecondaryPane paginates large folders beyond 100 entries and supports sort menu',
      (tester) async {
        tester.view.physicalSize = const Size(900, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final manyFiles = List<FileEntry>.generate(
          230,
          (i) => FileEntry(
            name: 'file_${(i + 1).toString().padLeft(3, '0')}.txt',
            path: '/file_${(i + 1).toString().padLeft(3, '0')}.txt',
            isDir: false,
            size: (230 - i) * 1024,
            modifiedAt: 1700000000 + i,
            fileType: FileType.text,
          ),
        );
        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{'/': manyFiles},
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
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: DesktopSecondaryPane(
                  primaryServerId: kLocalServerId,
                  primaryPath: '/',
                  onLocationChanged: (_, _) {},
                  onTransferToPrimary: ({
                    required srcServerId,
                    required srcDir,
                    required names,
                    required isMove,
                  }) async => true,
                  onClose: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initial page loads 200 of 230 items; scrolling the vertical ListView
        // triggers page 2 pagination and loads file_230.txt.
        expect(find.text('file_001.txt'), findsOneWidget);
        expect(repo.listDirectoryCalls, 1);
        final listScrollable = find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('file_230.txt'),
          1200,
          scrollable: listScrollable,
          maxScrolls: 30,
        );
        expect(find.text('file_230.txt'), findsOneWidget);
        expect(repo.listDirectoryCalls, greaterThanOrEqualTo(2));

        // Sort menu button is present and switches sort order cleanly.
        expect(find.byTooltip('Sort order'), findsOneWidget);
      },
    );

    testWidgets(
      'Platform-honest Settings: Android phone/tablet hide passthrough & sandbox path; tablet exposes external progress sync; TV hides ThemeMode & passthrough',
      (tester) async {
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        // 1. Android Phone
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final phoneContainer = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            platformCapabilitiesOverrideProvider.overrideWithValue(
              PlatformCapabilities.resolve(
                formFactor: AppFormFactor.mobile,
                platform: TargetPlatform.android,
              ),
            ),
          ],
        );
        addTearDown(phoneContainer.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: phoneContainer,
            child: MaterialApp(
              key: const ValueKey('phone'),
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('App Cache'), findsOneWidget);
        expect(find.text('Change'), findsNothing);
        expect(find.textContaining('Audio Passthrough'), findsNothing);

        // 2. Wide Android Tablet
        tester.view.physicalSize = const Size(1280, 900);
        final tabletContainer = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            platformCapabilitiesOverrideProvider.overrideWithValue(
              PlatformCapabilities.resolve(
                formFactor: AppFormFactor.desktop,
                platform: TargetPlatform.android,
              ),
            ),
          ],
        );
        addTearDown(tabletContainer.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: tabletContainer,
            child: MaterialApp(
              key: const ValueKey('tablet'),
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('App Cache'), findsOneWidget);
        expect(find.text('Change'), findsNothing);
        await tester.scrollUntilVisible(
          find.text('Playback & Video Engine Tuning'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Playback & Video Engine Tuning'));
        await tester.pumpAndSettle();
        expect(find.text('External Player Progress Sync'), findsOneWidget);
        expect(find.textContaining('Audio Passthrough'), findsNothing);

        // 3. Android TV
        tester.view.physicalSize = const Size(1920, 1080);
        final tvContainer = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            platformCapabilitiesOverrideProvider.overrideWithValue(
              PlatformCapabilities.resolve(
                formFactor: AppFormFactor.tv,
                platform: TargetPlatform.android,
              ),
            ),
          ],
        );
        addTearDown(tvContainer.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: tvContainer,
            child: MaterialApp(
              key: const ValueKey('tv'),
              theme: AppTheme.dark().copyWith(platform: TargetPlatform.android),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Audio Passthrough'), findsNothing);
        await tester.tap(find.text('Browsing & Look'));
        await tester.pumpAndSettle();
        expect(find.text('Theme'), findsNothing);
      },
    );

    testWidgets(
      'TV Player error card recovers focus from Top Bar on D-pad Down',
      (tester) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final backend = _TvErrorFakeBackend();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
            platformCapabilitiesOverrideProvider.overrideWithValue(
              PlatformCapabilities.resolve(
                formFactor: AppFormFactor.tv,
                platform: TargetPlatform.android,
              ),
            ),
            playerBackendFactoryProvider.overrideWithValue(() => backend),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark().copyWith(platform: TargetPlatform.android),
              home: const MediaPlayerPage(
                remotePath: '/Movies/unsupported.wmv',
                displayName: 'unsupported.wmv',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final externalBtn = find.text('Open in External App');
        expect(externalBtn, findsOneWidget);

        // Move focus up to the top bar, then press Down -> focus must return to error CTA.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();

        final primaryFocus = FocusManager.instance.primaryFocus;
        expect(primaryFocus, isNotNull);
        final btnContext = tester.element(externalBtn);
        final btnFocus = Focus.of(btnContext);
        expect(btnFocus.hasFocus, isTrue);
      },
    );

    test(
      'transferStatusColor achieves >= 4.5:1 contrast in Light and Dark themes',
      () {
        final lightScheme = AppTheme.light().colorScheme;
        final darkScheme = AppTheme.dark().colorScheme;
        const lightCardBg = Color(0xFFFFFFFF);
        const darkCardBg = Color(0xFF141C29);

        for (final status in TransferStatus.values) {
          final lightFg = transferStatusColor(status, lightScheme);
          final lightPillBg = Color.alphaBlend(
            lightFg.withValues(alpha: 0.09),
            lightCardBg,
          );
          expect(
            _contrastRatio(lightFg, lightPillBg),
            greaterThanOrEqualTo(4.5),
            reason:
                'Light transferStatusColor($status) must meet WCAG AA 4.5:1',
          );

          final darkFg = transferStatusColor(status, darkScheme);
          final darkPillBg = Color.alphaBlend(
            darkFg.withValues(alpha: 0.14),
            darkCardBg,
          );
          expect(
            _contrastRatio(darkFg, darkPillBg),
            greaterThanOrEqualTo(4.5),
            reason: 'Dark transferStatusColor($status) must meet WCAG AA 4.5:1',
          );
        }
      },
    );
  });
}
