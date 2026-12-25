import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_viewport.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/epub_preview_page.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/pdf_preview_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/player_providers.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

import '../fakes/fake_core_repository.dart';
import '../fakes/fake_player_backend.dart';

/// Composites [foreground] (possibly semi-transparent) over opaque [background].
Color _compositeOver(Color foreground, Color background) {
  final a = foreground.a;
  if (a >= 0.999) return foreground;
  final r = foreground.r * a + background.r * (1.0 - a);
  final g = foreground.g * a + background.g * (1.0 - a);
  final b = foreground.b * a + background.b * (1.0 - a);
  return Color.from(alpha: 1.0, red: r, green: g, blue: b);
}

/// Computes the WCAG 2.1 contrast ratio between [fg] (composited over [bg]) and [bg].
double _contrastRatio(Color fg, Color bg) {
  final opaqueBg = _compositeOver(bg, Colors.black);
  final opaqueFg = _compositeOver(fg, opaqueBg);
  final l1 = opaqueFg.computeLuminance();
  final l2 = opaqueBg.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

/// Audits rendered layout geometry across interactive controls and visible text.
void _auditVisualGeometry(
  WidgetTester tester, {
  required Size viewport,
  bool checkMobileTouchTargets = false,
}) {
  expect(
    tester.takeException(),
    isNull,
    reason: 'Viewport $viewport produced an uncaught layout/render exception.',
  );

  // 1. Check all visible Text widgets are not crushed vertically (< 10px)
  for (final element in find.byType(RichText).evaluate()) {
    final ro = element.renderObject;
    if (ro is! RenderParagraph || !ro.hasSize) continue;
    final plain = ro.text.toPlainText().trim();
    if (plain.isEmpty) continue;
    if (ro.size.width <= 0 || ro.size.height <= 0) continue;
    expect(
      ro.size.height,
      greaterThanOrEqualTo(11.0),
      reason: 'Crushed text `"$plain"` (${ro.size}) at viewport $viewport',
    );
  }

  // 2. Check interactive buttons stay inside horizontal viewport bounds and
  //    never overlap siblings in the same horizontal toolbar/bar.
  final buttonRects = <({Rect rect, String desc})>[];
  for (final type in const <Type>[
    IconButton,
    FilledButton,
    OutlinedButton,
    TextButton,
  ]) {
    for (final elem in find.byType(type).evaluate()) {
      final ro = elem.renderObject;
      if (ro is! RenderBox || !ro.hasSize || !ro.attached) continue;
      if (ro.size.width <= 0 || ro.size.height <= 0) continue;
      final topLeft = ro.localToGlobal(Offset.zero);
      final rect = topLeft & ro.size;
      // Ignore widgets scrolled entirely off-screen vertically
      if (rect.bottom <= 0 || rect.top >= viewport.height) continue;
      // Ignore widgets scrolled horizontally inside a horizontal scrollview if off-screen
      if (rect.right <= 0 || rect.left >= viewport.width) continue;

      expect(
        rect.left,
        greaterThanOrEqualTo(-2.0),
        reason: '$type clipped off left edge ($rect) at $viewport',
      );
      expect(
        rect.right,
        lessThanOrEqualTo(viewport.width + 2.0),
        reason: '$type clipped off right edge ($rect) at $viewport',
      );

      if (checkMobileTouchTargets && type == IconButton) {
        expect(
          rect.width,
          greaterThanOrEqualTo(40.0),
          reason: 'Mobile $type width ${rect.width} too small at $viewport',
        );
        expect(
          rect.height,
          greaterThanOrEqualTo(40.0),
          reason: 'Mobile $type height ${rect.height} too small at $viewport',
        );
      }
      buttonRects.add((rect: rect, desc: '$type@$rect'));
    }
  }

  for (var i = 0; i < buttonRects.length; i++) {
    for (var j = i + 1; j < buttonRects.length; j++) {
      final a = buttonRects[i].rect;
      final b = buttonRects[j].rect;
      final inter = a.intersect(b);
      if (inter.width > 4.0 && inter.height > 4.0) {
        // Allow nested wrapper buttons (one fully inside the other), forbid partial collisions.
        final aContainsB =
            a.left <= b.left + 1 &&
            a.right >= b.right - 1 &&
            a.top <= b.top + 1 &&
            a.bottom >= b.bottom - 1;
        final bContainsA =
            b.left <= a.left + 1 &&
            b.right >= a.right - 1 &&
            b.top <= a.top + 1 &&
            b.bottom >= a.bottom - 1;
        expect(
          aContainsB || bContainsA,
          isTrue,
          reason:
              'Overlapping buttons ${buttonRects[i].desc} vs ${buttonRects[j].desc} at $viewport',
        );
      }
    }
  }
}

List<FileEntry> _generate1500Entries() => List<FileEntry>.generate(
  1500,
  (i) => FileEntry(
    name: 'item_${i.toString().padLeft(4, '0')}.mkv',
    path: '/item_${i.toString().padLeft(4, '0')}.mkv',
    isDir: false,
    size: 1024 * (i + 1),
    modifiedAt: 1714600000 + i,
    fileType: FileType.video,
  ),
  growable: false,
);

class _SpyPreviewRepo extends FakeCoreRepository {
  _SpyPreviewRepo({super.tree});

  final List<String> passthroughPaths = <String>[];
  final List<String> playbackPaths = <String>[];
  final List<String> peekedArchives = <String>[];

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    passthroughPaths.add(path);
    return super.resolvePassthroughUrl(
      serverId: serverId,
      path: path,
      password: password,
    );
  }

  @override
  Future<String> resolvePlaybackUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    playbackPaths.add(path);
    return super.resolvePlaybackUrl(
      serverId: serverId,
      path: path,
      password: password,
    );
  }

  @override
  Future<List<ArchiveEntryInfo>> peekArchive({
    required String serverId,
    required String remotePath,
    String? password,
  }) async {
    peekedArchives.add(remotePath);
    return super.peekArchive(
      serverId: serverId,
      remotePath: remotePath,
      password: password,
    );
  }
}

