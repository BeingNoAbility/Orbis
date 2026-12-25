import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Returns the localized display label for a host [LocalRootEntry].
String localRootLabel(LocalRootEntry root, AppLocalizations l10n) {
  return switch (root.name) {
    'Home' => l10n.localRootHome,
    'Desktop' => l10n.localRootDesktop,
    'Downloads' || 'Download' => l10n.localRootDownloads,
    'Documents' => l10n.localRootDocuments,
    'Internal Storage' => l10n.localRootInternalStorage,
    'DCIM' => l10n.localRootDcim,
    'Movies' => l10n.localRootMovies,
    '/' => l10n.localRootFilesystem,
    _ => root.name,
  };
}
