import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';
import 'package:orbis/features/browser/shells/mobile_shell.dart';
import 'package:orbis/features/browser/shells/tv_shell.dart';
import 'package:orbis/src/rust/models.dart';

/// Picks the shell matching the current form factor and routes taps to previews.
class AdaptiveBrowserPage extends ConsumerWidget {
  /// Creates the page.
  const AdaptiveBrowserPage({super.key});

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
      FileType.epub || FileType.other => 'info',
      FileType.directory => 'info',
    };
  }

  static bool _isSupportedArchive(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.zip') ||
        lower.endsWith('.cbz') ||
        lower.endsWith('.tar') ||
        lower.endsWith('.tar.gz') ||
        lower.endsWith('.tgz');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final override = ref.watch(formFactorOverrideProvider);
    final width = MediaQuery.sizeOf(context).width;
    final formFactor =
        override ??
        resolveFormFactor(
          width: width,
          isTv:
              const bool.fromEnvironment('ORBIS_FORCE_TV') ||
              (defaultTargetPlatform == TargetPlatform.android &&
                  _looksLikeTv(context)),
          platform: defaultTargetPlatform,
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

  /// Heuristic used only when the platform is Android: TVs report a very wide
  /// viewport and no touch, so a width above 1600 logical pixels is a TV.
  static bool _looksLikeTv(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width >= 1600 && size.shortestSide >= 720;
  }
}
