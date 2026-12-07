import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/local_openlist_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/servers/site_connection_form.dart';
import 'package:orbis/src/rust/models.dart';

/// Adaptive tri-form-factor First-Run Onboarding Wizard:
/// - Desktop: centered frosted-glass split card (Appearance -> Connect Site -> Preset)
/// - Mobile/Tablet: full-screen touch stepper with live theme/language preview
/// - Android TV: 10-foot Dark Cinema D-pad-first welcome + embedded scannable QR pairing
class OnboardingWizardPage extends ConsumerStatefulWidget {
  /// Creates the onboarding wizard.
  const OnboardingWizardPage({this.fromSettings = false, super.key});

  /// True when manually re-launched from Settings (`/onboarding`).
  final bool fromSettings;

  @override
  ConsumerState<OnboardingWizardPage> createState() =>
      _OnboardingWizardPageState();
}

class _OnboardingWizardPageState extends ConsumerState<OnboardingWizardPage> {
  int _step = 0;
  ServerConfig? _connectedSite;

  // TV LAN QR pairing session state
  PairingSessionInfo? _tvPairingSession;
  String? _tvPairingError;
  bool _startingTvPairing = false;
  Timer? _tvPairingPollTimer;
  int _initialServerCount = 0;

  // Deterministic TV wizard focus graph (zero escape, zero layout jitter).
  final FocusNode _tvSkipNode = FocusNode(debugLabel: 'tv-wiz-skip');
  final FocusNode _tvStep0CtaNode = FocusNode(debugLabel: 'tv-wiz-s0-cta');
  final FocusNode _tvStep0LangNode = FocusNode(debugLabel: 'tv-wiz-s0-lang');
  final FocusNode _tvStep0EngineNode = FocusNode(
    debugLabel: 'tv-wiz-s0-engine',
  );
  final FocusNode _tvStep1BackNode = FocusNode(debugLabel: 'tv-wiz-s1-back');
  final FocusNode _tvStep1ManualNode = FocusNode(
    debugLabel: 'tv-wiz-s1-manual',
  );
  final FocusNode _tvStep1LaterNode = FocusNode(debugLabel: 'tv-wiz-s1-later');
  final FocusNode _tvStep2LaunchNode = FocusNode(
    debugLabel: 'tv-wiz-s2-launch',
  );

  @override
  void initState() {
    super.initState();
    _initialServerCount = ref.read(serverListProvider).value?.length ?? 0;
  }

  @override
  void dispose() {
    _tvPairingPollTimer?.cancel();
    _tvSkipNode.dispose();
    _tvStep0CtaNode.dispose();
    _tvStep0LangNode.dispose();
    _tvStep0EngineNode.dispose();
    _tvStep1BackNode.dispose();
    _tvStep1ManualNode.dispose();
    _tvStep1LaterNode.dispose();
    _tvStep2LaunchNode.dispose();
    super.dispose();
  }

