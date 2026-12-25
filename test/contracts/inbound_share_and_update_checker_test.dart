import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/inbound_share_bridge.dart';
import 'package:orbis/core/platform/update_checker_service.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/adaptive_browser_page.dart';
import 'package:orbis/features/browser/controllers/inbound_share_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/settings/settings_update_tile.dart';

import '../fakes/fake_core_repository.dart';

class _FakeInboundShareBridge implements InboundShareBridge {
  _FakeInboundShareBridge({
    this.initialPending = const <String>[],
    this.initialNotice,
  });

  List<String> initialPending;
  String? initialNotice;
  int takePendingCalls = 0;
  InboundShareBatchCallback? listener;
  InboundShareNoticeCallback? noticeListener;

  @override
  Future<List<String>> takePendingSharedFiles() async {
    takePendingCalls += 1;
    final out = List<String>.unmodifiable(initialPending);
    initialPending = const <String>[];
    return out;
  }

  @override
  Future<String?> takePendingShareNotice() async {
    final out = initialNotice;
    initialNotice = null;
    return out;
  }

  @override
  void setSharedFilesListener(InboundShareBatchCallback? next) {
    listener = next;
  }

  @override
  void setShareNoticeListener(InboundShareNoticeCallback? next) {
    noticeListener = next;
  }
}

