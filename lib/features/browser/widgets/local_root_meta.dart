import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_root_meta.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/src/rust/models.dart';

export 'package:orbis/core/platform/local_root_meta.dart';

/// Removes a managed local root from both Sidebar and All Locations Hub
/// (hiding OS defaults so they can be restored later; deleting custom pins).
void removeManagedLocalRoot(WidgetRef ref, ManagedLocalRootEntry entry) {
  final notifier = ref.read(appSettingsProvider.notifier);
  if (entry.isDefault) {
    notifier.hideLocalRoot(entry.root.path);
  } else {
    notifier.removeCustomLocalRoot(entry.root.path);
  }
}

/// Opens the unified frosted popover to pin a custom local folder or restore
/// hidden OS default locations. Shared between Sidebar and All Locations Hub.
Future<void> showManageLocalRootsMenu(
  BuildContext context,
  WidgetRef ref,
  Offset position,
) async {
  final l10n = ref.read(appLocalizationsProvider);
  final hiddenDefaults = ref.read(hiddenDefaultLocalRootsProvider);
  final entries = <OrbisMenuEntry>[
    OrbisMenuAction(
      OrbisMenuItem(
        id: 'add_custom',
        label: l10n.pinLocalFolder,
        icon: Icons.create_new_folder_outlined,
      ),
    ),
    if (hiddenDefaults.isNotEmpty) ...[
      const OrbisMenuDivider(),
      for (final hidden in hiddenDefaults)
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'restore:${hidden.path}',
            label: l10n.restore(localRootLabel(hidden, l10n)),
            icon: Icons.restore_rounded,
          ),
        ),
      if (hiddenDefaults.length > 1) ...[
        const OrbisMenuDivider(),
        OrbisMenuAction(
          OrbisMenuItem(
            id: 'restore_all',
            label: l10n.restoreAllDefaults,
            icon: Icons.settings_backup_restore_rounded,
          ),
        ),
      ],
    ],
  ];
  final action = await showOrbisFrostedMenu(
    context: context,
    anchorPosition: position,
    entries: entries,
    minWidth: 184,
    maxWidth: 248,
  );
  if (!context.mounted || action == null) return;
  final notifier = ref.read(appSettingsProvider.notifier);
  if (action == 'add_custom') {
    final picked = await NativeFileBridge.pickDirectoryPath(
      title: l10n.chooseFolderToPin,
    );
    if (picked != null && picked.trim().isNotEmpty) {
      notifier.addCustomLocalRoot(picked);
    }
    return;
  }
  if (action == 'restore_all') {
    notifier.restoreAllLocalRoots();
    return;
  }
  if (action.startsWith('restore:')) {
    notifier.restoreLocalRoot(action.substring('restore:'.length));
  }
}

/// Returns the semantic Material icon for a [LocalRootEntry.kind].
IconData localRootIcon(String kind, {bool rounded = false}) {
  if (rounded) {
    return switch (kind) {
      'home' => Icons.home_rounded,
      'desktop' => Icons.desktop_windows_rounded,
      'downloads' => Icons.download_rounded,
      'documents' => Icons.description_rounded,
      'dcim' => Icons.photo_library_rounded,
      'drive' || 'volume' => Icons.storage_rounded,
      _ => Icons.folder_rounded,
    };
  }
  return switch (kind) {
    'home' => Icons.home_outlined,
    'desktop' => Icons.desktop_windows_outlined,
    'downloads' => Icons.download_outlined,
    'documents' => Icons.description_outlined,
    'dcim' => Icons.photo_library_outlined,
    'drive' || 'volume' => Icons.storage_rounded,
    _ => Icons.folder_outlined,
  };
}
