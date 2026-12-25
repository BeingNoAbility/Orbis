import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/onboarding/onboarding_desktop_steps.dart';
import 'package:orbis/features/onboarding/onboarding_tv_steps.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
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
  CoreRepository? _tvPairingRepo;
  String? _tvPairingError;
  bool _startingTvPairing = false;
  Timer? _tvPairingPollTimer;

  void _logPairingError(String label, Object error) {
    if (kDebugMode) {
      debugPrint('$label: $error');
    }
  }

  @override
  void dispose() {
    _tvPairingPollTimer?.cancel();
    if (_tvPairingSession != null) {
      final repo = _tvPairingRepo;
      if (repo != null) {
        unawaited(
          repo.stopTvPairing().catchError(
            (Object error) => _logPairingError('Stop TV pairing error', error),
          ),
        );
      }
    }
    super.dispose();
  }

  void _stopTvPairingSession({bool clearError = false}) {
    _tvPairingPollTimer?.cancel();
    _tvPairingPollTimer = null;
    if (_tvPairingSession != null) {
      _tvPairingSession = null;
      final CoreRepository repo =
          _tvPairingRepo ?? ref.read(coreRepositoryProvider);
      unawaited(
        repo.stopTvPairing().catchError(
          (Object error) => _logPairingError('Stop TV pairing error', error),
        ),
      );
    }
    if (clearError) {
      _tvPairingError = null;
    }
  }

  void _setTvStep(int nextStep) {
    if (_step == 1 && nextStep != 1) {
      _stopTvPairingSession(clearError: true);
    }
    setState(() => _step = nextStep);
  }

  void _complete({bool loadRoot = false}) {
    _tvPairingPollTimer?.cancel();
    if (_tvPairingSession != null) {
      _tvPairingSession = null;
      unawaited(
        ref
            .read(coreRepositoryProvider)
            .stopTvPairing()
            .catchError(
              (Object error) =>
                  _logPairingError('Stop TV pairing error', error),
            ),
      );
    }
    ref.read(appSettingsProvider.notifier).setOnboardingCompleted(true);
    final activeId = ref.read(activeServerIdProvider);
    if (loadRoot && activeId != null) {
      final targetPath = defaultRootPathForServer(
        serverId: activeId,
        localRoots: ref.read(localRootsProvider),
        isAndroid: ref.read(isAndroidHostProvider),
      );
      unawaited(ref.read(browserProvider.notifier).load(path: targetPath));
    }
    if (widget.fromSettings && context.canPop()) {
      context.pop();
    }
  }

  void _startWithLocalFiles() {
    ref.read(activeServerIdProvider.notifier).select(kLocalServerId);
    _complete(loadRoot: true);
  }

  Future<void> _ensureTvPairingStarted() async {
    if (_tvPairingSession != null || _startingTvPairing) return;
    setState(() {
      _startingTvPairing = true;
      _tvPairingError = null;
    });
    try {
      final repo = ref.read(coreRepositoryProvider);
      final session = await repo.startTvPairing();
      if (!mounted) {
        unawaited(
          repo.stopTvPairing().catchError(
            (Object error) => _logPairingError('Stop TV pairing error', error),
          ),
        );
        return;
      }
      _tvPairingRepo = repo;
      setState(() {
        _tvPairingSession = session;
        _startingTvPairing = false;
      });
      _startTvPairingPoll();
    } on Object catch (error) {
      if (!mounted) return;
      final strings = ref.read(appLocalizationsProvider);
      setState(() {
        _tvPairingError = formatCoreError(error, strings);
        _startingTvPairing = false;
      });
    }
  }

  void _startTvPairingPoll() {
    _tvPairingPollTimer?.cancel();
    _tvPairingPollTimer = Timer.periodic(
      const Duration(milliseconds: 900),
      (_) => unawaited(_pollTvPairingOnce()),
    );
  }

  Future<void> _pollTvPairingOnce() async {
    if (!mounted || _step != 1) return;
    try {
      final paired = await ref
          .read(coreRepositoryProvider)
          .takePairedTvServer();
      if (!mounted || paired == null) return;
      _tvPairingPollTimer?.cancel();
      final stored = await ref.read(serverListProvider.notifier).save(paired);
      if (!mounted) return;
      _connectedSite = stored;
      _setTvStep(2);
    } on Object catch (error) {
      _logPairingError('TV pairing poll transient error', error);
    }
  }

  Future<void> _openTvManualServerForm() async {
    _stopTvPairingSession();
    final saved = await ServerFormDialog.show(context);
    if (!mounted) return;
    if (saved != null) {
      _connectedSite = saved;
      _setTvStep(2);
    } else if (_step == 1) {
      unawaited(_ensureTvPairingStarted());
    }
  }

  void _retryTvPairing() {
    _stopTvPairingSession(clearError: true);
    unawaited(_ensureTvPairingStarted());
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
          isTv: const bool.fromEnvironment('ORBIS_FORCE_TV') || nativeTv,
          platform: Theme.of(context).platform,
        );

    if (formFactor == AppFormFactor.tv) {
      return OnboardingTvSteps(
        step: _step,
        fromSettings: widget.fromSettings,
        connectedSite: _connectedSite,
        tvPairingSession: _tvPairingSession,
        tvPairingError: _tvPairingError,
        onStepChanged: _setTvStep,
        onEnsurePairingStarted: () => unawaited(_ensureTvPairingStarted()),
        onRetryPairing: _retryTvPairing,
        onOpenManualServerForm: () => unawaited(_openTvManualServerForm()),
        onComplete: _complete,
      );
    }

    return OnboardingDesktopSteps(
      step: _step,
      isMobile: formFactor == AppFormFactor.mobile,
      connectedSite: _connectedSite,
      onStepChanged: (next) => setState(() => _step = next),
      onSiteConnected: (stored) => setState(() {
        _connectedSite = stored;
        _step = 2;
      }),
      onComplete: _complete,
      onStartLocalFiles: _startWithLocalFiles,
    );
  }
}
