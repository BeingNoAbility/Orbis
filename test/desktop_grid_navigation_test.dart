import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_viewport_nav.dart';
import 'package:orbis/features/onboarding/onboarding_wizard_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

FileEntry _entry(int i) => FileEntry(
  name: 'item_$i.txt',
  path: '/item_$i.txt',
  isDir: false,
  size: 128,
  modifiedAt: 0,
  fileType: FileType.text,
);

void main() {
  group('DesktopViewportNav 2D grid & 1D details keyboard index math', () {
    test('computes crossAxisCount matching SliverGridDelegateWithMaxCrossAxisExtent', () {
      // padding=14*2=28, spacing=12, tileExtent=180
      // width 600 -> usable 572 -> (572 / (180 + 12)).ceil() = (572 / 192).ceil() = 3
      expect(
        DesktopViewportNav.computeGridCrossAxisCount(
          viewportWidth: 600,
          gridTileExtent: 180,
        ),
        3,
      );
      // width 600 -> usable 572, tileExtent=140 -> (572 / 152).ceil() = 4
      expect(
        DesktopViewportNav.computeGridCrossAxisCount(
          viewportWidth: 600,
          gridTileExtent: 140,
        ),
        4,
      );
      expect(
        DesktopViewportNav.computeGridCrossAxisCount(
          viewportWidth: 200,
          gridTileExtent: 180,
        ),
        1,
      );
      expect(
        DesktopViewportNav.computeGridCrossAxisCount(
          viewportWidth: 0,
          gridTileExtent: 180,
        ),
        1,
      );
    });

    test('details (1D) mode steps Up/Down/Home/End and ignores Left/Right', () {
      expect(
        DesktopViewportNav.resolveNavigationKeyIndex(
          key: LogicalKeyboardKey.arrowDown,
          count: 5,
          focusedIndex: null,
          isGridView: false,
        ),
        0,
      );
      expect(
        DesktopViewportNav.resolveNavigationKeyIndex(
          key: LogicalKeyboardKey.arrowUp,
          count: 5,
          focusedIndex: null,
          isGridView: false,
        ),
        4,
      );
      expect(
        DesktopViewportNav.resolveNavigationKeyIndex(
          key: LogicalKeyboardKey.arrowRight,
          count: 5,
          focusedIndex: 1,
          isGridView: false,
        ),
        isNull,
      );
      expect(
        DesktopViewportNav.resolveNavigationKeyIndex(
          key: LogicalKeyboardKey.arrowLeft,
          count: 5,
          focusedIndex: 1,
          isGridView: false,
        ),
        isNull,
      );
      expect(
        DesktopViewportNav.resolveNavigationKeyIndex(
          key: LogicalKeyboardKey.home,
          count: 5,
          focusedIndex: 3,
          isGridView: false,
        ),
        0,
      );
      expect(
        DesktopViewportNav.resolveNavigationKeyIndex(
          key: LogicalKeyboardKey.end,
          count: 5,
          focusedIndex: 1,
          isGridView: false,
        ),
        4,
      );
    });

    test(
      'grid (2D) mode navigates Left/Right/Up/Down and clamps ragged last row',
      () {
        // 8 items across 3 columns:
        // Row 0: [0, 1, 2]
        // Row 1: [3, 4, 5]
        // Row 2: [6, 7]  <-- ragged last row!
        int? step(LogicalKeyboardKey key, int? cur) =>
            DesktopViewportNav.resolveNavigationKeyIndex(
              key: key,
              count: 8,
              focusedIndex: cur,
              isGridView: true,
              crossAxisCount: 3,
            );

        expect(step(LogicalKeyboardKey.arrowRight, null), 0);
        expect(step(LogicalKeyboardKey.arrowLeft, null), 7);
        expect(step(LogicalKeyboardKey.arrowRight, 2), 3);
        expect(step(LogicalKeyboardKey.arrowLeft, 3), 2);
        expect(step(LogicalKeyboardKey.arrowDown, 0), 3);
        expect(step(LogicalKeyboardKey.arrowDown, 3), 6);
        // Column 2 on row 1 (index 5) stepping down clamps to last item (7) on ragged row 2.
        expect(step(LogicalKeyboardKey.arrowDown, 5), 7);
        // Already on last row (6 or 7) stays in place instead of jumping sideways.
        expect(step(LogicalKeyboardKey.arrowDown, 6), 6);
        expect(step(LogicalKeyboardKey.arrowDown, 7), 7);
        // Stepping up preserves column; row 0 stays in place.
        expect(step(LogicalKeyboardKey.arrowUp, 7), 4);
        expect(step(LogicalKeyboardKey.arrowUp, 4), 1);
        expect(step(LogicalKeyboardKey.arrowUp, 1), 1);
        expect(step(LogicalKeyboardKey.home, 5), 0);
        expect(step(LogicalKeyboardKey.end, 1), 7);
      },
    );
  });

  group('DesktopFileViewport 2D grid keyboard integration', () {
    testWidgets(
      'supports Left/Right/Up/Down and Shift range selection in grid view',
      (tester) async {
        final entries = List<FileEntry>.generate(8, _entry);
        int? focusedIndex = 0;
        var selected = <String>{entries[0].path};
        final anchor = 0;
        final focusNode = FocusNode(debugLabel: 'grid-nav-test');
        final scrollController = ScrollController();
        addTearDown(() {
          focusNode.dispose();
          scrollController.dispose();
        });

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(fake),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
              appLocalizationsProvider.overrideWithValue(
                l10nForLocale(const Locale('en')),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: StatefulBuilder(
                builder: (context, setState) => Scaffold(
                  body: SizedBox(
                    width: 600,
                    height: 500,
                    child: DesktopFileViewport(
                      paneId: BrowserPaneId.primary,
                      serverId: 'srv-1',
                      state: BrowserState(path: '/', entries: entries),
                      visibleEntries: entries,
                      viewMode: DesktopViewMode.grid,
                      scrollController: scrollController,
                      viewportFocusNode: focusNode,
                      selectedPaths: selected,
                      focusedIndex: focusedIndex,
                      gridTileExtent: 180,
                      showLoadMore: false,
                      onGridTileExtentChanged: (_) {},
                      onSort: (_) {},
                      onLoadMore: () {},
                      onItemTap: (i, e) => setState(() {
                        focusedIndex = i;
                        selected = <String>{e.path};
                      }),
                      onItemActivate: (_) {},
                      onItemContextMenu: (_, _) {},
                      onBlankContextMenu: (_) {},
                      onKeyboardMoveFocus: (next, {required extendSelection}) {
                        setState(() {
                          focusedIndex = next;
                          if (extendSelection) {
                            final lo = anchor < next ? anchor : next;
                            final hi = anchor > next ? anchor : next;
                            selected = {
                              for (var i = lo; i <= hi; i++) entries[i].path,
                            };
                          } else {
                            selected = <String>{entries[next].path};
                          }
                        });
                      },
                      onAcceptDrop: (_, _, _) async {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        focusNode.requestFocus();
        await tester.pump();

        // At width=600, padding=28, tileExtent=180, spacing=12 -> Flutter renders 3 columns!
        // Verify item_3 is visually directly underneath item_0 (same column dx).
        expect(
          tester.getTopLeft(find.text('item_3.txt')).dx,
          moreOrLessEquals(
            tester.getTopLeft(find.text('item_0.txt')).dx,
            epsilon: 1.0,
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(focusedIndex, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(focusedIndex, 4);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(focusedIndex, 3);

        // Shift+ArrowDown extends selection range across grid rows!
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(focusedIndex, 6);
        expect(selected.length, 7);
      },
    );
  });

  group('Desktop Local-First Onboarding CTA', () {
    testWidgets(
      'Start with Local Files selects kLocalServerId and completes onboarding in 1 click without ellipsis clipping',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 699);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fake = FakeCoreRepository();
        addTearDown(fake.dispose);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(fake),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            libraryStorageProvider.overrideWithValue(MemoryLibraryStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(platform: TargetPlatform.linux),
              home: const OnboardingWizardPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final localCta = find.text('Start with Local Files');
        expect(localCta, findsOneWidget);
        final ctaText = tester.widget<Text>(localCta);
        expect(ctaText.overflow, isNot(TextOverflow.ellipsis));
        expect(
          container.read(appSettingsProvider).onboardingCompleted,
          isFalse,
        );

        await tester.tap(localCta);
        await tester.pumpAndSettle();

        expect(container.read(appSettingsProvider).onboardingCompleted, isTrue);
        expect(container.read(activeServerIdProvider), kLocalServerId);
      },
    );
  });
}
