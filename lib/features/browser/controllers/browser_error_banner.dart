import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/path_normalizer.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_transfer_actions.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

/// Unified browser error, password-unlock & 2FA banner shared across Desktop
/// Primary, Desktop Split Secondary, and Mobile shells.
class BrowserErrorBanner extends ConsumerWidget {
  /// Creates the banner.
  const BrowserErrorBanner({
    required this.rawError,
    required this.requiresPassword,
    required this.currentPath,
    this.error,
    this.requires2fa = false,
    this.rounded = false,
    this.paneId = BrowserPaneId.primary,
    this.failedTargetPath,
    super.key,
  });

  /// Optional typed [CoreFfiError] emitted by the Rust core.
  final CoreFfiError? error;

  /// Raw error string from [BrowserState.errorMessage].
  final String rawError;

  /// True when the directory answered `[PASSWORD_REQUIRED]`.
  final bool requiresPassword;

  /// True when the OpenList site answered `[TWO_FACTOR_REQUIRED]`.
  final bool requires2fa;

  /// Current directory virtual path (displayed in the address bar).
  final String currentPath;

  /// Adds rounded margins (Mobile style) when true; full-bleed bar on Desktop.
  final bool rounded;

  /// Owning browser pane (`primary` or `secondary`).
  final BrowserPaneId paneId;

  /// Optional failed navigation target path distinct from [currentPath].
  final String? failedTargetPath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appLocalizationsProvider);
    final paneServerId = ref.watch(paneServerIdProvider(paneId));
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    ServerConfig? paneServer;
    if (paneServerId != null && paneServerId != kLocalServerId) {
      for (final s in servers) {
        if (s.id == paneServerId) {
          paneServer = s;
          break;
        }
      }
    }
    final scheme = Theme.of(context).colorScheme;
    final needs2fa =
        requires2fa ||
        isCoreErrorCode(error ?? rawError, CoreErrorCode.twoFactorRequired);
    final hasDistinctFailedTarget =
        failedTargetPath != null &&
        failedTargetPath!.isNotEmpty &&
        normalizeBoundaryPath(failedTargetPath!) !=
            normalizeBoundaryPath(currentPath);
    final baseMessage = formatCoreError(
      error ?? rawError,
      strings,
      serverType: paneServer?.serverType,
    );
    final message = hasDistinctFailedTarget
        ? '${formatFailedTargetLabel(failedTargetPath!)}: $baseMessage'
        : baseMessage;
    final unlockPath = hasDistinctFailedTarget
        ? failedTargetPath!
        : currentPath;
    final paneNotifier = ref.read(directoryPaneProvider(paneId).notifier);
    return Container(
      margin: rounded ? const EdgeInsets.fromLTRB(12, 6, 12, 4) : null,
      padding: EdgeInsets.symmetric(horizontal: rounded ? 12 : 14, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: rounded ? BorderRadius.circular(AppTheme.radiusMd) : null,
      ),
      child: Row(
        children: [
          Icon(
            needs2fa
                ? Icons.verified_user_outlined
                : requiresPassword
                ? Icons.lock_outline_rounded
                : Icons.error_outline_rounded,
            size: 18,
            color: scheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (needs2fa && paneServer != null)
            TextButton(
              onPressed: () => unawaited(
                BrowserEntryActions.promptOpenList2fa(
                  context,
                  ref,
                  serverId: paneServer!.id,
                  siteName: paneServer.name,
                  paneId: paneId,
                ),
              ),
              child: Text(
                strings.twoFactorVerify,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            )
          else if (requiresPassword)
            TextButton(
              onPressed: () => unawaited(
                BrowserEntryActions.promptFolderPassword(
                  context,
                  ref,
                  path: unlockPath,
                  paneId: paneId,
                ),
              ),
              child: Text(
                strings.unlockWithPassword,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            )
          else
            TextButton(
              onPressed: () => unawaited(paneNotifier.retryLastFailedTarget()),
              child: Text(
                hasDistinctFailedTarget ? strings.retry : strings.refresh,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          IconButton(
            tooltip: strings.cancel,
            visualDensity: VisualDensity.compact,
            onPressed: paneNotifier.dismissError,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: scheme.onErrorContainer,
            ),
          ),
        ],
      ),
    );
  }
}
