import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/media3_backend.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_page.dart';

import 'fakes/fake_core_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Android Media3 + NextLib Unification', () {
    test(
      'Media3Backend supports subtitleDelay over MethodChannel and forwards hdrToneMapping',
      () async {
        const channel = MethodChannel('com.orbis.orbis/media3_unification_test');
        const events = EventChannel('com.orbis.orbis/media3_unification_events');
        final calls = <MethodCall>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'open') {
                return <String, Object?>{'useSurfaceView': true};
              }
              if (call.method == 'setSubtitleDelay') {
                return true;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final backend = Media3Backend(
          channel: channel,
          eventChannel: events,
          engineConfig: const PlayerEngineConfig(
            hdrToneMapping: HdrToneMapping.bt2446a,
            hwdecMode: HwdecMode.autoSafe,
            bufferMb: 128,
          ),
        );
        addTearDown(backend.dispose);

        expect(backend.status.supportsSubtitleDelay, isTrue);

        await backend.open('http://127.0.0.1:9999/stream/test/1');
        final openCall = calls.firstWhere((c) => c.method == 'open');
        expect((openCall.arguments as Map)['hdrToneMapping'], 'force');
        expect((openCall.arguments as Map)['hardwareDecode'], isTrue);

        await backend.setSubtitleDelay(const Duration(milliseconds: 500));
        final delayCall = calls.firstWhere(
          (c) => c.method == 'setSubtitleDelay',
        );
        expect((delayCall.arguments as Map)['delayMs'], 500);
        expect(
          backend.status.subtitleDelay,
          const Duration(milliseconds: 500),
        );

        await backend.loadExternalSubtitle(
          'http://127.0.0.1:9999/stream/test/sub',
          title: '1917.ass',
        );
        expect(backend.status.subtitleDelay, Duration.zero);
      },
    );

    testWidgets(
      'Wide Android Tablet Settings hides libmpv-only knobs while Desktop Linux preserves them',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();

        // 1. Wide Android Tablet (>= 1080dp) -> Media3-only tuning, zero libmpv knobs.
        final androidContainer = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            platformCapabilitiesOverrideProvider.overrideWithValue(
              PlatformCapabilities.resolve(
                formFactor: AppFormFactor.desktop,
                platform: TargetPlatform.android,
              ),
            ),
          ],
        );
        addTearDown(androidContainer.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: androidContainer,
            child: MaterialApp(
              key: const ValueKey('android-app'),
              theme: AppTheme.light(),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Playback & Video Engine Tuning'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Playback & Video Engine Tuning'));
        await tester.pumpAndSettle();

        expect(find.text('HDR Tone Mapping'), findsOneWidget);
        expect(find.text('Video Quality & Deband'), findsNothing);
        expect(find.text('Advanced Custom mpv Options'), findsNothing);
        expect(find.text('Player Engine'), findsNothing);

        // 2. Desktop Linux -> preserves full libmpv tuning unchanged.
        final linuxContainer = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            platformCapabilitiesOverrideProvider.overrideWithValue(
              PlatformCapabilities.resolve(
                formFactor: AppFormFactor.desktop,
                platform: TargetPlatform.linux,
              ),
            ),
          ],
        );
        addTearDown(linuxContainer.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: linuxContainer,
            child: MaterialApp(
              key: const ValueKey('linux-app'),
              theme: AppTheme.light(),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Playback & Video Engine Tuning'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Playback & Video Engine Tuning'));
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Advanced Custom mpv Options'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Video Quality & Deband'), findsOneWidget);
        expect(find.text('Advanced Custom mpv Options'), findsOneWidget);
      },
    );
  });
}
