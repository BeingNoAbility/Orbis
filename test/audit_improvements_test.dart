import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/preview/epub_parser.dart';
import 'package:orbis/features/preview/epub_preview_page.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player/player_chrome.dart';
import 'package:orbis/features/preview/player/player_sheets.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _AuditFakePlayerBackend implements PlayerBackend {
  _AuditFakePlayerBackend({
    required this.engineTag,
    PlaybackStatus? initialStatus,
  }) : _status =
           initialStatus ??
           const PlaybackStatus(
             state: PlaybackState.idle,
             position: Duration(minutes: 10),
             duration: Duration(hours: 1, minutes: 58),
             audioTracks: <MediaTrackInfo>[
               MediaTrackInfo(
                 id: 'a1',
                 title: 'English Atmos',
                 language: 'en',
                 codec: 'eac3',
               ),
               MediaTrackInfo(
                 id: 'a2',
                 title: 'Chinese',
                 language: 'zh',
                 codec: 'aac',
               ),
             ],
             activeAudioTrackId: 'a2',
             subtitleTracks: <MediaTrackInfo>[
               MediaTrackInfo(
                 id: 's1',
                 title: 'English',
                 language: 'en',
                 codec: 'srt',
               ),
               MediaTrackInfo(
                 id: 's2',
                 title: 'Simplified Chinese',
                 language: 'zh',
                 codec: 'ass',
               ),
             ],
             activeSubtitleTrackId: 's2',
           );

  final String engineTag;
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status;

  final List<String> openedUrls = <String>[];
  final List<Duration> seekCalls = <Duration>[];
  final List<String> externalSubtitles = <String>[];
  bool disposed = false;

  @override
  PlaybackStatus get status => _status;

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  void _emit(PlaybackStatus next) {
    _status = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    openedUrls.add(url);
    _emit(_status.copyWith(state: PlaybackState.playing));
  }

  @override
  Future<void> play() async =>
      _emit(_status.copyWith(state: PlaybackState.playing));

  @override
  Future<void> pause() async =>
      _emit(_status.copyWith(state: PlaybackState.paused));

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    _emit(_status.copyWith(position: position));
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async =>
      _emit(_status.copyWith(hardwareDecode: enabled));

  @override
  Future<void> setRate(double rate) async =>
      _emit(_status.copyWith(rate: rate));

  @override
  Future<void> setVolume(double volume) async =>
      _emit(_status.copyWith(volume: volume));

  @override
  Future<void> setAudioTrack(String trackId) async =>
      _emit(_status.copyWith(activeAudioTrackId: trackId));

  @override
  Future<void> setSubtitleTrack(String? trackId) async => _emit(
    _status.copyWith(
      activeSubtitleTrackId: trackId,
      clearSubtitleTrack: trackId == null,
    ),
  );

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {
    externalSubtitles.add(uri);
    _emit(_status.copyWith(activeSubtitleTrackId: uri));
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async =>
      _emit(_status.copyWith(subtitleDelay: delay));

  @override
  Future<void> setFitMode(VideoFitMode mode) async =>
      _emit(_status.copyWith(fitMode: mode));

  @override
  Future<void> dispose() async {
    disposed = true;
    await _controller.close();
  }
}

