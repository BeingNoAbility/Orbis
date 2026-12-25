import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_sidebar.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';
import 'package:orbis/core/security/secret_store.dart';

class _SimplePlayerBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _c =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _s = const PlaybackStatus(
    state: PlaybackState.playing,
    duration: Duration(minutes: 20),
  );
  int playCalls = 0;
  int pauseCalls = 0;

  @override
  PlaybackStatus get status => _s;
  @override
  Stream<PlaybackStatus> get statusStream => _c.stream;

  void _emit(PlaybackStatus next) {
    _s = next;
    if (!_c.isClosed) _c.add(next);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async => _emit(_s.copyWith(state: PlaybackState.playing));
  @override
  Future<void> play() async {
    playCalls++;
    _emit(_s.copyWith(state: PlaybackState.playing));
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _emit(_s.copyWith(state: PlaybackState.paused));
  }

  @override
  Future<void> seek(Duration position) async =>
      _emit(_s.copyWith(position: position));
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
  Future<void> dispose() => _c.close();
}

void main() {
  test('AppSettingsNotifier follows OS locale by default and persists language, font scale, tray, and shortcuts', () async {
    final storage = MemorySettingsStorage();
    final c1 = ProviderContainer(
      overrides: [settingsStorageProvider.overrideWithValue(storage)],
    );
    final s0 = c1.read(appSettingsProvider);
    expect(
      s0.resolveLocale(systemLocale: const Locale('zh', 'CN')),
      const Locale('zh'),
    );
    expect(
      s0.resolveLocale(systemLocale: const Locale('en', 'US')),
      const Locale('en'),
    );

    final n1 = c1.read(appSettingsProvider.notifier);
    n1.setLanguagePreference(AppLanguagePreference.zh);
    n1.setUiFontScale(1.10);
    n1.setGridInlinePreview(false);
    n1.setCloseToTray(true);
    n1.setShortcut('fullscreen', 'Alt+Enter');
    c1.dispose();

    // Re-create container backed by the same storage -> settings persist!
    final c2 = ProviderContainer(
      overrides: [settingsStorageProvider.overrideWithValue(storage)],
    );
    addTearDown(c2.dispose);
    c2.read(appSettingsProvider);
    await Future<void>.delayed(Duration.zero);
    final restored = c2.read(appSettingsProvider);
    expect(restored.languagePreference, AppLanguagePreference.zh);
    expect(restored.uiFontScale, 1.10);
    expect(restored.gridInlinePreview, isFalse);
    expect(restored.closeToTray, isTrue);
    expect(restored.shortcuts['fullscreen'], 'Alt+Enter');
  });

  testWidgets(
    'MediaPlayerPage has fullscreen button, no Skip Intro, double-click pauses, and auto-hides controls',
    (tester) async {
      final repo = FakeCoreRepository();
      final backend = _SimplePlayerBackend();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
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
              remotePath: '/Movies/Demo.mkv',
              displayName: 'Demo.mkv',
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Skip Intro (+85s) removed; Fullscreen button present.
      expect(find.text('+85s'), findsNothing);
      expect(find.text('Fullscreen'), findsOneWidget);

      // Double-tap stage toggles pause.
      final center = tester.getCenter(find.byType(MediaPlayerPage));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 250));
      expect(backend.pauseCalls, 1);

      // Resume and verify auto-hide timer hides controls after 3.3s.
      await backend.play();
      await tester.pump(const Duration(milliseconds: 3500));
      await tester.pump(const Duration(milliseconds: 300));
      final opacities = tester.widgetList<AnimatedOpacity>(
        find.byType(AnimatedOpacity),
      );
      expect(opacities.every((o) => o.opacity == 0), isTrue);
    },
  );

  testWidgets(
    'DesktopShell supports right-clicking site to edit and right-clicking blank area',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: DesktopShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Right-click site in sidebar -> shows Edit site & Delete site.
      final siteCenter = tester.getCenter(
        find.descendant(
          of: find.byType(DesktopSiteSidebar),
          matching: find.text('Living Room NAS'),
        ),
      );
      await tester.tapAt(siteCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.text('Edit site'), findsOneWidget);
      expect(find.text('Delete site'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Right-click blank area in file pane -> shows Refresh / New folder / Grid image preview.
      await tester.tapAt(
        const Offset(900, 700),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('Refresh'), findsOneWidget);
      expect(find.text('Grid image preview'), findsOneWidget);
    },
  );

  test('PlayerEngineConfig blocks unsafe vo=gpu-next and persists all playback tunables', () async {
    final parsed = PlayerEngineConfig.sanitizeCustomMpvOptions(
      '# comment\nvo=gpu-next\nGPU-CONTEXT=d3d11\nsharpen=0.35\ndeband-iterations=2\n',
    );
    expect(parsed.blockedKeys, containsAll(<String>['vo', 'gpu-context']));
    expect(
      parsed.applied,
      equals(<String, String>{'sharpen': '0.35', 'deband-iterations': '2'}),
    );

    final storage = MemorySettingsStorage();
    final container = ProviderContainer(
      overrides: [settingsStorageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);

    final notifier = container.read(appSettingsProvider.notifier);
    notifier
      ..setHwdecMode(HwdecMode.autoCopy)
      ..setVideoQualityProfile(VideoQualityProfile.high)
      ..setHdrToneMapping(HdrToneMapping.bt2446a)
      ..setAudioDownmixStereo(true)
      ..setAudioNightMode(true)
      ..setAudioPassthrough(false)
      ..setPlayerBufferMb(256)
      ..setSubtitleScale(1.2)
      ..setSubtitlePos(90)
      ..setSubtitleAssOverride(true)
      ..setCustomMpvOptions('sharpen=0.35');

    final rawJson = container.read(appSettingsProvider).toJsonString();
    final restored = AppSettingsState.fromJsonString(rawJson);
    expect(restored.hwdecMode, HwdecMode.autoCopy);
    expect(restored.videoQualityProfile, VideoQualityProfile.high);
    expect(restored.hdrToneMapping, HdrToneMapping.bt2446a);
    expect(restored.audioDownmixStereo, isTrue);
    expect(restored.audioNightMode, isTrue);
    expect(restored.playerBufferMb, 256);
    expect(restored.subtitleScale, closeTo(1.2, 0.001));
    expect(restored.subtitlePos, 90);
    expect(restored.subtitleAssOverride, isTrue);
    expect(restored.customMpvOptions, 'sharpen=0.35');
  });

  testWidgets(
    'WindowControlBridge sends DWM title bar appearance payload and SettingsPage exposes playback tunables',
    (tester) async {
      final calls = <MethodCall>[];
      const channel = MethodChannel('com.orbis.orbis/window_control');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await WindowControlBridge.setTitleBarAppearance(
        isDark: true,
        captionColorRgb: 0x151B28,
        textColorRgb: 0xF0F4FA,
      );
      expect(calls, hasLength(1));
      expect(calls.single.method, 'setTitleBarAppearance');
      expect(calls.single.arguments, <String, Object>{
        'isDark': true,
        'captionColorRgb': 0x151B28,
        'textColorRgb': 0xF0F4FA,
      });

      final storage = MemorySettingsStorage();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [settingsStorageProvider.overrideWithValue(storage)],
          child: const MaterialApp(home: SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Advanced Playback Tuning'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Advanced Playback Tuning'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('HDR Tone Mapping'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('HDR Tone Mapping'), findsOneWidget);
      // Android Mobile Settings hides libmpv-only knobs & Desktop-only tray/shortcuts!
      expect(find.text('Video Quality & Deband'), findsNothing);
      expect(find.text('Custom mpv Options'), findsNothing);
      expect(find.text('Close to System Tray'), findsNothing);
      expect(find.text('Shortcuts & Mouse Controls'), findsNothing);
    },
  );

  test(
    'ShortcutMatcher parses custom key specs and engine/subtitle prefs persist',
    () {
      final ctrlF = ShortcutMatcher.parseActivator('Ctrl+F');
      expect(ctrlF, isNotNull);
      expect(ctrlF!.control, isTrue);
      expect(ctrlF.trigger, LogicalKeyboardKey.keyF);

      final space = ShortcutMatcher.parseActivator('Space');
      expect(space, isNotNull);
      expect(space!.trigger, LogicalKeyboardKey.space);

      final container = ProviderContainer(
        overrides: [
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      container
          .read(playerEnginePreferenceProvider.notifier)
          .select(PlayerEnginePreference.media3);
      container
          .read(subtitleCodepageProvider.notifier)
          .select(SubtitleCodepagePreference.gb18030);
      container
          .read(subtitleFontProvider.notifier)
          .select('Source Han Sans SC');

      final raw = container.read(appSettingsProvider).toJsonString();
      final restored = AppSettingsState.fromJsonString(raw);
      expect(restored.playerEnginePreference, PlayerEnginePreference.media3);
      expect(restored.subtitleCodepageName, 'gb18030');
      expect(restored.subtitleFont, 'Source Han Sans SC');
    },
  );

  test('PlayerErrorClassifier treats TrueHD decoder error as non-fatal and picks AC3/EAC3 fallback', () {
    const msg = "Failed to initialize a decoder for codec 'truehd'.";
    expect(PlayerErrorClassifier.isNonFatalWarning(msg), isTrue);
    expect(PlayerErrorClassifier.extractFailedCodec(msg), 'truehd');
    expect(
      PlayerErrorClassifier.isNonFatalWarning(
        'Failed to open http://127.0.0.1:12345/stream/abc',
      ),
      isFalse,
    );

    final fallback = PlayerErrorClassifier.pickFallbackAudioTrack(
      const <MediaTrackInfo>[
        MediaTrackInfo(id: '1', title: 'TrueHD Atmos', codec: 'truehd'),
        MediaTrackInfo(id: '2', title: 'Dolby Digital', codec: 'ac3'),
        MediaTrackInfo(id: '3', title: 'Stereo AAC', codec: 'aac'),
      ],
      'truehd',
    );
    expect(fallback, isNotNull);
    expect(fallback!.id, '2');
  });

  testWidgets(
    'PlatformCapabilities isolates Windows Desktop from Media3 and Mobile from Tray/Shortcuts',
    (tester) async {
      final winDesktop = PlatformCapabilities.resolve(
        formFactor: AppFormFactor.desktop,
        platform: TargetPlatform.windows,
      );
      expect(winDesktop.supportsMedia3Engine, isFalse);
      expect(winDesktop.supportsSystemTray, isTrue);
      expect(winDesktop.supportsDesktopShortcuts, isTrue);

      final androidMobile = PlatformCapabilities.resolve(
        formFactor: AppFormFactor.mobile,
        platform: TargetPlatform.android,
      );
      expect(androidMobile.supportsMedia3Engine, isTrue);
      expect(androidMobile.supportsSystemTray, isFalse);
      expect(androidMobile.supportsDesktopShortcuts, isFalse);

      final iosMobile = PlatformCapabilities.resolve(
        formFactor: AppFormFactor.mobile,
        platform: TargetPlatform.iOS,
      );
      expect(iosMobile.supportsMedia3Engine, isFalse);

      // Verify Desktop Settings hides Media3 completely
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
            platformCapabilitiesOverrideProvider.overrideWithValue(winDesktop),
          ],
          child: const MaterialApp(home: SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Media3'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Playback & Video Engine Tuning'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Playback & Video Engine Tuning'), findsOneWidget);
    },
  );
}
