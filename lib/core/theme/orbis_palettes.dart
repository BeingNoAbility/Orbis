import 'package:material_ui/material_ui.dart';

/// Semantic brand, status, Cinema/TV, and reader color palettes centralized
/// under `lib/core/theme/` so feature widgets never embed raw hex or Material
/// hue literals.
abstract final class OrbisPalettes {
  /// Primary Fluent azure-blue brand seed.
  static const Color brandSeed = Color(0xFF137CF5);

  /// Secondary teal accent for active transfers and progress indicators.
  static const Color brandAccent = Color(0xFF0EA5E9);

  /// High-contrast keyboard/D-pad focus ring on dark surfaces.
  static const Color focusRingDark = Color(0xFF38BDF8);

  /// High-contrast keyboard focus ring on light frosted surfaces.
  static const Color focusRingLight = Color(0xFF0B5ED7);

  /// Semantic positive/success green (AA-calibrated for dark & light).
  static const Color successLight = Color(0xFF15803D);
  static const Color successDark = Color(0xFF4ADE80);
  static const Color successAccent = Color(0xFF22C55E);

  /// Semantic warning amber/orange.
  static const Color warningLight = Color(0xFFB45309);
  static const Color warningDark = Color(0xFFFBBF24);
  static const Color warningAccent = Color(0xFFF59E0B);

  /// Semantic danger/error red for dark overlays.
  static const Color dangerDark = Color(0xFFF87171);

  /// Semantic info/link cyan-blue.
  static const Color infoLight = Color(0xFF0369A1);
  static const Color infoDark = Color(0xFF60A5FA);

  /// Purple/violet accent for secondary tags and media badges.
  static const Color violetAccent = Color(0xFFA78BFA);

  /// Teal accent for local storage / sidecar badges.
  static const Color tealAccent = Color(0xFF14B8A6);
  static const Color tealLight = Color(0xFF2DD4BF);
}

/// 10-foot Android TV dark cinema surfaces and borders.
abstract final class TvPalette {
  static const Color canvas = Color(0xFF080C14);
  static const Color canvasDeep = Color(0xFF0B111E);
  static const Color canvasMid = Color(0xFF0E1525);
  static const Color surface = Color(0xFF101827);
  static const Color card = Color(0xFF131A27);
  static const Color cardElevated = Color(0xFF162033);
  static const Color cardFocused = Color(0xFF1B2940);
  static const Color dialogSurface = Color(0xFF141D2E);
  static const Color pillSurface = Color(0xFF182234);
  static const Color inputContainer = Color(0xFF070D19);
  static const Color inputFill = Color(0xFF0E1729);
  static const Color fieldSurface = Color(0xFF0B1220);
  static const Color fieldFocusedSurface = Color(0xFF1A2B49);
  static const Color focusAccent = Color(0xFF38BDF8);
  static const Color focusHighlight = Color(0xFF60A5FA);
  static const Color textPrimary = Color(0xFFF1F5F9);
  static const Color textSecondary = Color(0xFFB8C4D4);
  static const Color textMuted = Color(0xFF94A3B8);
}

/// Dark obsidian frosted cinema overlay tokens for media/image/PDF viewers.
abstract final class CinemaPalette {
  static const Color backdrop = Color(0xFF0C1322);
  static const Color overlaySurface = Color(0xFF111827);
  static const Color overlayCard = Color(0xFF182232);
  static const Color controlSurface = Color(0xFF1E293B);
  static const Color accent = Color(0xFF38BDF8);
  static const Color accentSoft = Color(0xFF60A5FA);
  static const Color textPrimary = Color(0xFFF8FAFC);
  static const Color textSecondary = Color(0xFFCBD5E1);
  static const Color textMuted = Color(0xFF94A3B8);
}

/// Curated EPUB reader color schemes (Day, Sepia, Night).
abstract final class EpubReaderPalettes {
  static const Color dayBg = Color(0xFFFAFAFA);
  static const Color dayPanel = Color(0xFFFFFFFF);
  static const Color dayText = Color(0xFF1E293B);
  static const Color dayMuted = Color(0xFF475569);
  static const Color dayQuoteBg = Color(0xFFF1F5F9);
  static const Color dayAccent = Color(0xFF0B5ED7);

  static const Color sepiaBg = Color(0xFFF6EFE2);
  static const Color sepiaPanel = Color(0xFFEDE2CE);
  static const Color sepiaText = Color(0xFF3B2F23);
  static const Color sepiaMuted = Color(0xFF6B5A48);
  static const Color sepiaQuoteBg = Color(0xFFE7D9C0);
  static const Color sepiaAccent = Color(0xFF9A5B13);

  static const Color nightBg = Color(0xFF0F172A);
  static const Color nightPanel = Color(0xFF172033);
  static const Color nightText = Color(0xFFE2E8F0);
  static const Color nightMuted = Color(0xFF94A3B8);
  static const Color nightQuoteBg = Color(0xFF1E293B);
  static const Color nightAccent = Color(0xFF38BDF8);
}

