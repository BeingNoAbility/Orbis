import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/l10n/locale_autonyms.dart';
import 'package:orbis/core/platform/update_checker_service.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/settings/settings_shared.dart';
import 'package:orbis/features/settings/settings_update_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// 10-foot Android TV Settings view: classic living-room split-pane layout
/// (left D-pad category rail + right large focusable option cards) calibrated
/// for 960x540 dp (xhdpi 2.0x) TV screens with deterministic D-pad traversal
/// (Left from any right-pane option always returns to the active category,
/// Right returns to the remembered option in that category, 0px focus jitter).
class TvSettingsView extends ConsumerStatefulWidget {
  /// Creates the TV settings view.
  const TvSettingsView({super.key});

  @override
  ConsumerState<TvSettingsView> createState() => _TvSettingsViewState();
}

class _TvSettingsViewState extends ConsumerState<TvSettingsView> {
  static const int _categoryCount = 3;

  int _selectedCategory = 0;
  bool _checkingUpdates = false;

  late final List<FocusNode> _categoryNodes = List<FocusNode>.generate(
    _categoryCount,
    (i) => FocusNode(debugLabel: 'tv-settings-cat-$i'),
    growable: false,
  );

  final Map<String, FocusNode> _optionNodes = <String, FocusNode>{};
  final Map<int, int> _rememberedOptionByCategory = <int, int>{};

  @override
  void dispose() {
    for (final node in _categoryNodes) {
      node.dispose();
    }
    for (final node in _optionNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _optionNode(int category, int index) {
    return _optionNodes.putIfAbsent(
      '$category:$index',
      () => FocusNode(debugLabel: 'tv-settings-opt-$category-$index'),
    );
  }

  void _focusCategory(int index) {
    final safe = index.clamp(0, _categoryNodes.length - 1);
    _categoryNodes[safe].requestFocus();
  }

  void _focusRightPaneOption(int category, int optionCount) {
    if (optionCount <= 0) return;
    final remembered = (_rememberedOptionByCategory[category] ?? 0).clamp(
      0,
      optionCount - 1,
    );
    final target = _optionNode(category, remembered);
    if (target.context != null) {
      TvLinearFocusHelper.focusAndReveal(target);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final node = _optionNode(category, remembered);
        if (node.context != null) {
          TvLinearFocusHelper.focusAndReveal(node);
        }
      });
    }
  }

  Future<void> _openExternalPlayerPicker({
    required bool isAudio,
    required int restoreOptionIndex,
  }) async {
    final restoreNode = _optionNode(0, restoreOptionIndex);
    await showAndroidExternalPlayerPickerDialog(
      context,
      ref,
      isAudio: isAudio,
      isTvOverride: true,
    );
    if (mounted && restoreNode.context != null) {
      TvLinearFocusHelper.focusAndReveal(restoreNode);
    }
  }

