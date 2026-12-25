import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/window_control_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/router/app_router.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Root widget: design system + persisted theme/DPI text scale + DWM title bar sync + router.
class OrbisApp extends ConsumerWidget {
  /// Creates the app.
  const OrbisApp({super.key});

  /// Delegates composed for Flutter 3.50 + `package:material_ui`: combines
  /// Orbis's generated [AppLocalizations.delegate] with `package:material_ui`'s
  /// [GlobalMaterialLocalizations.delegates] so `MaterialLocalizations.of`
  /// resolves cleanly on non-English locales (such as `zh`) inside `showDialog`.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider) ||
        ref.watch(formFactorOverrideProvider) == AppFormFactor.tv;
    final effectiveThemeMode = isTv ? ThemeMode.dark : themeMode;
    final fontScale = ref.watch(
      appSettingsProvider.select((s) => s.uiFontScale),
    );
    final langPref = ref.watch(
      appSettingsProvider.select((s) => s.languagePreference),
    );
    final explicitLocale = switch (langPref) {
      AppLanguagePreference.zh => const Locale('zh'),
      AppLanguagePreference.en => const Locale('en'),
      AppLanguagePreference.system => null,
    };
    final l10n = ref.watch(appLocalizationsProvider);
    return MaterialApp.router(
      title: 'Orbis',
      debugShowCheckedModeBanner: false,
      locale: explicitLocale,
      localizationsDelegates: localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: effectiveThemeMode,
      routerConfig: router,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        final isDark = Theme.of(context).brightness == Brightness.dark;
        // WCAG 2.1 AA 1.4.4 Resize Text: allow up to 200% combined scaling.
        final combinedScale = (mq.textScaler.scale(1.0) * fontScale).clamp(
          0.80,
          2.00,
        );
        return _TitleBarThemeSync(
          isDark: isDark,
          showTrayLabel: l10n.trayShowOrbis,
          quitTrayLabel: l10n.trayQuitOrbis,
          child: MediaQuery(
            data: mq.copyWith(textScaler: TextScaler.linear(combinedScale)),
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
    );
  }
}

class _TitleBarThemeSync extends ConsumerStatefulWidget {
  const _TitleBarThemeSync({
    required this.isDark,
    required this.showTrayLabel,
    required this.quitTrayLabel,
    required this.child,
  });

  final bool isDark;
  final String showTrayLabel;
  final String quitTrayLabel;
  final Widget child;

  @override
  ConsumerState<_TitleBarThemeSync> createState() => _TitleBarThemeSyncState();
}

class _TitleBarThemeSyncState extends ConsumerState<_TitleBarThemeSync> {
  bool? _lastSyncedDark;
  String? _lastShowTrayLabel;
  String? _lastQuitTrayLabel;
  AppLifecycleListener? _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _syncTheme();
    _syncTrayLabels();
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.linux)) {
      _lifecycleListener = AppLifecycleListener(
        onExitRequested: () async {
          final repo = ref.read(coreRepositoryProvider);
          try {
            await repo.stopLocalOpenList().timeout(const Duration(seconds: 2));
          } catch (error) {
            if (kDebugMode) {
              debugPrint('OrbisApp exit stopLocalOpenList: $error');
            }
          }
          try {
            await repo.shutdownCore().timeout(const Duration(seconds: 2));
          } catch (error) {
            if (kDebugMode) {
              debugPrint('OrbisApp exit shutdownCore: $error');
            }
          }
          return AppExitResponse.exit;
        },
      );
    }
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _TitleBarThemeSync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isDark != widget.isDark) {
      _syncTheme();
    }
    if (oldWidget.showTrayLabel != widget.showTrayLabel ||
        oldWidget.quitTrayLabel != widget.quitTrayLabel) {
      _syncTrayLabels();
    }
  }

  void _syncTheme() {
    if (_lastSyncedDark == widget.isDark) return;
    _lastSyncedDark = widget.isDark;
    unawaited(
      WindowControlBridge.setTitleBarAppearance(
        isDark: widget.isDark,
        captionColorRgb: widget.isDark ? 0x151B28 : 0xF2F6FC,
        textColorRgb: widget.isDark ? 0xF0F4FA : 0x161E2E,
      ),
    );
    unawaited(
      WindowControlBridge.setCloseToTray(
        enabled: ref.read(appSettingsProvider).closeToTray,
      ),
    );
  }

  void _syncTrayLabels() {
    if (_lastShowTrayLabel == widget.showTrayLabel &&
        _lastQuitTrayLabel == widget.quitTrayLabel) {
      return;
    }
    _lastShowTrayLabel = widget.showTrayLabel;
    _lastQuitTrayLabel = widget.quitTrayLabel;
    unawaited(
      WindowControlBridge.setTrayLabels(
        showLabel: widget.showTrayLabel,
        quitLabel: widget.quitTrayLabel,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
