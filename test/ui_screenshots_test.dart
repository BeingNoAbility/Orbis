import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/onboarding/onboarding_wizard_page.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/features/preview/player_providers.dart';

class _PreviewFakePlayerBackend implements PlayerBackend {
  final StreamController<PlaybackStatus> _controller =
      StreamController<PlaybackStatus>.broadcast();
  PlaybackStatus _status = const PlaybackStatus(
    state: PlaybackState.playing,
    position: Duration(minutes: 14, seconds: 25),
    duration: Duration(hours: 1, minutes: 52, seconds: 10),
    hardwareDecode: true,
    audioTracks: <MediaTrackInfo>[
      MediaTrackInfo(id: '1', title: 'Japanese', language: 'ja', codec: 'aac'),
      MediaTrackInfo(id: '2', title: 'Chinese', language: 'zh', codec: 'ac3'),
    ],
    activeAudioTrackId: '1',
    subtitleTracks: <MediaTrackInfo>[
      MediaTrackInfo(id: '1', title: '简体中文', language: 'zh', codec: 'ass'),
    ],
    activeSubtitleTrackId: '1',
  );

  @override
  Stream<PlaybackStatus> get statusStream => _controller.stream;

  @override
  PlaybackStatus get status => _status;

  @override
  Future<void> open(
    String url, {
    bool autoPlay = true,
    Duration? startPosition,
  }) async {
    _controller.add(_status);
  }

  @override
  Future<void> play() async {
    _status = _status.copyWith(state: PlaybackState.playing);
    _controller.add(_status);
  }

  @override
  Future<void> pause() async {
    _status = _status.copyWith(state: PlaybackState.paused);
    _controller.add(_status);
  }

  @override
  Future<void> seek(Duration position) async {
    _status = _status.copyWith(position: position);
    _controller.add(_status);
  }

  @override
  Future<void> setHardwareDecode({required bool enabled}) async {
    _status = _status.copyWith(hardwareDecode: enabled);
    _controller.add(_status);
  }

  @override
  Future<void> setRate(double rate) async {
    _status = _status.copyWith(rate: rate);
    _controller.add(_status);
  }

  @override
  Future<void> setVolume(double volume) async {
    _status = _status.copyWith(volume: volume);
    _controller.add(_status);
  }

  @override
  Future<void> setAudioTrack(String trackId) async {
    _status = _status.copyWith(activeAudioTrackId: trackId);
    _controller.add(_status);
  }

  @override
  Future<void> setSubtitleTrack(String? trackId) async {
    _status = _status.copyWith(
      activeSubtitleTrackId: trackId,
      clearSubtitleTrack: trackId == null,
    );
    _controller.add(_status);
  }

  @override
  Future<void> loadExternalSubtitle(
    String uri, {
    String? title,
    String? language,
  }) async {
    _status = _status.copyWith(activeSubtitleTrackId: uri);
    _controller.add(_status);
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    _status = _status.copyWith(subtitleDelay: delay);
    _controller.add(_status);
  }

  @override
  Future<void> setFitMode(VideoFitMode mode) async {
    _status = _status.copyWith(fitMode: mode);
    _controller.add(_status);
  }

  @override
  Future<void> dispose() => _controller.close();
}

