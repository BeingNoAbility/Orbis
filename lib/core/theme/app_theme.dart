import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';

export 'package:orbis/core/theme/orbis_palettes.dart';

/// Orbis design system:
/// - Desktop & Mobile (2B Modern Frosted / Fluent Mica):
///   A static multi-stop Mica ambient backdrop (`RepaintBoundary`-cached once)
///   paired with floating frosted-glass shell panels (single-pass `BackdropFilter`
///   ONLY on outer static panes, NEVER inside scrolling list/grid items) so
///   visual depth is unmistakable while 60/120fps scrolling stays effortless.
/// - Android TV (10-foot Dark Cinema):
///   Independent deep cinema stage with pure gradients & crisp focus borders
///   (zero `BackdropFilter`, zero heavy blur shadows) for locked 60fps on ARM TV boxes.
abstract final class AppTheme {
  /// Primary Fluent azure-blue seed colour.
  static const Color seed = OrbisPalettes.brandSeed;

  /// Secondary teal accent for active transfers and progress indicators.
  static const Color accent = OrbisPalettes.brandAccent;

  /// High-visibility focus ring colour for 10-foot TV UI.
  static const Color focusRing = OrbisPalettes.focusRingDark;

  /// Unified Orbis brand emblem shared across Desktop, Mobile, and TV.
  static Widget brandLogo({double size = 32}) {
    final decodePx = (size * 2).round().clamp(48, 256);
    return Image.asset(
      'assets/branding/orbis_logo.png',
      width: size,
      height: size,
      cacheWidth: decodePx,
      cacheHeight: decodePx,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      errorBuilder: (_, _, _) =>
          Icon(Icons.blur_on_rounded, size: size * 0.8, color: seed),
    );
  }

  /// Desktop row height (comfortable Explorer density matching rounded typography).
  static const double desktopRowHeight = 48;

  /// Unified CJK/Latin font fallback chain shared across all component themes.
  static const List<String> roundedFontFallback = <String>[
    'PingFang SC',
    'HarmonyOS Sans SC',
    'MiSans',
    'Microsoft YaHei UI',
    'Noto Sans CJK SC',
    'Source Han Sans SC',
    'Segoe UI',
    'Roboto',
    'sans-serif',
  ];

  /// Gap used by shells between floating frosted panels.
  static const double gutter = 10;

  /// 4-tier unified corner radius design tokens.
  static const double radiusSm = 6;
  static const double radiusMd = 10;
  static const double radiusLg = 14;
  static const double radiusXl = 18;

  /// TV cinema deep stage background.
  static const Color tvCanvas = TvPalette.canvas;

  /// TV cinema card surface.
  static const Color tvCard = TvPalette.card;

  /// TV cinema focused card surface.
  static const Color tvCardFocused = TvPalette.cardFocused;

