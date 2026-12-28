import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:orbis/src/rust/models.dart';

/// Semantic visual categories used strictly for Dart presentation of file icons.
///
/// Rust's 9-variant [FileType] remains frozen for preview routing, TV media
/// whitelisting, and library serialization.
enum FileIconCategory {
  folder,
  video,
  audio,
  image,
  vectorDesign,
  model3d,
  pdf,
  ebook,
  comic,
  document,
  spreadsheet,
  presentation,
  markdown,
  code,
  shell,
  dataConfig,
  settings,
  subtitle,
  log,
  text,
  archive,
  androidPackage,
  installer,
  executable,
  diskImage,
  database,
  font,
  certificate,
  torrent,
  other,
}

/// Resolved icon glyph and brightness-calibrated semantic color pair.
@immutable
class FileIconSpec {
  /// Creates an icon specification.
  const FileIconSpec({
    required this.category,
    required this.icon,
    required this.lightColor,
    required this.darkColor,
    this.useThemePrimary = false,
    this.useThemeOnSurfaceVariant = false,
  });

  /// Semantic category matched for this file.
  final FileIconCategory category;

  /// Built-in tree-shaken Material icon glyph.
  final IconData icon;

  /// Icon color calibrated for Light Mica surfaces.
  final Color lightColor;

  /// Icon color calibrated for Dark Mica and 10-foot Android TV surfaces.
  final Color darkColor;

  /// When true, resolves to [ColorScheme.primary].
  final bool useThemePrimary;

  /// When true, resolves to [ColorScheme.onSurfaceVariant].
  final bool useThemeOnSurfaceVariant;

  /// Resolves the contrast-appropriate tint for [scheme] and [darkSurface].
  Color resolveColor(ColorScheme scheme, {bool darkSurface = false}) {
    if (useThemePrimary) return scheme.primary;
    if (useThemeOnSurfaceVariant) return scheme.onSurfaceVariant;
    final isDark = darkSurface || scheme.brightness == Brightness.dark;
    return isDark ? darkColor : lightColor;
  }
}