void main() {
  // ── P1-1: TV media-only whitelist filter (replaces auto-jump focus) ─────────
  group('P1-1: filterTvMediaEntries', () {
    test(
      'keeps videos and hides .ass & folder.jpg sidecar in movie folder',
      () {
        const entries = <FileEntry>[
          FileEntry(
            name: '1917.2019.2160p.HDR.mkv.ass',
            path: '/Movies/1917/1917.2019.2160p.HDR.mkv.ass',
            isDir: false,
            size: 124928,
            modifiedAt: 1,
            fileType: FileType.text,
          ),
          FileEntry(
            name: '1917.2019.2160p.HDR.mkv',
            path: '/Movies/1917/1917.2019.2160p.HDR.mkv',
            isDir: false,
            size: 18468359372,
            modifiedAt: 1,
            fileType: FileType.video,
          ),
          FileEntry(
            name: 'folder.jpg',
            path: '/Movies/1917/folder.jpg',
            isDir: false,
            size: 204800,
            modifiedAt: 1,
            fileType: FileType.image,
          ),
          FileEntry(
            name: 'trailer.mkv',
            path: '/Movies/1917/trailer.mkv',
            isDir: false,
            size: 52428800,
            modifiedAt: 1,
            fileType: FileType.video,
          ),
        ];
        final filtered = filterTvMediaEntries(entries, mediaOnly: true);
        expect(filtered.map((e) => e.name).toList(), <String>[
          '1917.2019.2160p.HDR.mkv',
          'trailer.mkv',
        ]);
        expect(filterTvMediaEntries(entries, mediaOnly: false).length, 4);
      },
    );

    test(
      'keeps all photos in a pure photo folder and keeps subdirectories',
      () {
        const entries = <FileEntry>[
          FileEntry(
            name: 'Season 1',
            path: '/Photos/Season 1',
            isDir: true,
            size: 0,
            modifiedAt: 1,
            fileType: FileType.directory,
          ),
          FileEntry(
            name: 'folder.jpg',
            path: '/Photos/folder.jpg',
            isDir: false,
            size: 204800,
            modifiedAt: 1,
            fileType: FileType.image,
          ),
          FileEntry(
            name: 'notes.txt',
            path: '/Photos/notes.txt',
            isDir: false,
            size: 1024,
            modifiedAt: 1,
            fileType: FileType.text,
          ),
        ];
        final filtered = filterTvMediaEntries(entries, mediaOnly: true);
        expect(filtered.map((e) => e.name).toList(), <String>[
          'Season 1',
          'folder.jpg',
        ]);
      },
    );
  });

  // ── P1-2: TV natural A-Z bucket helper + TV search & A-Z strip ─────────────
  group('P1-2: TV directory A-Z index & search', () {
    test('classifies decorated English and numeric titles cleanly without CJK bucket', () {
      expect(kTvJumpBuckets.contains('CJK'), isFalse);
      expect(kTvJumpBuckets.length, 28);
      expect(stripLeadingDecorations('[ANi] Frieren - 01'), 'Frieren - 01');
      expect(initialBucketForName('[LoliHouse] Bocchi the Rock'), 'B');
      expect(initialBucketForName('1917 (2019)'), '#');
      expect(
        localizedTvPairingUrl(
          'http://192.168.1.5:48123/',
          locale: const Locale('zh'),
        ),
        'http://192.168.1.5:48123/?lang=zh',
      );
    });

    testWidgets(
      'TvShell renders A-Z quick strip for >=50 dirs and Search dialog',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final bigDir = <FileEntry>[
          for (var i = 0; i < 60; i++)
            FileEntry(
              name: i == 0
                  ? 'Attack on Titan'
                  : i == 1
                  ? 'Bocchi the Rock'
                  : 'Item $i',
              path: '/Anime/item-$i',
              isDir: true,
              size: 0,
              modifiedAt: 1700000000 + i,
              fileType: FileType.directory,
            ),
        ];
        final repo = FakeCoreRepository(
          tree: <String, List<FileEntry>>{'/': bigDir},
        );
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  onboardingCompleted: true,
                ),
              ),
              nativeAndroidTvProvider.overrideWithValue(true),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: TvShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // A-Z jump strip appears because total >= 50.
        expect(find.text('全部'), findsOneWidget);
        expect(find.text('B'), findsOneWidget);

        // Selecting bucket 'B' filters down to 'Bocchi the Rock'.
        await tester.tap(find.text('B'));
        await tester.pumpAndSettle();
        expect(find.text('Bocchi the Rock'), findsWidgets);
        expect(find.text('Attack on Titan'), findsNothing);

        // Top bar Search pill opens 10-foot search dialog.
        await tester.tap(find.text('搜索'));
        await tester.pumpAndSettle();
        expect(find.text('搜索媒体库'), findsOneWidget);
      },
    );
  });

  // ── P1-3: Desktop paginated status bar & explicit search semantics ─────────
  group('P1-3: Desktop status bar & search semantics', () {
    testWidgets('DesktopStatusBar displays loaded vs total on paginated dirs', (
      tester,
    ) async {
      final state = BrowserState(
        path: '/Anime',
        entries: List<FileEntry>.generate(
          200,
          (i) => FileEntry(
            name: 'Folder $i',
            path: '/Anime/Folder $i',
            isDir: true,
            size: 0,
            modifiedAt: 1700000000,
            fileType: FileType.directory,
          ),
        ),
        total: 1888,
        hasMore: true,
      );

      final repo = FakeCoreRepository();
      addTearDown(repo.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: DesktopStatusBar(
                state: state,
                selected: const <FileEntry>[],
                speedLimitBps: 0,
                onSelectSpeedLimit: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已加载 200 / 共 1888 项'), findsOneWidget);
    });

    testWidgets(
      'DesktopShell search box displays explicit hint and submits server search',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  onboardingCompleted: true,
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: DesktopShell(onOpenEntry: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('过滤本页，回车全库搜索…'), findsOneWidget);
        await tester.enterText(find.byType(TextField).first, 'demo');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(find.text('demo.mkv'), findsOneWidget);
      },
    );
  });

  // ── P1-4: Lazy MediaKit initialization (no eager init in main.dart) ────────
  group('P1-4: Lazy MediaKit initialization', () {
    test('main.dart does not eagerly call MediaKit.ensureInitialized()', () {
      final mainSrc = File('lib/main.dart').readAsStringSync();
      expect(mainSrc.contains('MediaKit.ensureInitialized'), isFalse);

      final backendSrc = File('lib/features/preview/media_kit_backend.dart')
          .readAsStringSync();
      expect(backendSrc.contains('static void ensureInitialized()'), isTrue);
      expect(backendSrc.contains('_mediaKitInitialized'), isTrue);
    });
  });

  // ── P1-5: Android tablet form-factor threshold & capabilities fix ──────────
  group('P1-5: Android tablet breakpoint & platform capabilities', () {
    test('960dp Android tablet stays mobile while 1080dp enters desktop', () {
      expect(
        resolveFormFactor(
          width: 960,
          isTv: false,
          platform: TargetPlatform.android,
        ),
        AppFormFactor.mobile,
      );
      expect(
        resolveFormFactor(
          width: 1080,
          isTv: false,
          platform: TargetPlatform.android,
        ),
        AppFormFactor.desktop,
      );
    });

    test(
      'wide Android hides desktop tray/shortcuts and enables Media3 + touch',
      () {
        final caps = PlatformCapabilities.resolve(
          formFactor: AppFormFactor.desktop,
          platform: TargetPlatform.android,
        );
        expect(caps.supportsSystemTray, isFalse);
        expect(caps.supportsDesktopShortcuts, isFalse);
        expect(caps.supportsMedia3Engine, isTrue);
        expect(caps.supportsTouchPlayerGestures, isTrue);
        expect(caps.isTouchPrimary, isTrue);
      },
    );
  });

  // ── P2-6: Android TV hybrid smart media router + live HUD hot-switch ───────
  group('P2-6: Hybrid smart media router & HUD engine hot-switch', () {
    test('resolveSmartUseMedia3 unifies all Android media (incl. ASS) onto Media3 and keeps Desktop on libmpv', () {
      // 4K HDR movie with .ass sidecar uses Media3 + NextLib on Android TV.
      expect(
        resolveSmartUseMedia3(
          preference: PlayerEnginePreference.auto,
          isAndroidTv: true,
          isAndroid: true,
          fileName: '1917.2019.2160p.UHD.BluRay.HDR.10bit.HEVC.mkv',
          hasAssSidecar: true,
        ),
        isTrue,
      );
      // 1080p standard anime with .ass sidecar ALSO stays on Media3 + NextLib (libass 0.17.5).
      expect(
        resolveSmartUseMedia3(
          preference: PlayerEnginePreference.auto,
          isAndroidTv: true,
          isAndroid: true,
          fileName: 'Frieren.S01E01.1080p.WEB-DL.mkv',
          hasAssSidecar: true,
        ),
        isTrue,
      );
      // Android phone/tablet also unifies onto Media3 + NextLib even with legacy mediaKit pref.
      expect(
        resolveSmartUseMedia3(
          preference: PlayerEnginePreference.mediaKit,
          isAndroidTv: false,
          isAndroid: true,
          fileName: 'Documentary.1080p.mp4',
          hasAssSidecar: false,
        ),
        isTrue,
      );
      // Desktop (Linux/Windows/macOS) stays on libmpv.
      expect(
        resolveSmartUseMedia3(
          preference: PlayerEnginePreference.auto,
          isAndroidTv: false,
          isAndroid: false,
          fileName: '1917.2160p.HDR.mkv',
          hasAssSidecar: true,
        ),
        isFalse,
      );
      expect(
        resolveSmartUseMedia3(
          preference: PlayerEnginePreference.media3,
          isAndroidTv: false,
          isAndroid: false,
          fileName: 'Anime.1080p.mkv',
          hasAssSidecar: true,
        ),
        isTrue,
      );
    });

    testWidgets(
      'MediaPlayerPage hot-switches Media3 <-> libmpv preserving position',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final created = <_AuditFakePlayerBackend>[];
        final repo = FakeCoreRepository(
          tree: const <String, List<FileEntry>>{
            '/Movies/1917': <FileEntry>[
              FileEntry(
                name: '1917.2160p.HDR.10bit.mkv',
                path: '/Movies/1917/1917.2160p.HDR.10bit.mkv',
                isDir: false,
                size: 18000000000,
                modifiedAt: 1,
                fileType: FileType.video,
              ),
              FileEntry(
                name: '1917.2160p.HDR.10bit.ass',
                path: '/Movies/1917/1917.2160p.HDR.10bit.ass',
                isDir: false,
                size: 120000,
                modifiedAt: 1,
                fileType: FileType.text,
              ),
            ],
          },
        );
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  onboardingCompleted: true,
                ),
              ),
              nativeAndroidTvProvider.overrideWithValue(true),
              smartPlayerBackendFactoryProvider.overrideWithValue((useMedia3) {
                final b = _AuditFakePlayerBackend(
                  engineTag: useMedia3 ? 'media3' : 'libmpv',
                );
                created.add(b);
                return b;
              }),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Builder(
                builder: (context) {
                  return Consumer(
                    builder: (context, ref, _) {
                      final active = ref.watch(activeServerIdProvider);
                      if (active == null) {
                        Future<void>.microtask(
                          () => ref
                              .read(activeServerIdProvider.notifier)
                              .select('srv-openlist'),
                        );
                        return const SizedBox.shrink();
                      }
                      return const MediaPlayerPage(
                        remotePath: '/Movies/1917/1917.2160p.HDR.10bit.mkv',
                        displayName: '1917.2160p.HDR.10bit.mkv',
                      );
                    },
                  );
                },
              ),
            ),
          ),
        );
        // Pump enough for async _prepare() to finish while keeping the 3.2s HUD visible.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        // Initial smart choice for 4K HDR MKV on TV is Media3.
        expect(created.length, 1);
        expect(created.first.engineTag, 'media3');
        // Advance position to 22:15 before hot-switching.
        await created.first.seek(const Duration(minutes: 22, seconds: 15));
        await tester.pump();

        // Tap engine pill ('Media3') inside PlayerBottomDock to hot-switch to libmpv.
        final enginePill = find.descendant(
          of: find.byType(PlayerBottomDock),
          matching: find.text('Media3'),
        );
        expect(enginePill, findsOneWidget);
        await tester.ensureVisible(enginePill);
        await tester.tap(enginePill);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        expect(created.length, 2);
        expect(created.first.disposed, isTrue);
        expect(created.last.engineTag, 'libmpv');
        expect(
          created.last.seekCalls,
          contains(const Duration(minutes: 22, seconds: 15)),
        );
        expect(
          find.descendant(
            of: find.byType(PlayerBottomDock),
            matching: find.text('libmpv'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  // ── P2-7: Zero-download HTTP Range EPUB parser & reader page ───────────────
  group('P2-7: HTTP Range EPUB parser & EpubPreviewPage', () {
    test(
      'parses container.xml, content.opf, toc.ncx, and Chinese XHTML blocks',
      () {
        const container = '''
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''';
        final opfPath = parseContainerRootfile(container);
        expect(opfPath, 'OEBPS/content.opf');

        const opf = '''
<package version="2.0" xmlns="http://www.idpf.org/2007/opf">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>三体 &amp; 黑暗森林</dc:title>
    <dc:creator>刘慈欣</dc:creator>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>
''';
        const ncx = '''
<ncx><navMap>
  <navPoint id="p1"><navLabel><text>第一章 科学边界</text></navLabel><content src="Text/ch1.xhtml#top"/></navPoint>
  <navPoint id="p2"><navLabel><text>第二章 台球</text></navLabel><content src="Text/ch2.xhtml"/></navPoint>
</navMap></ncx>
''';
        final toc = parseTocTitles(ncx, 'OEBPS/toc.ncx');
        final book = parseOpfPackage(opf, opfPath!, tocTitles: toc);
        expect(book.title, '三体 & 黑暗森林');
        expect(book.author, '刘慈欣');
        expect(book.chapters.length, 2);
        expect(book.chapters[0].zipPath, 'OEBPS/Text/ch1.xhtml');
        expect(book.chapters[0].title, '第一章 科学边界');
        expect(book.chapters[1].title, '第二章 台球');

        const xhtml = '''
<html><head><style>p { color: red; }</style></head><body>
  <h1>第一章&nbsp;科学边界</h1>
  <p>汪淼觉得，来找他的这四个人是一个奇怪的组合&hellip;</p>
  <blockquote>&ldquo;物理学从来就没有存在过。&rdquo;</blockquote>
</body></html>
''';
        final blocks = parseXhtmlToBlocks(xhtml);
        expect(blocks.length, 3);
        expect(blocks[0].kind, EpubBlockKind.heading1);
        expect(blocks[0].text, '第一章 科学边界');
        expect(blocks[1].kind, EpubBlockKind.paragraph);
        expect(blocks[1].text, contains('奇怪的组合…'));
        expect(blocks[2].kind, EpubBlockKind.quote);
        expect(blocks[2].text, '“物理学从来就没有存在过。”');
      },
    );

    testWidgets(
      'EpubPreviewPage streams chapters, switches chapter, theme, and font size',
      (tester) async {
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        const remotePath = '/Books/sample.epub';
        repo.archiveEntries[remotePath] = const <ArchiveEntryInfo>[
          ArchiveEntryInfo(
            name: 'META-INF/container.xml',
            compressedSize: 120,
            uncompressedSize: 180,
            compressionMethod: 8,
            localHeaderOffset: 0,
            isDir: false,
          ),
          ArchiveEntryInfo(
            name: 'OEBPS/content.opf',
            compressedSize: 300,
            uncompressedSize: 500,
            compressionMethod: 8,
            localHeaderOffset: 200,
            isDir: false,
          ),
          ArchiveEntryInfo(
            name: 'OEBPS/ch1.xhtml',
            compressedSize: 200,
            uncompressedSize: 300,
            compressionMethod: 8,
            localHeaderOffset: 600,
            isDir: false,
          ),
          ArchiveEntryInfo(
            name: 'OEBPS/ch2.xhtml',
            compressedSize: 200,
            uncompressedSize: 300,
            compressionMethod: 8,
            localHeaderOffset: 900,
            isDir: false,
          ),
        ];
        repo.archiveEntryContents['META-INF/container.xml'] =
            Uint8List.fromList(
              utf8.encode(
                '<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
              ),
            );
        repo.archiveEntryContents['OEBPS/content.opf'] = Uint8List.fromList(
          utf8.encode('''
<package>
  <metadata><dc:title>流式电子书示例</dc:title><dc:creator>Orbis</dc:creator></metadata>
  <manifest>
    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="c1"/><itemref idref="c2"/></spine>
</package>'''),
        );
        repo.archiveEntryContents['OEBPS/ch1.xhtml'] = Uint8List.fromList(
          utf8.encode('<body><h1>序幕</h1><p>第一章节正文内容。</p></body>'),
        );
        repo.archiveEntryContents['OEBPS/ch2.xhtml'] = Uint8List.fromList(
          utf8.encode('<body><h1>终章</h1><p>第二章节正文内容。</p></body>'),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  onboardingCompleted: true,
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Consumer(
                builder: (context, ref, _) {
                  final active = ref.watch(activeServerIdProvider);
                  if (active == null) {
                    Future<void>.microtask(
                      () => ref
                          .read(activeServerIdProvider.notifier)
                          .select('srv-openlist'),
                    );
                    return const SizedBox.shrink();
                  }
                  return const EpubPreviewPage(
                    remotePath: remotePath,
                    displayName: 'sample.epub',
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('流式电子书示例'), findsOneWidget);
        expect(find.text('第一章节正文内容。'), findsOneWidget);
        expect(find.textContaining('第 1 / 2 章'), findsOneWidget);

        // Increase font size & cycle reader theme.
        await tester.tap(find.byIcon(Icons.text_increase_rounded));
        await tester.pumpAndSettle();
        expect(find.textContaining('20px'), findsOneWidget);

        await tester.tap(find.text('羊皮纸'));
        await tester.pumpAndSettle();
        expect(find.text('夜间'), findsOneWidget);

        // Advance to Chapter 2 and verify persisted reading progress.
        await tester.tap(find.text('下一章'));
        await tester.pumpAndSettle();
        expect(find.text('第二章节正文内容。'), findsOneWidget);
        final saved = await repo.getPlaybackProgress(
          serverId: 'srv-openlist',
          remotePath: remotePath,
        );
        expect(saved?.positionMs, 1);
        expect(saved?.durationMs, 2);
      },
    );
  });

  // ── P2-8: Cross-device config sync (redacted default + Keychain round-trip) ─
  group('P2-8: Cross-device config sync service & dialog', () {
    test('redacts passwords by default and imports with deduplication into Keychain', () async {
      final repo = FakeCoreRepository(servers: <ServerConfig>[]);
      addTearDown(repo.dispose);
      final secretStore = MemorySecretStore();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(secretStore),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(container.dispose);

      // Seed one site on source device.
      await container.read(serverListProvider.future);
      final saved = await container
          .read(serverListProvider.notifier)
          .save(
            const ServerConfig(
              id: '',
              name: 'Home NAS',
              serverType: ServerType.openList,
              baseUrl: 'https://nas.example.local:5244',
              username: 'alice',
              password: 'top-secret-password',
              rootPath: '/',
              allowInsecureTls: false,
              maxConcurrency: 4,
              createdAt: 1,
              updatedAt: 1,
            ),
          );

      // 1. Default export MUST NOT include passwords.
      final redactedJson = await ConfigSyncService.exportBundle(
        servers: <ServerConfig>[saved],
        secretStore: secretStore,
        settings: const AppSettingsState(themeMode: ThemeMode.dark),
      );
      expect(redactedJson.contains('top-secret-password'), isFalse);
      final parsedRedacted = jsonDecode(redactedJson) as Map<String, dynamic>;
      expect(parsedRedacted['includePasswords'], isFalse);
      expect(
        ((parsedRedacted['servers'] as List).first as Map)['password'],
        '',
      );

      // 2. Explicit includePasswords export round-trips into a fresh device Keychain.
      final fullJson = await ConfigSyncService.exportBundle(
        servers: <ServerConfig>[saved],
        secretStore: secretStore,
        settings: const AppSettingsState(themeMode: ThemeMode.dark),
        includePasswords: true,
      );
      expect(fullJson.contains('top-secret-password'), isTrue);

      final dstRepo = FakeCoreRepository(servers: <ServerConfig>[]);
      addTearDown(dstRepo.dispose);
      final dstSecret = MemorySecretStore();
      final dstContainer = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(dstRepo),
          secretStoreProvider.overrideWithValue(dstSecret),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
        ],
      );
      addTearDown(dstContainer.dispose);
      await dstContainer.read(serverListProvider.future);

      final res1 = await ConfigSyncService.importBundle(
        fullJson,
        existingServers: const <ServerConfig>[],
        secretStore: dstSecret,
        serverListNotifier: dstContainer.read(serverListProvider.notifier),
        settingsNotifier: dstContainer.read(appSettingsProvider.notifier),
      );
      expect(res1.added, 1);
      expect(res1.updated, 0);
      expect(res1.settingsApplied, isTrue);
      expect(dstContainer.read(appSettingsProvider).themeMode, ThemeMode.dark);

      final dstServers = dstContainer.read(serverListProvider).value!;
      expect(dstServers.length, 1);
      // Password written to Keychain & Rust RAM, scrubbed from SQLite!
      expect(
        await dstSecret.readPassword(dstServers.first.id),
        'top-secret-password',
      );
      expect(dstServers.first.password, '');

      // 3. Re-importing redacted bundle updates metadata without wiping Keychain password.
      final res2 = await ConfigSyncService.importBundle(
        redactedJson,
        existingServers: dstServers,
        secretStore: dstSecret,
        serverListNotifier: dstContainer.read(serverListProvider.notifier),
      );
      expect(res2.added, 0);
      expect(res2.updated, 1);
      expect(
        await dstSecret.readPassword(dstServers.first.id),
        'top-secret-password',
      );
    });

    testWidgets(
      'ConfigSyncDialog renders ScannableQrCode when payload <= 1800 bytes',
      (tester) async {
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const Scaffold(body: ConfigSyncDialog()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ScannableQrCode), findsOneWidget);
        expect(find.textContaining('包含站点密码（默认关闭）'), findsOneWidget);
      },
    );
  });

  // ── P2-9: Debounced ±10s seek preview bar & active sheet autofocus ─────────
  group('P2-9: TV debounced ±10s seek preview & sheet autofocus', () {
    testWidgets(
      'rapid ArrowRight presses batch into 1 seek with +30s preview bar',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final backend = _AuditFakePlayerBackend(
          engineTag: 'libmpv',
          initialStatus: const PlaybackStatus(
            state: PlaybackState.idle,
            position: Duration(minutes: 10),
            duration: Duration(minutes: 60),
          ),
        );
        final repo = FakeCoreRepository();
        addTearDown(repo.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRepositoryProvider.overrideWithValue(repo),
              secretStoreProvider.overrideWithValue(MemorySecretStore()),
              settingsStorageProvider.overrideWithValue(
                MemorySettingsStorage(),
              ),
              initialAppSettingsProvider.overrideWithValue(
                const AppSettingsState(
                  languagePreference: AppLanguagePreference.zh,
                  onboardingCompleted: true,
                ),
              ),
              playerBackendFactoryProvider.overrideWithValue(() => backend),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: Consumer(
                builder: (context, ref, _) {
                  final active = ref.watch(activeServerIdProvider);
                  if (active == null) {
                    Future<void>.microtask(
                      () => ref
                          .read(activeServerIdProvider.notifier)
                          .select('srv-openlist'),
                    );
                    return const SizedBox.shrink();
                  }
                  return const MediaPlayerPage(
                    remotePath: '/Movies/demo.mkv',
                    displayName: 'demo.mkv',
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        backend.seekCalls.clear();
        // Press ArrowRight 3 times rapidly (100ms apart < 450ms debounce).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 100));

        // Preview bar shows accumulated +30s and zero seeks have fired yet!
        expect(find.byType(PlayerSeekPreviewBar), findsOneWidget);
        expect(find.text('+30s'), findsOneWidget);
        expect(backend.seekCalls, isEmpty);

        // After 450ms debounce elapses, exactly ONE batched seek fires to 10:30!
        await tester.pump(const Duration(milliseconds: 500));
        expect(backend.seekCalls.length, 1);
        expect(
          backend.seekCalls.single,
          const Duration(minutes: 10, seconds: 30),
        );
        expect(find.byType(PlayerSeekPreviewBar), findsNothing);
      },
    );

    testWidgets(
      'audio & subtitle sheets autofocus the currently active track',
      (tester) async {
        final backend = _AuditFakePlayerBackend(engineTag: 'media3');
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    ElevatedButton(
                      onPressed: () => showPlayerAudioSheet(
                        context: context,
                        strings: l10nForLocale(const Locale('zh')),
                        backend: backend,
                        status: backend.status,
                        onShowHud: (_) {},
                      ),
                      child: const Text('OpenAudio'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OpenAudio'));
        await tester.pumpAndSettle();

        final surfaces = tester
            .widgetList<TvFocusableSurface>(find.byType(TvFocusableSurface))
            .toList();
        expect(surfaces.length, 2);
        expect(surfaces[0].autofocus, isFalse);
        expect(surfaces[1].autofocus, isTrue);
      },
    );
  });
}
