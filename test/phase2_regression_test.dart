import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/onboarding/onboarding_wizard_page.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/desktop_settings_view.dart';
import 'package:orbis/features/settings/mobile_settings_view.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

void main() {
  group('Phase 2 (v2.5.0) regression tests', () {
    test('friendlyTrackLabel maps Media3 MIME codec strings cleanly', () {
      const pgs = MediaTrackInfo(
        id: 's1',
        title: 'Chinese',
        language: 'zh',
        codec: 'APPLICATION/PGS',
      );
      const ssa = MediaTrackInfo(
        id: 's2',
        title: 'Sub',
        language: 'zh',
        codec: 'TEXT/X-SSA',
      );
      const dts = MediaTrackInfo(
        id: 'a1',
        title: 'Main',
        language: 'en',
        codec: 'AUDIO/VND.DTS',
      );

      final zhL10n = l10nForLocale(const Locale('zh'));
      final enL10n = l10nForLocale(const Locale('en'));
      expect(friendlyTrackLabel(pgs, zhL10n), contains('蓝光图形字幕 (PGS)'));
      expect(friendlyTrackLabel(ssa, zhL10n), contains('ASS/SSA 特效字幕'));
      expect(friendlyTrackLabel(dts, enL10n), contains('DTS'));
    });

    test(
      'NativeFileBridge cache path is deterministic and leaves /tmp on Linux',
      () {
        final path1 = NativeFileBridge.tempCachePathFor(
          serverId: 'srv-1',
          remotePath: '/Movies/1917.mkv',
          fileName: '1917.mkv',
        );
        final path2 = NativeFileBridge.tempCachePathFor(
          serverId: 'srv-1',
          remotePath: '/Movies/1917.mkv',
          fileName: '1917.mkv',
        );
        expect(path1, equals(path2));
        expect(path1, endsWith('_1917.mkv'));
        final defaultDir = NativeFileBridge.effectiveCacheDirPath('');
        expect(defaultDir, isNot(contains('/tmp/orbis_cache')));
      },
    );

    testWidgets(
      'ArchivePreviewPage renders Chinese localization and hides 0% local banner',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: ArchivePreviewPage(
              archiveName: 'book.cbz',
              totalArchiveBytes: 1024 * 1024 * 12,
              strings: l10nForLocale(const Locale('zh')),
              isLocal: true,
              onOpenComicReader: () {},
              entries: const <ArchiveItemView>[
                ArchiveItemView(
                  name: '001.jpg',
                  isDir: false,
                  compressedSize: 400000,
                  uncompressedSize: 400000,
                  compressionMethod: 0,
                ),
                ArchiveItemView(
                  name: 'notes.txt',
                  isDir: false,
                  compressedSize: 512,
                  uncompressedSize: 1024,
                  compressionMethod: 8,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('漫画模式'), findsOneWidget);
        expect(find.textContaining('本地压缩包'), findsOneWidget);
        expect(find.textContaining('原样存储'), findsOneWidget);
        expect(find.textContaining('标准压缩'), findsOneWidget);
        expect(find.text('预览'), findsOneWidget);
        expect(find.text('解压查看'), findsOneWidget);
        expect(find.textContaining('HTTP Range Peek'), findsNothing);
        expect(find.textContaining('节省'), findsNothing);
      },
    );

    testWidgets(
      '400dp portrait OnboardingWizardPage and MobileSettingsView render with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(400, 820);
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
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.mobile),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const OnboardingWizardPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Advance to Step 2 and verify no duplicate '暂不添加' nor Sidecar clutter.
        await tester.tap(find.text('下一步：连接站点'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('跳过'), findsOneWidget);
        expect(find.text('暂不添加'), findsNothing);
        expect(find.textContaining('一键启用'), findsNothing);

        // Mount MobileSettingsView at 400dp portrait and verify zero overflow.
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: MobileSettingsView(
                  capabilities: PlatformCapabilities.resolve(
                    formFactor: AppFormFactor.mobile,
                    platform: TargetPlatform.android,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'DesktopSettingsView preserves Touch Player Gestures on Android wide tablet',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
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
              l10nForLocale(const Locale('zh')),
            ),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: Scaffold(
                body: DesktopSettingsView(
                  capabilities: PlatformCapabilities.resolve(
                    formFactor: AppFormFactor.desktop,
                    platform: TargetPlatform.android,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('播放器触控手势'), findsOneWidget);
        await tester.tap(find.text('播放器触控手势'));
        await tester.pumpAndSettle();
        expect(find.text('左侧上下滑动'), findsOneWidget);
      },
    );

    testWidgets('MobileShell hides floating + FAB on read-only site', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fake = FakeCoreRepository()
        ..permissionsByServer['srv-openlist'] = const AccountPermissions(
          isReadOnly: true,
          canWrite: false,
          canRename: false,
          canMove: false,
          canCopy: false,
          canDelete: false,
          canOfflineDl: false,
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
            theme: AppTheme.light(),
            home: MobileShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FloatingActionButton), findsNothing);
    });

    testWidgets(
      'TvShell renders Continue Watching shelf at root when playback progress exists',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        await fake.savePlaybackProgress(
          const PlaybackProgress(
            serverId: 'srv-openlist',
            remotePath: '/Movies/Dune.mkv',
            positionMs: 120000,
            durationMs: 600000,
            updatedAt: 1700000000,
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

        expect(find.text('继续观看'), findsOneWidget);
        expect(find.text('Dune.mkv'), findsOneWidget);
      },
    );
  });
}