  List<_TvSettingOptionSpec> _buildPlaybackOptions(
    AppSettingsState settings,
    AppSettingsNotifier settingsNotifier,
    AppLocalizations strings,
  ) {
    return <_TvSettingOptionSpec>[
      _TvSettingOptionSpec(
        icon: Icons.memory_outlined,
        title: strings.hwdecModeTitle,
        subtitle: strings.switchToSoftwareDecodeIf,
        valueLabel: androidHwdecModeLabel(settings.hwdecMode, strings),
        onTap: () {
          final next = settings.hwdecMode == HwdecMode.disabled
              ? HwdecMode.autoSafe
              : HwdecMode.disabled;
          settingsNotifier.setHwdecMode(next);
        },
      ),
      _TvSettingOptionSpec(
        icon: Icons.hdr_on_rounded,
        title: strings.hdrToneMappingTitle,
        subtitle: strings.media3HdrSubtitle,
        valueLabel: androidHdrToneMappingLabel(
          settings.hdrToneMapping,
          strings,
        ),
        onTap: () {
          final next = settings.hdrToneMapping == HdrToneMapping.auto
              ? HdrToneMapping.bt2446a
              : HdrToneMapping.auto;
          settingsNotifier.setHdrToneMapping(next);
        },
      ),
      _TvSettingOptionSpec(
        icon: Icons.fast_forward_rounded,
        title: strings.seekForwardBackStep,
        subtitle: strings.pressOkToCycle5s,
        valueLabel: '${settings.playerSeekSeconds}s',
        onTap: () {
          const presets = <int>[5, 10, 15, 30, 60];
          final idx = presets.indexOf(settings.playerSeekSeconds);
          final next = presets[(idx + 1) % presets.length];
          settingsNotifier.setPlayerSeekSeconds(next);
        },
      ),
      _TvSettingOptionSpec(
        icon: Icons.open_in_new_rounded,
        title: strings.externalPlayerSyncProgressTitle,
        subtitle: strings.externalPlayerSyncProgressSubtitle,
        valueLabel: settings.externalPlayerSyncProgress
            ? strings.l10nOn
            : strings.off,
        highlighted: settings.externalPlayerSyncProgress,
        onTap: () => settingsNotifier.setExternalPlayerSyncProgress(
          !settings.externalPlayerSyncProgress,
        ),
      ),
      _TvSettingOptionSpec(
        icon: Icons.smart_display_outlined,
        title: strings.defaultExternalVideoPlayer,
        subtitle: strings.externalPlayerDetectedApps,
        valueLabel:
            settings.androidExternalVideoPlayer?.label ??
            strings.externalPlayerAskEveryTime,
        highlighted: settings.androidExternalVideoPlayer != null,
        onTap: () => unawaited(
          _openExternalPlayerPicker(isAudio: false, restoreOptionIndex: 4),
        ),
      ),
      _TvSettingOptionSpec(
        icon: Icons.music_note_outlined,
        title: strings.defaultExternalAudioPlayer,
        subtitle: strings.externalPlayerDetectedApps,
        valueLabel:
            settings.androidExternalAudioPlayer?.label ??
            strings.externalPlayerAskEveryTime,
        highlighted: settings.androidExternalAudioPlayer != null,
        onTap: () => unawaited(
          _openExternalPlayerPicker(isAudio: true, restoreOptionIndex: 5),
        ),
      ),
    ];
  }

  List<_TvSettingOptionSpec> _buildSubtitleOptions(
    AppSettingsState settings,
    AppSettingsNotifier settingsNotifier,
    AppLocalizations strings,
  ) {
    return <_TvSettingOptionSpec>[
      _TvSettingOptionSpec(
        icon: Icons.format_size_outlined,
        title: strings.subtitleScaleTitle,
        subtitle: strings.subtitleTextOnlyNote,
        valueLabel: '${(settings.subtitleScale * 100).round()}%',
        onTap: () {
          const scales = <double>[0.8, 1.0, 1.2, 1.4];
          final idx = scales.indexOf(settings.subtitleScale);
          final next = scales[(idx + 1) % scales.length];
          settingsNotifier.setSubtitleScale(next);
        },
      ),
      _TvSettingOptionSpec(
        icon: Icons.vertical_align_bottom_outlined,
        title: strings.subtitlePosTitle,
        subtitle: strings.pressOkToCycleSubtitlePos,
        valueLabel: '${settings.subtitlePos}%',
        onTap: () {
          const positions = <int>[85, 90, 95, 100];
          final idx = positions.indexOf(settings.subtitlePos);
          final next = positions[(idx + 1) % positions.length];
          settingsNotifier.setSubtitlePos(next);
        },
      ),
    ];
  }

