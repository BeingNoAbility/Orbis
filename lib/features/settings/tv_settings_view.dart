import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/settings/settings_shared.dart';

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

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);

    final categories = <(IconData, String)>[
      (Icons.video_settings_rounded, strings.l10n.playback),
      (Icons.closed_caption_rounded, strings.l10n.subtitlesAudio),
      (Icons.palette_rounded, strings.l10n.browsingLook),
    ];

    final optionSpecs = <_TvSettingOptionSpec>[
      if (_selectedCategory == 0) ...[
        _TvSettingOptionSpec(
          icon: Icons.memory_outlined,
          title: strings.hwdecModeTitle,
          subtitle: strings.l10n.switchToSoftwareDecodeIf,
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
          subtitle: strings.l10n.media3HdrSubtitle,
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
          title: strings.l10n.seekForwardBackStep,
          subtitle: strings.l10n.pressOkToCycle5s,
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
          title: strings.l10n.externalPlayerSyncProgressTitle,
          subtitle: strings.l10n.externalPlayerSyncProgressSubtitle,
          valueLabel: settings.externalPlayerSyncProgress
              ? (strings.l10n.l10nOn)
              : (strings.l10n.off),
          highlighted: settings.externalPlayerSyncProgress,
          onTap: () => settingsNotifier.setExternalPlayerSyncProgress(
            !settings.externalPlayerSyncProgress,
          ),
        ),
        _TvSettingOptionSpec(
          icon: Icons.smart_display_outlined,
          title: strings.l10n.defaultExternalVideoPlayer,
          subtitle: strings.l10n.externalPlayerDetectedApps,
          valueLabel:
              settings.androidExternalVideoPlayer?.label ??
              strings.l10n.externalPlayerAskEveryTime,
          highlighted: settings.androidExternalVideoPlayer != null,
          onTap: () async {
            final restoreNode = _optionNode(0, 4);
            await showAndroidExternalPlayerPickerDialog(
              context,
              ref,
              isAudio: false,
              isTvOverride: true,
            );
            if (mounted && restoreNode.context != null) {
              TvLinearFocusHelper.focusAndReveal(restoreNode);
            }
          },
        ),
        _TvSettingOptionSpec(
          icon: Icons.music_note_outlined,
          title: strings.l10n.defaultExternalAudioPlayer,
          subtitle: strings.l10n.externalPlayerDetectedApps,
          valueLabel:
              settings.androidExternalAudioPlayer?.label ??
              strings.l10n.externalPlayerAskEveryTime,
          highlighted: settings.androidExternalAudioPlayer != null,
          onTap: () async {
            final restoreNode = _optionNode(0, 5);
            await showAndroidExternalPlayerPickerDialog(
              context,
              ref,
              isAudio: true,
              isTvOverride: true,
            );
            if (mounted && restoreNode.context != null) {
              TvLinearFocusHelper.focusAndReveal(restoreNode);
            }
          },
        ),
      ],
      if (_selectedCategory == 1) ...[
        _TvSettingOptionSpec(
          icon: Icons.format_size_outlined,
          title: strings.subtitleScaleTitle,
          subtitle: strings.l10n.subtitleTextOnlyNote,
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
          subtitle: strings.l10n.pressOkToCycleSubtitlePos,
          valueLabel: '${settings.subtitlePos}%',
          onTap: () {
            const positions = <int>[85, 90, 95, 100];
            final idx = positions.indexOf(settings.subtitlePos);
            final next = positions[(idx + 1) % positions.length];
            settingsNotifier.setSubtitlePos(next);
          },
        ),
      ],
      if (_selectedCategory == 2) ...[
        _TvSettingOptionSpec(
          icon: Icons.movie_filter_rounded,
          title: strings.l10n.mediaOnlyFilterVideoAudio,
          subtitle: strings.l10n.hidesNfoAssSrtAnd,
          valueLabel: settings.tvMediaOnlyFilter
              ? (strings.l10n.l10nOn)
              : (strings.l10n.showAll),
          highlighted: settings.tvMediaOnlyFilter,
          onTap: () => settingsNotifier.setTvMediaOnlyFilter(
            !settings.tvMediaOnlyFilter,
          ),
        ),
        _TvSettingOptionSpec(
          icon: Icons.translate_rounded,
          title: strings.languageLabel,
          subtitle: strings.l10n.pressOkToCycleSystem,
          valueLabel: switch (settings.languagePreference) {
            AppLanguagePreference.system => strings.languageSystem,
            AppLanguagePreference.zh => '简体中文',
            AppLanguagePreference.en => 'English',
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
          title: strings.l10n.manageAppCache,
          subtitle: strings.l10n.selectivelyClearDirectoryArtworkStaging,
          valueLabel: strings.l10n.manage2,
          onTap: () => showGranularCacheManagerDialog(context, ref),
        ),
        _TvSettingOptionSpec(
          icon: Icons.sync_alt_rounded,
          title: strings.l10n.crossDeviceConfigSync2,
          subtitle: strings.l10n.generateSyncQrOrImport,
          valueLabel: strings.l10n.l10nSync,
          onTap: () => showConfigSyncDialog(context),
        ),
        _TvSettingOptionSpec(
          icon: Icons.auto_awesome_outlined,
          title: strings.l10n.runSetupWizardAgain,
          subtitle: strings.l10n.reOpenTheWelcomeGuide,
          valueLabel: strings.l10n.launch,
          onTap: () => context.push('/onboarding'),
        ),
      ],
    ];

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
          // Left 10-foot category navigation rail
          SizedBox(
            width: 248,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF0F1727).withValues(alpha: 0.88),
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
                      onDirectionalKey: (event) =>
                          TvLinearFocusHelper.handleRailKey(
                            event,
                            current: _categoryNodes[i],
                            nodes: _categoryNodes,
                            onMoveRight: () => _focusRightPaneOption(
                              _selectedCategory,
                              optionSpecs.length,
                            ),
                            clampVertical: true,
                            clampLeft: true,
                            clampRight: true,
                          ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  const Spacer(),
                  Container(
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
                            color: Colors.white54,
                            fontSize: 11,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 24),
          // Right 10-foot option cards with deterministic ArrowLeft back to active category
          Expanded(
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 14),
                  child: Semantics(
                    header: true,
                    child: Text(
                      categories[_selectedCategory].$2,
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
                    onDirectionalKey: (event) =>
                        TvLinearFocusHelper.handleRailKey(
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
              color: active ? AppTheme.focusRing : Colors.white60,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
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
      backgroundColor: const Color(0xFF11192B).withValues(alpha: 0.9),
      focusedBackgroundColor: const Color(0xFF1A2842),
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
              color: focused ? AppTheme.focusRing : Colors.white70,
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
                  style: const TextStyle(color: Colors.white54, fontSize: 13),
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
