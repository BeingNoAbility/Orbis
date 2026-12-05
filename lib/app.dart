import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/router/app_router.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Root widget: design system + persisted theme/DPI text scale + router.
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
        final combinedScale = (mq.textScaler.scale(1.0) * fontScale).clamp(
          0.80,
          1.60,
        );
        return MediaQuery(
          data: mq.copyWith(textScaler: TextScaler.linear(combinedScale)),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