Future<void> _loadRealFonts() async {
  final home = Platform.environment['HOME'] ?? '/home/agent';
  final candidates = <String>[
    '$home/develop/flutter/bin/cache/artifacts/material_fonts',
    '$home/flutter/bin/cache/artifacts/material_fonts',
  ];
  final fontDir = candidates.firstWhere(
    (dir) => Directory(dir).existsSync(),
    orElse: () => candidates.first,
  );

  // Load the app's bundled primary Latin font (`OrbisRounded` = Nunito Variable)
  // so Flutter widget tests render real glyphs instead of the Ahem test font.
  final orbisRoundedFile = File('assets/fonts/Nunito-Variable.ttf');
  if (orbisRoundedFile.existsSync()) {
    final bytes = await orbisRoundedFile.readAsBytes();
    final orbisRounded = FontLoader('OrbisRounded')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await orbisRounded.load();
  }

  final roboto = FontLoader('Roboto');
  for (final name in <String>[
    'Roboto-Regular.ttf',
    'Roboto-Medium.ttf',
    'Roboto-Bold.ttf',
  ]) {
    final file = File('$fontDir/$name');
    if (file.existsSync()) {
      final bytes = await file.readAsBytes();
      roboto.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    }
  }
  await roboto.load();

  // Register every CJK fallback family in `AppTheme.roundedFontFallback` so
  // `flutter_tester` never resolves an unregistered name (like `PingFang SC`)
  // to the built-in Ahem test font (which renders boxes for CJK chars like
  // 一/中/文/本/正/确/当).
  final droidCjk = File(
    '/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf',
  );
  if (droidCjk.existsSync()) {
    final bytes = await droidCjk.readAsBytes();
    for (final family in const <String>[
      'PingFang SC',
      'HarmonyOS Sans SC',
      'MiSans',
      'Microsoft YaHei UI',
      'Noto Sans CJK SC',
      'Source Han Sans SC',
      'OrbisCjkFallback',
    ]) {
      final loader = FontLoader(family)
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
    }
  }

  // Load DejaVuSans into `'Segoe UI'` & `'sans-serif'` (remaining fallback
  // entries in `AppTheme.roundedFontFallback`) to cover symbols like ← → ⋮.
  final dejavu = File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf');
  if (dejavu.existsSync()) {
    final bytes = await dejavu.readAsBytes();
    for (final family in const <String>['Segoe UI', 'sans-serif']) {
      final loader = FontLoader(family)
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
    }
  }

  final iconsFile = File('$fontDir/MaterialIcons-Regular.otf');
  if (iconsFile.existsSync()) {
    final iconBytes = await iconsFile.readAsBytes();
    final icons = FontLoader('MaterialIcons')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(iconBytes)));
    await icons.load();
  }
}

Future<void> _capturePng(
  WidgetTester tester,
  GlobalKey boundaryKey,
  String outDir,
  String filename,
) async {
  await tester.binding.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.0);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final dir = Directory(outDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    await File('$outDir/$filename')
        .writeAsBytes(byteData!.buffer.asUint8List());
  });
}

FakeCoreRepository _richRepository() {
  final repo = FakeCoreRepository();
  repo.seedTransfers(<TransferTask>[
    const TransferTask(
      id: 't-1',
      serverId: 'srv-openlist',
      direction: TransferDirection.download,
      remotePath: '/Movies/Interstellar.2014.2160p.Remux.mkv',
      localPath: '/Downloads/Interstellar.mkv',
      fileName: 'Interstellar.2014.2160p.Remux.mkv',
      totalBytes: 64 * 1024 * 1024 * 1024,
      transferredBytes: 42 * 1024 * 1024 * 1024,
      status: TransferStatus.running,
      errorMessage: null,
      etag: '"etag-1"',
      createdAt: 1000,
      updatedAt: 2000,
    ),
    const TransferTask(
      id: 't-2',
      serverId: 'srv-openlist',
      direction: TransferDirection.download,
      remotePath: '/Music/DaftPunk_RAM_FLAC.zip',
      localPath: '/Downloads/DaftPunk_RAM_FLAC.zip',
      fileName: 'DaftPunk_RAM_FLAC.zip',
      totalBytes: 980 * 1024 * 1024,
      transferredBytes: 980 * 1024 * 1024,
      status: TransferStatus.completed,
      errorMessage: null,
      etag: '"etag-2"',
      createdAt: 900,
      updatedAt: 1500,
    ),
    const TransferTask(
      id: 't-3',
      serverId: 'srv-openlist',
      direction: TransferDirection.download,
      remotePath: '/Archive/Backup_2026.tar.gz',
      localPath: '/Downloads/Backup_2026.tar.gz',
      fileName: 'Backup_2026.tar.gz',
      totalBytes: 2 * 1024 * 1024 * 1024,
      transferredBytes: 410 * 1024 * 1024,
      status: TransferStatus.paused,
      errorMessage: null,
      etag: '"etag-3"',
      createdAt: 800,
      updatedAt: 1200,
    ),
  ]);
  return repo;
}

