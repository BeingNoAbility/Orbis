import 'package:material_ui/material_ui.dart';

/// Orbis design system.
///
/// A calm blue-grey file-manager palette with compact desktop metrics and a
/// clearly visible focus ring (required by the Android TV shell, where the whole
/// navigation model is D-pad focus).
abstract final class AppTheme {
  /// Seed colour shared by both brightness modes.
  static const Color seed = Color(0xFF3E6EA8);

  /// Accent used for running transfers and progress bars.
  static const Color accent = Color(0xFF2F9E8F);

  /// Focus ring colour for 10-foot UI.
  static const Color focusRing = Color(0xFF7FB2F0);

  /// Desktop row height (compact density).
  static const double desktopRowHeight = 40;

  /// Gap used by shells between major sections.
  static const double gutter = 16;

  /// Corner radius shared by cards, dialogs and tiles.
  static const double radius = 10;

  /// Light theme.
  static ThemeData light() => _build(Brightness.light);

  /// Dark theme.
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
          ? const Color(0xFF14171C)
          : const Color(0xFFF6F7F9),
      dividerTheme: DividerThemeData(
        space: 1,
        thickness: 1,
        color: scheme.outlineVariant.withValues(alpha: 0.5),
      ),
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 1,
        centerTitle: false,
        backgroundColor: isDark ? const Color(0xFF1B1F26) : Colors.white,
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
        fillColor: isDark ? const Color(0xFF1E232B) : Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(radius)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: isDark ? const Color(0xFF1B1F26) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius + 4),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 62,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        backgroundColor: isDark ? const Color(0xFF1B1F26) : Colors.white,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      focusColor: focusRing.withValues(alpha: 0.32),
      // A visible 2px ring is what makes D-pad navigation usable on a TV.
      buttonTheme: ButtonThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }

  /// Decoration used by the TV shell to show which card owns the focus.
  static BoxDecoration focusableCard(
    BuildContext context, {
    required bool focused,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return BoxDecoration(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(radius + 2),
      border: Border.all(
        color: focused ? focusRing : scheme.outlineVariant,
        width: focused ? 3 : 1,
      ),
      boxShadow: focused
          ? [
              BoxShadow(
                color: focusRing.withValues(alpha: 0.35),
                blurRadius: 18,
                spreadRadius: 2,
              ),
            ]
          : null,
    );
  }
}
