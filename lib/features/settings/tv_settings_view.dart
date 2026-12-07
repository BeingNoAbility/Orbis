import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/config_sync_dialog.dart';
import 'package:orbis/features/settings/settings_shared.dart';

/// 10-foot Android TV Settings view: classic living-room split-pane layout
/// (left D-pad category rail + right large focusable option cards) calibrated
/// for 960x540 dp (xhdpi 2.0x) TV screens.
class TvSettingsView extends ConsumerStatefulWidget {
  /// Creates the TV settings view.
  const TvSettingsView({super.key});

  @override
  ConsumerState<TvSettingsView> createState() => _TvSettingsViewState();
}

class _TvSettingsViewState extends ConsumerState<TvSettingsView> {
  int _selectedCategory = 0;

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final engine = ref.watch(playerEnginePreferenceProvider);
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);

    final categories = <(IconData, String)>[
      (Icons.video_settings_rounded, strings.isZh ? '播放与画质' : 'Playback'),
      (
        Icons.closed_caption_rounded,
        strings.isZh ? '字幕与音频' : 'Subtitles & Audio',
      ),
      (Icons.palette_rounded, strings.isZh ? '浏览与外观' : 'Browsing & Look'),
    ];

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
                      icon: categories[i].$1,
                      label: categories[i].$2,
                      selected: _selectedCategory == i,
                      autofocus: i == 0,
                      onSelect: () => setState(() => _selectedCategory = i),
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
                        const Text(
                          'Orbis TV',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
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
          // Right 10-foot option cards
          Expanded(
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 14),
                  child: Text(
                    categories[_selectedCategory].$2,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (_selectedCategory == 0) ...[
                  _TvOptionCard(
                    icon: Icons.video_settings_outlined,
                    title: strings.playerEngineTitle,
                    subtitle: strings.isZh
                        ? '按确认键切换：自动 / libmpv / Media3（推荐自动或 Media3 硬解）'
                        : 'Press OK to cycle: Auto / libmpv / Media3',
                    valueLabel: playerEngineLabel(engine, strings),
                    onTap: () {
                      const order = PlayerEnginePreference.values;
                      final next =
                          order[(order.indexOf(engine) + 1) % order.length];
                      ref
                          .read(playerEnginePreferenceProvider.notifier)
                          .select(next);
                    },
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.memory_outlined,
                    title: strings.hwdecModeTitle,
                    subtitle: strings.isZh ? '遇到特定 10bit/HDR 片源花屏时可切为纯软解' : 'Switch to software decode if a video exhibits artifacts',
                    valueLabel: hwdecModeLabel(settings.hwdecMode, strings),
                    onTap: () {
                      const order = HwdecMode.values;
                      final next =
                          order[(order.indexOf(settings.hwdecMode) + 1) %
                              order.length];
                      settingsNotifier.setHwdecMode(next);
                    },
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.hdr_on_rounded,
                    title: strings.hdrToneMappingTitle,
                    subtitle: strings.hdrToneMappingSubtitle,
                    valueLabel: hdrToneMappingLabel(
                      settings.hdrToneMapping,
                      strings,
                    ),
                    onTap: () {
                      const order = HdrToneMapping.values;
                      final next =
                          order[(order.indexOf(settings.hdrToneMapping) + 1) %
                              order.length];
                      settingsNotifier.setHdrToneMapping(next);
                    },
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.fast_forward_rounded,
                    title: strings.isZh
                        ? '快进 / 快退步进秒数'
                        : 'Seek Forward / Back Step',
                    subtitle: strings.isZh
                        ? '按确认键切换：5秒 / 10秒 / 15秒 / 30秒 / 60秒（遥控器左右键与快捷按钮共用）'
                        : 'Press OK to cycle: 5s / 10s / 15s / 30s / 60s',
                    valueLabel: '${settings.playerSeekSeconds}s',
                    onTap: () {
                      const presets = <int>[5, 10, 15, 30, 60];
                      final idx = presets.indexOf(settings.playerSeekSeconds);
                      final next = presets[(idx + 1) % presets.length];
                      settingsNotifier.setPlayerSeekSeconds(next);
                    },
                  ),
                ],
                if (_selectedCategory == 1) ...[
                  _TvOptionCard(
                    icon: Icons.speaker_group_outlined,
                    title: strings.audioPassthroughTitle,
                    subtitle: strings.audioPassthroughSubtitle,
                    valueLabel: settings.audioPassthrough
                        ? (strings.isZh ? '已开启' : 'On')
                        : (strings.isZh ? '已关闭' : 'Off'),
                    highlighted: settings.audioPassthrough,
                    onTap: () => settingsNotifier.setAudioPassthrough(
                      !settings.audioPassthrough,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.closed_caption_outlined,
                    title: strings.subtitleEncodingTitle,
                    subtitle: strings.isZh
                        ? '自动识别 UTF-8 / GBK / Big5 字幕防止中文乱码'
                        : 'Auto-detect UTF-8 / GBK / Big5 to prevent garbled text',
                    valueLabel: subCodepage.label,
                    onTap: () {
                      const order = SubtitleCodepagePreference.values;
                      final next =
                          order[(order.indexOf(subCodepage) + 1) %
                              order.length];
                      ref.read(subtitleCodepageProvider.notifier).select(next);
                    },
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.font_download_outlined,
                    title: strings.subtitleFontTitle,
                    subtitle: strings.isZh
                        ? '用于 ASS / SRT 中文字幕缺失字体时的回退渲染'
                        : 'Fallback font for ASS / SRT Chinese subtitles',
                    valueLabel: subFont.isEmpty
                        ? (strings.isZh ? '跟随系统' : 'System')
                        : subFont,
                    onTap: () {
                      const fonts = <String>[
                        'Noto Sans CJK SC',
                        'Source Han Sans SC',
                        '',
                      ];
                      final idx = fonts.indexOf(subFont);
                      final next = fonts[(idx + 1) % fonts.length];
                      ref.read(subtitleFontProvider.notifier).select(next);
                    },
                  ),
                ],
                if (_selectedCategory == 2) ...[
                  _TvOptionCard(
                    icon: Icons.movie_filter_rounded,
                    title: strings.isZh
                        ? '仅显示媒体文件（视频 / 音频 / 图片）'
                        : 'Media-Only Filter (Video / Audio / Photo)',
                    subtitle: strings.isZh
                        ? '开启后自动隐藏 .nfo / .ass / .srt 与海报侧车文件，只保留可浏览的媒体内容'
                        : 'Hides .nfo / .ass / .srt and cover sidecar clutter on TV',
                    valueLabel: settings.tvMediaOnlyFilter
                        ? (strings.isZh ? '已开启' : 'On')
                        : (strings.isZh ? '显示全部' : 'Show All'),
                    highlighted: settings.tvMediaOnlyFilter,
                    onTap: () => settingsNotifier.setTvMediaOnlyFilter(
                      !settings.tvMediaOnlyFilter,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.translate_rounded,
                    title: strings.languageLabel,
                    subtitle: strings.isZh ? '按确认键在跟随系统 / 简体中文 / English 间切换' : 'Press OK to cycle System / Simplified Chinese / English',
                    valueLabel: switch (settings.languagePreference) {
                      AppLanguagePreference.system => strings.languageSystem,
                      AppLanguagePreference.zh => '简体中文',
                      AppLanguagePreference.en => 'English',
                    },
                    onTap: () {
                      const order = AppLanguagePreference.values;
                      final next =
                          order[(order.indexOf(settings.languagePreference) +
                                  1) %
                              order.length];
                      settingsNotifier.setLanguagePreference(next);
                    },
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.palette_outlined,
                    title: strings.themeModeLabel,
                    subtitle: strings.isZh
                        ? '客厅观影推荐保持深色模式以减少反光'
                        : 'Dark mode is recommended for living-room viewing',
                    valueLabel: switch (settings.themeMode) {
                      ThemeMode.system => strings.themeSystem,
                      ThemeMode.light => strings.themeLight,
                      ThemeMode.dark => strings.themeDark,
                    },
                    onTap: () {
                      const order = ThemeMode.values;
                      final next =
                          order[(order.indexOf(settings.themeMode) + 1) %
                              order.length];
                      settingsNotifier.setThemeMode(next);
                    },
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.cleaning_services_outlined,
                    title: strings.isZh ? '分类清理应用缓存' : 'Manage App Cache',
                    subtitle: strings.isZh
                        ? '按类型清理目录列表、图片封面、暂存文件与压缩包索引缓存（保留站点配置）'
                        : 'Selectively clear directory, artwork, staging & archive caches',
                    valueLabel: strings.isZh ? '清理缓存' : 'Manage',
                    onTap: () => showGranularCacheManagerDialog(context, ref),
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.sync_alt_rounded,
                    title: strings.isZh
                        ? '跨设备配置同步（导入 / 导出）'
                        : 'Cross-Device Config Sync',
                    subtitle: strings.isZh
                        ? '生成同步二维码或导入其他设备的站点配置（默认不含密码）'
                        : 'Generate sync QR or import site config bundle',
                    valueLabel: strings.isZh ? '同步配置' : 'Sync',
                    onTap: () => showConfigSyncDialog(context),
                  ),
                  const SizedBox(height: 12),
                  _TvOptionCard(
                    icon: Icons.auto_awesome_outlined,
                    title: strings.isZh
                        ? '重新运行首次启动向导'
                        : 'Run Setup Wizard Again',
                    subtitle: strings.isZh
                        ? '重新打开欢迎引导与手机扫码配对流程'
                        : 'Re-open the welcome guide & phone QR pairing flow',
                    valueLabel: strings.isZh ? '打开向导' : 'Launch',
                    onTap: () => context.push('/onboarding'),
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

class _TvCategoryTile extends StatefulWidget {
  const _TvCategoryTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onSelect,
    this.autofocus = false,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onSelect;
  final bool autofocus;

  @override
  State<_TvCategoryTile> createState() => _TvCategoryTileState();
}

class _TvCategoryTileState extends State<_TvCategoryTile> {
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.selected || _focused;
    return Focus(
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      onFocusChange: (focused) {
        setState(() => _focused = focused);
        if (focused) widget.onSelect();
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: InkWell(
        canRequestFocus: false,
        onTap: () {
          _focusNode.requestFocus();
          widget.onSelect();
        },
        borderRadius: BorderRadius.circular(14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
          decoration: BoxDecoration(
            color: widget.selected
                ? AppTheme.focusRing.withValues(alpha: 0.2)
                : _focused
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _focused
                  ? AppTheme.focusRing
                  : widget.selected
                  ? AppTheme.focusRing.withValues(alpha: 0.45)
                  : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 22,
                color: active ? AppTheme.focusRing : Colors.white60,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? Colors.white : Colors.white70,
                    fontSize: 16,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TvOptionCard extends StatefulWidget {
  const _TvOptionCard({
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

  @override
  State<_TvOptionCard> createState() => _TvOptionCardState();
}

class _TvOptionCardState extends State<_TvOptionCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onFocusChange: (focused) => setState(() => _focused = focused),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onTap();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: InkWell(
        canRequestFocus: false,
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(18),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          decoration: BoxDecoration(
            color: _focused
                ? const Color(0xFF1A2842)
                : const Color(0xFF11192B).withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _focused
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.08),
              width: 2.2,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _focused
                      ? AppTheme.focusRing.withValues(alpha: 0.2)
                      : Colors.white.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  widget.icon,
                  size: 24,
                  color: _focused ? AppTheme.focusRing : Colors.white70,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: widget.highlighted || _focused
                      ? AppTheme.focusRing.withValues(alpha: 0.22)
                      : Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: widget.highlighted || _focused
                        ? AppTheme.focusRing.withValues(alpha: 0.6)
                        : Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                child: Text(
                  widget.valueLabel,
                  style: TextStyle(
                    color: widget.highlighted || _focused
                        ? AppTheme.focusRing
                        : Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