const Map<FileIconCategory, FileIconSpec> _kSpecs =
    <FileIconCategory, FileIconSpec>{
      FileIconCategory.folder: FileIconSpec(
        category: FileIconCategory.folder,
        icon: Icons.folder_rounded,
        lightColor: FileIconPalette.amberLight,
        darkColor: FileIconPalette.amberDark,
      ),
      FileIconCategory.video: FileIconSpec(
        category: FileIconCategory.video,
        icon: Icons.movie_outlined,
        lightColor: FileIconPalette.azureLight,
        darkColor: FileIconPalette.azureDark,
      ),
      FileIconCategory.audio: FileIconSpec(
        category: FileIconCategory.audio,
        icon: Icons.audiotrack_outlined,
        lightColor: FileIconPalette.violetLight,
        darkColor: FileIconPalette.violetDark,
      ),
      FileIconCategory.image: FileIconSpec(
        category: FileIconCategory.image,
        icon: Icons.image_outlined,
        lightColor: FileIconPalette.tealLight,
        darkColor: FileIconPalette.tealDark,
      ),
      FileIconCategory.vectorDesign: FileIconSpec(
        category: FileIconCategory.vectorDesign,
        icon: Icons.draw_outlined,
        lightColor: FileIconPalette.roseLight,
        darkColor: FileIconPalette.roseDark,
      ),
      FileIconCategory.model3d: FileIconSpec(
        category: FileIconCategory.model3d,
        icon: Icons.view_in_ar_outlined,
        lightColor: FileIconPalette.indigoLight,
        darkColor: FileIconPalette.indigoDark,
      ),
      FileIconCategory.pdf: FileIconSpec(
        category: FileIconCategory.pdf,
        icon: Icons.picture_as_pdf_outlined,
        lightColor: FileIconPalette.coralLight,
        darkColor: FileIconPalette.coralDark,
      ),
      FileIconCategory.ebook: FileIconSpec(
        category: FileIconCategory.ebook,
        icon: Icons.menu_book_outlined,
        lightColor: FileIconPalette.roseLight,
        darkColor: FileIconPalette.roseDark,
      ),
      FileIconCategory.comic: FileIconSpec(
        category: FileIconCategory.comic,
        icon: Icons.auto_stories_outlined,
        lightColor: FileIconPalette.roseLight,
        darkColor: FileIconPalette.roseDark,
      ),
      FileIconCategory.document: FileIconSpec(
        category: FileIconCategory.document,
        icon: Icons.article_outlined,
        lightColor: FileIconPalette.azureLight,
        darkColor: FileIconPalette.azureDark,
      ),
      FileIconCategory.spreadsheet: FileIconSpec(
        category: FileIconCategory.spreadsheet,
        icon: Icons.table_chart_outlined,
        lightColor: FileIconPalette.emeraldLight,
        darkColor: FileIconPalette.emeraldDark,
      ),
      FileIconCategory.presentation: FileIconSpec(
        category: FileIconCategory.presentation,
        icon: Icons.slideshow_outlined,
        lightColor: FileIconPalette.orangeLight,
        darkColor: FileIconPalette.orangeDark,
      ),
      FileIconCategory.markdown: FileIconSpec(
        category: FileIconCategory.markdown,
        icon: Icons.notes_rounded,
        lightColor: FileIconPalette.cyanLight,
        darkColor: FileIconPalette.cyanDark,
      ),
      FileIconCategory.code: FileIconSpec(
        category: FileIconCategory.code,
        icon: Icons.code_rounded,
        lightColor: FileIconPalette.indigoLight,
        darkColor: FileIconPalette.indigoDark,
      ),
      FileIconCategory.shell: FileIconSpec(
        category: FileIconCategory.shell,
        icon: Icons.terminal_rounded,
        lightColor: FileIconPalette.emeraldLight,
        darkColor: FileIconPalette.emeraldDark,
      ),
      FileIconCategory.dataConfig: FileIconSpec(
        category: FileIconCategory.dataConfig,
        icon: Icons.data_object_rounded,
        lightColor: FileIconPalette.cyanLight,
        darkColor: FileIconPalette.cyanDark,
      ),
      FileIconCategory.settings: FileIconSpec(
        category: FileIconCategory.settings,
        icon: Icons.tune_rounded,
        lightColor: FileIconPalette.slateLight,
        darkColor: FileIconPalette.slateDark,
      ),
      FileIconCategory.subtitle: FileIconSpec(
        category: FileIconCategory.subtitle,
        icon: Icons.subtitles_outlined,
        lightColor: FileIconPalette.tealLight,
        darkColor: FileIconPalette.tealDark,
      ),
      FileIconCategory.log: FileIconSpec(
        category: FileIconCategory.log,
        icon: Icons.receipt_long_outlined,
        lightColor: FileIconPalette.slateLight,
        darkColor: FileIconPalette.slateDark,
      ),
      FileIconCategory.text: FileIconSpec(
        category: FileIconCategory.text,
        icon: Icons.description_outlined,
        lightColor: FileIconPalette.azureLight,
        darkColor: FileIconPalette.azureDark,
        useThemePrimary: true,
      ),
      FileIconCategory.archive: FileIconSpec(
        category: FileIconCategory.archive,
        icon: Icons.folder_zip_outlined,
        lightColor: FileIconPalette.slateLight,
        darkColor: FileIconPalette.slateDark,
      ),
      FileIconCategory.androidPackage: FileIconSpec(
        category: FileIconCategory.androidPackage,
        icon: Icons.android_rounded,
        lightColor: FileIconPalette.emeraldLight,
        darkColor: FileIconPalette.emeraldDark,
      ),
      FileIconCategory.installer: FileIconSpec(
        category: FileIconCategory.installer,
        icon: Icons.install_desktop_outlined,
        lightColor: FileIconPalette.indigoLight,
        darkColor: FileIconPalette.indigoDark,
      ),
      FileIconCategory.executable: FileIconSpec(
        category: FileIconCategory.executable,
        icon: Icons.memory_rounded,
        lightColor: FileIconPalette.indigoLight,
        darkColor: FileIconPalette.indigoDark,
      ),
      FileIconCategory.diskImage: FileIconSpec(
        category: FileIconCategory.diskImage,
        icon: Icons.album_outlined,
        lightColor: FileIconPalette.slateLight,
        darkColor: FileIconPalette.slateDark,
      ),
      FileIconCategory.database: FileIconSpec(
        category: FileIconCategory.database,
        icon: Icons.storage_rounded,
        lightColor: FileIconPalette.cyanLight,
        darkColor: FileIconPalette.cyanDark,
      ),
      FileIconCategory.font: FileIconSpec(
        category: FileIconCategory.font,
        icon: Icons.font_download_outlined,
        lightColor: FileIconPalette.roseLight,
        darkColor: FileIconPalette.roseDark,
      ),
      FileIconCategory.certificate: FileIconSpec(
        category: FileIconCategory.certificate,
        icon: Icons.verified_user_outlined,
        lightColor: FileIconPalette.amberLight,
        darkColor: FileIconPalette.amberDark,
      ),
      FileIconCategory.torrent: FileIconSpec(
        category: FileIconCategory.torrent,
        icon: Icons.hub_outlined,
        lightColor: FileIconPalette.tealLight,
        darkColor: FileIconPalette.tealDark,
      ),
      FileIconCategory.other: FileIconSpec(
        category: FileIconCategory.other,
        icon: Icons.insert_drive_file_outlined,
        lightColor: FileIconPalette.slateLight,
        darkColor: FileIconPalette.slateDark,
        useThemeOnSurfaceVariant: true,
      ),
    };

