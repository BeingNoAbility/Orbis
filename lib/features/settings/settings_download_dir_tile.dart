import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/widgets/orbis_destination_picker_dialog.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Shared configurable Default Download Directory & mode tile (Desktop + Mobile).
///
/// Renders as a clean single-row summary tile that expands inline on tap
/// (matching [InlineAccordionSelector]) to switch between "Ask every time" and
/// "Save to default directory", pick a custom folder, or reset to platform default.
class DefaultDownloadDirSettingsTile extends ConsumerStatefulWidget {
  /// Creates the tile.
  const DefaultDownloadDirSettingsTile({super.key});

  @override
  ConsumerState<DefaultDownloadDirSettingsTile> createState() =>
      _DefaultDownloadDirSettingsTileState();
}

class _DefaultDownloadDirSettingsTileState
    extends ConsumerState<DefaultDownloadDirSettingsTile> {
  bool _expanded = false;

  String _resolvePlatformDefaultLabel({
    required TargetPlatform platform,
    required bool hasAllFiles,
    required List<LocalRootEntry> localRoots,
  }) {
    if (platform == TargetPlatform.android) {
      return hasAllFiles
          ? '$kAndroidInternalStorageRoot/Download/Orbis'
          : 'Android/data/.../Downloads';
    }
    for (final root in localRoots) {
      if (root.kind == 'downloads' && root.path.trim().isNotEmpty) {
        return BrowserEntryActions.localVirtualPathToOs(root.path.trim());
      }
    }
    return '~/Downloads';
  }

  Future<void> _pickDownloadDir({
    required TargetPlatform platform,
    required bool isMobileOs,
    required String configuredDir,
    required String platformDefaultLabel,
    required AppSettingsState settings,
    required AppSettingsNotifier notifier,
    required AppLocalizations strings,
  }) async {
    if (isMobileOs) {
      final resolved = await BrowserEntryActions.resolveDownloadDirectory(
        ref,
        isAndroidOverride: platform == TargetPlatform.android,
      );
      if (!mounted) return;
      final choice = await showOrbisDestinationPickerDialog(
        context: context,
        ref: ref,
        currentServerId: kLocalServerId,
        currentPath: configuredDir.isNotEmpty
            ? BrowserEntryActions.localOsPathToVirtual(configuredDir)
            : BrowserEntryActions.localOsPathToVirtual(resolved.dirPath),
        isMove: false,
        localOnly: true,
        titleOverride: strings.chooseDefaultDownloadFolder,
        confirmLabelOverride: strings.useThisFolder,
      );
      if (!mounted || choice == null || choice.dirPath.trim().isEmpty) return;
      notifier.setDownloadDestination(
        mode: settings.downloadDestinationMode == DownloadDestinationMode.auto
            ? DownloadDestinationMode.defaultDirectory
            : null,
        directory: BrowserEntryActions.localVirtualPathToOs(
          choice.dirPath.trim(),
        ),
      );
      return;
    }

    final outcome = await NativeFileBridge.pickDirectoryOutcome(
      title: strings.chooseDefaultDownloadFolder,
      initialDirectory: configuredDir.isNotEmpty ? configuredDir : null,
    );
    if (!mounted || outcome.status == NativePickerStatus.cancelled) return;
    var picked = outcome.singlePath;
    if (outcome.status == NativePickerStatus.unavailable) {
      picked = await showOrbisTextDialog(
        context: context,
        strings: strings,
        title: strings.chooseDefaultDownloadFolder,
        label: strings.localFolderPath,
        initial: configuredDir.isNotEmpty
            ? configuredDir
            : platformDefaultLabel,
      );
    }
    if (!mounted || picked == null || picked.trim().isEmpty) return;
    notifier.setDownloadDestination(
      mode: settings.downloadDestinationMode == DownloadDestinationMode.auto
          ? DownloadDestinationMode.defaultDirectory
          : null,
      directory: picked.trim(),
    );
  }

  Widget _buildExpandedPanel({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required AppSettingsState settings,
    required AppSettingsNotifier notifier,
    required TargetPlatform platform,
    required bool isMobileOs,
    required DownloadDestinationMode effectiveMode,
    required String configuredDir,
    required String platformDefaultLabel,
    required String displayDir,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final leftPad = (isMobileOs || constraints.maxWidth < 460)
            ? 16.0
            : 56.0;
        return Padding(
          padding: EdgeInsets.fromLTRB(leftPad, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              OrbisSegmentedPill<DownloadDestinationMode>(
                expand: true,
                selected: effectiveMode,
                compact: !isMobileOs,
                options: <OrbisSegmentOption<DownloadDestinationMode>>[
                  OrbisSegmentOption<DownloadDestinationMode>(
                    value: DownloadDestinationMode.askEveryTime,
                    label: strings.downloadModeAskEveryTime,
                  ),
                  OrbisSegmentOption<DownloadDestinationMode>(
                    value: DownloadDestinationMode.defaultDirectory,
                    label: strings.downloadModeDirectSave,
                  ),
                ],
                onChanged: notifier.setDownloadDestinationMode,
              ),
              const SizedBox(height: 8),
              Text(
                displayDir,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => unawaited(
                      _pickDownloadDir(
                        platform: platform,
                        isMobileOs: isMobileOs,
                        configuredDir: configuredDir,
                        platformDefaultLabel: platformDefaultLabel,
                        settings: settings,
                        notifier: notifier,
                        strings: strings,
                      ),
                    ),
                    icon: const Icon(Icons.folder_open_rounded, size: 16),
                    label: Text(strings.downloadDirChange),
                  ),
                  if (configuredDir.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => notifier.setDefaultDownloadDir(''),
                      icon: const Icon(Icons.restore_rounded, size: 16),
                      label: Text(strings.downloadDirResetDefault),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final notifier = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(appLocalizationsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final platform = theme.platform;
    final isMobileOs =
        !kIsWeb &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
    final effectiveMode = settings.effectiveDownloadMode(isMobile: isMobileOs);
    final localRoots = ref.watch(localRootsProvider);
    final hasAllFiles =
        ref.watch(allFilesPermissionProvider).value ?? !isMobileOs;
    final platformDefaultLabel = _resolvePlatformDefaultLabel(
      platform: platform,
      hasAllFiles: hasAllFiles,
      localRoots: localRoots,
    );
    final configuredDir = BrowserEntryActions.localVirtualPathToOs(
      settings.defaultDownloadDir.trim(),
    );
    final displayDir = configuredDir.isNotEmpty
        ? configuredDir
        : strings.downloadDirPlatformDefault(platformDefaultLabel);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.download_for_offline_outlined),
          title: Text(
            strings.downloadDirectoryTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            effectiveMode == DownloadDestinationMode.askEveryTime
                ? strings.downloadDirectorySubtitleAsk
                : strings.downloadDirectorySubtitleAuto(displayDir),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Icon(
            _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          onTap: () => setState(() => _expanded = !_expanded),
        ),
        if (_expanded)
          _buildExpandedPanel(
            theme: theme,
            scheme: scheme,
            strings: strings,
            settings: settings,
            notifier: notifier,
            platform: platform,
            isMobileOs: isMobileOs,
            effectiveMode: effectiveMode,
            configuredDir: configuredDir,
            platformDefaultLabel: platformDefaultLabel,
            displayDir: displayDir,
          ),
      ],
    );
  }
}