void main() {
  final outDir = Platform.environment['ORBIS_SCREENSHOT_DIR'];

  testWidgets('captures Orbis UI gallery when ORBIS_SCREENSHOT_DIR is set', (
    tester,
  ) async {
    if (outDir == null || outDir.isEmpty) {
      return;
    }

    await tester.binding.runAsync(_loadRealFonts);

    final repo = _richRepository();
    final vault = MemorySecretStore();

    Future<void> renderScreen({
      required String filename,
      required Size size,
      required ThemeData theme,
      required Widget child,
      Future<void> Function(ProviderContainer container)? afterPump,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;

      final key = GlobalKey();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(vault),
          playerBackendFactoryProvider.overrideWithValue(
            () => _PreviewFakePlayerBackend(),
          ),
        ],
      );
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: theme.copyWith(
                textTheme: theme.textTheme.apply(
                  fontFamilyFallback: const <String>['OrbisCjkFallback'],
                ),
              ),
              home: child,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Allow bundled PNG brand logo asset to finish async decode before capture.
      await tester.binding.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      if (afterPump != null) {
        await afterPump(container);
        await tester.pumpAndSettle();
      }
      await _capturePng(tester, key, outDir, filename);
      container.dispose();
    }

    // 0a. Desktop Onboarding Wizard Step 0 (Light)
    await renderScreen(
      filename: '00a_desktop_onboarding_step0_light.png',
      size: const Size(1280, 768),
      theme: AppTheme.light(),
      child: ProviderScope(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(vault),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
        ],
        child: const OnboardingWizardPage(),
      ),
    );

    // 0b. Desktop Onboarding Wizard Step 1 (Connect Server Form - Dark)
    await renderScreen(
      filename: '00b_desktop_onboarding_step1_dark.png',
      size: const Size(1280, 768),
      theme: AppTheme.dark(),
      child: ProviderScope(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(vault),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.desktop),
        ],
        child: const OnboardingWizardPage(),
      ),
      afterPump: (_) async {
        final nextEn = find.text('Next: Connect Server');
        final nextZh = find.text('下一步：连接站点');
        await tester.tap(nextEn.evaluate().isNotEmpty ? nextEn : nextZh);
        await tester.pumpAndSettle();
        final fields = find.byType(TextField);
        await tester.enterText(fields.at(1), 'https://nas.example.com/dav');
        await tester.pumpAndSettle();
      },
    );

    // 0c. Mobile Onboarding Wizard Step 0 (Light)
    await renderScreen(
      filename: '00c_mobile_onboarding_step0.png',
      size: const Size(390, 844),
      theme: AppTheme.light(),
      child: ProviderScope(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(vault),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.mobile),
        ],
        child: const OnboardingWizardPage(),
      ),
    );

    // 0d. Mobile Onboarding Wizard Step 1 (Connect Server Form)
    await renderScreen(
      filename: '00d_mobile_onboarding_step1.png',
      size: const Size(390, 844),
      theme: AppTheme.light(),
      child: ProviderScope(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(vault),
          settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
          formFactorOverrideProvider.overrideWithValue(AppFormFactor.mobile),
        ],
        child: const OnboardingWizardPage(),
      ),
      afterPump: (_) async {
        final nextEn = find.text('Next: Connect Server');
        final nextZh = find.text('下一步：连接站点');
        await tester.tap(nextEn.evaluate().isNotEmpty ? nextEn : nextZh);
        await tester.pumpAndSettle();
      },
    );

    // 1. Desktop Browser (Light)
    await renderScreen(
      filename: '01_desktop_browser_light.png',
      size: const Size(1280, 800),
      theme: AppTheme.light(),
      child: DesktopShell(onOpenEntry: (_) {}),
    );

    // 2. Desktop Browser + Multi-select + Transfers Drawer
    await renderScreen(
      filename: '01b_desktop_grid_inspector.png',
      size: const Size(1280, 800),
      theme: AppTheme.light(),
      child: DesktopShell(onOpenEntry: (_) {}),
      afterPump: (_) async {
        await tester.tap(find.byTooltip('Switch to thumbnail grid'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Inspector pane'));
        await tester.pumpAndSettle();
      },
    );

    await renderScreen(
      filename: '02_desktop_multiselect_transfers.png',
      size: const Size(1280, 800),
      theme: AppTheme.light(),
      child: DesktopShell(onOpenEntry: (_) {}),
      afterPump: (container) async {
        container.read(transferDrawerProvider.notifier).setOpen(true);
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      },
    );

    // 3. Desktop Browser (Dark)
    await renderScreen(
      filename: '03_desktop_browser_dark.png',
      size: const Size(1280, 800),
      theme: AppTheme.dark(),
      child: DesktopShell(onOpenEntry: (_) {}),
    );

    // 4. Mobile Browser
    await renderScreen(
      filename: '04_mobile_browser.png',
      size: const Size(390, 844),
      theme: AppTheme.light(),
      child: MobileShell(onOpenEntry: (_) {}),
    );

    // 5. Mobile Transfers Tab
    await renderScreen(
      filename: '05_mobile_transfers.png',
      size: const Size(390, 844),
      theme: AppTheme.light(),
      child: MobileShell(onOpenEntry: (_) {}),
      afterPump: (_) async {
        await tester.tap(find.text('Transfers').last);
      },
    );

    // 6. Android TV Shell Grid
    await renderScreen(
      filename: '06_tv_shell_grid.png',
      size: const Size(1920, 1080),
      theme: AppTheme.dark(),
      child: TvShell(onOpenEntry: (_) {}),
    );

    // 7. Android TV LAN QR Pairing Dialog
    await renderScreen(
      filename: '07_tv_qr_pairing_dialog.png',
      size: const Size(1920, 1080),
      theme: AppTheme.dark(),
      child: TvShell(onOpenEntry: (_) {}),
      afterPump: (_) async {
        await tester.tap(find.text('Scan to pair'));
      },
    );

    // 8. Add/Edit Site Dialog
    await renderScreen(
      filename: '08_server_form_dialog.png',
      size: const Size(1280, 800),
      theme: AppTheme.light(),
      child: DesktopShell(onOpenEntry: (_) {}),
      afterPump: (_) async {
        await tester.tap(find.text('Add site'));
      },
    );

    // 9. Media Player Page
    await renderScreen(
      filename: '09_media_player_page.png',
      size: const Size(1280, 800),
      theme: AppTheme.dark(),
      child: const MediaPlayerPage(
        remotePath: '/Movies/Interstellar.2014.2160p.Remux.mkv',
        displayName: 'Interstellar.2014.2160p.Remux.mkv',
      ),
    );

    // 10. Settings Page (Keychain + Media3/libmpv Engine Selector)
    await renderScreen(
      filename: '10_settings_page.png',
      size: const Size(1280, 800),
      theme: AppTheme.light(),
      child: const SettingsPage(),
    );

    // 11. ZIP/CBZ Online HTTP Range Archive Peeker
    await renderScreen(
      filename: '11_archive_preview_page.png',
      size: const Size(1280, 800),
      theme: AppTheme.light(),
      child: const ArchivePreviewPage(
        archiveName: 'OnePiece_Vol01_HD.cbz',
        totalArchiveBytes: 248 * 1024 * 1024,
        entries: <ArchiveItemView>[
          ArchiveItemView(
            name: 'chapter01/',
            isDir: true,
            compressedSize: 0,
            uncompressedSize: 0,
            compressionMethod: 0,
          ),
          ArchiveItemView(
            name: 'chapter01/001_cover.jpg',
            isDir: false,
            compressedSize: 1840000,
            uncompressedSize: 1840000,
            compressionMethod: 0,
          ),
          ArchiveItemView(
            name: 'chapter01/002_spread.webp',
            isDir: false,
            compressedSize: 2150000,
            uncompressedSize: 2150000,
            compressionMethod: 0,
          ),
          ArchiveItemView(
            name: 'chapter01/metadata.xml',
            isDir: false,
            compressedSize: 820,
            uncompressedSize: 3420,
            compressionMethod: 8,
          ),
        ],
      ),
    );

    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final docsOutDir = Platform.environment['ORBIS_DOCS_SCREENSHOT_DIR'];

  testWidgets(
    'captures README docs/screenshots gallery when ORBIS_DOCS_SCREENSHOT_DIR is set',
    (tester) async {
      if (docsOutDir == null || docsOutDir.isEmpty) {
        return;
      }

      await tester.binding.runAsync(_loadRealFonts);

      final repo = FakeCoreRepository(
        servers: const <ServerConfig>[
          ServerConfig(
            id: 'srv-nas',
            name: '家庭 NAS',
            serverType: ServerType.openList,
            baseUrl: 'https://nas.example.com',
            username: 'media',
            password: 'redacted',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1700000000000,
            updatedAt: 1700000000000,
          ),
          ServerConfig(
            id: 'srv-dav',
            name: '私有云 WebDAV',
            serverType: ServerType.webDav,
            baseUrl: 'https://cloud.example.com/dav',
            username: 'user',
            password: 'redacted',
            rootPath: '/',
            allowInsecureTls: false,
            maxConcurrency: 4,
            createdAt: 1700000000000,
            updatedAt: 1700000000000,
          ),
        ],
        tree: const <String, List<FileEntry>>{
          '/': <FileEntry>[
            FileEntry(
              name: '电影',
              path: '/电影',
              isDir: true,
              size: 0,
              modifiedAt: 1765000000,
              fileType: FileType.directory,
            ),
            FileEntry(
              name: '剧集',
              path: '/剧集',
              isDir: true,
              size: 0,
              modifiedAt: 1764900000,
              fileType: FileType.directory,
            ),
            FileEntry(
              name: '动画',
              path: '/动画',
              isDir: true,
              size: 0,
              modifiedAt: 1764800000,
              fileType: FileType.directory,
            ),
            FileEntry(
              name: '无损音乐',
              path: '/无损音乐',
              isDir: true,
              size: 0,
              modifiedAt: 1764700000,
              fileType: FileType.directory,
            ),
            FileEntry(
              name: 'Interstellar.2014.2160p.UHD.HDR10.mkv',
              path: '/Interstellar.2014.2160p.UHD.HDR10.mkv',
              isDir: false,
              size: 28 * 1024 * 1024 * 1024,
              modifiedAt: 1764600000,
              fileType: FileType.video,
            ),
            FileEntry(
              name: 'Dune.Part.Two.2024.2160p.TrueHD.mkv',
              path: '/Dune.Part.Two.2024.2160p.TrueHD.mkv',
              isDir: false,
              size: 24 * 1024 * 1024 * 1024,
              modifiedAt: 1764500000,
              fileType: FileType.video,
            ),
            FileEntry(
              name: 'Architecture_Notes.pdf',
              path: '/Architecture_Notes.pdf',
              isDir: false,
              size: 14 * 1024 * 1024,
              modifiedAt: 1764400000,
              fileType: FileType.pdf,
            ),
            FileEntry(
              name: 'Manga_Vol01.cbz',
              path: '/Manga_Vol01.cbz',
              isDir: false,
              size: 215 * 1024 * 1024,
              modifiedAt: 1764300000,
              fileType: FileType.archive,
            ),
            FileEntry(
              name: 'OST_Suite.flac',
              path: '/OST_Suite.flac',
              isDir: false,
              size: 48 * 1024 * 1024,
              modifiedAt: 1764200000,
              fileType: FileType.audio,
            ),
          ],
        },
      );
      repo.seedTransfers(const <TransferTask>[
        TransferTask(
          id: 't-1',
          serverId: 'srv-nas',
          direction: TransferDirection.download,
          remotePath: '/Interstellar.2014.2160p.UHD.HDR10.mkv',
          localPath: '/Downloads/Interstellar.mkv',
          fileName: 'Interstellar.2014.2160p.UHD.HDR10.mkv',
          totalBytes: 28 * 1024 * 1024 * 1024,
          transferredBytes: 19 * 1024 * 1024 * 1024,
          status: TransferStatus.running,
          errorMessage: null,
          etag: '"etag-1"',
          createdAt: 1000,
          updatedAt: 2000,
        ),
        TransferTask(
          id: 't-2',
          serverId: 'srv-nas',
          direction: TransferDirection.upload,
          remotePath: '/Manga_Vol01.cbz',
          localPath: '/Uploads/Manga_Vol01.cbz',
          fileName: 'Manga_Vol01.cbz',
          totalBytes: 215 * 1024 * 1024,
          transferredBytes: 215 * 1024 * 1024,
          status: TransferStatus.completed,
          errorMessage: null,
          etag: '"etag-2"',
          createdAt: 900,
          updatedAt: 1500,
        ),
      ]);
      await repo.savePlaybackProgress(
        PlaybackProgress(
          serverId: 'srv-nas',
          remotePath: '/Interstellar.2014.2160p.UHD.HDR10.mkv',
          positionMs: 38 * 60 * 1000 + 24 * 1000,
          durationMs: 169 * 60 * 1000,
          updatedAt: 1765000100000,
        ),
      );
      await repo.savePlaybackProgress(
        PlaybackProgress(
          serverId: 'srv-nas',
          remotePath: '/Dune.Part.Two.2024.2160p.TrueHD.mkv',
          positionMs: 52 * 60 * 1000 + 10 * 1000,
          durationMs: 166 * 60 * 1000,
          updatedAt: 1765000050000,
        ),
      );

      final vault = MemorySecretStore();

      Future<void> captureDoc({
        required String filename,
        required Size size,
        required ThemeData theme,
        required AppFormFactor formFactor,
        required TargetPlatform platform,
        required Widget child,
        Future<void> Function(ProviderContainer container)? afterPump,
      }) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        final key = GlobalKey();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(vault),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            initialAppSettingsProvider.overrideWithValue(
              const AppSettingsState(
                languagePreference: AppLanguagePreference.zh,
                themeMode: ThemeMode.system,
                tempCacheDir: '~/.cache/orbis',
                externalPlayerSyncProgress: true,
              ),
            ),
            formFactorOverrideProvider.overrideWithValue(formFactor),
            platformCapabilitiesOverrideProvider.overrideWithValue(
              PlatformCapabilities.resolve(
                formFactor: formFactor,
                platform: platform,
              ),
            ),
            playerBackendFactoryProvider.overrideWithValue(
              () => _PreviewFakePlayerBackend(),
            ),
          ],
        );
        container.read(activeServerIdProvider.notifier).select('srv-nas');

        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: theme.copyWith(platform: platform),
                home: child,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.binding.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();
        if (afterPump != null) {
          await afterPump(container);
          await tester.pumpAndSettle();
        }
        await _capturePng(tester, key, docsOutDir, filename);
        container.dispose();
      }

      await captureDoc(
        filename: 'desktop_browser_light.png',
        size: const Size(1360, 840),
        theme: AppTheme.light(),
        formFactor: AppFormFactor.desktop,
        platform: TargetPlatform.linux,
        child: DesktopShell(onOpenEntry: (_) {}),
      );

      await captureDoc(
        filename: 'desktop_browser_dark.png',
        size: const Size(1360, 840),
        theme: AppTheme.dark(),
        formFactor: AppFormFactor.desktop,
        platform: TargetPlatform.linux,
        child: DesktopShell(onOpenEntry: (_) {}),
        afterPump: (container) async {
          container.read(transferDrawerProvider.notifier).setOpen(true);
        },
      );

      await captureDoc(
        filename: 'desktop_settings.png',
        size: const Size(1280, 860),
        theme: AppTheme.light(),
        formFactor: AppFormFactor.desktop,
        platform: TargetPlatform.linux,
        child: const SettingsPage(),
      );

      await captureDoc(
        filename: 'mobile_browser.png',
        size: const Size(412, 915),
        theme: AppTheme.light(),
        formFactor: AppFormFactor.mobile,
        platform: TargetPlatform.android,
        child: MobileShell(onOpenEntry: (_) {}),
      );

      await captureDoc(
        filename: 'mobile_settings.png',
        size: const Size(412, 915),
        theme: AppTheme.light(),
        formFactor: AppFormFactor.mobile,
        platform: TargetPlatform.android,
        child: const SettingsPage(),
      );

      await captureDoc(
        filename: 'tv_cinema.png',
        size: const Size(1920, 1080),
        theme: AppTheme.dark(),
        formFactor: AppFormFactor.tv,
        platform: TargetPlatform.android,
        child: TvShell(onOpenEntry: (_) {}),
      );

      await captureDoc(
        filename: 'tv_settings.png',
        size: const Size(1920, 1080),
        theme: AppTheme.dark(),
        formFactor: AppFormFactor.tv,
        platform: TargetPlatform.android,
        child: const SettingsPage(),
      );

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
  );
}