const Map<String, FileIconCategory> _kSpecialFileNames =
    <String, FileIconCategory>{
      'dockerfile': FileIconCategory.code,
      'containerfile': FileIconCategory.code,
      'docker-compose.yml': FileIconCategory.dataConfig,
      'docker-compose.yaml': FileIconCategory.dataConfig,
      'compose.yml': FileIconCategory.dataConfig,
      'compose.yaml': FileIconCategory.dataConfig,
      'makefile': FileIconCategory.code,
      'gnumakefile': FileIconCategory.code,
      'cmakelists.txt': FileIconCategory.code,
      'justfile': FileIconCategory.code,
      'rakefile': FileIconCategory.code,
      'gemfile': FileIconCategory.code,
      'podfile': FileIconCategory.code,
      'procfile': FileIconCategory.settings,
      'vagrantfile': FileIconCategory.code,
      'jenkinsfile': FileIconCategory.code,
      'brewfile': FileIconCategory.code,
      'cargo.toml': FileIconCategory.settings,
      'cargo.lock': FileIconCategory.settings,
      'pubspec.yaml': FileIconCategory.settings,
      'pubspec.lock': FileIconCategory.settings,
      'package.json': FileIconCategory.settings,
      'package-lock.json': FileIconCategory.settings,
      'pnpm-lock.yaml': FileIconCategory.settings,
      'yarn.lock': FileIconCategory.settings,
      'go.mod': FileIconCategory.settings,
      'go.sum': FileIconCategory.settings,
      'pyproject.toml': FileIconCategory.settings,
      'requirements.txt': FileIconCategory.settings,
      'build.gradle': FileIconCategory.settings,
      'build.gradle.kts': FileIconCategory.settings,
      'settings.gradle': FileIconCategory.settings,
      'settings.gradle.kts': FileIconCategory.settings,
      'pom.xml': FileIconCategory.settings,
      'flake.nix': FileIconCategory.settings,
      '.gitignore': FileIconCategory.settings,
      '.gitattributes': FileIconCategory.settings,
      '.gitmodules': FileIconCategory.settings,
      '.dockerignore': FileIconCategory.settings,
      '.editorconfig': FileIconCategory.settings,
      '.env': FileIconCategory.settings,
      '.env.local': FileIconCategory.settings,
      '.env.example': FileIconCategory.settings,
      '.env.production': FileIconCategory.settings,
      '.env.development': FileIconCategory.settings,
      '.bashrc': FileIconCategory.shell,
      '.zshrc': FileIconCategory.shell,
      '.profile': FileIconCategory.shell,
      '.npmrc': FileIconCategory.settings,
      '.prettierrc': FileIconCategory.settings,
      '.eslintrc': FileIconCategory.settings,
      'readme': FileIconCategory.markdown,
      'readme.md': FileIconCategory.markdown,
      'readme.txt': FileIconCategory.text,
      'license': FileIconCategory.text,
      'license.md': FileIconCategory.text,
      'licence': FileIconCategory.text,
      'copying': FileIconCategory.text,
      'notice': FileIconCategory.text,
      'changelog': FileIconCategory.markdown,
      'changelog.md': FileIconCategory.markdown,
      'authors': FileIconCategory.text,
      'contributing.md': FileIconCategory.markdown,
      'agents.md': FileIconCategory.markdown,
    };

