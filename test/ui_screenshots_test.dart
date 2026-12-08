import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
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

  for (final cjkPath in <String>[
    '/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
  ]) {
    final cjk = File(cjkPath);
    if (cjk.existsSync()) {
      final bytes = await cjk.readAsBytes();
      final loader = FontLoader('OrbisCjkFallback')
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
      break;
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
}