  void _setTvStep(int nextStep) {
    setState(() => _step = nextStep);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = switch (nextStep) {
        0 => _tvStep0CtaNode,
        1 => _tvStep1ManualNode,
        _ => _tvStep2LaunchNode,
      };
      if (target.context != null) {
        target.requestFocus();
      }
    });
  }

  void _complete({bool loadRoot = false}) {
    _tvPairingPollTimer?.cancel();
    ref.read(appSettingsProvider.notifier).setOnboardingCompleted(true);
    if (loadRoot && ref.read(activeServerIdProvider) != null) {
      unawaited(ref.read(browserProvider.notifier).load(path: '/'));
    }
    if (widget.fromSettings && context.canPop()) {
      context.pop();
    }
  }

  Future<void> _ensureTvPairingStarted() async {
    if (_tvPairingSession != null || _startingTvPairing) return;
    setState(() {
      _startingTvPairing = true;
      _tvPairingError = null;
    });
    try {
      final session = await ref.read(coreRepositoryProvider).startTvPairing();
      if (!mounted) return;
      setState(() {
        _tvPairingSession = session;
        _startingTvPairing = false;
      });
      _startTvPairingPoll();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _tvPairingError = error.toString();
        _startingTvPairing = false;
      });
    }
  }

  void _startTvPairingPoll() {
    _tvPairingPollTimer?.cancel();
    _tvPairingPollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted || _step != 1) return;
      try {
        final raw = await ref.read(coreRepositoryProvider).listServers();
        if (!mounted) return;
        if (raw.length > _initialServerCount) {
          _tvPairingPollTimer?.cancel();
          await ref.read(serverListProvider.notifier).reload();
          if (!mounted) return;
          final list = ref.read(serverListProvider).value ?? raw;
          _connectedSite = list.isNotEmpty ? list.last : raw.last;
          _setTvStep(2);
        }
      } catch (_) {
        // Ignore transient poll errors while waiting for phone submission.
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final override = ref.watch(formFactorOverrideProvider);
    final nativeTv = ref.watch(nativeAndroidTvProvider);
    final size = MediaQuery.sizeOf(context);
    final formFactor =
        override ??
        resolveFormFactor(
          width: size.width,
          isTv:
              const bool.fromEnvironment('ORBIS_FORCE_TV') ||
              nativeTv ||
              (defaultTargetPlatform == TargetPlatform.android &&
                  size.width >= 1600 &&
                  size.shortestSide >= 720),
          platform: Theme.of(context).platform,
        );

    return switch (formFactor) {
      AppFormFactor.tv => _buildTvWizard(context),
      AppFormFactor.desktop => _buildDesktopWizard(context),
      AppFormFactor.mobile => _buildMobileWizard(context),
    };
  }

  // ---------------------------------------------------------------------------
  // DESKTOP WIZARD (Frosted Mica Split Card)
  // ---------------------------------------------------------------------------
  Widget _buildDesktopWizard(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final steps = <(IconData, String)>[
      (Icons.palette_outlined, strings.isZh ? '外观与语言' : 'Appearance'),
      (Icons.cloud_outlined, strings.isZh ? '连接媒体库' : 'Connect Server'),
      (Icons.rocket_launch_outlined, strings.isZh ? '准备就绪' : 'Ready'),
    ];

    return Focus(
      autofocus: false,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _complete();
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
                      // Left brand rail & step indicator
                      Container(
                        width: 236,
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              scheme.primary.withValues(alpha: 0.16),
                              scheme.primaryContainer.withValues(alpha: 0.08),
                            ],
                          ),
                          borderRadius: const BorderRadius.horizontal(
                            left: Radius.circular(22),
                          ),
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
                                  style: theme.textTheme.headlineSmall
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Text(
                              strings.isZh ? '高性能跨平台 OpenList / WebDAV 媒体库客户端' : 'High-performance OpenList & WebDAV media client',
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
                                active: _step == i,
                                done: _step > i,
                              ),
                              const SizedBox(height: 12),
                            ],
                            const Spacer(),
                            TextButton.icon(
                              onPressed: () => _complete(),
                              icon: const Icon(
                                Icons.skip_next_rounded,
                                size: 17,
                              ),
                              label: Text(
                                strings.isZh ? '稍后配置，直接跳过' : 'Skip for now',
                              ),
                            ),
                          ],
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      // Right step workspace
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: _buildDesktopOrMobileStepBody(
                            context,
                            isMobile: false,
                          ),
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

  // ---------------------------------------------------------------------------
  // MOBILE / TABLET WIZARD
  // ---------------------------------------------------------------------------
  Widget _buildMobileWizard(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final scheme = Theme.of(context).colorScheme;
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
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const Spacer(),
                    Text(
                      '${_step + 1} / 3',
                      style: Theme.of(context).textTheme.labelMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () => _complete(),
                      child: Text(strings.isZh ? '跳过' : 'Skip'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: (_step + 1) / 3,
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
                      child: _buildDesktopOrMobileStepBody(
                        context,
                        isMobile: true,
                      ),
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

  Widget _buildDesktopOrMobileStepBody(
    BuildContext context, {
    required bool isMobile,
  }) {
    final strings = ref.watch(appStringsProvider);
    final settings = ref.watch(appSettingsProvider);
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isAndroid = Theme.of(context).platform == TargetPlatform.android;

    if (_step == 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: isMobile ? MainAxisSize.min : MainAxisSize.max,
        children: [
          Text(
            strings.isZh ? '欢迎使用 Orbis' : 'Welcome to Orbis',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            strings.isZh ? '一分钟完成语言、主题与首个 OpenList / WebDAV 媒体库配置。' : 'Set up your appearance, language, and first OpenList / WebDAV site in under a minute.',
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
          SegmentedButton<AppLanguagePreference>(
            segments: <ButtonSegment<AppLanguagePreference>>[
              ButtonSegment<AppLanguagePreference>(
                value: AppLanguagePreference.system,
                label: Text(strings.languageSystem),
              ),
              const ButtonSegment<AppLanguagePreference>(
                value: AppLanguagePreference.zh,
                label: Text('简体中文'),
              ),
              const ButtonSegment<AppLanguagePreference>(
                value: AppLanguagePreference.en,
                label: Text('English'),
              ),
            ],
            selected: <AppLanguagePreference>{settings.languagePreference},
            onSelectionChanged: (sel) =>
                settingsNotifier.setLanguagePreference(sel.first),
          ),
          const SizedBox(height: 18),
          Text(
            strings.themeModeLabel,
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedButton<ThemeMode>(
            segments: <ButtonSegment<ThemeMode>>[
              ButtonSegment<ThemeMode>(
                value: ThemeMode.system,
                icon: const Icon(Icons.brightness_auto_outlined, size: 16),
                label: Text(strings.themeSystem),
              ),
              ButtonSegment<ThemeMode>(
                value: ThemeMode.light,
                icon: const Icon(Icons.light_mode_outlined, size: 16),
                label: Text(strings.themeLight),
              ),
              ButtonSegment<ThemeMode>(
                value: ThemeMode.dark,
                icon: const Icon(Icons.dark_mode_outlined, size: 16),
                label: Text(strings.themeDark),
              ),
            ],
            selected: <ThemeMode>{settings.themeMode},
            onSelectionChanged: (sel) =>
                settingsNotifier.setThemeMode(sel.first),
          ),
          if (!isMobile) const Spacer() else const SizedBox(height: 26),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FilledButton.icon(
                onPressed: () => setState(() => _step = 1),
                icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                label: Text(strings.isZh ? '下一步：连接站点' : 'Next: Connect Server'),
              ),
            ],
          ),
        ],
      );
    }

    if (_step == 1) {
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: strings.isZh ? '上一步' : 'Back',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _step = 0),
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    strings.isZh ? '连接你的第一个站点' : 'Connect Your First Site',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _step = 2),
                  child: Text(strings.isZh ? '暂不添加' : 'Later'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SiteConnectionForm(
              compact: true,
              saveLabel: strings.isZh ? '连接并继续' : 'Connect & Continue',
              onSaved: (stored) => setState(() {
                _connectedSite = stored;
                _step = 2;
              }),
            ),
            if (!isMobile &&
                PlatformCapabilities.resolve(
                  formFactor: AppFormFactor.desktop,
                  platform: Theme.of(context).platform,
                ).supportsLocalOpenListSidecar) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.24),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(Icons.hub_rounded, size: 20, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        strings.isZh
                            ? '还没有 OpenList 服务？一键启动本机聚合引擎，通过浏览器 WebUI 挂载 40+ 网盘。'
                            : 'No OpenList server yet? Launch the Local Engine and mount 40+ storages via WebUI.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.tonal(
                      onPressed: () async {
                        final started = await LocalOpenListDialog.show(context);
                        if (!mounted || started != true) return;
                        final servers =
                            ref.read(serverListProvider).value ??
                            const <ServerConfig>[];
                        final localSite = servers
                            .where((s) => s.id == kLocalOpenListServerId)
                            .firstOrNull;
                        setState(() {
                          _connectedSite = localSite;
                          _step = 2;
                        });
                      },
                      child: Text(strings.isZh ? '一键启用' : 'Launch'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    }

    // Step 2: Ready & Playback Preset
    final engine = ref.watch(playerEnginePreferenceProvider);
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
                color: Colors.green.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(
                Icons.check_circle_rounded,
                color: Colors.green,
                size: 26,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.isZh ? '一切准备就绪！' : 'You’re All Set!',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    _connectedSite != null
                        ? (strings.isZh
                              ? '已配置站点：${_connectedSite!.name}（密码已由系统密钥库托管）'
                              : 'Connected: ${_connectedSite!.name} (password stored in OS Keychain)')
                        : (strings.isZh
                              ? '随时可在侧栏或顶部“添加站点”配置 OpenList / WebDAV'
                              : 'You can add OpenList or WebDAV servers anytime.'),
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
        if (isAndroid) ...[
          Text(
            strings.playerEngineTitle,
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedButton<PlayerEnginePreference>(
            segments: <ButtonSegment<PlayerEnginePreference>>[
              ButtonSegment<PlayerEnginePreference>(
                value: PlayerEnginePreference.auto,
                label: Text(strings.isZh ? '自动推荐' : 'Auto'),
              ),
              const ButtonSegment<PlayerEnginePreference>(
                value: PlayerEnginePreference.media3,
                label: Text('Media3'),
              ),
              const ButtonSegment<PlayerEnginePreference>(
                value: PlayerEnginePreference.mediaKit,
                label: Text('libmpv'),
              ),
            ],
            selected: <PlayerEnginePreference>{engine},
            onSelectionChanged: (sel) => ref
                .read(playerEnginePreferenceProvider.notifier)
                .select(sel.first),
          ),
          const SizedBox(height: 8),
          Text(
            strings.isZh
                ? 'Media3 具备最佳 4K HDR 硬件解码与低内存占用；libmpv 支持复杂特效 ASS 字幕。'
                : 'Media3 excels at 4K HDR hardware decoding; libmpv supports complex ASS subtitle styling.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ] else ...[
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
                label: Text(strings.isZh ? '省电流畅' : 'Fast'),
              ),
              ButtonSegment<VideoQualityProfile>(
                value: VideoQualityProfile.balanced,
                label: Text(strings.isZh ? '均衡推荐' : 'Balanced'),
              ),
              ButtonSegment<VideoQualityProfile>(
                value: VideoQualityProfile.high,
                label: Text(strings.isZh ? '高清锐化' : 'High'),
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
                  strings.isZh ? '桌面效率快捷键' : 'Desktop Quick Shortcuts',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  strings.isZh
                      ? 'Ctrl+T 新建标签页  ·  Ctrl+F 当前目录秒搜  ·  Space 播/停  ·  F 全屏'
                      : 'Ctrl+T New Tab  ·  Ctrl+F Quick Filter  ·  Space Play/Pause  ·  F Fullscreen',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (!isMobile) const Spacer() else const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: () => setState(() => _step = 1),
              icon: const Icon(Icons.arrow_back_rounded, size: 17),
              label: Text(strings.isZh ? '上一步' : 'Back'),
            ),
            FilledButton.icon(
              onPressed: () => _complete(loadRoot: _connectedSite != null),
              icon: const Icon(Icons.play_arrow_rounded, size: 19),
              label: Text(strings.isZh ? '开始使用 Orbis' : 'Start Using Orbis'),
            ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 10-FOOT ANDROID TV DARK CINEMA WIZARD (D-pad First)
  // ---------------------------------------------------------------------------
  Widget _buildTvWizard(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final settings = ref.watch(appSettingsProvider);
    final engine = ref.watch(playerEnginePreferenceProvider);

    return Theme(
      data: AppTheme.dark(),
      child: Scaffold(
        backgroundColor: AppTheme.tvCanvas,
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(-0.5, -0.7),
              radius: 1.4,
              colors: <Color>[
                Color(0xFF152542),
                Color(0xFF0A101E),
                Color(0xFF060911),
              ],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(44, 28, 44, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Fixed 52dp top bar prevents any vertical shift when Skip gains focus.
                  SizedBox(
                    height: 52,
                    child: Row(
                      children: [
                        AppTheme.brandLogo(size: 42),
                        const SizedBox(width: 14),
                        const Text(
                          'Orbis TV',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.focusRing.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: AppTheme.focusRing.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Text(
                            strings.isZh
                                ? '首次启动向导 · 第 ${_step + 1} / 3 步'
                                : 'Setup Wizard · Step ${_step + 1} of 3',
                            style: const TextStyle(
                              color: AppTheme.focusRing,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const Spacer(),
                        _TvWizardButton(
                          focusNode: _tvSkipNode,
                          label: strings.isZh ? '跳过向导' : 'Skip',
                          clampUp: true,
                          clampLeft: true,
                          clampRight: true,
                          onMoveDown: () {
                            final target = switch (_step) {
                              0 => _tvStep0LangNode,
                              1 => _tvStep1LaterNode,
                              _ => _tvStep2LaunchNode,
                            };
                            target.requestFocus();
                          },
                          onPressed: () => _complete(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Expanded(
                    child: switch (_step) {
                      0 => _buildTvStep0(strings, settings, engine),
                      1 => _buildTvStep1Pairing(strings),
                      _ => _buildTvStep2Ready(strings),
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTvStep0(
    AppStrings strings,
    AppSettingsState settings,
    PlayerEnginePreference engine,
  ) {
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final engineLabel = switch (engine) {
      PlayerEnginePreference.auto =>
        strings.isZh ? '自动（TV 优先 Media3 硬解）' : 'Auto (Media3 HW on TV)',
      PlayerEnginePreference.media3 => 'Media3 (ExoPlayer HW)',
      PlayerEnginePreference.mediaKit => 'libmpv (ASS 特效字幕)',
    };
    final langLabel = switch (settings.languagePreference) {
      AppLanguagePreference.system => strings.languageSystem,
      AppLanguagePreference.zh => '简体中文',
      AppLanguagePreference.en => 'English',
    };

    return Row(
      children: [
        Expanded(
          flex: 5,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.isZh ? '欢迎来到客厅大屏影院' : 'Welcome to Orbis TV',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                strings.isZh
                    ? '直连你的 OpenList 与 WebDAV 影音库，内置硬件级 Media3 4K HDR 解码与手机扫码配对，无需用遥控器艰难敲网址。'
                    : 'Stream directly from OpenList & WebDAV with hardware Media3 4K HDR decoding and instant phone QR pairing.',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 16,
                  height: 1.6,
                ),
              ),
              const SizedBox(height: 28),
              _TvWizardButton(
                focusNode: _tvStep0CtaNode,
                label: strings.isZh
                    ? '开始扫码连接媒体库  →'
                    : 'Next: Pair with Phone  →',
                primary: true,
                autofocus: true,
                icon: Icons.qr_code_scanner_rounded,
                clampLeft: true,
                clampDown: true,
                onMoveUp: () => _tvSkipNode.requestFocus(),
                onMoveRight: () => _tvStep0LangNode.requestFocus(),
                onPressed: () {
                  _setTvStep(1);
                  unawaited(_ensureTvPairingStarted());
                },
              ),
            ],
          ),
        ),
        const SizedBox(width: 36),
        Expanded(
          flex: 4,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _TvWizardOptionTile(
                focusNode: _tvStep0LangNode,
                icon: Icons.translate_rounded,
                title: strings.languageLabel,
                subtitle: strings.isZh ? '按确认键切换界面语言' : 'Press OK to cycle',
                value: langLabel,
                clampRight: true,
                onMoveUp: () => _tvSkipNode.requestFocus(),
                onMoveLeft: () => _tvStep0CtaNode.requestFocus(),
                onMoveDown: () => _tvStep0EngineNode.requestFocus(),
                onPressed: () {
                  const vals = AppLanguagePreference.values;
                  final next =
                      vals[(vals.indexOf(settings.languagePreference) + 1) %
                          vals.length];
                  settingsNotifier.setLanguagePreference(next);
                },
              ),
              const SizedBox(height: 14),
              _TvWizardOptionTile(
                focusNode: _tvStep0EngineNode,
                icon: Icons.video_settings_rounded,
                title: strings.playerEngineTitle,
                subtitle: strings.isZh
                    ? '自动模式将在电视上优先启用 Media3 硬解，避免 4K 10bit 花屏'
                    : 'Auto prefers Media3 HW decode on TV for smooth 4K HDR',
                value: engineLabel,
                clampRight: true,
                clampDown: true,
                onMoveUp: () => _tvStep0LangNode.requestFocus(),
                onMoveLeft: () => _tvStep0CtaNode.requestFocus(),
                onPressed: () {
                  const vals = PlayerEnginePreference.values;
                  final next = vals[(vals.indexOf(engine) + 1) % vals.length];
                  ref
                      .read(playerEnginePreferenceProvider.notifier)
                      .select(next);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTvStep1Pairing(AppStrings strings) {
    final session = _tvPairingSession;
    final pairingUrl = session == null
        ? null
        : localizedTvPairingUrl(session.url, isZh: strings.isZh);
    final formattedPin = session != null && session.pin.length == 6
        ? '${session.pin.substring(0, 3)} ${session.pin.substring(3)}'
        : (session?.pin ?? '------');

    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: const Color(0xFF11192B).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Row(
        children: [
          if (pairingUrl != null)
            ScannableQrCode(data: pairingUrl, size: 196)
          else
            Container(
              width: 224,
              height: 224,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Center(
                child: _tvPairingError != null
                    ? const Icon(
                        Icons.wifi_off_rounded,
                        color: Colors.orangeAccent,
                        size: 48,
                      )
                    : const CircularProgressIndicator(),
              ),
            ),
          const SizedBox(width: 32),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.isZh
                      ? '手机扫码一键推送 OpenList / WebDAV 站点'
                      : 'Scan with Phone to Push Server Config',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                if (_tvPairingError != null)
                  Text(
                    _tvPairingError!,
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontSize: 14,
                    ),
                  )
                else ...[
                  Text(
                    strings.isZh
                        ? '1. 手机与电视连接同一 Wi-Fi\n2. 微信/系统相机扫描左侧二维码，或浏览器输入下方地址\n3. 输入一次性配对码并提交，电视将自动检测并跳转！'
                        : '1. Connect phone to the same Wi-Fi\n2. Scan QR or open the URL below\n3. Enter the PIN & submit — TV advances automatically!',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      height: 1.55,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Text(
                        formattedPin,
                        style: const TextStyle(
                          color: AppTheme.focusRing,
                          fontSize: 32,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 4,
                        ),
                      ),
                      const SizedBox(width: 20),
                      if (pairingUrl != null)
                        Expanded(
                          child: Text(
                            pairingUrl,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    _TvWizardButton(
                      focusNode: _tvStep1BackNode,
                      label: strings.isZh ? '上一步' : 'Back',
                      clampLeft: true,
                      clampDown: true,
                      onMoveUp: () => _tvSkipNode.requestFocus(),
                      onMoveRight: () => _tvStep1ManualNode.requestFocus(),
                      onPressed: () => _setTvStep(0),
                    ),
                    _TvWizardButton(
                      focusNode: _tvStep1ManualNode,
                      label: strings.isZh ? '改用遥控器手动输入' : 'Enter Manually',
                      autofocus: true,
                      icon: Icons.keyboard_outlined,
                      clampDown: true,
                      onMoveUp: () => _tvSkipNode.requestFocus(),
                      onMoveLeft: () => _tvStep1BackNode.requestFocus(),
                      onMoveRight: () => _tvStep1LaterNode.requestFocus(),
                      onPressed: () async {
                        final saved = await ServerFormDialog.show(context);
                        if (mounted && saved != null) {
                          _connectedSite = saved;
                          _setTvStep(2);
                        }
                      },
                    ),
                    _TvWizardButton(
                      focusNode: _tvStep1LaterNode,
                      label: strings.isZh ? '稍后再配对' : 'Pair Later',
                      clampRight: true,
                      clampDown: true,
                      onMoveUp: () => _tvSkipNode.requestFocus(),
                      onMoveLeft: () => _tvStep1ManualNode.requestFocus(),
                      onPressed: () => _setTvStep(2),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTvStep2Ready(AppStrings strings) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Container(
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: const Color(0xFF11192B).withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: AppTheme.focusRing.withValues(alpha: 0.35),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.check_circle_rounded,
                color: Colors.greenAccent,
                size: 56,
              ),
              const SizedBox(height: 14),
              Text(
                _connectedSite != null
                    ? (strings.isZh
                          ? '已连接「${_connectedSite!.name}」'
                          : 'Connected to "${_connectedSite!.name}"')
                    : (strings.isZh ? 'Orbis TV 已准备就绪' : 'Orbis TV Is Ready'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                strings.isZh ? '方向键浏览海报墙 · 确认键即刻硬解播放 · 返回键回到上级目录（根目录双击退出）' : 'D-pad to browse · OK to play with hardware decode · BACK to go up (double-back to exit)',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 15),
              ),
              const SizedBox(height: 26),
              _TvWizardButton(
                focusNode: _tvStep2LaunchNode,
                label: strings.isZh ? '立即进入大屏媒体库' : 'Launch Media Library',
                primary: true,
                autofocus: true,
                icon: Icons.play_arrow_rounded,
                clampLeft: true,
                clampRight: true,
                clampDown: true,
                onMoveUp: () => _tvSkipNode.requestFocus(),
                onPressed: () => _complete(loadRoot: _connectedSite != null),
              ),
            ],
          ),
        ),
      ),
    );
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
    final scheme = Theme.of(context).colorScheme;
    final fg = active
        ? scheme.primary
        : done
        ? Colors.green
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
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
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

class _TvWizardButton extends StatelessWidget {
  const _TvWizardButton({
    required this.label,
    required this.onPressed,
    this.focusNode,
    this.primary = false,
    this.autofocus = false,
    this.icon,
    this.onMoveUp,
    this.onMoveDown,
    this.onMoveLeft,
    this.onMoveRight,
    this.clampUp = false,
    this.clampDown = false,
    this.clampLeft = false,
    this.clampRight = false,
  });

  final String label;
  final VoidCallback onPressed;
  final FocusNode? focusNode;
  final bool primary;
  final bool autofocus;
  final IconData? icon;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;
  final bool clampUp;
  final bool clampDown;
  final bool clampLeft;
  final bool clampRight;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      autofocus: autofocus,
      onPressed: onPressed,
      onMoveUp: onMoveUp,
      onMoveDown: onMoveDown,
      onMoveLeft: onMoveLeft,
      onMoveRight: onMoveRight,
      clampUp: clampUp,
      clampDown: clampDown,
      clampLeft: clampLeft,
      clampRight: clampRight,
      borderRadius: 14,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      backgroundColor: primary
          ? AppTheme.focusRing
          : Colors.white.withValues(alpha: 0.08),
      focusedBackgroundColor: primary
          ? const Color(0xFF56C2FF)
          : AppTheme.focusRing.withValues(alpha: 0.24),
      borderColor: primary
          ? AppTheme.focusRing
          : Colors.white.withValues(alpha: 0.16),
      focusedBorderColor: Colors.white,
      focusedGlow: false,
      builder: (context, focused) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 19,
              color: primary
                  ? const Color(0xFF07111F)
                  : (focused ? Colors.white : Colors.white70),
            ),
            const SizedBox(width: 8),
          ],
          Text(
            label,
            style: TextStyle(
              color: primary ? const Color(0xFF07111F) : Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _TvWizardOptionTile extends StatelessWidget {
  const _TvWizardOptionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onPressed,
    this.focusNode,
    this.onMoveUp,
    this.onMoveDown,
    this.onMoveLeft,
    this.clampDown = false,
    this.clampRight = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String value;
  final VoidCallback onPressed;
  final FocusNode? focusNode;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback? onMoveLeft;
  final bool clampDown;
  final bool clampRight;

  @override
  Widget build(BuildContext context) {
    return TvFocusableSurface(
      focusNode: focusNode,
      onPressed: onPressed,
      onMoveUp: onMoveUp,
      onMoveDown: onMoveDown,
      onMoveLeft: onMoveLeft,
      clampDown: clampDown,
      clampRight: clampRight,
      borderRadius: 18,
      borderWidth: 2.2,
      padding: const EdgeInsets.all(18),
      backgroundColor: const Color(0xFF11192B).withValues(alpha: 0.9),
      focusedBackgroundColor: const Color(0xFF1A2842),
      borderColor: Colors.white.withValues(alpha: 0.1),
      focusedBorderColor: AppTheme.focusRing,
      builder: (context, focused) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: focused ? AppTheme.focusRing : Colors.white70,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: AppTheme.focusRing.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              value,
              style: const TextStyle(
                color: AppTheme.focusRing,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
