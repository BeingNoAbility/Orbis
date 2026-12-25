import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:orbis/features/browser/controllers/inbound_share_coordinator.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/features/onboarding/onboarding_wizard_page.dart';
import 'package:orbis/src/rust/models.dart';

/// Picks the shell matching the current form factor and routes taps to previews.
class AdaptiveBrowserPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const AdaptiveBrowserPage({super.key});

  @override
  ConsumerState<AdaptiveBrowserPage> createState() =>
      _AdaptiveBrowserPageState();
}

class _AdaptiveBrowserPageState extends ConsumerState<AdaptiveBrowserPage> {
  bool _wizardActive = false;
  InboundShareCoordinator? _inboundShareCoordinator;

  @override
  void dispose() {
    _inboundShareCoordinator?.dispose();
    _inboundShareCoordinator = null;
    super.dispose();
  }

  void _syncInboundShareCoordinator({
    required bool isAndroidHost,
    required bool isTv,
    required bool showingOnboarding,
  }) {
    final shouldBeActive = isAndroidHost && !isTv && !showingOnboarding;
    if (shouldBeActive) {
      if (_inboundShareCoordinator == null) {
        final coordinator = InboundShareCoordinator(
          ref: ref,
          contextProvider: () => context,
          isMounted: () => mounted,
        );
        _inboundShareCoordinator = coordinator;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_inboundShareCoordinator, coordinator)) {
            coordinator.attach();
          }
        });
      }
    } else if (_inboundShareCoordinator != null) {
      _inboundShareCoordinator!.dispose();
      _inboundShareCoordinator = null;
    }
  }

  /// Opens the preview route matching [entry]'s [FileType] and records history
  /// when history recording is enabled.
  void openEntry(BuildContext context, WidgetRef ref, FileEntry entry) {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId != null) {
      ref
          .read(libraryProvider.notifier)
          .recordVisit(serverId: serverId, entry: entry);
    }
    final route = _previewRouteFor(entry);
    final uri = Uri(
      path: '/preview/$route',
      queryParameters: <String, String>{
        'path': entry.path,
        'name': entry.name,
        if (route == 'archive' || route == 'info')
          'size': entry.size.toString(),
        if (route == 'info') 'type': entry.fileType.name,
      },
    );
    context.push(uri.toString());
  }

  static String _previewRouteFor(FileEntry entry) {
    return switch (entry.fileType) {
      FileType.video || FileType.audio => 'media',
      FileType.image => 'image',
      FileType.archive => _isSupportedArchive(entry.name) ? 'archive' : 'info',
      FileType.text => 'text',
      FileType.pdf => 'pdf',
      FileType.epub => 'epub',
      FileType.other => 'info',
      FileType.directory => 'info',
    };
  }

  static bool _isSupportedArchive(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.zip') || lower.endsWith('.cbz');
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(appSettingsProvider.select((s) => s.onboardingCompleted), (
      prev,
      next,
    ) {
      if (next && _wizardActive && mounted) {
        setState(() => _wizardActive = false);
      }
    });

    final override = ref.watch(formFactorOverrideProvider);
    final nativeTv = ref.watch(nativeAndroidTvProvider);
    final isAndroidHost = ref.watch(isAndroidHostProvider);
    final onboardingCompleted = ref.watch(
      appSettingsProvider.select((s) => s.onboardingCompleted),
    );
    final width = MediaQuery.sizeOf(context).width;
    // Rely on native Android Leanback / TV detection (`nativeTv`) or explicit
    // `ORBIS_FORCE_TV` instead of a viewport-width heuristic that misclassifies
    // high-resolution Android tablets and DeX desktops as TVs.
    final formFactor =
        override ??
        resolveFormFactor(
          width: width,
          isTv: const bool.fromEnvironment('ORBIS_FORCE_TV') || nativeTv,
          platform: defaultTargetPlatform,
        );

    if (!onboardingCompleted) {
      if (_wizardActive) {
        _syncInboundShareCoordinator(
          isAndroidHost: isAndroidHost,
          isTv: formFactor == AppFormFactor.tv,
          showingOnboarding: true,
        );
        return const OnboardingWizardPage();
      }
      final serversAsync = ref.watch(serverListProvider);
      if (serversAsync.isLoading && !serversAsync.hasValue) {
        _syncInboundShareCoordinator(
          isAndroidHost: isAndroidHost,
          isTv: formFactor == AppFormFactor.tv,
          showingOnboarding: true,
        );
        return Scaffold(
          backgroundColor: formFactor == AppFormFactor.tv
              ? TvPalette.canvas
              : null,
          body: const Center(child: CircularProgressIndicator()),
        );
      }
      final servers = serversAsync.value ?? const <ServerConfig>[];
      if (servers.isEmpty) {
        _syncInboundShareCoordinator(
          isAndroidHost: isAndroidHost,
          isTv: formFactor == AppFormFactor.tv,
          showingOnboarding: true,
        );
        if (!_wizardActive) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_wizardActive) {
              setState(() => _wizardActive = true);
            }
          });
        }
        return const OnboardingWizardPage();
      }
      // Legacy upgrade: users who already have saved servers bypass the wizard silently.
      Future<void>.microtask(() {
        if (mounted) {
          ref.read(appSettingsProvider.notifier).setOnboardingCompleted(true);
        }
      });
    }

    _syncInboundShareCoordinator(
      isAndroidHost: isAndroidHost,
      isTv: formFactor == AppFormFactor.tv,
      showingOnboarding: false,
    );

    return switch (formFactor) {
      AppFormFactor.desktop => DesktopShell(
        onOpenEntry: (entry) => openEntry(context, ref, entry),
      ),
      AppFormFactor.mobile => MobileShell(
        onOpenEntry: (entry) => openEntry(context, ref, entry),
      ),
      AppFormFactor.tv => TvShell(
        onOpenEntry: (entry) => openEntry(context, ref, entry),
      ),
    };
  }
}