  List<_TvSettingOptionSpec> _buildLookOptions(
    BuildContext context,
    AppSettingsState settings,
    AppSettingsNotifier settingsNotifier,
    AppLocalizations strings,
  ) {
    return <_TvSettingOptionSpec>[
      _TvSettingOptionSpec(
        icon: Icons.movie_filter_rounded,
        title: strings.mediaOnlyFilterVideoAudio,
        subtitle: strings.hidesNfoAssSrtAnd,
        valueLabel: settings.tvMediaOnlyFilter
            ? strings.l10nOn
            : strings.showAll,
        highlighted: settings.tvMediaOnlyFilter,
        onTap: () =>
            settingsNotifier.setTvMediaOnlyFilter(!settings.tvMediaOnlyFilter),
      ),
      _TvSettingOptionSpec(
        icon: Icons.translate_rounded,
        title: strings.languageLabel,
        subtitle: strings.pressOkToCycleSystem,
        valueLabel: switch (settings.languagePreference) {
          AppLanguagePreference.system => strings.themeSystem,
          AppLanguagePreference.zh => LocaleAutonyms.zh,
          AppLanguagePreference.en => LocaleAutonyms.en,
        },
        onTap: () {
          const order = AppLanguagePreference.values;
          final next =
              order[(order.indexOf(settings.languagePreference) + 1) %
                  order.length];
          settingsNotifier.setLanguagePreference(next);
        },
      ),
      _TvSettingOptionSpec(
        icon: Icons.cleaning_services_outlined,
        title: strings.manageAppCache,
        subtitle: strings.selectivelyClearDirectoryArtworkStaging,
        valueLabel: strings.manageCacheAction,
        onTap: () => unawaited(showGranularCacheManagerDialog(context, ref)),
      ),
      _TvSettingOptionSpec(
        icon: Icons.sync_alt_rounded,
        title: strings.crossDeviceConfigSyncDetail,
        subtitle: strings.generateSyncQrOrImport,
        valueLabel: strings.l10nSync,
        onTap: () => unawaited(showConfigSyncDialog(context)),
      ),
      _TvSettingOptionSpec(
        icon: Icons.auto_awesome_outlined,
        title: strings.runSetupWizardAgain,
        subtitle: strings.reOpenTheWelcomeGuide,
        valueLabel: strings.launch,
        onTap: () => unawaited(context.push('/onboarding')),
      ),
      if (kAllowManualUpdateCheck &&
          (ref.watch(allowManualUpdateCheckProvider).value ?? false))
        _TvSettingOptionSpec(
          icon: Icons.system_update_alt_rounded,
          title: strings.checkForUpdates,
          subtitle: _checkingUpdates
              ? strings.checkingForUpdates
              : strings.checkForUpdatesSubtitle,
          valueLabel: ref.watch(appVersionLabelProvider),
          onTap: () {
            if (_checkingUpdates) return;
            setState(() => _checkingUpdates = true);
            unawaited(
              runManualUpdateCheckFlow(
                context,
                ref,
                onCheckFinished: () {
                  if (mounted && _checkingUpdates) {
                    setState(() => _checkingUpdates = false);
                  }
                },
              ).whenComplete(() {
                if (mounted && _checkingUpdates) {
                  setState(() => _checkingUpdates = false);
                }
              }),
            );
          },
        ),
    ];
  }

  List<_TvSettingOptionSpec> _buildOptionSpecs(
    BuildContext context,
    AppSettingsState settings,
    AppSettingsNotifier settingsNotifier,
    AppLocalizations strings,
  ) {
    return switch (_selectedCategory) {
      0 => _buildPlaybackOptions(settings, settingsNotifier, strings),
      1 => _buildSubtitleOptions(settings, settingsNotifier, strings),
      _ => _buildLookOptions(context, settings, settingsNotifier, strings),
    };
  }