void _seedEpub(
  FakeCoreRepository repo, {
  required String remotePath,
  required String title,
  required String bodyParagraph,
}) {
  const containerXml = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';
  final opfXml =
      '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
    <dc:creator>Orbis Test</dc:creator>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="ch1"/></spine>
</package>''';
  final ch1Xhtml =
      '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <body><h1>$title</h1><p>$bodyParagraph</p></body>
</html>''';

  repo.archiveEntries[remotePath] = const <ArchiveEntryInfo>[
    ArchiveEntryInfo(
      name: 'META-INF/container.xml',
      isDir: false,
      compressedSize: 200,
      uncompressedSize: 200,
      compressionMethod: 0,
      localHeaderOffset: 0,
    ),
    ArchiveEntryInfo(
      name: 'OEBPS/content.opf',
      isDir: false,
      compressedSize: 300,
      uncompressedSize: 300,
      compressionMethod: 0,
      localHeaderOffset: 200,
    ),
    ArchiveEntryInfo(
      name: 'OEBPS/ch1.xhtml',
      isDir: false,
      compressedSize: 150,
      uncompressedSize: 150,
      compressionMethod: 0,
      localHeaderOffset: 500,
    ),
  ];
  repo.archiveEntryContents['$remotePath::META-INF/container.xml'] =
      Uint8List.fromList(utf8.encode(containerXml));
  repo.archiveEntryContents['$remotePath::OEBPS/content.opf'] =
      Uint8List.fromList(utf8.encode(opfXml));
  repo.archiveEntryContents['$remotePath::OEBPS/ch1.xhtml'] =
      Uint8List.fromList(utf8.encode(ch1Xhtml));
}

