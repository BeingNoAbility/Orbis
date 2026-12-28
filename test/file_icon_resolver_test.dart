import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:orbis/features/browser/shells/tv/tv_shell_widgets.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_icon_resolver.dart';
import 'package:orbis/features/browser/widgets/orbis_conflict_dialog.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/file_info_preview_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

void main() {
  group('resolveFileIcon contract', () {
    test('keeps .ts as Video while mapping .tsx/.mts/.cts to Code', () {
      final ts = resolveFileIcon(fileType: FileType.video, fileName: 'clip.ts');
      expect(ts.category, FileIconCategory.video);
      expect(ts.icon, Icons.movie_outlined);

      for (final name in <String>['App.tsx', 'mod.mts', 'cjs.cts']) {
        final spec = resolveFileIcon(fileType: FileType.other, fileName: name);
        expect(spec.category, FileIconCategory.code, reason: name);
        expect(spec.icon, Icons.code_rounded, reason: name);
      }
    });

    test('resolves special filenames and compound .tar.* archives', () {
      expect(
        resolveFileIcon(
          fileType: FileType.other,
          fileName: 'Dockerfile',
        ).category,
        FileIconCategory.code,
      );
      expect(
        resolveFileIcon(
          fileType: FileType.other,
          fileName: 'Makefile',
        ).category,
        FileIconCategory.code,
      );
      expect(
        resolveFileIcon(
          fileType: FileType.other,
          fileName: 'Cargo.toml',
        ).category,
        FileIconCategory.settings,
      );
      expect(
        resolveFileIcon(
          fileType: FileType.other,
          fileName: 'pubspec.yaml',
        ).category,
        FileIconCategory.settings,
      );
      expect(
        resolveFileIcon(
          fileType: FileType.other,
          fileName: '.gitignore',
        ).category,
        FileIconCategory.settings,
      );
      expect(
        resolveFileIcon(fileType: FileType.other, fileName: '.bashrc').category,
        FileIconCategory.shell,
      );
      expect(
        resolveFileIcon(
          fileType: FileType.other,
          fileName: 'README.md',
        ).category,
        FileIconCategory.markdown,
      );
      expect(
        resolveFileIcon(fileType: FileType.other, fileName: 'LICENSE').category,
        FileIconCategory.text,
      );

      for (final tarName in <String>[
        'backup.tar.gz',
        'release.tar.xz',
        'logs.tar.bz2',
        'snap.tar.zst',
        'fast.tar.lz4',
      ]) {
        final spec = resolveFileIcon(
          fileType: FileType.other,
          fileName: tarName,
        );
        expect(spec.category, FileIconCategory.archive, reason: tarName);
        expect(spec.icon, Icons.folder_zip_outlined, reason: tarName);
      }
    });

    test('maps rich file categories distinctly across extensions', () {
      const cases = <String, (FileIconCategory, IconData)>{
        'report.docx': (FileIconCategory.document, Icons.article_outlined),
        'budget.xlsx': (
          FileIconCategory.spreadsheet,
          Icons.table_chart_outlined,
        ),
        'deck.pptx': (FileIconCategory.presentation, Icons.slideshow_outlined),
        'app.apk': (FileIconCategory.androidPackage, Icons.android_rounded),
        'setup.dmg': (
          FileIconCategory.installer,
          Icons.install_desktop_outlined,
        ),
        'tool.exe': (FileIconCategory.executable, Icons.memory_rounded),
        'ubuntu.iso': (FileIconCategory.diskImage, Icons.album_outlined),
        'orbis.sqlite': (FileIconCategory.database, Icons.storage_rounded),
        'nunito.ttf': (FileIconCategory.font, Icons.font_download_outlined),
        'cert.pem': (
          FileIconCategory.certificate,
          Icons.verified_user_outlined,
        ),
        'linux.torrent': (FileIconCategory.torrent, Icons.hub_outlined),
        'logo.svg': (FileIconCategory.vectorDesign, Icons.draw_outlined),
        'mesh.glb': (FileIconCategory.model3d, Icons.view_in_ar_outlined),
        'vol1.cbz': (FileIconCategory.comic, Icons.auto_stories_outlined),
        'novel.epub': (FileIconCategory.ebook, Icons.menu_book_outlined),
        'subs.ass': (FileIconCategory.subtitle, Icons.subtitles_outlined),
        'server.log': (FileIconCategory.log, Icons.receipt_long_outlined),
        'config.json': (FileIconCategory.dataConfig, Icons.data_object_rounded),
        'deploy.sh': (FileIconCategory.shell, Icons.terminal_rounded),
      };
      for (final entry in cases.entries) {
        final spec = resolveFileIcon(
          fileType: FileType.other,
          fileName: entry.key,
        );
        expect(spec.category, entry.value.$1, reason: entry.key);
        expect(spec.icon, entry.value.$2, reason: entry.key);
      }
    });

    test('always resolves directories as folder and uses dark contrast token for archives', () {
      final dirWithExt = resolveFileIcon(
        fileType: FileType.other,
        fileName: 'movies.mp4',
        isDir: true,
      );
      expect(dirWithExt.category, FileIconCategory.folder);

      final lightScheme = ColorScheme.fromSeed(
        seedColor: OrbisPalettes.brandSeed,
        brightness: Brightness.light,
      );
      final darkScheme = ColorScheme.fromSeed(
        seedColor: OrbisPalettes.brandSeed,
        brightness: Brightness.dark,
      );
      final archive = resolveFileIcon(
        fileType: FileType.archive,
        fileName: 'data.zip',
      );
      expect(archive.resolveColor(lightScheme), FileIconPalette.slateLight);
      expect(archive.resolveColor(darkScheme), FileIconPalette.slateDark);
      expect(
        archive.resolveColor(lightScheme, darkSurface: true),
        FileIconPalette.slateDark,
      );
      expect(archive.resolveColor(darkScheme), isNot(MicaPalette.lightOutline));
    });

    test('extractFileExtensionLabel returns clean uppercase ASCII tags', () {
      expect(extractFileExtensionLabel('app-release.apk'), 'APK');
      expect(extractFileExtensionLabel('/dir/budget.xlsx'), 'XLSX');
      expect(extractFileExtensionLabel('README'), isNull);
      expect(extractFileExtensionLabel('.gitignore'), isNull);
      expect(extractFileExtensionLabel('file.toolongextension'), isNull);
    });
  });

  group('File icon surface wiring widget tests', () {
    testWidgets(
      'ArchivePreviewPage uses rich icons instead of hardcoded text icon',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ArchivePreviewPage(
              archiveName: 'bundle.zip',
              totalArchiveBytes: 102400,
              strings: l10nForLocale(const Locale('en')),
              entries: const <ArchiveItemView>[
                ArchiveItemView(
                  name: 'src/',
                  isDir: true,
                  compressedSize: 0,
                  uncompressedSize: 0,
                  compressionMethod: 0,
                ),
                ArchiveItemView(
                  name: 'src/main.rs',
                  isDir: false,
                  compressedSize: 100,
                  uncompressedSize: 200,
                  compressionMethod: 8,
                ),
                ArchiveItemView(
                  name: 'manual.pdf',
                  isDir: false,
                  compressedSize: 500,
                  uncompressedSize: 1000,
                  compressionMethod: 8,
                ),
                ArchiveItemView(
                  name: 'clip.mp4',
                  isDir: false,
                  compressedSize: 1000,
                  uncompressedSize: 2000,
                  compressionMethod: 0,
                ),
              ],
            ),
          ),
        );

        expect(find.byIcon(Icons.folder_rounded), findsOneWidget);
        expect(find.byIcon(Icons.code_rounded), findsOneWidget);
        expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
        expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
      },
    );

    testWidgets(
      'OrbisConflictDialog renders resolved file icon for source & target',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () {
                      showOrbisConflictDialog(
                        context: context,
                        strings: l10nForLocale(const Locale('en')),
                        conflict: const TransferConflictInfo(
                          name: 'app.apk',
                          srcIsDir: false,
                          dstIsDir: false,
                          srcSize: 1024,
                          dstSize: 2048,
                          srcModifiedAt: 1700000000,
                          dstModifiedAt: 1700000010,
                          isSameLocation: false,
                          suggestedRename: 'app (1).apk',
                        ),
                        currentIndex: 1,
                        totalConflicts: 1,
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.android_rounded), findsNWidgets(2));
      },
    );

    testWidgets(
      'FileInfoPreviewPage shows rich icon & extension chip; EntryArtwork stays pure glyph',
      (tester) async {
        final repo = FakeCoreRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(repo.dispose);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: FileInfoPreviewPage(
                remotePath: '/releases/Orbis.apk',
                displayName: 'Orbis.apk',
                fileSize: 52428800,
                fileTypeName: 'other',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.android_rounded), findsOneWidget);
        expect(find.text('APK'), findsOneWidget);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 120,
                  height: 160,
                  child: EntryArtwork(
                    entry: FileEntry(
                      name: 'Orbis.apk',
                      path: '/Orbis.apk',
                      isDir: false,
                      size: 100,
                      modifiedAt: 0,
                      fileType: FileType.other,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.android_rounded), findsOneWidget);
        expect(find.byType(Text), findsNothing);
      },
    );

    testWidgets(
      'TvHeroBanner shows clean extension badge instead of raw OTHER',
      (tester) async {
        final repo = FakeCoreRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            secretStoreProvider.overrideWithValue(MemorySecretStore()),
          ],
        );
        addTearDown(repo.dispose);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: TvHeroBanner(
                  l10n: l10nForLocale(const Locale('en')),
                  entry: const FileEntry(
                    name: 'Orbis.apk',
                    path: '/Orbis.apk',
                    isDir: false,
                    size: 1024,
                    modifiedAt: 1700000000,
                    fileType: FileType.other,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('APK'), findsOneWidget);
        expect(find.text('OTHER'), findsNothing);
      },
    );
  });
}