const Set<String> _kCompoundTarExts = <String>{
  'gz',
  'xz',
  'bz2',
  'zst',
  'lz4',
  'br',
  'lz',
};

const Map<String, FileIconCategory>
_kExtensionCategories = <String, FileIconCategory>{
  // Video (CRITICAL: `.ts` stays MPEG-TS Video to match Rust FileType::Video!)
  'mp4': FileIconCategory.video,
  'mkv': FileIconCategory.video,
  'webm': FileIconCategory.video,
  'avi': FileIconCategory.video,
  'mov': FileIconCategory.video,
  'flv': FileIconCategory.video,
  'ts': FileIconCategory.video,
  'm2ts': FileIconCategory.video,
  'wmv': FileIconCategory.video,
  'm4v': FileIconCategory.video,
  '3gp': FileIconCategory.video,
  'mpg': FileIconCategory.video,
  'mpeg': FileIconCategory.video,
  'rmvb': FileIconCategory.video,
  'rm': FileIconCategory.video,
  'vob': FileIconCategory.video,
  'ogv': FileIconCategory.video,
  // Audio
  'mp3': FileIconCategory.audio,
  'flac': FileIconCategory.audio,
  'wav': FileIconCategory.audio,
  'aac': FileIconCategory.audio,
  'ogg': FileIconCategory.audio,
  'opus': FileIconCategory.audio,
  'm4a': FileIconCategory.audio,
  'ape': FileIconCategory.audio,
  'alac': FileIconCategory.audio,
  'wma': FileIconCategory.audio,
  'aiff': FileIconCategory.audio,
  'mid': FileIconCategory.audio,
  'midi': FileIconCategory.audio,
  'dsf': FileIconCategory.audio,
  'dff': FileIconCategory.audio,
  // Raster images
  'jpg': FileIconCategory.image,
  'jpeg': FileIconCategory.image,
  'png': FileIconCategory.image,
  'webp': FileIconCategory.image,
  'gif': FileIconCategory.image,
  'avif': FileIconCategory.image,
  'bmp': FileIconCategory.image,
  'heic': FileIconCategory.image,
  'heif': FileIconCategory.image,
  'tif': FileIconCategory.image,
  'tiff': FileIconCategory.image,
  'ico': FileIconCategory.image,
  'raw': FileIconCategory.image,
  'cr2': FileIconCategory.image,
  'nef': FileIconCategory.image,
  'arw': FileIconCategory.image,
  'dng': FileIconCategory.image,
  'jxl': FileIconCategory.image,
  // Vector & design assets
  'svg': FileIconCategory.vectorDesign,
  'psd': FileIconCategory.vectorDesign,
  'psb': FileIconCategory.vectorDesign,
  'ai': FileIconCategory.vectorDesign,
  'eps': FileIconCategory.vectorDesign,
  'fig': FileIconCategory.vectorDesign,
  'sketch': FileIconCategory.vectorDesign,
  'xd': FileIconCategory.vectorDesign,
  'xcf': FileIconCategory.vectorDesign,
  // 3D models
  'obj': FileIconCategory.model3d,
  'fbx': FileIconCategory.model3d,
  'gltf': FileIconCategory.model3d,
  'glb': FileIconCategory.model3d,
  'stl': FileIconCategory.model3d,
  'blend': FileIconCategory.model3d,
  'dae': FileIconCategory.model3d,
  '3ds': FileIconCategory.model3d,
  'ply': FileIconCategory.model3d,
  'usdz': FileIconCategory.model3d,
  // PDF, eBooks & Comics
  'pdf': FileIconCategory.pdf,
  'epub': FileIconCategory.ebook,
  'mobi': FileIconCategory.ebook,
  'azw': FileIconCategory.ebook,
  'azw3': FileIconCategory.ebook,
  'fb2': FileIconCategory.ebook,
  'djvu': FileIconCategory.ebook,
  'cbz': FileIconCategory.comic,
  'cbr': FileIconCategory.comic,
  'cb7': FileIconCategory.comic,
  'cbt': FileIconCategory.comic,
  // Office documents
  'doc': FileIconCategory.document,
  'docx': FileIconCategory.document,
  'odt': FileIconCategory.document,
  'rtf': FileIconCategory.document,
  'pages': FileIconCategory.document,
  'wps': FileIconCategory.document,
  'xls': FileIconCategory.spreadsheet,
  'xlsx': FileIconCategory.spreadsheet,
  'xlsm': FileIconCategory.spreadsheet,
  'ods': FileIconCategory.spreadsheet,
  'csv': FileIconCategory.spreadsheet,
  'tsv': FileIconCategory.spreadsheet,
  'numbers': FileIconCategory.spreadsheet,
  'et': FileIconCategory.spreadsheet,
  'ppt': FileIconCategory.presentation,
  'pptx': FileIconCategory.presentation,
  'odp': FileIconCategory.presentation,
  'key': FileIconCategory.presentation,
  'dps': FileIconCategory.presentation,
  // Markdown & docs
  'md': FileIconCategory.markdown,
  'markdown': FileIconCategory.markdown,
  'mkd': FileIconCategory.markdown,
  'mdx': FileIconCategory.markdown,
  'rst': FileIconCategory.markdown,
  'adoc': FileIconCategory.markdown,
  'tex': FileIconCategory.markdown,
  // Source code (`.tsx`, `.mts`, `.cts` are TypeScript; `.ts` stays Video!)
  'dart': FileIconCategory.code,
  'rs': FileIconCategory.code,
  'py': FileIconCategory.code,
  'js': FileIconCategory.code,
  'jsx': FileIconCategory.code,
  'tsx': FileIconCategory.code,
  'mjs': FileIconCategory.code,
  'cjs': FileIconCategory.code,
  'mts': FileIconCategory.code,
  'cts': FileIconCategory.code,
  'go': FileIconCategory.code,
  'kt': FileIconCategory.code,
  'kts': FileIconCategory.code,
  'java': FileIconCategory.code,
  'c': FileIconCategory.code,
  'h': FileIconCategory.code,
  'cpp': FileIconCategory.code,
  'cc': FileIconCategory.code,
  'cxx': FileIconCategory.code,
  'hpp': FileIconCategory.code,
  'cs': FileIconCategory.code,
  'swift': FileIconCategory.code,
  'm': FileIconCategory.code,
  'mm': FileIconCategory.code,
  'rb': FileIconCategory.code,
  'php': FileIconCategory.code,
  'lua': FileIconCategory.code,
  'zig': FileIconCategory.code,
  'nim': FileIconCategory.code,
  'r': FileIconCategory.code,
  'scala': FileIconCategory.code,
  'ex': FileIconCategory.code,
  'exs': FileIconCategory.code,
  'hs': FileIconCategory.code,
  'html': FileIconCategory.code,
  'htm': FileIconCategory.code,
  'css': FileIconCategory.code,
  'scss': FileIconCategory.code,
  'sass': FileIconCategory.code,
  'less': FileIconCategory.code,
  'vue': FileIconCategory.code,
  'svelte': FileIconCategory.code,
  'proto': FileIconCategory.code,
  'graphql': FileIconCategory.code,
  'wasm': FileIconCategory.code,
  'gradle': FileIconCategory.code,
  // Shell & terminal scripts
  'sh': FileIconCategory.shell,
  'bash': FileIconCategory.shell,
  'zsh': FileIconCategory.shell,
  'fish': FileIconCategory.shell,
  'ps1': FileIconCategory.shell,
  'psm1': FileIconCategory.shell,
  'bat': FileIconCategory.shell,
  'cmd': FileIconCategory.shell,
  'awk': FileIconCategory.shell,
  'sed': FileIconCategory.shell,
  // Structured data & config
  'json': FileIconCategory.dataConfig,
  'jsonc': FileIconCategory.dataConfig,
  'json5': FileIconCategory.dataConfig,
  'yaml': FileIconCategory.dataConfig,
  'yml': FileIconCategory.dataConfig,
  'toml': FileIconCategory.dataConfig,
  'xml': FileIconCategory.dataConfig,
  'plist': FileIconCategory.dataConfig,
  'ini': FileIconCategory.settings,
  'cfg': FileIconCategory.settings,
  'conf': FileIconCategory.settings,
  'env': FileIconCategory.settings,
  'properties': FileIconCategory.settings,
  'desktop': FileIconCategory.settings,
  'service': FileIconCategory.settings,
  // Subtitles, logs, plain text
  'srt': FileIconCategory.subtitle,
  'ass': FileIconCategory.subtitle,
  'ssa': FileIconCategory.subtitle,
  'vtt': FileIconCategory.subtitle,
  'sub': FileIconCategory.subtitle,
  'idx': FileIconCategory.subtitle,
  'sup': FileIconCategory.subtitle,
  'lrc': FileIconCategory.subtitle,
  'log': FileIconCategory.log,
  'out': FileIconCategory.log,
  'trace': FileIconCategory.log,
  'crash': FileIconCategory.log,
  'dmp': FileIconCategory.log,
  'txt': FileIconCategory.text,
  'nfo': FileIconCategory.text,
  'patch': FileIconCategory.text,
  'diff': FileIconCategory.text,
  // Archives
  'zip': FileIconCategory.archive,
  'rar': FileIconCategory.archive,
  '7z': FileIconCategory.archive,
  'tar': FileIconCategory.archive,
  'gz': FileIconCategory.archive,
  'tgz': FileIconCategory.archive,
  'bz2': FileIconCategory.archive,
  'tbz2': FileIconCategory.archive,
  'xz': FileIconCategory.archive,
  'txz': FileIconCategory.archive,
  'zst': FileIconCategory.archive,
  'tzst': FileIconCategory.archive,
  'lz4': FileIconCategory.archive,
  'lzma': FileIconCategory.archive,
  'cab': FileIconCategory.archive,
  'arj': FileIconCategory.archive,
  'lzh': FileIconCategory.archive,
  // Packages, installers & executables
  'apk': FileIconCategory.androidPackage,
  'apks': FileIconCategory.androidPackage,
  'xapk': FileIconCategory.androidPackage,
  'aab': FileIconCategory.androidPackage,
  'msi': FileIconCategory.installer,
  'msix': FileIconCategory.installer,
  'dmg': FileIconCategory.installer,
  'pkg': FileIconCategory.installer,
  'appimage': FileIconCategory.installer,
  'deb': FileIconCategory.installer,
  'rpm': FileIconCategory.installer,
  'flatpak': FileIconCategory.installer,
  'snap': FileIconCategory.installer,
  'exe': FileIconCategory.executable,
  'dll': FileIconCategory.executable,
  'so': FileIconCategory.executable,
  'dylib': FileIconCategory.executable,
  'bin': FileIconCategory.executable,
  'elf': FileIconCategory.executable,
  'class': FileIconCategory.executable,
  'jar': FileIconCategory.executable,
  // Disk images, databases, fonts, certificates, torrents
  'iso': FileIconCategory.diskImage,
  'img': FileIconCategory.diskImage,
  'vhd': FileIconCategory.diskImage,
  'vhdx': FileIconCategory.diskImage,
  'vmdk': FileIconCategory.diskImage,
  'qcow2': FileIconCategory.diskImage,
  'vdi': FileIconCategory.diskImage,
  'nrg': FileIconCategory.diskImage,
  'wim': FileIconCategory.diskImage,
  'db': FileIconCategory.database,
  'sqlite': FileIconCategory.database,
  'sqlite3': FileIconCategory.database,
  'sql': FileIconCategory.database,
  'mdb': FileIconCategory.database,
  'accdb': FileIconCategory.database,
  'parquet': FileIconCategory.database,
  'duckdb': FileIconCategory.database,
  'realm': FileIconCategory.database,
  'ttf': FileIconCategory.font,
  'otf': FileIconCategory.font,
  'woff': FileIconCategory.font,
  'woff2': FileIconCategory.font,
  'eot': FileIconCategory.font,
  'fon': FileIconCategory.font,
  'pem': FileIconCategory.certificate,
  'crt': FileIconCategory.certificate,
  'cer': FileIconCategory.certificate,
  'der': FileIconCategory.certificate,
  'p12': FileIconCategory.certificate,
  'pfx': FileIconCategory.certificate,
  'jks': FileIconCategory.certificate,
  'keystore': FileIconCategory.certificate,
  'pub': FileIconCategory.certificate,
  'gpg': FileIconCategory.certificate,
  'pgp': FileIconCategory.certificate,
  'sig': FileIconCategory.certificate,
  'torrent': FileIconCategory.torrent,
  'magnet': FileIconCategory.torrent,
};