void main() {
  group('Play Flavor Fail-Closed Update Gate & SemVer (backs D-UPD-01)', () {
    test(
      'compile-time Play flag unconditionally disables manual update checks',
      () async {
        expect(
          await isManualUpdateCheckAllowed(
            compileTimeAllowed: false,
            isAndroidOverride: false,
          ),
          isFalse,
        );
        expect(
          await isManualUpdateCheckAllowed(
            compileTimeAllowed: false,
            isAndroidOverride: true,
            androidAllowedReader: () async => true,
          ),
          isFalse,
        );

        var fetched = false;
        final svc = UpdateCheckerService(
          compileTimeAllowed: false,
          isAndroidOverride: false,
          httpFetcher: (_, _) async {
            fetched = true;
            return '{}';
          },
        );
        final res = await svc.checkForUpdates(currentVersion: '3.2.0');
        expect(res.status, UpdateCheckStatus.disabled);
        expect(fetched, isFalse);
      },
    );

    test('Android runtime gate fails closed on Play flavor and allows GitHub flavor', () async {
      expect(
        await isManualUpdateCheckAllowed(
          compileTimeAllowed: true,
          isAndroidOverride: true,
          androidAllowedReader: () async => false,
        ),
        isFalse,
      );
      expect(
        await isManualUpdateCheckAllowed(
          compileTimeAllowed: true,
          isAndroidOverride: true,
          androidAllowedReader: () async => true,
        ),
        isTrue,
      );
      expect(
        await isManualUpdateCheckAllowed(
          compileTimeAllowed: true,
          isAndroidOverride: false,
        ),
        isTrue,
      );
    });

    test(
      'compareSemver orders major/minor/patch, prereleases, and ignores +build',
      () {
        expect(compareSemver('3.2.0', 'v3.2.0+16'), 0);
        expect(compareSemver('3.2.0-rc.1', '3.2.0'), lessThan(0));
        expect(compareSemver('3.2.0-beta.2', '3.2.0-beta.10'), lessThan(0));
        expect(compareSemver('3.10.0', '3.2.9'), greaterThan(0));
        expect(compareSemver('3.2.1', '3.2.0'), greaterThan(0));
        expect(compareSemver('3.1.4', '3.2.0'), lessThan(0));
      },
    );

    test('parseGithubLatestReleaseJson enforces GitHub release URL prefix and detects updates', () {
      final newer = UpdateCheckerService.parseGithubLatestReleaseJson(
        '{"tag_name":"v3.3.0","html_url":"https://github.com/BeingNoAbility/Orbis/releases/tag/v3.3.0"}',
        currentVersion: 'v3.2.0',
      );
      expect(newer.status, UpdateCheckStatus.updateAvailable);
      expect(newer.latestVersion, 'v3.3.0');
      expect(
        newer.releaseUrl,
        'https://github.com/BeingNoAbility/Orbis/releases/tag/v3.3.0',
      );

      final spoofed = UpdateCheckerService.parseGithubLatestReleaseJson(
        '{"tag_name":"v3.4.0","html_url":"https://evil.example/orbis.apk"}',
        currentVersion: '3.2.0',
      );
      expect(spoofed.status, UpdateCheckStatus.updateAvailable);
      expect(
        spoofed.releaseUrl,
        'https://github.com/BeingNoAbility/Orbis/releases/latest',
      );

      final same = UpdateCheckerService.parseGithubLatestReleaseJson(
        '{"tag_name":"v3.2.0","html_url":"https://github.com/BeingNoAbility/Orbis/releases/tag/v3.2.0"}',
        currentVersion: '3.2.0',
      );
      expect(same.status, UpdateCheckStatus.upToDate);

      final broken = UpdateCheckerService.parseGithubLatestReleaseJson(
        'not json',
        currentVersion: '3.2.0',
      );
      expect(broken.status, UpdateCheckStatus.error);
    });

    testWidgets(
      'SettingsUpdateTile is hidden on Play flavor and shows dialog when allowed',
      (tester) async {
        // Play flavor (allowed = false) -> completely invisible.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              allowManualUpdateCheckProvider.overrideWith((ref) async => false),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const Scaffold(body: SettingsUpdateTile()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Check for Updates'), findsNothing);

        // GitHub/Desktop flavor (allowed = true) -> visible and shows Update Available dialog.
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              allowManualUpdateCheckProvider.overrideWith((ref) async => true),
              packageVersionReaderProvider.overrideWithValue(
                () async => '3.2.0',
              ),
              updateCheckerServiceProvider.overrideWithValue(
                UpdateCheckerService(
                  compileTimeAllowed: true,
                  isAndroidOverride: false,
                  httpFetcher: (_, _) async => '{"tag_name":"v3.3.0","html_url":"https://github.com/BeingNoAbility/Orbis/releases/tag/v3.3.0"}',
                ),
              ),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const Scaffold(body: SettingsUpdateTile()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Check for Updates'), findsOneWidget);

        await tester.tap(find.text('Check for Updates'));
        await tester.pumpAndSettle();
        expect(find.text('Update Available'), findsOneWidget);
        expect(find.text('Open Release Page'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
    );
  });

  group(
    'Android Inbound Share Coordinator (cold/warm queue, TV no-op & cleanup)',
    () {
      testWidgets('no-ops completely on Android TV hosts', (tester) async {
        final bridge = _FakeInboundShareBridge(
          initialPending: const <String>['/cache/orbis_uploads/shared.jpg'],
        );
        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);

        InboundShareCoordinator? coordinator;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(fake),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              nativeAndroidTvProvider.overrideWithValue(true),
              inboundShareBridgeProvider.overrideWithValue(bridge),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Consumer(
                builder: (context, ref, _) {
                  coordinator ??= InboundShareCoordinator(
                    ref: ref,
                    contextProvider: () => context,
                    isMounted: () => context.mounted,
                  )..attach();
                  return const Scaffold(body: SizedBox.shrink());
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(bridge.takePendingCalls, 0);
        expect(bridge.listener, isNull);
        coordinator?.dispose();
      });

      testWidgets(
        'drains cold-start batch after hydration and cleans up staged uploads on Cancel',
        (tester) async {
          final bridge = _FakeInboundShareBridge(
            initialPending: const <String>[
              '/cache/orbis_uploads/batch_1/a.jpg',
            ],
          );
          final cleaned = <String>[];
          final fake = FakeCoreRepository();
          addTearDown(fake.dispose);

          InboundShareCoordinator? coordinator;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(fake),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                libraryStorageProvider.overrideWithValue(
                  MemoryLibraryStorage(),
                ),
                nativeAndroidTvProvider.overrideWithValue(false),
                inboundShareBridgeProvider.overrideWithValue(bridge),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Consumer(
                  builder: (context, ref, _) {
                    coordinator ??= InboundShareCoordinator(
                      ref: ref,
                      contextProvider: () => context,
                      isMounted: () => context.mounted,
                      cleanupStagedUploads: (paths) async {
                        cleaned.addAll(paths);
                      },
                    )..attach();
                    return const Scaffold(body: SizedBox.shrink());
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(bridge.takePendingCalls, 1);
          expect(find.byType(Dialog), findsOneWidget);

          // Cancel destination picker -> staged files MUST be cleaned up in finally!
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(cleaned, const <String>['/cache/orbis_uploads/batch_1/a.jpg']);

          coordinator?.dispose();
          expect(bridge.listener, isNull);
        },
      );

      testWidgets(
        'handles warm onSharedFilesReceived batch: remote upload preserves staged path for transfer queue',
        (tester) async {
          final bridge = _FakeInboundShareBridge();
          final cleaned = <String>[];
          final fake = FakeCoreRepository();
          addTearDown(fake.dispose);

          InboundShareCoordinator? coordinator;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(fake),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                libraryStorageProvider.overrideWithValue(
                  MemoryLibraryStorage(),
                ),
                nativeAndroidTvProvider.overrideWithValue(false),
                inboundShareBridgeProvider.overrideWithValue(bridge),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Consumer(
                  builder: (context, ref, _) {
                    coordinator ??= InboundShareCoordinator(
                      ref: ref,
                      contextProvider: () => context,
                      isMounted: () => context.mounted,
                      cleanupStagedUploads: (paths) async {
                        cleaned.addAll(paths);
                      },
                    )..attach();
                    return const Scaffold(body: SizedBox.shrink());
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(bridge.listener, isNotNull);
          await bridge.listener!(const <String>[
            '/cache/orbis_uploads/batch_2/shared_photo.jpg',
          ]);
          await tester.pumpAndSettle();

          expect(find.byType(Dialog), findsOneWidget);
          // Seeded remote server ("Living Room NAS") is preselected; confirm upload!
          final confirmBtn = find.descendant(
            of: find.byType(Dialog),
            matching: find.byType(FilledButton),
          );
          await tester.tap(confirmBtn);
          await tester.pumpAndSettle();

          final transfers = await fake.listTransfers();
          expect(
            transfers.any(
              (t) =>
                  t.serverId == 'srv-openlist' &&
                  t.localPath ==
                      '/cache/orbis_uploads/batch_2/shared_photo.jpg' &&
                  t.remotePath == '/shared_photo.jpg',
            ),
            isTrue,
          );
          // Handed off to TransferListNotifier; MUST NOT be prematurely deleted while upload runs.
          expect(cleaned, isEmpty);

          coordinator?.dispose();
          expect(bridge.listener, isNull);
          expect(bridge.noticeListener, isNull);
        },
      );

      testWidgets(
        'wide Android tablet/DeX (>= 1080dp) AdaptiveBrowserPage mounts DesktopShell and drains inbound shares',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final bridge = _FakeInboundShareBridge(
            initialPending: const <String>[
              '/cache/orbis_uploads/dex_1/tablet_note.pdf',
            ],
          );
          final fake = FakeCoreRepository();
          addTearDown(fake.dispose);

          final container = ProviderContainer(
            overrides: [
              coreRepositoryProvider.overrideWithValue(fake),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              isAndroidHostProvider.overrideWithValue(true),
              nativeAndroidTvProvider.overrideWithValue(false),
              formFactorOverrideProvider.overrideWithValue(
                AppFormFactor.desktop,
              ),
              inboundShareBridgeProvider.overrideWithValue(bridge),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
          );
          addTearDown(container.dispose);
          container
              .read(appSettingsProvider.notifier)
              .setOnboardingCompleted(true);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.light().copyWith(
                  platform: TargetPlatform.android,
                ),
                home: const AdaptiveBrowserPage(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(DesktopShell), findsOneWidget);
          expect(bridge.takePendingCalls, 1);
          expect(bridge.listener, isNotNull);
          expect(find.byType(Dialog), findsOneWidget);

          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
        },
      );

      testWidgets(
        'surfaces non-fatal INSUFFICIENT_STORAGE and UNSUPPORTED_TEXT_ONLY notices via SnackBar',
        (tester) async {
          final bridge = _FakeInboundShareBridge(
            initialNotice: 'INSUFFICIENT_STORAGE',
          );
          final fake = FakeCoreRepository();
          addTearDown(fake.dispose);

          InboundShareCoordinator? coordinator;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(fake),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                libraryStorageProvider.overrideWithValue(
                  MemoryLibraryStorage(),
                ),
                nativeAndroidTvProvider.overrideWithValue(false),
                inboundShareBridgeProvider.overrideWithValue(bridge),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Consumer(
                  builder: (context, ref, _) {
                    coordinator ??= InboundShareCoordinator(
                      ref: ref,
                      contextProvider: () => context,
                      isMounted: () => context.mounted,
                    )..attach();
                    return const Scaffold(body: SizedBox.shrink());
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.text('Not enough free storage space to receive shared files'),
            findsOneWidget,
          );

          bridge.noticeListener?.call('UNSUPPORTED_TEXT_ONLY');
          await tester.pumpAndSettle();
          expect(
            find.text('Orbis can only upload shared files, not plain text'),
            findsOneWidget,
          );

          coordinator?.dispose();
          expect(bridge.noticeListener, isNull);
        },
      );
    },
  );
}
