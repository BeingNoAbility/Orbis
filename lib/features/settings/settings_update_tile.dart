import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/update_checker_service.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:url_launcher/url_launcher.dart';

/// Runs the manual GitHub Releases check and displays localized feedback
/// (up-to-date toast, error toast, or release-page confirmation dialog).
///
/// Always a strict no-op when [kAllowManualUpdateCheck] is `false` (`play` AAB).
Future<void> runManualUpdateCheckFlow(
  BuildContext context,
  WidgetRef ref, {
  Future<bool> Function(Uri uri)? urlOpener,
  VoidCallback? onCheckFinished,
}) async {
  if (!kAllowManualUpdateCheck) return;
  final strings = ref.read(appLocalizationsProvider);
  final currentVersion = ref.read(appVersionLabelProvider);
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(
    SnackBar(
      content: Text(strings.checkingForUpdates),
      duration: const Duration(seconds: 2),
    ),
  );

  final result = await ref
      .read(updateCheckerServiceProvider)
      .checkForUpdates(currentVersion: currentVersion);
  onCheckFinished?.call();
  if (!context.mounted) return;
  messenger?.hideCurrentSnackBar();

  switch (result.status) {
    case UpdateCheckStatus.disabled:
      return;
    case UpdateCheckStatus.upToDate:
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.updateUpToDate(result.currentVersion))),
      );
    case UpdateCheckStatus.error:
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.updateCheckFailed(result.errorDetail ?? 'unknown'),
          ),
        ),
      );
    case UpdateCheckStatus.updateAvailable:
      final latest = result.latestVersion ?? result.currentVersion;
      final releaseUrl = result.releaseUrl;
      final shouldOpen = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusXl),
          ),
          icon: const Icon(Icons.system_update_rounded, size: 30),
          title: Text(strings.updateAvailableTitle),
          content: Text(
            strings.updateAvailableBody(latest, result.currentVersion),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(strings.cancel),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.open_in_new_rounded, size: 17),
              label: Text(strings.openReleasePage),
            ),
          ],
        ),
      );
      if (shouldOpen == true && releaseUrl != null) {
        final uri = Uri.tryParse(releaseUrl);
        if (uri != null) {
          final opener =
              urlOpener ??
              (target) =>
                  launchUrl(target, mode: LaunchMode.externalApplication);
          await opener(uri);
        }
      }
  }
}

/// Settings About tile triggering a zero-telemetry manual GitHub Releases check.
///
/// Renders `SizedBox.shrink()` when disabled at compile time (`ORBIS_FLAVOR=play`)
/// or when Android's `BuildConfig.ALLOW_MANUAL_UPDATE_CHECK` is `false`.
class SettingsUpdateTile extends ConsumerStatefulWidget {
  /// Creates a manual update-check tile with an optional leading divider.
  const SettingsUpdateTile({this.includeLeadingDivider = true, super.key});

  /// Whether to render a `Divider(height: 1)` above the tile when visible.
  final bool includeLeadingDivider;

  @override
  ConsumerState<SettingsUpdateTile> createState() => _SettingsUpdateTileState();
}

class _SettingsUpdateTileState extends ConsumerState<SettingsUpdateTile> {
  bool _checking = false;

  Future<void> _handleTap() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      await runManualUpdateCheckFlow(
        context,
        ref,
        onCheckFinished: () {
          if (mounted && _checking) {
            setState(() => _checking = false);
          }
        },
      );
    } finally {
      if (mounted && _checking) {
        setState(() => _checking = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!kAllowManualUpdateCheck) return const SizedBox.shrink();
    final allowed = ref.watch(allowManualUpdateCheckProvider).value ?? false;
    if (!allowed) return const SizedBox.shrink();
    final strings = ref.watch(appLocalizationsProvider);
    final tile = ListTile(
      leading: _checking
          ? const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.system_update_alt_rounded),
      title: Text(strings.checkForUpdates),
      subtitle: Text(
        _checking
            ? strings.checkingForUpdates
            : strings.checkForUpdatesSubtitle,
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      enabled: !_checking,
      onTap: () => unawaited(_handleTap()),
    );
    if (!widget.includeLeadingDivider) return tile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [const Divider(height: 1), tile],
    );
  }
}
