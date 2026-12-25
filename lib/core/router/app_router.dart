import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:orbis/features/browser/adaptive_browser_page.dart';
import 'package:orbis/features/onboarding/onboarding_wizard_page.dart';
import 'package:orbis/features/preview/archive_preview_page.dart';
import 'package:orbis/features/preview/epub_preview_page.dart';
import 'package:orbis/features/preview/file_info_preview_page.dart';
import 'package:orbis/features/preview/image_preview_page.dart';
import 'package:orbis/features/preview/media_player_page.dart';
import 'package:orbis/features/preview/pdf_preview_page.dart';
import 'package:orbis/features/preview/text_preview_page.dart';
import 'package:orbis/features/settings/settings_page.dart';

/// The application router.
final appRouterProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    initialLocation: '/',
    routes: <RouteBase>[
      GoRoute(
        path: '/',
        builder: (context, state) => const AdaptiveBrowserPage(),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) =>
            const OnboardingWizardPage(fromSettings: true),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsPage(),
      ),
      GoRoute(
        path: '/preview/media',
        builder: (context, state) => MediaPlayerPage(
          remotePath: state.uri.queryParameters['path'] ?? '/',
          displayName: state.uri.queryParameters['name'] ?? '',
          serverId: state.uri.queryParameters['serverId'],
        ),
      ),
      GoRoute(
        path: '/preview/image',
        builder: (context, state) => ImagePreviewPage(
          remotePath: state.uri.queryParameters['path'] ?? '/',
          displayName: state.uri.queryParameters['name'] ?? '',
          serverId: state.uri.queryParameters['serverId'],
        ),
      ),
      GoRoute(
        path: '/preview/archive',
        builder: (context, state) => LiveArchivePreviewPage(
          remotePath: state.uri.queryParameters['path'] ?? '/',
          displayName: state.uri.queryParameters['name'] ?? '',
          serverId: state.uri.queryParameters['serverId'],
          totalArchiveBytes:
              int.tryParse(state.uri.queryParameters['size'] ?? '') ?? 0,
        ),
      ),
      GoRoute(
        path: '/preview/pdf',
        builder: (context, state) => PdfPreviewPage(
          remotePath: state.uri.queryParameters['path'] ?? '/',
          displayName: state.uri.queryParameters['name'] ?? '',
          serverId: state.uri.queryParameters['serverId'],
        ),
      ),
      GoRoute(
        path: '/preview/epub',
        builder: (context, state) => EpubPreviewPage(
          remotePath: state.uri.queryParameters['path'] ?? '/',
          displayName: state.uri.queryParameters['name'] ?? '',
          serverId: state.uri.queryParameters['serverId'],
        ),
      ),
      GoRoute(
        path: '/preview/text',
        builder: (context, state) => TextPreviewPage(
          remotePath: state.uri.queryParameters['path'] ?? '/',
          displayName: state.uri.queryParameters['name'] ?? '',
          serverId: state.uri.queryParameters['serverId'],
        ),
      ),
      GoRoute(
        path: '/preview/info',
        builder: (context, state) => FileInfoPreviewPage(
          remotePath: state.uri.queryParameters['path'] ?? '/',
          displayName: state.uri.queryParameters['name'] ?? '',
          serverId: state.uri.queryParameters['serverId'],
          fileSize: int.tryParse(state.uri.queryParameters['size'] ?? '') ?? 0,
          fileTypeName: state.uri.queryParameters['type'] ?? 'other',
        ),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