/// Desktop & Mobile frosted Mica ambient gradient and chrome tokens.
abstract final class MicaPalette {
  static const List<Color> darkGradient = <Color>[
    Color(0xFF0B1324),
    Color(0xFF0E1B2A),
    Color(0xFF15172B),
  ];

  static const List<Color> lightGradient = <Color>[
    Color(0xFFD6E6FA),
    Color(0xFFE3F2F1),
    Color(0xFFECE8FA),
  ];

  static const Color darkBlobPrimary = Color(0xFF2563EB);
  static const Color lightBlobPrimary = Color(0xFF60A5FA);
  static const Color darkPanelElevated = Color(0xFF182232);
  static const Color darkPanelBase = Color(0xFF141C29);
  static const Color darkChromeSurface = Color(0xFF0E1624);
  static const Color darkInnerCard = Color(0xFF1C2636);
  static const Color darkCardSurface = Color(0xFF1A2434);
  static const Color darkDialogSurface = Color(0xFF172030);
  static const Color lightDialogSurface = Color(0xFFF8FAFE);
  static const Color darkPopupSurface = Color(0xFF172133);
  static const Color lightPopupSurface = Color(0xFFFAFCFF);
  static const Color darkSnackSurface = Color(0xFF192438);
  static const Color lightScaffoldBg = Color(0xFFE6EEF9);
  static const Color lightInkDark = Color(0xFF0F172A);
  static const Color lightShadowTint = Color(0xFF1E3A5F);
  static const Color lightOnSurfaceVariant = Color(0xFF475569);
  static const Color lightOutline = Color(0xFF64748B);
  static const Color darkOnSurfaceVariant = Color(0xFFB8C4D4);
  static const Color darkOutline = Color(0xFF8B9BB2);
}

/// Curated, brightness-calibrated color families for file-type icons across
/// Light Mica, Dark Mica, and 10-foot Android TV dark cinema surfaces.
abstract final class FileIconPalette {
  /// Folders, certificates, and security keys.
  static const Color amberLight = Color(0xFFD97706);
  static const Color amberDark = Color(0xFFFBBF24);

  /// Video and rich documents.
  static const Color azureLight = Color(0xFF137CF5);
  static const Color azureDark = Color(0xFF60A5FA);

  /// Audio tracks and playlists.
  static const Color violetLight = Color(0xFF7C3AED);
  static const Color violetDark = Color(0xFFA78BFA);

  /// Images, subtitles, and torrent files.
  static const Color tealLight = Color(0xFF0D9488);
  static const Color tealDark = Color(0xFF2DD4BF);

  /// PDF documents.
  static const Color coralLight = Color(0xFFDC2626);
  static const Color coralDark = Color(0xFFF87171);

  /// eBooks, comics, vector design, and fonts.
  static const Color roseLight = Color(0xFFC026D3);
  static const Color roseDark = Color(0xFFE879F9);

  /// Spreadsheets, Android packages, and shell scripts.
  static const Color emeraldLight = Color(0xFF15803D);
  static const Color emeraldDark = Color(0xFF4ADE80);

  /// Presentations.
  static const Color orangeLight = Color(0xFFEA580C);
  static const Color orangeDark = Color(0xFFFB923C);

  /// Source code, 3D models, and desktop executables.
  static const Color indigoLight = Color(0xFF4F46E5);
  static const Color indigoDark = Color(0xFF818CF8);

  /// Structured config (JSON/YAML/TOML/XML), Markdown, and databases.
  static const Color cyanLight = Color(0xFF0284C7);
  static const Color cyanDark = Color(0xFF38BDF8);

  /// Archives, disk images, logs, and settings files (AA-safe on dark & TV).
  static const Color slateLight = Color(0xFF475569);
  static const Color slateDark = Color(0xFF94A3B8);
}

/// AA-calibrated Light and Dark/TV syntax token colors for lightweight code
/// preview in `TextPreviewPage` and fenced Markdown code blocks.
abstract final class SyntaxPalette {
  static const Color keywordLight = Color(0xFF7C3AED);
  static const Color keywordDark = Color(0xFFC084FC);

  static const Color stringLight = Color(0xFF15803D);
  static const Color stringDark = Color(0xFF86EFAC);

  static const Color commentLight = Color(0xFF64748B);
  static const Color commentDark = Color(0xFF94A3B8);

  static const Color numberLight = Color(0xFFC2410C);
  static const Color numberDark = Color(0xFFFDBA74);

  static const Color typeOrKeyLight = Color(0xFF0369A1);
  static const Color typeOrKeyDark = Color(0xFF7DD3FC);

  static const Color metaTagLight = Color(0xFFBE185D);
  static const Color metaTagDark = Color(0xFFF9A8D4);
}
