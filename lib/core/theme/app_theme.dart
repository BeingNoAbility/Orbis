import 'dart:ui';

import 'package:material_ui/material_ui.dart';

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
  static const Color seed = Color(0xFF137CF5);

  /// Secondary teal accent for active transfers and progress indicators.
  static const Color accent = Color(0xFF0EA5E9);

  /// High-visibility focus ring colour for 10-foot TV UI.
  static const Color focusRing = Color(0xFF38BDF8);

  /// Unified Orbis brand emblem shared across Desktop, Mobile, and TV.
  static Widget brandLogo({double size = 32}) {
    return Image.asset(
      'assets/branding/orbis_logo.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      errorBuilder: (_, _, _) =>
          Icon(Icons.blur_on_rounded, size: size * 0.8, color: seed),
    );
  }

  /// Desktop row height (comfortable Explorer density matching rounded typography).
  static const double desktopRowHeight = 46;

  /// Gap used by shells between floating frosted panels.
  static const double gutter = 10;

  /// 4-tier unified corner radius design tokens.
  static const double radiusSm = 6;
  static const double radiusMd = 10;
  static const double radiusLg = 14;
  static const double radiusXl = 18;

  /// Default corner radius shared by floating panels, cards and dialogs.
  static const double radius = radiusLg;

  /// TV cinema deep stage background.
  static const Color tvCanvas = Color(0xFF080C14);

  /// TV cinema card surface.
  static const Color tvCard = Color(0xFF131A27);

  /// TV cinema focused card surface.
  static const Color tvCardFocused = Color(0xFF1B2940);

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
                    ? const <Color>[
                        Color(0xFF0B1324),
                        Color(0xFF0E1B2A),
                        Color(0xFF15172B),
                      ]
                    : const <Color>[
                        Color(0xFFD6E6FA),
                        Color(0xFFE3F2F1),
                        Color(0xFFECE8FA),
                      ],
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Subtle ambient glow blobs to make frosted-glass refraction visible.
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
                                const Color(0xFF2563EB).withValues(alpha: 0.24),
                                Colors.transparent,
                              ]
                            : <Color>[
                                const Color(0xFF60A5FA).withValues(alpha: 0.34),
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
                                const Color(0xFF14B8A6).withValues(alpha: 0.2),
                                Colors.transparent,
                              ]
                            : <Color>[
                                const Color(0xFF2DD4BF).withValues(alpha: 0.28),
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

  /// Floating frosted-glass shell panel (single-pass blur ONLY on static outer panes).
  static Widget frostedPanel(
    BuildContext context, {
    required Widget child,
    double borderRadius = radiusLg,
    double blurSigma = 16,
    bool elevated = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = isDark
        ? (elevated
              ? const Color(0xFF182232).withValues(alpha: 0.78)
              : const Color(0xFF141C29).withValues(alpha: 0.72))
        : (elevated
              ? Colors.white.withValues(alpha: 0.80)
              : Colors.white.withValues(alpha: 0.68));
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.13)
        : Colors.white.withValues(alpha: 0.82);

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.36)
                : const Color(0xFF1E3A5F).withValues(alpha: 0.08),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(borderRadius),
              border: Border.all(color: borderColor, width: 1),
            ),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ),
    );
  }

  /// Dark obsidian frosted-glass chrome for media/image cinema overlays.
  ///
  /// Uses a single-pass blur on floating control bars (never on video frames)
  /// so the player feels seamlessly unified with Orbis's 2B Modern Frosted aesthetic.
  static Widget cinemaGlass({
    required Widget child,
    double borderRadius = radiusLg,
    double blurSigma = 16,
    bool enableBlur = true,
    EdgeInsetsGeometry? padding,
  }) {
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF0C1322).withValues(alpha: 0.78),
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

  /// Translucent Fluent sidebar tint.
  static Color sidebarSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? const Color(0xFF141C29).withValues(alpha: 0.74)
        : Colors.white.withValues(alpha: 0.62);
  }

  /// Translucent Fluent toolbar / status bar tint.
  static Color chromeSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? Colors.white.withValues(alpha: 0.04)
        : Colors.white.withValues(alpha: 0.52);
  }

  /// Lightweight inner card surface (zero BackdropFilter for fast scrolling).
  static Color panelSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? const Color(0xFF1C2636).withValues(alpha: 0.86)
        : Colors.white.withValues(alpha: 0.82);
  }

  /// Crisp hairline border colour.
  static Color hairline(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? Colors.white.withValues(alpha: 0.10)
        : const Color(0xFF0F172A).withValues(alpha: 0.08);
  }

  /// Light theme (Fluent Mica Frosted Light).
  static ThemeData light() => _build(Brightness.light);

  /// Dark theme (Fluent Obsidian Frosted Dark).
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      secondary: accent,
    );
    final isDark = brightness == Brightness.dark;
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: brightness,
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
      fontFamily: 'OrbisRounded',
      fontFamilyFallback: const <String>[
        'OrbisRoundedCJK',
        'PingFang SC',
        'HarmonyOS Sans SC',
        'MiSans',
        'Microsoft YaHei UI',
        'Noto Sans CJK SC',
        'Segoe UI',
        'Roboto',
      ],
    );
    final baseText = base.textTheme;
    final roundedTextTheme = baseText.copyWith(
      headlineMedium: baseText.headlineMedium?.copyWith(
        fontSize: 28,
        height: 1.25,
        letterSpacing: -0.2,
      ),
      headlineSmall: baseText.headlineSmall?.copyWith(
        fontSize: 24,
        height: 1.28,
        letterSpacing: -0.1,
      ),
      titleLarge: baseText.titleLarge?.copyWith(
        fontSize: 21,
        height: 1.3,
        fontWeight: FontWeight.w700,
      ),
      titleMedium: baseText.titleMedium?.copyWith(
        fontSize: 16.5,
        height: 1.32,
        fontWeight: FontWeight.w600,
      ),
      titleSmall: baseText.titleSmall?.copyWith(
        fontSize: 15,
        height: 1.32,
        fontWeight: FontWeight.w600,
      ),
      bodyLarge: baseText.bodyLarge?.copyWith(fontSize: 16, height: 1.4),
      bodyMedium: baseText.bodyMedium?.copyWith(fontSize: 14.5, height: 1.38),
      bodySmall: baseText.bodySmall?.copyWith(fontSize: 13.5, height: 1.36),
      labelLarge: baseText.labelLarge?.copyWith(
        fontSize: 14,
        height: 1.3,
        fontWeight: FontWeight.w600,
      ),
      labelMedium: baseText.labelMedium?.copyWith(
        fontSize: 13,
        height: 1.3,
        fontWeight: FontWeight.w600,
      ),
      labelSmall: baseText.labelSmall?.copyWith(fontSize: 12, height: 1.28),
    );
    return base.copyWith(
      textTheme: roundedTextTheme,
      primaryTextTheme: roundedTextTheme,
      scaffoldBackgroundColor: isDark
          ? const Color(0xFF0C1322)
          : const Color(0xFFE6EEF9),
      dividerTheme: DividerThemeData(
        space: 1,
        thickness: 1,
        color: isDark
            ? Colors.white.withValues(alpha: 0.09)
            : const Color(0xFF0F172A).withValues(alpha: 0.07),
      ),
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        backgroundColor: isDark
            ? const Color(0xFF141C29).withValues(alpha: 0.88)
            : Colors.white.withValues(alpha: 0.78),
        foregroundColor: scheme.onSurface,
        titleTextStyle: roundedTextTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      listTileTheme: const ListTileThemeData(
        dense: true,
        minVerticalPadding: 6,
        visualDensity: VisualDensity.compact,
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: isDark
            ? Colors.white.withValues(alpha: 0.07)
            : Colors.white.withValues(alpha: 0.78),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : const Color(0xFF0F172A).withValues(alpha: 0.10),
          ),
        ),
      ),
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
            ? const Color(0xFF141C29).withValues(alpha: 0.92)
            : Colors.white.withValues(alpha: 0.86),
        indicatorColor: scheme.primary.withValues(alpha: isDark ? 0.24 : 0.14),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      focusColor: focusRing.withValues(alpha: 0.28),
      popupMenuTheme: PopupMenuThemeData(
        color: isDark
            ? const Color(0xFF172133).withValues(alpha: 0.95)
            : const Color(0xFFFAFCFF).withValues(alpha: 0.96),
        elevation: 8,
        shadowColor: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : const Color(0xFF0F172A).withValues(alpha: 0.09),
          ),
        ),
      ),
      buttonTheme: ButtonThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),
    );
  }

  /// Performance-first 10-foot TV card decoration.
  ///
  /// Uses a crisp 2.5px focus ring and tinted surface instead of expensive
  /// blurred `BoxShadow`s so low-end ARM TV boxes stay locked at 60fps.
  static BoxDecoration focusableCard(
    BuildContext context, {
    required bool focused,
  }) {
    return BoxDecoration(
      color: focused ? tvCardFocused : tvCard,
      borderRadius: BorderRadius.circular(radiusLg),
      border: Border.all(
        color: focused ? focusRing : Colors.white.withValues(alpha: 0.10),
        width: focused ? 2.5 : 1,
      ),
    );
  }
}
