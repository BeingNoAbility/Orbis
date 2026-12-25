import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/settings/desktop_settings_view.dart';
import 'package:orbis/features/settings/mobile_settings_view.dart';
import 'package:orbis/features/settings/tv_settings_view.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';

/// Platform-decoupled Settings router: mounts the dedicated Desktop, Mobile, or
/// TV settings experience gated by [PlatformCapabilities].
class SettingsPage extends ConsumerWidget {
  /// Creates the page.
  const SettingsPage({this.embedded = false, super.key});

  /// True when embedded inside MobileShell's bottom tab (hides redundant back arrow).
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final overrideFormFactor = ref.watch(formFactorOverrideProvider);
    final overrideCaps = ref.watch(platformCapabilitiesOverrideProvider);
    final nativeTv = ref.watch(nativeAndroidTvProvider);
    final formFactor =
        overrideFormFactor ??
        resolveFormFactor(
          width: MediaQuery.sizeOf(context).width,
          isTv: const bool.fromEnvironment('ORBIS_FORCE_TV') || nativeTv,
          platform: Theme.of(context).platform,
        );
    final capabilities =
        overrideCaps ??
        PlatformCapabilities.resolve(
          formFactor: formFactor,
          platform: Theme.of(context).platform,
        );

    final body = switch (capabilities.formFactor) {
      AppFormFactor.desktop => DesktopSettingsView(capabilities: capabilities),
      AppFormFactor.mobile => MobileSettingsView(capabilities: capabilities),
      AppFormFactor.tv => const TvSettingsView(),
    };

    if (embedded) {
      return body;
    }

    if (capabilities.formFactor == AppFormFactor.tv) {
      return Theme(
        data: AppTheme.dark(),
        child: Scaffold(
          backgroundColor: const Color(0xFF070C16),
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            foregroundColor: Colors.white,
            // Remote BACK pops cleanly; exclude AppBar icon from D-pad Up traversal
            // so focus never escapes the TV settings rail/options grid.
            leading: ExcludeFocus(
              child: IconButton(
                tooltip: strings.back,
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            ),
            title: Text(strings.settings),
          ),
          body: SafeArea(child: body),
        ),
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: Text(strings.settings)),
      body: AppTheme.micaBackdrop(context, child: SafeArea(child: body)),
    );
  }
}