  /// Static Mica ambient mesh backdrop (painted once inside a RepaintBoundary).
  static Widget micaBackdrop(BuildContext context, {required Widget child}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: isDark
                    ? MicaPalette.darkGradient
                    : MicaPalette.lightGradient,
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  top: -120,
                  left: -80,
                  child: Container(
                    width: 420,
                    height: 420,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: isDark
                            ? <Color>[
                                MicaPalette.darkBlobPrimary.withValues(
                                  alpha: 0.24,
                                ),
                                Colors.transparent,
                              ]
                            : <Color>[
                                MicaPalette.lightBlobPrimary.withValues(
                                  alpha: 0.34,
                                ),
                                Colors.transparent,
                              ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: -140,
                  right: -60,
                  child: Container(
                    width: 460,
                    height: 460,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: isDark
                            ? <Color>[
                                OrbisPalettes.tealAccent.withValues(alpha: 0.2),
                                Colors.transparent,
                              ]
                            : <Color>[
                                OrbisPalettes.tealLight.withValues(alpha: 0.28),
                                Colors.transparent,
                              ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }

  /// Floating frosted-glass shell panel.
  static Widget frostedPanel(
    BuildContext context, {
    required Widget child,
    double borderRadius = radiusLg,
    double blurSigma = 16,
    bool elevated = false,
    bool enableBlur = true,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = enableBlur
        ? (isDark
              ? (elevated
                    ? MicaPalette.darkPanelElevated.withValues(alpha: 0.78)
                    : MicaPalette.darkPanelBase.withValues(alpha: 0.72))
              : (elevated
                    ? Colors.white.withValues(alpha: 0.80)
                    : Colors.white.withValues(alpha: 0.68)))
        : (isDark
              ? (elevated
                    ? MicaPalette.darkPanelElevated.withValues(alpha: 0.88)
                    : MicaPalette.darkPanelBase.withValues(alpha: 0.82))
              : (elevated
                    ? Colors.white.withValues(alpha: 0.88)
                    : Colors.white.withValues(alpha: 0.78)));
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.13)
        : Colors.white.withValues(alpha: 0.82);

    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.36)
                : MicaPalette.lightShadowTint.withValues(alpha: 0.08),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: enableBlur
            ? BackdropFilter(
                filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
                child: surface,
              )
            : surface,
      ),
    );
  }

  /// Dark obsidian frosted-glass chrome for media/image cinema overlays.
  static Widget cinemaGlass({
    required Widget child,
    double borderRadius = radiusLg,
    double blurSigma = 16,
    bool enableBlur = true,
    EdgeInsetsGeometry? padding,
  }) {
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: CinemaPalette.backdrop.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.14),
          width: 1,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: padding != null
            ? Padding(padding: padding, child: child)
            : child,
      ),
    );

    if (!enableBlur) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: surface,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: surface,
      ),
    );
  }

  /// Translucent Fluent toolbar / status bar tint.
  static Color chromeSurface(
    BuildContext context, {
    double lightAlpha = 0.52,
    double darkAlpha = 0.44,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? MicaPalette.darkChromeSurface.withValues(alpha: darkAlpha)
        : Colors.white.withValues(alpha: lightAlpha);
  }

  /// Lightweight inner card surface (zero BackdropFilter for fast scrolling).
  static Color panelSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? MicaPalette.darkInnerCard.withValues(alpha: 0.86)
        : Colors.white.withValues(alpha: 0.82);
  }

  /// Crisp hairline border colour.
  static Color hairline(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? Colors.white.withValues(alpha: 0.10)
        : MicaPalette.lightInkDark.withValues(alpha: 0.08);
  }

  /// High-contrast keyboard focus outline colour (WCAG 2.1 AA >= 3:1 UI border).
  static Color focusBorder(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? focusRing : OrbisPalettes.focusRingLight;
  }

  static final ThemeData _lightTheme = _build(Brightness.light);
  static final ThemeData _darkTheme = _build(Brightness.dark);

  /// Light theme (Fluent Mica Frosted Light).
  static ThemeData light() => _lightTheme;

  /// Dark theme (Fluent Obsidian Frosted Dark).
  static ThemeData dark() => _darkTheme;

  static ColorScheme _buildColorScheme(Brightness brightness) {
    final baseScheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      secondary: accent,
    );
    if (brightness == Brightness.dark) {
      return baseScheme.copyWith(
        onSurfaceVariant: MicaPalette.darkOnSurfaceVariant,
        outline: MicaPalette.darkOutline,
      );
    }
    return baseScheme.copyWith(
      primary: OrbisPalettes.focusRingLight,
      secondary: OrbisPalettes.infoLight,
      onSecondary: Colors.white,
      onSurfaceVariant: MicaPalette.lightOnSurfaceVariant,
      outline: MicaPalette.lightOutline,
    );
  }

  static TextTheme _buildTextTheme(TextTheme baseText) {
    TextStyle? bump(
      TextStyle? style, {
      required double size,
      required double height,
      FontWeight? weight,
      double? letterSpacing,
    }) => style?.copyWith(
      fontFamily: 'OrbisRounded',
      fontFamilyFallback: roundedFontFallback,
      fontSize: size,
      height: height,
      fontWeight: weight,
      letterSpacing: letterSpacing,
    );
    return baseText.copyWith(
      headlineMedium: bump(
        baseText.headlineMedium,
        size: 30,
        height: 1.25,
        letterSpacing: -0.2,
      ),
      headlineSmall: bump(
        baseText.headlineSmall,
        size: 25,
        height: 1.28,
        letterSpacing: -0.1,
      ),
      titleLarge: bump(
        baseText.titleLarge,
        size: 22,
        height: 1.3,
        weight: FontWeight.w700,
      ),
      titleMedium: bump(
        baseText.titleMedium,
        size: 17.5,
        height: 1.32,
        weight: FontWeight.w600,
      ),
      titleSmall: bump(
        baseText.titleSmall,
        size: 16,
        height: 1.32,
        weight: FontWeight.w600,
      ),
      bodyLarge: bump(baseText.bodyLarge, size: 17, height: 1.4),
      bodyMedium: bump(baseText.bodyMedium, size: 15.5, height: 1.38),
      bodySmall: bump(baseText.bodySmall, size: 14.5, height: 1.36),
      labelLarge: bump(
        baseText.labelLarge,
        size: 15,
        height: 1.3,
        weight: FontWeight.w600,
      ),
      labelMedium: bump(
        baseText.labelMedium,
        size: 14,
        height: 1.3,
        weight: FontWeight.w600,
      ),
      labelSmall: bump(baseText.labelSmall, size: 13, height: 1.28),
    );
  }

  static SnackBarThemeData _buildSnackBarTheme(
    bool isDark,
    TextTheme roundedTextTheme,
  ) {
    if (isDark) {
      return SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF192438),
        contentTextStyle: roundedTextTheme.bodyMedium?.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w600,
        ),
        actionTextColor: focusRing,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
        ),
        elevation: 8,
      );
    }
    return SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: MicaPalette.lightPopupSurface,
      contentTextStyle: roundedTextTheme.bodyMedium?.copyWith(
        color: MicaPalette.lightInkDark,
        fontWeight: FontWeight.w600,
      ),
      actionTextColor: OrbisPalettes.focusRingLight,
      disabledActionTextColor: MicaPalette.lightOutline,
      closeIconColor: MicaPalette.lightOnSurfaceVariant,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radiusLg),
        side: BorderSide(
          color: MicaPalette.lightInkDark.withValues(alpha: 0.10),
        ),
      ),
      elevation: 8,
    );
  }

  static InputDecorationTheme _buildInputTheme(
    bool isDark,
    ColorScheme scheme,
  ) {
    return InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: isDark
          ? Colors.white.withValues(alpha: 0.07)
          : Colors.white.withValues(alpha: 0.78),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(radiusMd)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radiusMd),
        borderSide: BorderSide(
          color: isDark
              ? Colors.white.withValues(alpha: 0.38)
              : const Color(0xFF64748B),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radiusMd),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
    );
  }

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final scheme = _buildColorScheme(brightness);
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: brightness,
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
      fontFamily: 'OrbisRounded',
      fontFamilyFallback: roundedFontFallback,
    );
    final roundedTextTheme = _buildTextTheme(base.textTheme);
    return base.copyWith(
      textTheme: roundedTextTheme,
      primaryTextTheme: roundedTextTheme,
      scaffoldBackgroundColor: isDark
          ? CinemaPalette.backdrop
          : MicaPalette.lightScaffoldBg,
      dividerTheme: DividerThemeData(
        space: 1,
        thickness: 1,
        color: isDark
            ? Colors.white.withValues(alpha: 0.09)
            : MicaPalette.lightInkDark.withValues(alpha: 0.07),
      ),
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        backgroundColor: isDark
            ? MicaPalette.darkPanelBase.withValues(alpha: 0.88)
            : Colors.white.withValues(alpha: 0.78),
        foregroundColor: scheme.onSurface,
        titleTextStyle: roundedTextTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      listTileTheme: ListTileThemeData(
        dense: false,
        minVerticalPadding: 8,
        visualDensity: const VisualDensity(horizontal: 0, vertical: -1),
        titleTextStyle: roundedTextTheme.bodyMedium?.copyWith(
          fontSize: 15.5,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
        subtitleTextStyle: roundedTextTheme.bodySmall?.copyWith(
          fontSize: 13.5,
          color: scheme.onSurfaceVariant,
        ),
      ),
      inputDecorationTheme: _buildInputTheme(isDark, scheme),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: isDark
            ? const Color(0xFF1A2434).withValues(alpha: 0.86)
            : Colors.white.withValues(alpha: 0.82),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.white.withValues(alpha: 0.85),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: isDark
            ? const Color(0xFF172030)
            : const Color(0xFFF8FAFE),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusXl),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 62,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        backgroundColor: isDark
            ? MicaPalette.darkPanelBase.withValues(alpha: 0.92)
            : Colors.white.withValues(alpha: 0.86),
        indicatorColor: scheme.primary.withValues(alpha: isDark ? 0.24 : 0.14),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      focusColor: isDark
          ? focusRing.withValues(alpha: 0.20)
          : OrbisPalettes.focusRingLight.withValues(alpha: 0.16),
      popupMenuTheme: PopupMenuThemeData(
        color: isDark
            ? MicaPalette.darkPopupSurface.withValues(alpha: 0.95)
            : MicaPalette.lightPopupSurface.withValues(alpha: 0.96),
        elevation: 8,
        shadowColor: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : MicaPalette.lightInkDark.withValues(alpha: 0.09),
          ),
        ),
      ),
      snackBarTheme: _buildSnackBarTheme(isDark, roundedTextTheme),
      buttonTheme: ButtonThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),
    );
  }
}
