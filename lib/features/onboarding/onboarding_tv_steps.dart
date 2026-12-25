import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/l10n/locale_autonyms.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/shells/tv_directory_helpers.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// 10-foot Android TV dark-cinema onboarding wizard steps (D-pad first).
///
/// Owns all TV wizard [FocusNode]s in its own [State] and restores deterministic
/// step focus automatically via [didUpdateWidget].
class OnboardingTvSteps extends ConsumerStatefulWidget {
  /// Creates the 10-foot TV onboarding wizard view.
  const OnboardingTvSteps({
    required this.step,
    required this.fromSettings,
    required this.connectedSite,
    required this.tvPairingSession,
    required this.tvPairingError,
    required this.onStepChanged,
    required this.onEnsurePairingStarted,
    required this.onRetryPairing,
    required this.onOpenManualServerForm,
    required this.onComplete,
    super.key,
  });

  final int step;
  final bool fromSettings;
  final ServerConfig? connectedSite;
  final PairingSessionInfo? tvPairingSession;
  final String? tvPairingError;
  final ValueChanged<int> onStepChanged;
  final VoidCallback onEnsurePairingStarted;
  final VoidCallback onRetryPairing;
  final VoidCallback onOpenManualServerForm;
  final void Function({bool loadRoot}) onComplete;

  @override
  ConsumerState<OnboardingTvSteps> createState() => _OnboardingTvStepsState();
}

class _OnboardingTvStepsState extends ConsumerState<OnboardingTvSteps> {
  final FocusNode _tvSkipNode = FocusNode(debugLabel: 'tv-wiz-skip');
  final FocusNode _tvStep0CtaNode = FocusNode(debugLabel: 'tv-wiz-s0-cta');
  final FocusNode _tvStep0LangNode = FocusNode(debugLabel: 'tv-wiz-s0-lang');
  final FocusNode _tvStep0EngineNode = FocusNode(
    debugLabel: 'tv-wiz-s0-engine',
  );
  final FocusNode _tvStep1BackNode = FocusNode(debugLabel: 'tv-wiz-s1-back');
  final FocusNode _tvStep1RetryNode = FocusNode(debugLabel: 'tv-wiz-s1-retry');
  final FocusNode _tvStep1ManualNode = FocusNode(
    debugLabel: 'tv-wiz-s1-manual',
  );
  final FocusNode _tvStep1LaterNode = FocusNode(debugLabel: 'tv-wiz-s1-later');
  final FocusNode _tvStep2LaunchNode = FocusNode(
    debugLabel: 'tv-wiz-s2-launch',
  );

