import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/settings/desktop_settings_view.dart';
import 'package:orbis/features/settings/mobile_settings_view.dart';
import 'package:orbis/features/settings/tv_settings_view.dart';

/// Platform-decoupled Settings router: mounts the dedicated Desktop, Mobile, or
/// TV settings experience gated by [PlatformCapabilities].
class SettingsPage extends ConsumerWidget {
  /// Creates the page.
  const SettingsPage({this.embedded = false, super.key});

  /// True when embedded inside MobileShell's bottom tab (hides redundant back arrow).
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final overrideFormFactor = ref.watch(formFactorOverrideProvider);
    final overrideCaps = ref.watch(platformCapabilitiesOverrideProvider);
    final formFactor =
        overrideFormFactor ??
        resolveFormFactor(
          width: MediaQuery.sizeOf(context).width,
          isTv: const bool.fromEnvironment('ORBIS_FORCE_TV'),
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

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: Text(strings.settingsTitle)),
      body: AppTheme.micaBackdrop(context, child: SafeArea(child: body)),
    );
  }
}
