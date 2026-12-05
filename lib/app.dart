import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/router/app_router.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Root widget: design system + persisted theme/DPI text scale + DWM title bar sync + router.
class OrbisApp extends ConsumerWidget {
  /// Creates the app.
  const OrbisApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final fontScale = ref.watch(appSettingsProvider).uiFontScale;
    return MaterialApp.router(
      title: 'Orbis',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      routerConfig: router,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final combinedScale = (mq.textScaler.scale(1.0) * fontScale).clamp(
          0.80,
          1.60,
        );
        return _TitleBarThemeSync(
          isDark: isDark,
          child: MediaQuery(
            data: mq.copyWith(textScaler: TextScaler.linear(combinedScale)),
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
    );
  }
}

class _TitleBarThemeSync extends StatefulWidget {
  const _TitleBarThemeSync({required this.isDark, required this.child});

  final bool isDark;
  final Widget child;

  @override
  State<_TitleBarThemeSync> createState() => _TitleBarThemeSyncState();
}

class _TitleBarThemeSyncState extends State<_TitleBarThemeSync> {
  bool? _lastSyncedDark;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _TitleBarThemeSync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isDark != widget.isDark) {
      _sync();
    }
  }

  void _sync() {
    if (_lastSyncedDark == widget.isDark) return;
    _lastSyncedDark = widget.isDark;
    unawaited(
      WindowControlBridge.setTitleBarAppearance(
        isDark: widget.isDark,
        captionColorRgb: widget.isDark ? 0x151B28 : 0xF2F6FC,
        textColorRgb: widget.isDark ? 0xF0F4FA : 0x161E2E,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
