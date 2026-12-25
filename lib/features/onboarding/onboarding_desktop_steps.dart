import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/l10n/locale_autonyms.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/site_connection_form.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Desktop and Mobile/Tablet onboarding wizard views (Appearance -> Connect -> Ready).
class OnboardingDesktopSteps extends ConsumerWidget {
  /// Creates the desktop/mobile onboarding steps view.
  const OnboardingDesktopSteps({
    required this.step,
    required this.isMobile,
    required this.connectedSite,
    required this.onStepChanged,
    required this.onSiteConnected,
    required this.onComplete,
    this.onStartLocalFiles,
    super.key,
  });

  final int step;
  final bool isMobile;
  final ServerConfig? connectedSite;
  final ValueChanged<int> onStepChanged;
  final ValueChanged<ServerConfig> onSiteConnected;
  final void Function({bool loadRoot}) onComplete;
  final VoidCallback? onStartLocalFiles;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isMobile) {
      return _buildMobileWizard(context, ref);
    }
    return _buildDesktopWizard(context, ref);
  }

  Widget _buildDesktopWizard(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final steps = <(IconData, String)>[
      (Icons.palette_outlined, strings.appearance),
      (Icons.cloud_outlined, strings.connectServer),
      (Icons.rocket_launch_outlined, strings.ready),
    ];

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          onComplete();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: AppTheme.micaBackdrop(
          context,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 840,
                  maxHeight: 650,
                ),
                child: AppTheme.frostedPanel(
                  context,
                  elevated: true,
                  borderRadius: 22,
                  child: Row(
                    children: [
                      _buildDesktopBrandRail(theme, scheme, strings, steps),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: _buildStepBody(context, ref),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopBrandRail(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations strings,
    List<(IconData, String)> steps,
  ) {
    return Container(
      width: 252,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            scheme.primary.withValues(alpha: 0.16),
            scheme.primaryContainer.withValues(alpha: 0.08),
          ],
        ),
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AppTheme.brandLogo(size: 40),
              const SizedBox(width: 12),
              Text(
                'Orbis',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            strings.highPerformanceOpenlistWebdavMedia,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 28),
          for (var i = 0; i < steps.length; i++) ...[
            _DesktopStepPill(
              index: i + 1,
              icon: steps[i].$1,
              label: steps[i].$2,
              active: step == i,
              done: step > i,
            ),
            const SizedBox(height: 12),
          ],
          const Spacer(),
          if (onStartLocalFiles != null) ...[
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
                onPressed: onStartLocalFiles,
                icon: const Icon(Icons.folder_open_rounded, size: 17),
                label: Text(
                  strings.startWithLocalFiles,
                  softWrap: true,
                  maxLines: 2,
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          TextButton.icon(
            onPressed: onComplete,
            icon: const Icon(Icons.skip_next_rounded, size: 17),
            label: Text(strings.skipForNow),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileWizard(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      body: AppTheme.micaBackdrop(
        context,
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 12, 6),
                child: Row(
                  children: [
                    AppTheme.brandLogo(size: 32),
                    const SizedBox(width: 10),
                    Text(
                      'Orbis',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${step + 1} / 3',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: onComplete,
                      child: Text(strings.skip),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: (step + 1) / 3,
                    minHeight: 4,
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
                  child: AppTheme.frostedPanel(
                    context,
                    elevated: true,
                    enableBlur: false,
                    borderRadius: 20,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: _buildStepBody(context, ref),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStepBody(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return switch (step) {
      0 => _buildStep0Appearance(
        theme: theme,
        scheme: scheme,
        strings: strings,
        settings: settings,
        settingsNotifier: settingsNotifier,
      ),
      1 => _buildStep1ConnectSite(theme: theme, strings: strings),
      _ => _buildStep2Ready(
        context,
        ref,
        theme: theme,
        scheme: scheme,
        strings: strings,
        settings: settings,
        settingsNotifier: settingsNotifier,
      ),
    };
  }

  Widget _buildStep0Appearance({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required AppSettingsState settings,
    required AppSettingsNotifier settingsNotifier,
  }) {
    final compactStyle = isMobile
        ? const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: isMobile ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Text(
          strings.welcomeToOrbis,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          strings.setUpYourAppearanceLanguage,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 22),
        Text(
          strings.languageLabel,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        _buildLanguageSelector(
          strings: strings,
          settings: settings,
          settingsNotifier: settingsNotifier,
          compactStyle: compactStyle,
        ),
        const SizedBox(height: 18),
        Text(
          strings.themeModeLabel,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        _buildThemeModeSelector(
          strings: strings,
          settings: settings,
          settingsNotifier: settingsNotifier,
          compactStyle: compactStyle,
        ),
        if (!isMobile) const Spacer() else const SizedBox(height: 26),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            FilledButton.icon(
              onPressed: () => onStepChanged(1),
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
              label: Text(strings.nextConnectServer),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLanguageSelector({
    required AppLocalizations strings,
    required AppSettingsState settings,
    required AppSettingsNotifier settingsNotifier,
    required ButtonStyle? compactStyle,
  }) {
    return SegmentedButton<AppLanguagePreference>(
      showSelectedIcon: !isMobile,
      style: compactStyle,
      segments: <ButtonSegment<AppLanguagePreference>>[
        ButtonSegment<AppLanguagePreference>(
          value: AppLanguagePreference.system,
          label: Text(
            strings.themeSystem,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const ButtonSegment<AppLanguagePreference>(
          value: AppLanguagePreference.zh,
          label: Text(
            LocaleAutonyms.zh,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const ButtonSegment<AppLanguagePreference>(
          value: AppLanguagePreference.en,
          label: Text(
            LocaleAutonyms.en,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
      selected: <AppLanguagePreference>{settings.languagePreference},
      onSelectionChanged: (sel) =>
          settingsNotifier.setLanguagePreference(sel.first),
    );
  }

  Widget _buildThemeModeSelector({
    required AppLocalizations strings,
    required AppSettingsState settings,
    required AppSettingsNotifier settingsNotifier,
    required ButtonStyle? compactStyle,
  }) {
    return SegmentedButton<ThemeMode>(
      showSelectedIcon: !isMobile,
      style: compactStyle,
      segments: <ButtonSegment<ThemeMode>>[
        ButtonSegment<ThemeMode>(
          value: ThemeMode.system,
          icon: isMobile
              ? null
              : const Icon(Icons.brightness_auto_outlined, size: 16),
          label: Text(
            strings.themeSystem,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ButtonSegment<ThemeMode>(
          value: ThemeMode.light,
          icon: isMobile
              ? null
              : const Icon(Icons.light_mode_outlined, size: 16),
          label: Text(
            strings.themeLight,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ButtonSegment<ThemeMode>(
          value: ThemeMode.dark,
          icon: isMobile
              ? null
              : const Icon(Icons.dark_mode_outlined, size: 16),
          label: Text(
            strings.themeDark,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
      selected: <ThemeMode>{settings.themeMode},
      onSelectionChanged: (sel) => settingsNotifier.setThemeMode(sel.first),
    );
  }

  Widget _buildStep1ConnectSite({
    required ThemeData theme,
    required AppLocalizations strings,
  }) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: strings.wizardStepBack,
                visualDensity: VisualDensity.compact,
                onPressed: () => onStepChanged(0),
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  strings.connectYourFirstSite,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      (isMobile
                              ? theme.textTheme.titleMedium
                              : theme.textTheme.titleLarge)
                          ?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              if (!isMobile)
                TextButton(
                  onPressed: () => onStepChanged(2),
                  child: Text(strings.later),
                ),
            ],
          ),
          const SizedBox(height: 10),
          SiteConnectionForm(
            compact: true,
            saveLabel: strings.connectContinue,
            onSaved: onSiteConnected,
          ),
        ],
      ),
    );
  }

  Widget _buildStep2Ready(
    BuildContext context,
    WidgetRef ref, {
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required AppSettingsState settings,
    required AppSettingsNotifier settingsNotifier,
  }) {
    final isAndroid = Theme.of(context).platform == TargetPlatform.android;
    final successColor = theme.brightness == Brightness.dark
        ? OrbisPalettes.successDark
        : OrbisPalettes.successLight;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: isMobile ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: successColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                Icons.check_circle_rounded,
                color: successColor,
                size: 26,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.youReAllSet,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    connectedSite != null
                        ? (ref.watch(secretStoreProvider).isPersistent
                              ? strings.connectedPasswordStoredInOs(
                                  connectedSite!.name,
                                )
                              : strings.connectedPasswordInSessionMemory(
                                  connectedSite!.name,
                                ))
                        : strings.youCanAddOpenlistOr,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        if (isAndroid)
          ..._buildStep2AndroidPreset(
            theme: theme,
            scheme: scheme,
            strings: strings,
            settings: settings,
            settingsNotifier: settingsNotifier,
          )
        else
          ..._buildStep2DesktopPreset(
            theme: theme,
            scheme: scheme,
            strings: strings,
            settings: settings,
            settingsNotifier: settingsNotifier,
          ),
        if (!isMobile) const Spacer() else const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: () => onStepChanged(1),
              icon: const Icon(Icons.arrow_back_rounded, size: 17),
              label: Text(strings.wizardStepBack),
            ),
            FilledButton.icon(
              onPressed: () => onComplete(loadRoot: connectedSite != null),
              icon: const Icon(Icons.play_arrow_rounded, size: 19),
              label: Text(strings.startUsingOrbis),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildStep2AndroidPreset({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required AppSettingsState settings,
    required AppSettingsNotifier settingsNotifier,
  }) {
    final normalizedAndroidHwdec = settings.hwdecMode == HwdecMode.disabled
        ? HwdecMode.disabled
        : HwdecMode.autoSafe;
    return <Widget>[
      Text(
        strings.hwdecModeTitle,
        style: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 8),
      SegmentedButton<HwdecMode>(
        showSelectedIcon: !isMobile,
        style: isMobile
            ? const ButtonStyle(
                visualDensity: VisualDensity.compact,
                padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
                  EdgeInsets.symmetric(horizontal: 6),
                ),
              )
            : null,
        segments: <ButtonSegment<HwdecMode>>[
          ButtonSegment<HwdecMode>(
            value: HwdecMode.autoSafe,
            label: Text(
              strings.media3HwdecAuto,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          ButtonSegment<HwdecMode>(
            value: HwdecMode.disabled,
            label: Text(
              strings.media3HwdecSw,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
        selected: <HwdecMode>{normalizedAndroidHwdec},
        onSelectionChanged: (sel) => settingsNotifier.setHwdecMode(sel.first),
      ),
      const SizedBox(height: 8),
      Text(
        strings.media3EngineSummary,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    ];
  }

  List<Widget> _buildStep2DesktopPreset({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required AppSettingsState settings,
    required AppSettingsNotifier settingsNotifier,
  }) {
    return <Widget>[
      Text(
        strings.videoQualityTitle,
        style: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 8),
      SegmentedButton<VideoQualityProfile>(
        segments: <ButtonSegment<VideoQualityProfile>>[
          ButtonSegment<VideoQualityProfile>(
            value: VideoQualityProfile.fast,
            label: Text(strings.qualityFast),
          ),
          ButtonSegment<VideoQualityProfile>(
            value: VideoQualityProfile.balanced,
            label: Text(strings.balanced),
          ),
          ButtonSegment<VideoQualityProfile>(
            value: VideoQualityProfile.high,
            label: Text(strings.high),
          ),
        ],
        selected: <VideoQualityProfile>{settings.videoQualityProfile},
        onSelectionChanged: (sel) =>
            settingsNotifier.setVideoQualityProfile(sel.first),
      ),
      const SizedBox(height: 18),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              strings.desktopQuickShortcuts,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              strings.ctrlTNewTabCtrl,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    ];
  }
}

class _DesktopStepPill extends StatelessWidget {
  const _DesktopStepPill({
    required this.index,
    required this.icon,
    required this.label,
    required this.active,
    required this.done,
  });

  final int index;
  final IconData icon;
  final String label;
  final bool active;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final doneColor = theme.brightness == Brightness.dark
        ? OrbisPalettes.successDark
        : OrbisPalettes.successLight;
    final fg = active
        ? scheme.primary
        : done
        ? doneColor
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: active
            ? scheme.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: active
              ? scheme.primary.withValues(alpha: 0.35)
              : Colors.transparent,
        ),
      ),
      child: Row(
        children: [
          Icon(done ? Icons.check_circle_rounded : icon, size: 18, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$index. $label',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? scheme.onSurface : scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
