import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_split_pane.dart';
import 'package:orbis/features/browser/widgets/orbis_conflict_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/preview/text_preview_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

void main() {
  group('v3.0.0 Conflict Policy, Split Pane Parity & Dark Dialog Fixes', () {
    testWidgets(
      'Destination Picker Dialog renders dark obsidian surfaces (never white) in Dark Mode',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark().copyWith(platform: TargetPlatform.windows),
              home: Consumer(
                builder: (context, ref, _) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => showOrbisDestinationPickerDialog(
                        context: context,
                        ref: ref,
                        currentServerId: 'srv-openlist',
                        currentPath: '/',
                        isMove: false,
                      ),
                      child: const Text('Open Picker'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Picker'));
        await tester.pumpAndSettle();

        expect(find.text('Copy to Destination'), findsOneWidget);

        // Verify every Container surface inside the Dialog stays dark (no bright white fill).
        final dialogContainers = tester.widgetList<Container>(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.byType(Container),
          ),
        );
        for (final c in dialogContainers) {
          final color =
              c.color ??
              (c.decoration is BoxDecoration
                  ? (c.decoration! as BoxDecoration).color
                  : null);
          if (color == null || color.a < 0.20) continue;
          expect(
            color.computeLuminance(),
            lessThan(0.35),
            reason:
                'Dark mode Destination Picker must never paint a bright white surface: $color',
          );
        }
      },
    );

    testWidgets(
      'OrbisConflictDialog supports Keep Both / Apply to All, disables Overwrite on same-location, and warns on folder overwrite',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        ConflictDecision? result;
        final strings = l10nForLocale(const Locale('en'));

        // 1. Multi-conflict batch with Apply to remaining + Keep both
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () async {
                        result = await showOrbisConflictDialog(
                          context: ctx,
                          strings: strings,
                          conflict: const TransferConflictInfo(
                            name: 'report.pdf',
                            isSameLocation: false,
                            srcIsDir: false,
                            srcSize: 2048,
                            srcModifiedAt: 1765000000,
                            dstIsDir: false,
                            dstSize: 1024,
                            dstModifiedAt: 1764000000,
                            suggestedRename: 'report (1).pdf',
                          ),
                          currentIndex: 1,
                          totalConflicts: 3,
                        );
                      },
                      child: const Text('Trigger'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Trigger'));
        await tester.pumpAndSettle();

        expect(find.text('Name Conflict (1 / 3)'), findsOneWidget);
        expect(find.textContaining('report (1).pdf'), findsOneWidget);
        await tester.tap(find.textContaining('Apply this choice'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Keep both'));
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.action, ConflictAction.keepBoth);
        expect(result!.applyToAll, isTrue);

        // 2. Same-location conflict disables Overwrite
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('same-loc'),
            overrides: [
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => showOrbisConflictDialog(
                        context: ctx,
                        strings: strings,
                        conflict: const TransferConflictInfo(
                          name: 'photo.jpg',
                          isSameLocation: true,
                          srcIsDir: false,
                          srcSize: 512,
                          srcModifiedAt: 100,
                          dstIsDir: false,
                          dstSize: 512,
                          dstModifiedAt: 100,
                          suggestedRename: 'photo (1).jpg',
                        ),
                        currentIndex: 1,
                        totalConflicts: 1,
                      ),
                      child: const Text('TriggerSame'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('TriggerSame'));
        await tester.pumpAndSettle();
        final overwriteBtn = tester.widget<FilledButton>(
          find.ancestor(
            of: find.text('Overwrite'),
            matching: find.byType(FilledButton),
          ),
        );
        expect(overwriteBtn.onPressed, isNull);
        expect(find.textContaining('overwrite is disabled'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // 3. Folder conflict displays explicit Replace folder warning
        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('folder-conflict'),
            overrides: [
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => showOrbisConflictDialog(
                        context: ctx,
                        strings: strings,
                        conflict: const TransferConflictInfo(
                          name: 'Photos',
                          isSameLocation: false,
                          srcIsDir: true,
                          srcSize: 0,
                          srcModifiedAt: 100,
                          dstIsDir: true,
                          dstSize: 0,
                          dstModifiedAt: 90,
                          suggestedRename: 'Photos (1)',
                        ),
                        currentIndex: 1,
                        totalConflicts: 1,
                      ),
                      child: const Text('TriggerDir'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('TriggerDir'));
        await tester.pumpAndSettle();
        expect(find.text('Replace folder'), findsOneWidget);
        expect(
          find.textContaining('overwrite the existing destination folder'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'transferWithConflictResolution applies per-item Keep Both / Overwrite and Apply-to-All Skip end-to-end',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository(
          tree: const <String, List<FileEntry>>{
            '/Src': <FileEntry>[
              FileEntry(
                name: 'a.txt',
                path: '/Src/a.txt',
                isDir: false,
                size: 100,
                modifiedAt: 200,
                fileType: FileType.text,
              ),
              FileEntry(
                name: 'b.txt',
                path: '/Src/b.txt',
                isDir: false,
                size: 200,
                modifiedAt: 200,
                fileType: FileType.text,
              ),
              FileEntry(
                name: 'c.txt',
                path: '/Src/c.txt',
                isDir: false,
                size: 300,
                modifiedAt: 200,
                fileType: FileType.text,
              ),
            ],
            '/Dst': <FileEntry>[
              FileEntry(
                name: 'a.txt',
                path: '/Dst/a.txt',
                isDir: false,
                size: 50,
                modifiedAt: 100,
                fileType: FileType.text,
              ),
              FileEntry(
                name: 'b.txt',
                path: '/Dst/b.txt',
                isDir: false,
                size: 60,
                modifiedAt: 100,
                fileType: FileType.text,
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
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        TransferConflictOutcome? outcome1;
        TransferConflictOutcome? outcome2;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Consumer(
                builder: (ctx, ref, _) => Scaffold(
                  body: Column(
                    children: [
                      FilledButton(
                        onPressed: () async {
                          outcome1 =
                              await BrowserEntryActions.transferWithConflictResolution(
                                ctx,
                                ref,
                                srcServerId: 'srv-openlist',
                                srcDir: '/Src',
                                dstServerId: 'srv-openlist',
                                dstDir: '/Dst',
                                names: const <String>[
                                  'a.txt',
                                  'b.txt',
                                  'c.txt',
                                ],
                                isMove: false,
                              );
                        },
                        child: const Text('Run1'),
                      ),
                      FilledButton(
                        onPressed: () async {
                          outcome2 =
                              await BrowserEntryActions.transferWithConflictResolution(
                                ctx,
                                ref,
                                srcServerId: 'srv-openlist',
                                srcDir: '/Src',
                                dstServerId: 'srv-openlist',
                                dstDir: '/Dst',
                                names: const <String>[
                                  'a.txt',
                                  'b.txt',
                                  'c.txt',
                                ],
                                isMove: false,
                              );
                        },
                        child: const Text('Run2'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // Run 1: a.txt -> Keep both, b.txt -> Overwrite, c.txt -> normal
        await tester.tap(find.text('Run1'));
        await tester.pumpAndSettle();
        expect(find.text('Name Conflict (1 / 2)'), findsOneWidget);
        await tester.tap(find.text('Keep both'));
        await tester.pumpAndSettle();

        expect(find.text('Name Conflict (2 / 2)'), findsOneWidget);
        await tester.tap(find.text('Overwrite'));
        await tester.pumpAndSettle();

        expect(outcome1?.hasError, isFalse);
        expect(outcome1?.executedCount, 3);
        expect(repo.lastResolvedTransferItems, const <ResolvedTransferItem>[
          ResolvedTransferItem(
            srcName: 'a.txt',
            dstName: 'a (1).txt',
            overwrite: false,
          ),
          ResolvedTransferItem(
            srcName: 'b.txt',
            dstName: 'b.txt',
            overwrite: true,
          ),
          ResolvedTransferItem(
            srcName: 'c.txt',
            dstName: 'c.txt',
            overwrite: false,
          ),
        ]);

        // Run 2: all 3 now collide -> Skip + Apply to all -> 0 executed, 3 skipped
        await tester.tap(find.text('Run2'));
        await tester.pumpAndSettle();
        expect(find.text('Name Conflict (1 / 3)'), findsOneWidget);
        await tester.tap(find.textContaining('Apply this choice'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Skip'));
        await tester.pumpAndSettle();

        expect(outcome2?.executedCount, 0);
        expect(outcome2?.skippedCount, 3);
      },
    );

    testWidgets(
      'DesktopSecondaryPane aligns with Primary Pane: preview without changing primary server, context menu, New Folder, Grid toggle, local filter, full SelectionBar, and external refreshTrigger',
      (tester) async {
        tester.view.physicalSize = const Size(960, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final opened = <(String, String)>[];
        final refreshTick = ValueNotifier<int>(0);
        addTearDown(refreshTick.dispose);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        // Primary pane is Local; Secondary pane auto-opens 'srv-openlist'.
        container.read(activeServerIdProvider.notifier).select(kLocalServerId);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: Scaffold(
                body: DesktopSecondaryPane(
                  primaryServerId: kLocalServerId,
                  primaryPath: '/',
                  refreshTrigger: refreshTick,
                  onLocationChanged: (_, _) {},
                  onOpenEntry: (sid, entry) => opened.add((sid, entry.path)),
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

        // 1. Details sort header & entries are visible.
        expect(find.byType(DesktopSortHeader), findsOneWidget);
        expect(find.text('readme.txt'), findsOneWidget);

        // 2. Single-click selects row and opens full DesktopSelectionBar.
        await tester.tap(find.text('readme.txt'));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopSelectionBar), findsOneWidget);
        expect(find.text('Copy Left'), findsOneWidget);
        expect(find.text('Move Left'), findsOneWidget);
        expect(find.text('Delete'), findsOneWidget);

        // 3. Second tap within double-click window opens preview carrying
        // Secondary Pane's serverId without mutating Primary Pane's
        // activeServerId, and resets double-click tracking so a 3rd tap
        // selects instead of opening twice.
        await tester.tap(find.text('readme.txt'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('readme.txt'));
        await tester.pumpAndSettle();
        expect(opened, const <(String, String)>[
          ('srv-openlist', '/readme.txt'),
        ]);
        expect(container.read(activeServerIdProvider), kLocalServerId);

        // 4. Trailing ⋮ opens full context menu including Copy to left pane, Rename, Delete.
        await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
        await tester.pumpAndSettle();
        expect(find.text('Copy to left pane'), findsOneWidget);
        expect(find.text('Rename'), findsOneWidget);
        expect(find.text('Delete'), findsWidgets);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        // 5. Grid toggle switches to DesktopGridFileCard.
        await tester.tap(find.byTooltip('Switch to thumbnail grid'));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopGridFileCard), findsWidgets);

        // 6. Local filter filters entries in real time.
        await tester.enterText(find.byType(TextField).first, 'readme');
        await tester.pumpAndSettle();
        expect(find.text('readme.txt'), findsOneWidget);
        expect(find.text('Movies'), findsNothing);

        // 7. External refreshTrigger triggers reload cleanly.
        final callsBefore = repo.listDirectoryCalls;
        refreshTick.value += 1;
        await tester.pumpAndSettle();
        expect(repo.listDirectoryCalls, greaterThan(callsBefore));
      },
    );

    testWidgets(
      'TextPreviewPage respects explicit serverId override without switching activeServerIdProvider',
      (tester) async {
        final repo = _ServerTrackingFakeRepository();
        addTearDown(repo.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(serverListProvider.future);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: TextPreviewPage(
                remotePath: '/tmp/notes.txt',
                displayName: 'notes.txt',
                serverId: kLocalServerId,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(repo.lastPassthroughServerId, kLocalServerId);
        expect(container.read(activeServerIdProvider), 'srv-openlist');
      },
    );
  });
}

class _ServerTrackingFakeRepository extends FakeCoreRepository {
  String? lastPassthroughServerId;

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    lastPassthroughServerId = serverId;
    return super.resolvePassthroughUrl(
      serverId: serverId,
      path: path,
      password: password,
    );
  }
}