  Widget _buildCategoryRail(
    List<(IconData, String)> categories,
    int optionCount,
    AppLocalizations strings,
  ) {
    return SizedBox(
      width: 248,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: TvPalette.surface.withValues(alpha: 0.88),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < categories.length; i++) ...[
              _TvCategoryTile(
                focusNode: _categoryNodes[i],
                icon: categories[i].$1,
                label: categories[i].$2,
                selected: _selectedCategory == i,
                autofocus: i == 0,
                onSelect: () => setState(() => _selectedCategory = i),
                onDirectionalKey: (event) => TvLinearFocusHelper.handleRailKey(
                  event,
                  current: _categoryNodes[i],
                  nodes: _categoryNodes,
                  onMoveRight: () =>
                      _focusRightPaneOption(_selectedCategory, optionCount),
                  clampVertical: true,
                  clampLeft: true,
                  clampRight: true,
                ),
              ),
              const SizedBox(height: 8),
            ],
            const Spacer(),
            _buildBrandFooter(strings),
          ],
        ),
      ),
    );
  }

  Widget _buildBrandFooter(AppLocalizations strings) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AppTheme.brandLogo(size: 24),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Orbis TV',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                ref.watch(appVersionLabelProvider),
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.72),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            strings.aboutSubtitle,
            style: const TextStyle(
              color: TvPalette.textMuted,
              fontSize: 11,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOptionsPane(
    String categoryTitle,
    List<_TvSettingOptionSpec> optionSpecs,
    List<FocusNode> activeOptionNodes,
  ) {
    return Expanded(
      child: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 14),
            child: Semantics(
              header: true,
              child: Text(
                categoryTitle,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          for (var i = 0; i < optionSpecs.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            _TvOptionCard(
              focusNode: activeOptionNodes[i],
              icon: optionSpecs[i].icon,
              title: optionSpecs[i].title,
              subtitle: optionSpecs[i].subtitle,
              valueLabel: optionSpecs[i].valueLabel,
              highlighted: optionSpecs[i].highlighted,
              onTap: optionSpecs[i].onTap,
              onFocused: () {
                _rememberedOptionByCategory[_selectedCategory] = i;
              },
              onDirectionalKey: (event) => TvLinearFocusHelper.handleRailKey(
                event,
                current: activeOptionNodes[i],
                nodes: activeOptionNodes,
                onMoveLeft: () => _focusCategory(_selectedCategory),
                clampVertical: true,
                clampLeft: true,
                clampRight: true,
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appLocalizationsProvider);
    final categories = <(IconData, String)>[
      (Icons.video_settings_rounded, strings.playback),
      (Icons.closed_caption_rounded, strings.subtitlesAudio),
      (Icons.palette_rounded, strings.browsingLook),
    ];
    final optionSpecs = _buildOptionSpecs(
      context,
      settings,
      settingsNotifier,
      strings,
    );
    final activeOptionNodes = List<FocusNode>.generate(
      optionSpecs.length,
      (i) => _optionNode(_selectedCategory, i),
      growable: false,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 12, 32, 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildCategoryRail(categories, optionSpecs.length, strings),
          const SizedBox(width: 24),
          _buildOptionsPane(
            categories[_selectedCategory].$2,
            optionSpecs,
            activeOptionNodes,
          ),
        ],
      ),
    );
  }
}

class _TvSettingOptionSpec {
  const _TvSettingOptionSpec({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.valueLabel,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String valueLabel;
  final VoidCallback onTap;
  final bool highlighted;
}

class _TvCategoryTile extends StatelessWidget {
  const _TvCategoryTile({
    required this.focusNode,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onSelect,
    required this.onDirectionalKey,
    this.autofocus = false,
  });

  final FocusNode focusNode;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onSelect;
  final KeyEventResult Function(KeyEvent event) onDirectionalKey;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      autofocus: autofocus,
      selected: selected,
      borderRadius: 14,
      borderWidth: 2.0,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      backgroundColor: selected
          ? AppTheme.focusRing.withValues(alpha: 0.2)
          : Colors.transparent,
      focusedBackgroundColor: selected
          ? AppTheme.focusRing.withValues(alpha: 0.24)
          : Colors.white.withValues(alpha: 0.08),
      borderColor: selected
          ? AppTheme.focusRing.withValues(alpha: 0.45)
          : Colors.transparent,
      focusedBorderColor: AppTheme.focusRing,
      onFocusChange: (focused) {
        if (focused) onSelect();
      },
      onDirectionalKey: onDirectionalKey,
      onPressed: () {
        focusNode.requestFocus();
        onSelect();
      },
      builder: (context, focused) {
        final active = selected || focused;
        return Row(
          children: [
            Icon(
              icon,
              size: 22,
              color: active
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.60),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? Colors.white : TvPalette.textSecondary,
                  fontSize: 16,
                  // Constant fontWeight avoids subtle horizontal text shifts on focus.
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _TvOptionCard extends StatelessWidget {
  const _TvOptionCard({
    required this.focusNode,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.valueLabel,
    required this.onTap,
    required this.onFocused,
    required this.onDirectionalKey,
    this.highlighted = false,
  });

  final FocusNode focusNode;
  final IconData icon;
  final String title;
  final String subtitle;
  final String valueLabel;
  final VoidCallback onTap;
  final VoidCallback onFocused;
  final KeyEventResult Function(KeyEvent event) onDirectionalKey;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      borderRadius: 18,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      backgroundColor: TvPalette.card.withValues(alpha: 0.9),
      focusedBackgroundColor: TvPalette.cardFocused,
      borderColor: Colors.white.withValues(alpha: 0.08),
      focusedBorderColor: AppTheme.focusRing,
      onFocusChange: (focused) {
        if (focused) onFocused();
      },
      onDirectionalKey: onDirectionalKey,
      onPressed: onTap,
      builder: (context, focused) => Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: focused
                  ? AppTheme.focusRing.withValues(alpha: 0.2)
                  : Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              icon,
              size: 24,
              color: focused ? AppTheme.focusRing : TvPalette.textSecondary,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: TvPalette.textMuted,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: highlighted || focused
                    ? AppTheme.focusRing.withValues(alpha: 0.22)
                    : Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: highlighted || focused
                      ? AppTheme.focusRing.withValues(alpha: 0.6)
                      : Colors.white.withValues(alpha: 0.12),
                ),
              ),
              child: Text(
                valueLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
