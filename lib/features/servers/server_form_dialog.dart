import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/features/servers/local_openlist_dialog.dart';
import 'package:orbis/features/servers/site_connection_form.dart';
import 'package:orbis/src/rust/models.dart';

/// Add/edit modal dialog for OpenList and WebDAV sites.
class ServerFormDialog extends ConsumerWidget {
  /// Creates the dialog.
  const ServerFormDialog({this.existing, super.key});

  /// Site being edited, or `null` when creating a new one.
  final ServerConfig? existing;

  /// Shows the dialog; resolves to the stored configuration or `null`.
  static Future<ServerConfig?> show(
    BuildContext context, {
    ServerConfig? existing,
  }) {
    return showDialog<ServerConfig>(
      context: context,
      builder: (context) => ServerFormDialog(existing: existing),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final isNewSite = existing == null || existing!.id.isEmpty;
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final capsOverride = ref.watch(platformCapabilitiesOverrideProvider);
    final caps =
        capsOverride ??
        PlatformCapabilities.resolve(
          formFactor: resolveFormFactor(
            width: MediaQuery.sizeOf(context).width,
            isTv: isTv,
            platform: Theme.of(context).platform,
          ),
          platform: Theme.of(context).platform,
        );
    final showSidecarLink = isNewSite && caps.supportsLocalOpenListSidecar;

    return AlertDialog(
      backgroundColor: isTv ? const Color(0xFF141B29) : null,
      shape: isTv
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
            )
          : null,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
      titlePadding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      title: Text(isNewSite ? strings.addSite : strings.editSite),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SiteConnectionForm(
                existing: existing,
                compact: true,
                onCancel: () => Navigator.of(context).pop(),
                onSaved: (stored) => Navigator.of(context).pop(stored),
              ),
              if (showSidecarLink) ...[
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () async {
                      final nav = Navigator.of(context);
                      nav.pop();
                      await LocalOpenListDialog.show(nav.context);
                    },
                    icon: const Icon(Icons.hub_rounded, size: 17),
                    label: Text(strings.l10n.noOpenlistServerYetLaunch),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