void main() {
  group('1. Exhaustive WCAG 2.1 AA color contrast math sweep', () {
    test('AppTheme Light & Dark ColorSchemes satisfy AA text (>=4.5) and UI (>=3.0) contrast', () {
      for (final theme in <ThemeData>[AppTheme.light(), AppTheme.dark()]) {
        final s = theme.colorScheme;
        final label = theme.brightness.name;
        expect(
          _contrastRatio(s.onSurface, s.surface),
          greaterThanOrEqualTo(4.5),
          reason: '$label onSurface/surface',
        );
        expect(
          _contrastRatio(s.onSurfaceVariant, s.surface),
          greaterThanOrEqualTo(4.5),
          reason: '$label onSurfaceVariant/surface',
        );
        expect(
          _contrastRatio(s.onPrimary, s.primary),
          greaterThanOrEqualTo(4.5),
          reason: '$label onPrimary/primary',
        );
        expect(
          _contrastRatio(s.onPrimaryContainer, s.primaryContainer),
          greaterThanOrEqualTo(4.5),
          reason: '$label onPrimaryContainer',
        );
        expect(
          _contrastRatio(s.onSecondaryContainer, s.secondaryContainer),
          greaterThanOrEqualTo(4.5),
          reason: '$label onSecondaryContainer',
        );
        expect(
          _contrastRatio(s.onError, s.error),
          greaterThanOrEqualTo(4.5),
          reason: '$label onError/error',
        );
        expect(
          _contrastRatio(s.primary, s.surface),
          greaterThanOrEqualTo(3.0),
          reason: '$label primary/surface UI',
        );

        // Transfer status colors remain readable on theme surface (>= 3.0 UI / badge contrast).
        for (final status in TransferStatus.values) {
          final statusColor = transferStatusColor(status, s);
          expect(
            _contrastRatio(statusColor, s.surface),
            greaterThanOrEqualTo(3.0),
            reason: '$label transferStatusColor($status) on surface',
          );
        }

        // Disabled foreground alpha (0.45) stays legible and clearly distinct from active foreground.
        final disabledFg = s.onSurface.withValues(alpha: 0.45);
        expect(
          _contrastRatio(disabledFg, s.surface),
          greaterThanOrEqualTo(2.4),
        );
        expect(
          _contrastRatio(s.onSurface, s.surface),
          greaterThan(_contrastRatio(disabledFg, s.surface) + 2.0),
        );
      }
    });

    test('OrbisPalettes, TvPalette, CinemaPalette, and EpubReaderPalettes satisfy AA contrast', () {
      // Semantic status tokens on Light & Dark panels
      expect(
        _contrastRatio(
          OrbisPalettes.successLight,
          MicaPalette.lightPopupSurface,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(
          OrbisPalettes.warningLight,
          MicaPalette.lightPopupSurface,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(OrbisPalettes.infoLight, MicaPalette.lightPopupSurface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(
          OrbisPalettes.focusRingLight,
          MicaPalette.lightScaffoldBg,
        ),
        greaterThanOrEqualTo(4.5),
      );

      expect(
        _contrastRatio(OrbisPalettes.successDark, MicaPalette.darkPanelBase),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(OrbisPalettes.warningDark, MicaPalette.darkPanelBase),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(OrbisPalettes.dangerDark, MicaPalette.darkPanelBase),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(OrbisPalettes.infoDark, MicaPalette.darkPanelBase),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(
          OrbisPalettes.focusRingDark,
          MicaPalette.darkChromeSurface,
        ),
        greaterThanOrEqualTo(4.5),
      );

      // TV 10-foot dark cinema tokens
      for (final bg in const <Color>[
        TvPalette.canvas,
        TvPalette.card,
        TvPalette.cardFocused,
        TvPalette.dialogSurface,
      ]) {
        expect(
          _contrastRatio(TvPalette.textPrimary, bg),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(TvPalette.textSecondary, bg),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(TvPalette.textMuted, bg),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(TvPalette.focusAccent, bg),
          greaterThanOrEqualTo(4.5),
        );
      }

      // Cinema player overlay tokens
      for (final bg in const <Color>[
        CinemaPalette.backdrop,
        CinemaPalette.overlaySurface,
        CinemaPalette.overlayCard,
      ]) {
        expect(
          _contrastRatio(CinemaPalette.textPrimary, bg),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(CinemaPalette.textSecondary, bg),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(CinemaPalette.textMuted, bg),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(CinemaPalette.accent, bg),
          greaterThanOrEqualTo(4.5),
        );
      }

      // EPUB Day / Sepia / Night palettes
      expect(
        _contrastRatio(EpubReaderPalettes.dayText, EpubReaderPalettes.dayBg),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(EpubReaderPalettes.dayMuted, EpubReaderPalettes.dayBg),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(EpubReaderPalettes.dayAccent, EpubReaderPalettes.dayBg),
        greaterThanOrEqualTo(4.5),
      );

      expect(
        _contrastRatio(
          EpubReaderPalettes.sepiaText,
          EpubReaderPalettes.sepiaBg,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(
          EpubReaderPalettes.sepiaMuted,
          EpubReaderPalettes.sepiaBg,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(
          EpubReaderPalettes.sepiaAccent,
          EpubReaderPalettes.sepiaBg,
        ),
        greaterThanOrEqualTo(4.5),
      );

      expect(
        _contrastRatio(
          EpubReaderPalettes.nightText,
          EpubReaderPalettes.nightBg,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(
          EpubReaderPalettes.nightMuted,
          EpubReaderPalettes.nightBg,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrastRatio(
          EpubReaderPalettes.nightAccent,
          EpubReaderPalettes.nightBg,
        ),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  group('2. RenderBox geometry audit across 6 viewports x 2 textScales (1.0 & 1.5)', () {
    for (final scale in const <double>[1.0, 1.5]) {
      for (final size in const <Size>[Size(1440, 900), Size(1024, 700)]) {
        testWidgets(
          'DesktopShell passes visual geometry audit at ${size.width.toInt()}x${size.height.toInt()} @ ${scale}x',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final repo = FakeCoreRepository();
            addTearDown(repo.dispose);
            final container = ProviderContainer(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                formFactorOverrideProvider.overrideWithValue(
                  AppFormFactor.desktop,
                ),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
            );
            addTearDown(container.dispose);
            container
                .read(activeServerIdProvider.notifier)
                .select('srv-openlist');
            await container.read(browserProvider.notifier).load(path: '/');

            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  theme: AppTheme.dark(),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(scale)),
                    child: child!,
                  ),
                  home: DesktopShell(onOpenEntry: (_) {}),
                ),
              ),
            );
            await tester.pumpAndSettle();

            _auditVisualGeometry(tester, viewport: size);
          },
        );
      }

      for (final size in const <Size>[Size(360, 780), Size(412, 915)]) {
        testWidgets(
          'MobileShell passes visual geometry audit at ${size.width.toInt()}x${size.height.toInt()} @ ${scale}x',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final repo = FakeCoreRepository();
            addTearDown(repo.dispose);
            final container = ProviderContainer(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                formFactorOverrideProvider.overrideWithValue(
                  AppFormFactor.mobile,
                ),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
            );
            addTearDown(container.dispose);
            container
                .read(activeServerIdProvider.notifier)
                .select('srv-openlist');
            await container.read(browserProvider.notifier).load(path: '/');

            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  theme: AppTheme.light().copyWith(
                    platform: TargetPlatform.android,
                  ),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(scale)),
                    child: child!,
                  ),
                  home: MobileShell(onOpenEntry: (_) {}),
                ),
              ),
            );
            await tester.pumpAndSettle();

            _auditVisualGeometry(
              tester,
              viewport: size,
              checkMobileTouchTargets: true,
            );
          },
        );
      }

      for (final size in const <Size>[Size(1280, 720), Size(1920, 1080)]) {
        testWidgets(
          'TvShell passes visual geometry & D-pad focus audit at ${size.width.toInt()}x${size.height.toInt()} @ ${scale}x',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final repo = FakeCoreRepository();
            addTearDown(repo.dispose);
            final container = ProviderContainer(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
                nativeAndroidTvProvider.overrideWithValue(true),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
            );
            addTearDown(container.dispose);
            container
                .read(activeServerIdProvider.notifier)
                .select('srv-openlist');
            await container.read(browserProvider.notifier).load(path: '/');

            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  theme: AppTheme.dark(),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(scale)),
                    child: child!,
                  ),
                  home: TvShell(onOpenEntry: (_) {}),
                ),
              ),
            );
            await tester.pumpAndSettle();

            _auditVisualGeometry(tester, viewport: size);
            // Verify D-pad focus traversal handles ArrowDown/ArrowRight cleanly without errors.
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  });

  group('3. 1,500-entry lazy-virtualization stress gate (< 80 mounted widgets)', () {
    testWidgets(
      'DesktopFileViewport list & grid mount < 80 rows/cards for 1,500 entries',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final entries = _generate1500Entries();
        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{'/': entries},
        );
        addTearDown(repo.dispose);

        for (final mode in const <DesktopViewMode>[
          DesktopViewMode.details,
          DesktopViewMode.grid,
        ]) {
          final scrollCtrl = ScrollController();
          final focusNode = FocusNode();
          addTearDown(scrollCtrl.dispose);
          addTearDown(focusNode.dispose);

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRepositoryProvider.overrideWithValue(repo),
                secretStoreProvider.overrideWithValue(MemorySecretStore()),
                settingsStorageProvider.overrideWithValue(
                  MemorySettingsStorage(),
                ),
                appLocalizationsProvider.overrideWithValue(
                  l10nForLocale(const Locale('en')),
                ),
              ],
              child: MaterialApp(
                theme: AppTheme.dark(),
                home: Scaffold(
                  body: DesktopFileViewport(
                    paneId: BrowserPaneId.primary,
                    serverId: 'srv-openlist',
                    state: BrowserState(
                      path: '/',
                      entries: entries,
                      total: entries.length,
                    ),
                    visibleEntries: entries,
                    selectedPaths: const <String>{},
                    viewMode: mode,
                    scrollController: scrollCtrl,
                    viewportFocusNode: focusNode,
                    gridTileExtent: 180,
                    onGridTileExtentChanged: (_) {},
                    onSort: (_) {},
                    onLoadMore: () {},
                    onItemTap: (_, _) {},
                    onItemActivate: (_) {},
                    onItemContextMenu: (_, _) {},
                    onBlankContextMenu: (_) {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final mountedItems = tester
              .widgetList(find.textContaining('item_'))
              .length;
          expect(
            mountedItems,
            greaterThan(0),
            reason: 'Desktop $mode rendered 0 items',
          );
          expect(
            mountedItems,
            lessThan(80),
            reason:
                'Desktop $mode mounted $mountedItems/1500 rows (virtualization broken!)',
          );
        }
      },
    );

    testWidgets('MobileShell list & grid mount < 80 items for 1,500 entries', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final entries = _generate1500Entries();
      final repo = FakeCoreRepository(
        tree: <String, List<FileEntry>>{'/': entries},
      );
      addTearDown(repo.dispose);

      for (final isGrid in const <bool>[false, true]) {
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            formFactorOverrideProvider.overrideWithValue(AppFormFactor.mobile),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');
        await container.read(browserProvider.notifier).load(path: '/');
        container.read(browserGridViewProvider.notifier).setGrid(isGrid);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light().copyWith(
                platform: TargetPlatform.android,
              ),
              home: MobileShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap site tile from MobileShell's Files Home hub to enter the 1,500-item folder.
        await tester.tap(find.text('Living Room NAS'));
        await tester.pumpAndSettle();

        final mountedItems = tester
            .widgetList(find.textContaining('item_'))
            .length;
        expect(mountedItems, greaterThan(0));
        expect(
          mountedItems,
          lessThan(80),
          reason: 'MobileShell(grid=$isGrid) mounted $mountedItems/1500 items!',
        );
      }
    });

    testWidgets('TvShell grid mounts < 80 cards for 1,500 entries', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final entries = _generate1500Entries();
      final repo = FakeCoreRepository(
        tree: <String, List<FileEntry>>{'/': entries},
      );
      addTearDown(repo.dispose);

      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.tv),
          nativeAndroidTvProvider.overrideWithValue(true),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');
      await container.read(browserProvider.notifier).load(path: '/');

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

      final mountedItems = tester
          .widgetList(find.textContaining('item_'))
          .length;
      expect(mountedItems, greaterThan(0));
      expect(
        mountedItems,
        lessThan(80),
        reason: 'TvShell mounted $mountedItems/1500 cards!',
      );
    });
  });

  group('4. didUpdateWidget reload contracts on all 5 preview pages', () {
    testWidgets('ImagePreviewPage reloads when remotePath changes', (
      tester,
    ) async {
      final repo = _SpyPreviewRepo(
        tree: const <String, List<FileEntry>>{
          '/Movies': <FileEntry>[
            FileEntry(
              name: 'a.jpg',
              path: '/Movies/a.jpg',
              isDir: false,
              size: 1024,
              modifiedAt: 1,
              fileType: FileType.image,
            ),
            FileEntry(
              name: 'b.jpg',
              path: '/Movies/b.jpg',
              isDir: false,
              size: 1024,
              modifiedAt: 2,
              fileType: FileType.image,
            ),
          ],
        },
      );
      addTearDown(repo.dispose);

      Widget buildApp(String path, String name) => ProviderScope(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: ImagePreviewPage(
            serverId: 'srv-openlist',
            remotePath: path,
            displayName: name,
          ),
        ),
      );

      await tester.pumpWidget(buildApp('/Movies/a.jpg', 'a.jpg'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(repo.passthroughPaths, contains('/Movies/a.jpg'));

      await tester.pumpWidget(buildApp('/Movies/b.jpg', 'b.jpg'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(repo.passthroughPaths, contains('/Movies/b.jpg'));
      expect(find.text('b.jpg'), findsOneWidget);
    });

    testWidgets(
      'LiveArchivePreviewPage reloads entries when remotePath changes',
      (tester) async {
        final repo = _SpyPreviewRepo();
        addTearDown(repo.dispose);
        repo.archiveEntries['/Archives/a.zip'] = const <ArchiveEntryInfo>[
          ArchiveEntryInfo(
            name: 'alpha_only.txt',
            isDir: false,
            compressedSize: 10,
            uncompressedSize: 10,
            compressionMethod: 0,
            localHeaderOffset: 0,
          ),
        ];
        repo.archiveEntries['/Archives/b.zip'] = const <ArchiveEntryInfo>[
          ArchiveEntryInfo(
            name: 'beta_only.txt',
            isDir: false,
            compressedSize: 20,
            uncompressedSize: 20,
            compressionMethod: 0,
            localHeaderOffset: 0,
          ),
        ];

        Widget buildApp(String path, String name) => ProviderScope(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: LiveArchivePreviewPage(
              serverId: 'srv-openlist',
              remotePath: path,
              displayName: name,
            ),
          ),
        );

        await tester.pumpWidget(buildApp('/Archives/a.zip', 'a.zip'));
        await tester.pumpAndSettle();
        expect(find.text('alpha_only.txt'), findsOneWidget);

        await tester.pumpWidget(buildApp('/Archives/b.zip', 'b.zip'));
        await tester.pumpAndSettle();
        expect(
          repo.peekedArchives,
          containsAll(const <String>['/Archives/a.zip', '/Archives/b.zip']),
        );
        expect(find.text('beta_only.txt'), findsOneWidget);
        expect(find.text('alpha_only.txt'), findsNothing);
      },
    );

    testWidgets('PdfPreviewPage reloads stream URL when remotePath changes', (
      tester,
    ) async {
      final repo = _SpyPreviewRepo();
      addTearDown(repo.dispose);

      Widget buildApp(String path, String name) => ProviderScope(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          appLocalizationsProvider.overrideWithValue(
            l10nForLocale(const Locale('en')),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: PdfPreviewPage(
            serverId: 'srv-openlist',
            remotePath: path,
            displayName: name,
          ),
        ),
      );

      await tester.pumpWidget(buildApp('/Docs/first.pdf', 'first.pdf'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(repo.passthroughPaths, contains('/Docs/first.pdf'));
      expect(find.text('first.pdf'), findsOneWidget);

      await tester.pumpWidget(buildApp('/Docs/second.pdf', 'second.pdf'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(repo.passthroughPaths, contains('/Docs/second.pdf'));
      expect(find.text('second.pdf'), findsOneWidget);
    });

    testWidgets(
      'EpubPreviewPage reloads book chapters when remotePath changes',
      (tester) async {
        final repo = _SpyPreviewRepo();
        addTearDown(repo.dispose);
        _seedEpub(
          repo,
          remotePath: '/Books/a.epub',
          title: 'Alpha Odyssey',
          bodyParagraph: 'Alpha chapter body text.',
        );
        _seedEpub(
          repo,
          remotePath: '/Books/b.epub',
          title: 'Beta Chronicles',
          bodyParagraph: 'Beta chapter body text.',
        );

        Widget buildApp(String path, String name) => ProviderScope(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: EpubPreviewPage(
              serverId: 'srv-openlist',
              remotePath: path,
              displayName: name,
            ),
          ),
        );

        await tester.pumpWidget(buildApp('/Books/a.epub', 'a.epub'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Alpha chapter body text.'), findsOneWidget);

        await tester.pumpWidget(buildApp('/Books/b.epub', 'b.epub'));
        await tester.pumpAndSettle();
        expect(
          repo.peekedArchives,
          containsAll(const <String>['/Books/a.epub', '/Books/b.epub']),
        );
        expect(find.textContaining('Beta chapter body text.'), findsOneWidget);
        expect(find.textContaining('Alpha chapter body text.'), findsNothing);
      },
    );

    testWidgets(
      'MediaPlayerPage reloads media target when remotePath changes',
      (tester) async {
        final repo = _SpyPreviewRepo();
        addTearDown(repo.dispose);
        final backend = FakePlayerBackend(
          initialStatus: const PlaybackStatus(
            state: PlaybackState.idle,
            duration: Duration(minutes: 30),
          ),
        );
        addTearDown(backend.dispose);

        Widget buildApp(String path, String name) => ProviderScope(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appLocalizationsProvider.overrideWithValue(
              l10nForLocale(const Locale('en')),
            ),
            playerBackendFactoryProvider.overrideWithValue(() => backend),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: MediaPlayerPage(
              serverId: 'srv-openlist',
              remotePath: path,
              displayName: name,
            ),
          ),
        );

        await tester.pumpWidget(buildApp('/Movies/ep1.mkv', 'ep1.mkv'));
        await tester.pumpAndSettle();
        expect(repo.playbackPaths, contains('/Movies/ep1.mkv'));
        expect(backend.openedUrls, hasLength(1));

        await tester.pumpWidget(buildApp('/Movies/ep2.mkv', 'ep2.mkv'));
        await tester.pumpAndSettle();
        expect(repo.playbackPaths, contains('/Movies/ep2.mkv'));
        expect(backend.openedUrls.length, greaterThanOrEqualTo(2));
        expect(find.text('ep2.mkv'), findsAtLeastNWidgets(1));
        expect(find.text('ep1.mkv'), findsNothing);
      },
    );
  });
}
