import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/servers/local_openlist_dialog.dart';
import 'package:orbis/features/servers/site_connection_form.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';

/// Add/edit modal dialog for OpenList and WebDAV sites.
class ServerFormDialog extends ConsumerStatefulWidget {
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
  ConsumerState<ServerFormDialog> createState() => _ServerFormDialogState();
}

class _ServerFormDialogState extends ConsumerState<ServerFormDialog> {
  final ValueNotifier<int> _exitEditSignal = ValueNotifier<int>(0);
  bool _tvFieldEditing = false;
  DateTime? _lastEditExitAt;

  @override
  void dispose() {
    _exitEditSignal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final existing = widget.existing;
    final isNewSite = existing == null || existing.id.isEmpty;
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);

    if (isTv) {
      final size = MediaQuery.sizeOf(context);
      final dialogWidth = math
          .min(620.0, size.width - 48.0)
          .clamp(320.0, 620.0);
      final dialogMaxHeight = (size.height * 0.90).clamp(360.0, 760.0);
      return Theme(
        data: AppTheme.dark(),
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            final now = DateTime.now();
            if (_tvFieldEditing) {
              _lastEditExitAt = now;
              _exitEditSignal.value++;
              return;
            }
            // Absorb any trailing Android TV system BACK event delivered right
            // after exiting text edit mode so a single remote BACK never pops
            // both the editor and the entire dialog.
            if (_lastEditExitAt != null &&
                now.difference(_lastEditExitAt!) <
                    const Duration(milliseconds: 300)) {
              return;
            }
            Navigator.of(context).pop();
          },
          child: Dialog(
            backgroundColor: const Color(0xFF111827),
            surfaceTintColor: Colors.transparent,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 16,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
              side: BorderSide(
                color: Colors.white.withValues(alpha: 0.16),
                width: 1.5,
              ),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: dialogWidth,
                maxHeight: dialogMaxHeight,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: AppTheme.focusRing.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: AppTheme.focusRing.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Icon(
                            isNewSite
                                ? Icons.add_circle_outline_rounded
                                : Icons.edit_rounded,
                            size: 20,
                            color: AppTheme.focusRing,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isNewSite ? strings.addSite : strings.editSite,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                strings.tvFormHintLegend,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFCBD5E1),
                                  fontSize: 12.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.10),
                    ),
                    const SizedBox(height: 14),
                    Flexible(
                      child: SiteConnectionForm(
                        existing: existing,
                        compact: true,
                        tvMode: true,
                        exitEditSignal: _exitEditSignal,
                        onFieldEditingChanged: (editing) {
                          if (!editing && _tvFieldEditing) {
                            _lastEditExitAt = DateTime.now();
                          }
                          if (mounted && _tvFieldEditing != editing) {
                            setState(() => _tvFieldEditing = editing);
                          }
                        },
                        onCancel: () => Navigator.of(context).pop(),
                        onSaved: (stored) => Navigator.of(context).pop(stored),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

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
                    label: Text(strings.noOpenlistServerYetLaunch),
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