String _basenameLower(String raw) {
  final slash = raw.lastIndexOf('/');
  final backslash = raw.lastIndexOf('\\');
  final sep = slash > backslash ? slash : backslash;
  final base = sep >= 0 ? raw.substring(sep + 1) : raw;
  return base.trim().toLowerCase();
}

FileIconCategory _fallbackCategoryForFileType(FileType fileType) {
  return switch (fileType) {
    FileType.directory => FileIconCategory.folder,
    FileType.video => FileIconCategory.video,
    FileType.audio => FileIconCategory.audio,
    FileType.image => FileIconCategory.image,
    FileType.pdf => FileIconCategory.pdf,
    FileType.epub => FileIconCategory.ebook,
    FileType.archive => FileIconCategory.archive,
    FileType.text => FileIconCategory.text,
    FileType.other => FileIconCategory.other,
  };
}

/// Resolves the visual [FileIconSpec] for an entry in O(1) time with zero
/// regular expressions and zero list allocations.
FileIconSpec resolveFileIcon({
  required FileType fileType,
  String? fileName,
  bool? isDir,
}) {
  if (isDir == true || fileType == FileType.directory) {
    return _kSpecs[FileIconCategory.folder]!;
  }
  if (fileName != null && fileName.isNotEmpty) {
    final base = _basenameLower(fileName);
    if (base.isNotEmpty) {
      final special = _kSpecialFileNames[base];
      if (special != null) return _kSpecs[special]!;

      final dot = base.lastIndexOf('.');
      if (dot > 0 && dot < base.length - 1) {
        final ext = base.substring(dot + 1);
        if (_kCompoundTarExts.contains(ext) &&
            dot >= 4 &&
            base.startsWith('.tar.', dot - 4)) {
          return _kSpecs[FileIconCategory.archive]!;
        }
        final matched = _kExtensionCategories[ext];
        if (matched != null) return _kSpecs[matched]!;
      }
    }
  }
  return _kSpecs[_fallbackCategoryForFileType(fileType)]!;
}

/// Extracts a concise uppercase ASCII extension label (e.g. `DOCX`, `APK`,
/// `ISO`, `7Z`) suitable for large detail headers (`FileInfoPreviewPage`) and
/// 10-foot TV spotlight banners (`TvHeroBanner`), or `null` when unavailable.
String? extractFileExtensionLabel(String? fileName) {
  if (fileName == null || fileName.isEmpty) return null;
  final base = _basenameLower(fileName);
  final dot = base.lastIndexOf('.');
  if (dot <= 0 || dot >= base.length - 1) return null;
  final ext = base.substring(dot + 1);
  if (ext.isEmpty || ext.length > 6) return null;
  for (var i = 0; i < ext.length; i++) {
    final c = ext.codeUnitAt(i);
    final isAlnum = (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x7A);
    if (!isAlnum) return null;
  }
  return ext.toUpperCase();
}
