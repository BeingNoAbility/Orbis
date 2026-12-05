import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/settings/settings_shared.dart';

/// 10-foot Android TV Settings view: large focusable tiles for D-pad remote
/// navigation with only living-room essentials (Language, Theme, Player Engine,
/// Hwdec, Audio Passthrough, Buffer, Subtitle Encoding & CJK Font).
class TvSettingsView extends ConsumerWidget {
  /// Creates the TV settings view.
  const TvSettingsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    final engine = ref.watch(playerEnginePreferenceProvider);
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(32, 16, 32, 32),
          children: [
            SettingsGroupCard(
              title: strings.appearanceSection,
              children: [
                ListTile(
                  leading: const Icon(Icons.translate_rounded, size: 26),
                  title: Text(strings.languageLabel),
                  trailing: Text(switch (settings.languagePreference) {
                    AppLanguagePreference.system => strings.languageSystem,
                    AppLanguagePreference.zh => '简体中文',
                    AppLanguagePreference.en => 'English',
                  }),
                  onTap: () {
                    const order = AppLanguagePreference.values;
                    final next =
                        order[(order.indexOf(settings.languagePreference) + 1) %
                            order.length];
                    settingsNotifier.setLanguagePreference(next);
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.palette_outlined, size: 26),
                  title: Text(strings.themeModeLabel),
                  trailing: Text(switch (settings.themeMode) {
                    ThemeMode.system => strings.themeSystem,
                    ThemeMode.light => strings.themeLight,
                    ThemeMode.dark => strings.themeDark,
                  }),
                  onTap: () {
                    const order = ThemeMode.values;
                    final next =
                        order[(order.indexOf(settings.themeMode) + 1) %
                            order.length];
                    settingsNotifier.setThemeMode(next);
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),
            SettingsGroupCard(
              title: strings.playbackSection,
              children: [
                ListTile(
                  leading: const Icon(Icons.video_settings_outlined, size: 26),
                  title: Text(strings.playerEngineTitle),
                  subtitle: Text(
                    strings.isZh
                        ? '按确认键切换：自动 / libmpv / Media3'
                        : 'Press OK to cycle: Auto / libmpv / Media3',
                  ),
                  trailing: Text(playerEngineLabel(engine, strings)),
                  onTap: () {
                    const order = PlayerEnginePreference.values;
                    final next =
                        order[(order.indexOf(engine) + 1) % order.length];
                    ref
                        .read(playerEnginePreferenceProvider.notifier)
                        .select(next);
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.memory_outlined, size: 26),
                  title: Text(strings.hwdecModeTitle),
                  trailing: Text(hwdecModeLabel(settings.hwdecMode, strings)),
                  onTap: () {
                    const order = HwdecMode.values;
                    final next =
                        order[(order.indexOf(settings.hwdecMode) + 1) %
                            order.length];
                    settingsNotifier.setHwdecMode(next);
                  },
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.speaker_group_outlined, size: 26),
                  title: Text(strings.audioPassthroughTitle),
                  subtitle: Text(strings.audioPassthroughSubtitle),
                  value: settings.audioPassthrough,
                  onChanged: settingsNotifier.setAudioPassthrough,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.closed_caption_outlined, size: 26),
                  title: Text(strings.subtitleEncodingTitle),
                  trailing: Text(subCodepage.label),
                  onTap: () {
                    const order = SubtitleCodepagePreference.values;
                    final next =
                        order[(order.indexOf(subCodepage) + 1) % order.length];
                    ref.read(subtitleCodepageProvider.notifier).select(next);
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.font_download_outlined, size: 26),
                  title: Text(strings.subtitleFontTitle),
                  trailing: Text(
                    subFont.isEmpty
                        ? (strings.isZh ? '跟随系统字体' : 'System Default')
                        : subFont,
                  ),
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
            ),
            const SizedBox(height: 16),
            SettingsGroupCard(
              title: strings.aboutSection,
              children: [
                ListTile(
                  leading: const Icon(Icons.info_outline, size: 26),
                  title: const Text('Orbis TV'),
                  subtitle: Text(strings.aboutSubtitle),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