  @override
  void didUpdateWidget(covariant OnboardingTvSteps oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.step != widget.step) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final target = switch (widget.step) {
          0 => _tvStep0CtaNode,
          1 => _tvStep1ManualNode,
          _ => _tvStep2LaunchNode,
        };
        if (target.context != null) {
          target.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _tvSkipNode.dispose();
    _tvStep0CtaNode.dispose();
    _tvStep0LangNode.dispose();
    _tvStep0EngineNode.dispose();
    _tvStep1BackNode.dispose();
    _tvStep1RetryNode.dispose();
    _tvStep1ManualNode.dispose();
    _tvStep1LaterNode.dispose();
    _tvStep2LaunchNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final settings = ref.watch(appSettingsProvider);

    return Theme(
      data: AppTheme.dark(),
      child: PopScope(
        canPop: widget.step == 0 && widget.fromSettings,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (widget.step == 2) {
            widget.onStepChanged(1);
            widget.onEnsurePairingStarted();
          } else if (widget.step == 1) {
            widget.onStepChanged(0);
          }
        },
        child: Scaffold(
          backgroundColor: AppTheme.tvCanvas,
          body: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(-0.5, -0.7),
                radius: 1.4,
                colors: <Color>[
                  TvPalette.cardFocused,
                  TvPalette.canvasDeep,
                  TvPalette.canvas,
                ],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(44, 28, 44, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildTopBar(strings),
                    const SizedBox(height: 24),
                    Expanded(
                      child: switch (widget.step) {
                        0 => _buildStep0(strings, settings),
                        1 => _buildStep1Pairing(strings),
                        _ => _buildStep2Ready(strings),
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(AppLocalizations strings) {
    // Fixed 52dp top bar prevents any vertical shift when Skip gains focus.
    return SizedBox(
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
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: AppTheme.focusRing.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: AppTheme.focusRing.withValues(alpha: 0.4),
              ),
            ),
            child: Text(
              strings.setupWizardStepProgress(widget.step + 1),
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
            label: strings.skipWizard,
            clampUp: true,
            clampLeft: true,
            clampRight: true,
            onMoveDown: () {
              final target = switch (widget.step) {
                0 => _tvStep0LangNode,
                1 => _tvStep1LaterNode,
                _ => _tvStep2LaunchNode,
              };
              target.requestFocus();
            },
            onPressed: widget.onComplete,
          ),
        ],
      ),
    );
  }

  Widget _buildStep0(AppLocalizations strings, AppSettingsState settings) {
    final settingsNotifier = ref.read(appSettingsProvider.notifier);
    final hwdecLabel = settings.hwdecMode == HwdecMode.disabled
        ? strings.media3HwdecSw
        : strings.media3HwdecAuto;
    final langLabel = switch (settings.languagePreference) {
      AppLanguagePreference.system => strings.themeSystem,
      AppLanguagePreference.zh => LocaleAutonyms.zh,
      AppLanguagePreference.en => LocaleAutonyms.en,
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
                strings.welcomeToOrbisTv,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                strings.streamDirectlyFromOpenlistWebdav,
                style: const TextStyle(
                  color: TvPalette.textSecondary,
                  fontSize: 16,
                  height: 1.6,
                ),
              ),
              const SizedBox(height: 28),
              _TvWizardButton(
                focusNode: _tvStep0CtaNode,
                label: strings.nextPairWithPhone,
                primary: true,
                autofocus: true,
                icon: Icons.qr_code_scanner_rounded,
                clampLeft: true,
                clampDown: true,
                onMoveUp: _tvSkipNode.requestFocus,
                onMoveRight: _tvStep0LangNode.requestFocus,
                onPressed: () {
                  widget.onStepChanged(1);
                  widget.onEnsurePairingStarted();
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
                subtitle: strings.pressOkToCycle,
                value: langLabel,
                clampRight: true,
                onMoveUp: _tvSkipNode.requestFocus,
                onMoveLeft: _tvStep0CtaNode.requestFocus,
                onMoveDown: _tvStep0EngineNode.requestFocus,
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
                icon: Icons.memory_rounded,
                title: strings.hwdecModeTitle,
                subtitle: strings.media3EngineSummary,
                value: hwdecLabel,
                clampRight: true,
                clampDown: true,
                onMoveUp: _tvStep0LangNode.requestFocus,
                onMoveLeft: _tvStep0CtaNode.requestFocus,
                onPressed: () {
                  final next = settings.hwdecMode == HwdecMode.disabled
                      ? HwdecMode.autoSafe
                      : HwdecMode.disabled;
                  settingsNotifier.setHwdecMode(next);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStep1Pairing(AppLocalizations strings) {
    final session = widget.tvPairingSession;
    final pairingUrl = session == null
        ? null
        : localizedTvPairingUrl(
            session.url,
            locale: Locale(strings.localeName),
          );
    final formattedPin = session != null && session.pin.length == 6
        ? '${session.pin.substring(0, 3)} ${session.pin.substring(3)}'
        : (session?.pin ?? '------');

    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: TvPalette.card.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Row(
        children: [
          _buildPairingQrBox(pairingUrl),
          const SizedBox(width: 32),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.scanWithPhoneToPush,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                _buildPairingStatusDetails(
                  strings: strings,
                  formattedPin: formattedPin,
                  pairingUrl: pairingUrl,
                ),
                const SizedBox(height: 18),
                _buildPairingActionRow(strings),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPairingQrBox(String? pairingUrl) {
    if (pairingUrl != null) {
      return ScannableQrCode(data: pairingUrl, size: 196);
    }
    return Container(
      width: 224,
      height: 224,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Center(
        child: widget.tvPairingError != null
            ? const Icon(
                Icons.wifi_off_rounded,
                color: OrbisPalettes.warningDark,
                size: 48,
              )
            : const CircularProgressIndicator(),
      ),
    );
  }

  Widget _buildPairingStatusDetails({
    required AppLocalizations strings,
    required String formattedPin,
    required String? pairingUrl,
  }) {
    if (widget.tvPairingError != null) {
      return Text(
        widget.tvPairingError!,
        style: const TextStyle(color: OrbisPalettes.warningDark, fontSize: 14),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          strings.tvOnboardingPairingSteps,
          style: const TextStyle(
            color: TvPalette.textSecondary,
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
                    color: TvPalette.textMuted,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildPairingActionRow(AppLocalizations strings) {
    final hasError = widget.tvPairingError != null;
    return Wrap(
      spacing: 12,
      runSpacing: 10,
      children: [
        _TvWizardButton(
          focusNode: _tvStep1BackNode,
          label: strings.wizardStepBack,
          clampLeft: true,
          clampDown: true,
          onMoveUp: _tvSkipNode.requestFocus,
          onMoveRight: () => (hasError ? _tvStep1RetryNode : _tvStep1ManualNode)
              .requestFocus(),
          onPressed: () => widget.onStepChanged(0),
        ),
        if (hasError)
          _TvWizardButton(
            focusNode: _tvStep1RetryNode,
            label: strings.retry,
            icon: Icons.refresh_rounded,
            clampDown: true,
            onMoveUp: _tvSkipNode.requestFocus,
            onMoveLeft: _tvStep1BackNode.requestFocus,
            onMoveRight: _tvStep1ManualNode.requestFocus,
            onPressed: widget.onRetryPairing,
          ),
        _TvWizardButton(
          focusNode: _tvStep1ManualNode,
          label: strings.enterManually,
          autofocus: true,
          icon: Icons.keyboard_outlined,
          clampDown: true,
          onMoveUp: _tvSkipNode.requestFocus,
          onMoveLeft: () =>
              (hasError ? _tvStep1RetryNode : _tvStep1BackNode).requestFocus(),
          onMoveRight: _tvStep1LaterNode.requestFocus,
          onPressed: widget.onOpenManualServerForm,
        ),
        _TvWizardButton(
          focusNode: _tvStep1LaterNode,
          label: strings.pairLater,
          clampRight: true,
          clampDown: true,
          onMoveUp: _tvSkipNode.requestFocus,
          onMoveLeft: _tvStep1ManualNode.requestFocus,
          onPressed: () => widget.onStepChanged(2),
        ),
      ],
    );
  }

  Widget _buildStep2Ready(AppLocalizations strings) {
    final site = widget.connectedSite;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Container(
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: TvPalette.card.withValues(alpha: 0.92),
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
                color: OrbisPalettes.successDark,
                size: 56,
              ),
              const SizedBox(height: 14),
              Text(
                site != null
                    ? strings.connectedTo(site.name)
                    : strings.orbisTvIsReady,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                strings.dPadToBrowseOk,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: TvPalette.textSecondary,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 26),
              _TvWizardButton(
                focusNode: _tvStep2LaunchNode,
                label: strings.launchMediaLibrary,
                primary: true,
                autofocus: true,
                icon: Icons.play_arrow_rounded,
                clampLeft: true,
                clampRight: true,
                clampDown: true,
                onMoveUp: _tvSkipNode.requestFocus,
                onPressed: () => widget.onComplete(loadRoot: site != null),
              ),
            ],
          ),
        ),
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
          ? TvPalette.focusHighlight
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
                  ? TvPalette.canvas
                  : (focused ? Colors.white : TvPalette.textSecondary),
            ),
            const SizedBox(width: 8),
          ],
          Text(
            label,
            style: TextStyle(
              color: primary ? TvPalette.canvas : Colors.white,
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
      backgroundColor: TvPalette.card.withValues(alpha: 0.9),
      focusedBackgroundColor: TvPalette.cardFocused,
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
                color: focused ? AppTheme.focusRing : TvPalette.textSecondary,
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
            style: const TextStyle(color: TvPalette.textMuted, fontSize: 12),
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
