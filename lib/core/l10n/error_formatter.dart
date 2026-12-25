import 'dart:async';
import 'dart:io';

import 'package:orbis/core/platform/path_normalizer.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

/// Extracts a concise display label for a failed target directory path
/// (e.g. `/C:/System Volume Information` -> `System Volume Information`,
/// `/root` -> `root`, `/` -> `/`).
String formatFailedTargetLabel(String path) {
  final norm = normalizeBoundaryPath(path);
  if (norm == '/') return '/';
  final segs = norm
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
  return segs.isEmpty ? norm : segs.last;
}

/// Returns `true` when [error] is a typed [CoreFfiError] carrying [code].
bool isCoreErrorCode(Object error, CoreErrorCode code) =>
    error is CoreFfiError && error.code == code;

/// Returns the typed [CoreErrorCode] for [error], or `null` for non-FFI errors.
CoreErrorCode? extractCoreErrorCode(Object error) =>
    error is CoreFfiError ? error.code : null;

/// Translates a typed [CoreErrorCode] into an idiomatic localized end-user message.
String formatCoreErrorCode(
  CoreErrorCode code,
  AppLocalizations l10n, {
  String? message,
  int? status,
  int? retryAfterSecs,
  ServerType? serverType,
}) {
  final detail = (message ?? '').trim();
  return switch (code) {
    CoreErrorCode.permissionDenied => l10n.permissionDeniedThisAccountDoes,
    CoreErrorCode.conflict => l10n.anItemWithTheSame,
    CoreErrorCode.twoFactorRequired => l10n.twoFactorRequiredError,
    CoreErrorCode.auth => l10n.authenticationFailedOrSessionExpired,
    CoreErrorCode.passwordRequired => l10n.thisFolderIsPasswordProtected,
    CoreErrorCode.notFound => l10n.itemNotFoundItMay,
    CoreErrorCode.rateLimited =>
      retryAfterSecs != null && retryAfterSecs > 0
          ? l10n.rateLimitedRetryAfter(retryAfterSecs)
          : l10n.rateLimitedByServerHttp,
    CoreErrorCode.unsupported => l10n.thisOperationIsNotSupported,
    CoreErrorCode.cancelled => l10n.operationCancelled,
    CoreErrorCode.network =>
      detail.toLowerCase().contains('builder error')
          ? l10n.invalidServerUrl
          : l10n.networkConnectionFailedOrTimed,
    CoreErrorCode.database => l10n.databaseError,
    CoreErrorCode.io =>
      detail.isNotEmpty
          ? l10n.ioError(detail)
          : l10n.operationFailedPleaseRetry,
    CoreErrorCode.invalidArgument =>
      detail.isNotEmpty ? detail : l10n.invalidServerUrl,
    CoreErrorCode.upstream => _formatUpstreamError(
      l10n,
      status: status,
      detail: detail,
      serverType: serverType,
    ),
  };
}

String _formatUpstreamError(
  AppLocalizations l10n, {
  required int? status,
  required String detail,
  required ServerType? serverType,
}) {
  if (status == 413) {
    return l10n.uploadRejectedFileExceedsServer;
  }
  if (status == 524) {
    return l10n.uploadTimedOutAtReverse;
  }
  if (status == 500 && serverType == ServerType.webDav) {
    return l10n.webdavServerReturnedHttp500;
  }
  if (status != null && status > 0) {
    return l10n.upstreamServerError(
      status,
      detail.isNotEmpty ? detail : l10n.operationFailedPleaseRetry,
    );
  }
  return detail.isNotEmpty ? detail : l10n.operationFailedPleaseRetry;
}

/// Translates typed [CoreFfiError] or Dart platform/network exceptions into
/// concise, actionable localized end-user messages.
String formatCoreError(
  Object error,
  AppLocalizations l10n, {
  ServerType? serverType,
}) {
  if (error is CoreFfiError) {
    return formatCoreErrorCode(
      error.code,
      l10n,
      message: error.message,
      status: error.status,
      retryAfterSecs: error.retryAfterSecs?.toInt(),
      serverType: serverType,
    );
  }
  if (error is TimeoutException || error is SocketException) {
    return l10n.networkConnectionFailedOrTimed;
  }
  var raw = error.toString().trim();
  if (raw.startsWith('Exception:')) {
    raw = raw.substring('Exception:'.length).trim();
  }
  if (raw.isEmpty) return l10n.operationFailedPleaseRetry;
  final lower = raw.toLowerCase();
  if (lower.contains('connection failed') || lower.contains('timed out')) {
    return l10n.networkConnectionFailedOrTimed;
  }
  return raw;
}

/// Formats a persisted or live transfer failure, preferring the typed
/// [errorCode] when present and falling back to [errorMessage].
String formatTransferError({
  required CoreErrorCode? errorCode,
  required String? errorMessage,
  required AppLocalizations l10n,
  ServerType? serverType,
}) {
  if (errorCode != null) {
    return formatCoreErrorCode(
      errorCode,
      l10n,
      message: errorMessage,
      serverType: serverType,
    );
  }
  if (errorMessage != null && errorMessage.trim().isNotEmpty) {
    return formatCoreError(errorMessage, l10n, serverType: serverType);
  }
  return l10n.operationFailedPleaseRetry;
}
