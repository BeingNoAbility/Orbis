import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// 2B Modern Frosted Settings page: Appearance & Language, Sites, ICU4X natural
/// collation locale, playback engine selection, keychain status, and app info.
class SettingsPage extends ConsumerWidget {
  /// Creates the page.
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final servers = ref.watch(serverListProvider);
    final engine = ref.watch(playerEnginePreferenceProvider);
    final secretStore = ref.watch(secretStoreProvider);
    final sortLocale = ref.watch(sortLocaleProvider);
    final themeMode = ref.watch(themeModeProvider);
    final language = ref.watch(appLanguageProvider);
    final strings = ref.watch(appStringsProvider);
    final library = ref.watch(libraryProvider);
    final subCodepage = ref.watch(subtitleCodepageProvider);
    final subFont = ref.watch(subtitleFontProvider);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: Text(strings.settingsTitle)),
      body: AppTheme.micaBackdrop(
        context,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 780),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  _SettingsGroupCard(
                    title: strings.appearanceSection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.palette_outlined),
                        title: Text(strings.themeModeLabel),
                        trailing: SegmentedButton<ThemeMode>(
                          segments: <ButtonSegment<ThemeMode>>[
                            ButtonSegment<ThemeMode>(
                              value: ThemeMode.system,
                              label: Text(strings.themeSystem),
                            ),
                            ButtonSegment<ThemeMode>(
                              value: ThemeMode.light,
                              label: Text(strings.themeLight),
                            ),
                            ButtonSegment<ThemeMode>(
                              value: ThemeMode.dark,
                              label: Text(strings.themeDark),
                            ),
                          ],
                          selected: <ThemeMode>{themeMode},
                          onSelectionChanged: (selected) {
                            ref
                                .read(themeModeProvider.notifier)
                                .select(selected.first);
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.translate_outlined),
                        title: Text(strings.languageLabel),
                        trailing: SegmentedButton<AppLanguage>(
                          segments: const <ButtonSegment<AppLanguage>>[
                            ButtonSegment<AppLanguage>(
                              value: AppLanguage.en,
                              label: Text('English'),
                            ),
                            ButtonSegment<AppLanguage>(
                              value: AppLanguage.zh,
                              label: Text('简体中文'),
                            ),
                          ],
                          selected: <AppLanguage>{language},
                          onSelectionChanged: (selected) {
                            ref
                                .read(appLanguageProvider.notifier)
                                .select(selected.first);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.privacySection,
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.history_rounded),
                        title: Text(strings.historyToggleTitle),
                        subtitle: Text(strings.historyToggleSubtitle),
                        value: library.historyEnabled,
                        onChanged: (enabled) => ref
                            .read(libraryProvider.notifier)
                            .setHistoryEnabled(enabled),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.delete_sweep_outlined),
                        title: Text(strings.clearHistoryTitle),
                        subtitle: Text('${library.history.length} items'),
                        enabled: library.history.isNotEmpty,
                        onTap: () {
                          ref.read(libraryProvider.notifier).clearHistory();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(strings.historyCleared)),
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.sitesSection,
                    children: [
                      servers.when(
                        loading: () => const Padding(
                          padding: EdgeInsets.all(20),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                        error: (error, _) =>
                            ListTile(title: Text(error.toString())),
                        data: (list) => Column(
                          children: [
                            for (var i = 0; i < list.length; i++) ...[
                              ListTile(
                                leading: Icon(switch (list[i].serverType) {
                                  ServerType.openList => Icons.cloud_outlined,
                                  ServerType.webDav => Icons.dns_outlined,
                                  ServerType.smb => Icons.lan_outlined,
                                }),
                                title: Text(list[i].name),
                                subtitle: Text(list[i].baseUrl),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: strings.editTooltip,
                                      icon: const Icon(
                                        Icons.edit_outlined,
                                        size: 18,
                                      ),
                                      onPressed: () => ServerFormDialog.show(
                                        context,
                                        existing: list[i],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: strings.deleteTooltip,
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 18,
                                      ),
                                      onPressed: () => ref
                                          .read(serverListProvider.notifier)
                                          .remove(list[i].id),
                                    ),
                                  ],
                                ),
                              ),
                              const Divider(height: 1),
                            ],
                            ListTile(
                              leading: const Icon(Icons.add),
                              title: Text(strings.addSite),
                              onTap: () => ServerFormDialog.show(context),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.sortingSection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.sort_by_alpha),
                        title: Text(strings.naturalSortTitle),
                        subtitle: Text(strings.naturalSortSubtitle),
                        trailing: DropdownButton<String?>(
                          value: sortLocale,
                          underline: const SizedBox.shrink(),
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: const <DropdownMenuItem<String?>>[
                            DropdownMenuItem<String?>(
                              value: null,
                              child: Text('Auto (Pinyin / System)'),
                            ),
                            DropdownMenuItem<String?>(
                              value: 'zh-u-co-pinyin',
                              child: Text('中文拼音 (zh-pinyin)'),
                            ),
                            DropdownMenuItem<String?>(
                              value: 'zh-u-co-stroke',
                              child: Text('中文笔画 (zh-stroke)'),
                            ),
                            DropdownMenuItem<String?>(
                              value: 'en-US',
                              child: Text('English (en-US)'),
                            ),
                            DropdownMenuItem<String?>(
                              value: 'ja-JP',
                              child: Text('日本語 (ja-JP)'),
                            ),
                            DropdownMenuItem<String?>(
                              value: 'ko-KR',
                              child: Text('한국어 (ko-KR)'),
                            ),
                            DropdownMenuItem<String?>(
                              value: 'de-DE',
                              child: Text('Deutsch (de-DE)'),
                            ),
                          ],
                          onChanged: (value) {
                            ref
                                .read(sortLocaleProvider.notifier)
                                .setLocale(value);
                            ref.read(browserProvider.notifier).load();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.playbackSection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.subtitles_outlined),
                        title: const Text('Subtitle Encoding (Anti-Garble)'),
                        subtitle: const Text(
                          'Auto-detect UTF-8 / GB18030 / Big5 / Shift-JIS to prevent CJK mojibake',
                        ),
                        trailing: DropdownButton<SubtitleCodepagePreference>(
                          value: subCodepage,
                          underline: const SizedBox.shrink(),
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: SubtitleCodepagePreference.values
                              .map(
                                (p) => DropdownMenuItem(
                                  value: p,
                                  child: Text(p.label),
                                ),
                              )
                              .toList(growable: false),
                          onChanged: (value) {
                            if (value != null) {
                              ref
                                  .read(subtitleCodepageProvider.notifier)
                                  .select(value);
                            }
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.font_download_outlined),
                        title: const Text('Subtitle CJK Font (TV & Desktop)'),
                        subtitle: const Text(
                          'Fallback font for libass/libmpv; custom .ttf/.otf also loaded from app fonts/ folder',
                        ),
                        trailing: DropdownButton<String>(
                          value: subFont,
                          underline: const SizedBox.shrink(),
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          items: const <DropdownMenuItem<String>>[
                            DropdownMenuItem(
                              value: 'Noto Sans CJK SC',
                              child: Text('Noto Sans CJK SC'),
                            ),
                            DropdownMenuItem(
                              value: 'Source Han Sans SC',
                              child: Text('Source Han Sans SC'),
                            ),
                            DropdownMenuItem(
                              value: '',
                              child: Text('System Default'),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              ref
                                  .read(subtitleFontProvider.notifier)
                                  .select(value);
                            }
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.video_settings_outlined),
                        title: Text(strings.playerEngineTitle),
                        subtitle: Text(switch (engine) {
                          PlayerEnginePreference.auto => 'Auto (libmpv primary · Media3 TV hardware fallback)',
                          PlayerEnginePreference.mediaKit =>
                            'media_kit (libmpv)',
                          PlayerEnginePreference.media3 =>
                            'AndroidX Media3 (TV Hardware Decode)',
                        }),
                        trailing: SegmentedButton<PlayerEnginePreference>(
                          segments:
                              const <ButtonSegment<PlayerEnginePreference>>[
                                ButtonSegment<PlayerEnginePreference>(
                                  value: PlayerEnginePreference.auto,
                                  label: Text('Auto'),
                                ),
                                ButtonSegment<PlayerEnginePreference>(
                                  value: PlayerEnginePreference.mediaKit,
                                  label: Text('libmpv'),
                                ),
                                ButtonSegment<PlayerEnginePreference>(
                                  value: PlayerEnginePreference.media3,
                                  label: Text('Media3'),
                                ),
                              ],
                          selected: <PlayerEnginePreference>{engine},
                          onSelectionChanged: (selected) {
                            ref
                                .read(playerEnginePreferenceProvider.notifier)
                                .select(selected.first);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.securitySection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.key_outlined),
                        title: Text(strings.credentialStorageTitle),
                        subtitle: Text(secretStore.backendLabel),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.speed_outlined),
                        title: Text(strings.localProxyTitle),
                        subtitle: Text(strings.localProxySubtitle),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _SettingsGroupCard(
                    title: strings.aboutSection,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.info_outline),
                        title: const Text('Orbis'),
                        subtitle: Text(strings.aboutSubtitle),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
          child: Text(
            title,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        AppTheme.frostedPanel(
          context,
          borderRadius: AppTheme.radiusLg,
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ],
    );
  }
}
