import 'package:material_ui/material_ui.dart';

/// Orbis design system:
/// - Desktop & Mobile: Modern Fluent / Frosted layered surfaces (2B) built with
///   lightweight elevation & translucent tint tokens (zero per-item `BackdropFilter`
///   in scrolling lists so 60/120fps stays rock-solid).
/// - Android TV: Independent 10-foot Dark Cinema palette with GPU-friendly
///   focus rings (no heavy blur shadows on low-end ARM TV boxes).
abstract final class AppTheme {
  /// Primary Fluent azure-blue seed colour.
  static const Color seed = Color(0xFF2563EB);

  /// Secondary teal accent for active transfers and progress indicators.
  static const Color accent = Color(0xFF14B8A6);

  /// High-visibility focus ring colour for 10-foot TV UI.
  static const Color focusRing = Color(0xFF60A5FA);

  /// Desktop row height (Windows Explorer-inspired compact density).
  static const double desktopRowHeight = 40;

  /// Gap used by shells between major sections.
  static const double gutter = 16;

  /// Corner radius shared by cards, dialogs and tiles.
  static const double radius = 10;

  /// TV cinema background surface.
  static const Color tvCanvas = Color(0xFF0B0E14);

  /// TV cinema card surface.
  static const Color tvCard = Color(0xFF151A23);

  /// TV cinema focused card surface.
  static const Color tvCardFocused = Color(0xFF1D293B);

  /// Layered Fluent sidebar surface (frosted Mica feel without blur jank).
  static Color sidebarSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFF161B23) : const Color(0xFFECEFF5);
  }

  /// Layered Fluent toolbar / status bar surface.
  static Color chromeSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFF191F29) : const Color(0xFFF7F9FC);
  }

  /// Elevated card / inspector surface.
  static Color panelSurface(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFF1B222C) : const Color(0xFFFFFFFF);
  }

  /// Subtle 1px hairline border colour.
  static Color hairline(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.07);
  }

  /// Light theme (Fluent Mica Light).
  static ThemeData light() => _build(Brightness.light);

  /// Dark theme (Fluent Obsidian Dark).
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
      visualDensity: VisualDensity.compact,
      splashFactory: InkSparkle.splashFactory,
    );
    return base.copyWith(
      scaffoldBackgroundColor: isDark
          ? const Color(0xFF11151B)
          : const Color(0xFFF3F5F9),
      dividerTheme: DividerThemeData(
        space: 1,
        thickness: 1,
        color: isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.07),
      ),
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        backgroundColor: isDark
            ? const Color(0xFF191F29)
            : const Color(0xFFF7F9FC),
        foregroundColor: scheme.onSurface,
        titleTextStyle: base.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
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
            ? const Color(0xFF1F2632)
            : Colors.white.withValues(alpha: 0.92),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.1)
                : Colors.black.withValues(alpha: 0.1),
          ),
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: isDark ? const Color(0xFF1B222C) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.black.withValues(alpha: 0.06),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: isDark ? const Color(0xFF1B222C) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius + 4),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 62,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        backgroundColor: isDark
            ? const Color(0xFF161B23)
            : const Color(0xFFF7F9FC),
        indicatorColor: scheme.primary.withValues(alpha: isDark ? 0.22 : 0.14),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      focusColor: focusRing.withValues(alpha: 0.28),
      buttonTheme: ButtonThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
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
      borderRadius: BorderRadius.circular(radius + 2),
      border: Border.all(
        color: focused ? focusRing : Colors.white.withValues(alpha: 0.09),
        width: focused ? 2.5 : 1,
      ),
    );
  }
}
