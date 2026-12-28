import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart' show NetworkImageLoadException;
import 'package:orbis/core/platform/path_normalizer.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

/// Typed HTTP failure returned by Orbis's loopback streaming proxy.
///
/// Intentionally omits the loopback URL and stream access token from
/// [toString] so per-process proxy credentials can never leak into UI copy.
class ProxyHttpException implements Exception {
  /// Creates a typed proxy HTTP exception.
  const ProxyHttpException({required this.statusCode, this.errorCode});

  /// HTTP status code returned by the proxy or upstream server.
  final int statusCode;

  /// Optional machine-readable error token from `X-Orbis-Error-Code`.
  final String? errorCode;

  @override
  String toString() {
    final code = errorCode?.trim();
    if (code != null && code.isNotEmpty) {
      return 'ProxyHttpException(statusCode: $statusCode, errorCode: $code)';
    }
    return 'ProxyHttpException(statusCode: $statusCode)';
  }
}

final RegExp _reLoopbackUriAttr = RegExp(
  r''',?\s*uri\s*=\s*https?://(?:127\.0\.0\.1|localhost|\[::1\]):\d+[^\s,)'"\]}>]*''',
  caseSensitive: false,
);

final RegExp _reLoopbackWhileReading = RegExp(
  r'''while\s+reading\s+https?://(?:127\.0\.0\.1|localhost|\[::1\]):\d+[^\s,)'"\]}>]*''',
  caseSensitive: false,
);

final RegExp _reLoopbackUrl = RegExp(
  r'''https?://(?:127\.0\.0\.1|localhost|\[::1\]):\d+(?:/[^\s,)'"\]}>]*)?''',
  caseSensitive: false,
);

final RegExp _reBareLoopbackStream = RegExp(
  r'''(?:127\.0\.0\.1|localhost|\[::1\]):\d+/stream/[^\s,)'"\]}>]*''',
  caseSensitive: false,
);

final RegExp _reMultiSpace = RegExp(r'\s{2,}');

final List<RegExp> _httpStatusPatterns = <RegExp>[
  RegExp(r'\bHTTP(?:\s+error)?\s+([45]\d{2})\b', caseSensitive: false),
  RegExp(r'\bstatus(?:\s*code)?[:\s]+([45]\d{2})\b', caseSensitive: false),
  RegExp(r'\bResponse\s+code:\s*([45]\d{2})\b', caseSensitive: false),
  RegExp(
    r'Failed\s+to\s+download\s+PDF\s+file:\s*([45]\d{2})\b',
    caseSensitive: false,
  ),
];

/// Strips any loopback proxy URL (`127.0.0.1` / `localhost` / `[::1]`) and its
/// stream access token from a diagnostic string before surfacing it in UI.
String sanitizeLoopbackProxyUrls(String raw) {
  if (raw.isEmpty) return '';
  var cleaned = raw
      .replaceAll(_reLoopbackUriAttr, '')
      .replaceAll(_reLoopbackWhileReading, '')
      .replaceAll(_reLoopbackUrl, '')
      .replaceAll(_reBareLoopbackStream, '')
      .replaceAll(_reMultiSpace, ' ')
      .trim();
  while (cleaned.endsWith(',') ||
      cleaned.endsWith(':') ||
      cleaned.endsWith('-')) {
    cleaned = cleaned.substring(0, cleaned.length - 1).trim();
  }
  return cleaned;
}

/// Extracts an HTTP 4xx/5xx status code from third-party transport messages
/// (`HttpException`, `PdfException`, `Media3`, `libmpv`), or `null` when none
/// is present.
int? extractHttpStatusCode(String text) {
  if (text.isEmpty) return null;
  for (final pattern in _httpStatusPatterns) {
    final match = pattern.firstMatch(text);
    if (match != null) {
      final parsed = int.tryParse(match.group(1) ?? '');
      if (parsed != null && parsed >= 400 && parsed <= 599) {
        return parsed;
      }
    }
  }
  return null;
}

/// Maps a proxy/upstream HTTP status code and optional `X-Orbis-Error-Code`
/// token into a concise localized end-user message.
String? formatHttpStatusMessage(
  int statusCode,
  AppLocalizations l10n, {
  String? errorCode,
  ServerType? serverType,
  bool isLocal = false,
}) {
  final normalizedCode = errorCode?.trim().toLowerCase();
  switch (normalizedCode) {
    case 'file_locked':
      return l10n.fileLockedOrInUse;
    case 'permission_denied':
    case 'forbidden':
      return l10n.fileReadPermissionDenied;
    case 'not_found':
      return l10n.itemNotFoundItMay;
    case 'session_expired':
    case 'io_error':
      return l10n.operationFailedPleaseRetry;
    case 'is_directory':
      return l10n.thisOperationIsNotSupported;
  }

  return switch (statusCode) {
    401 => l10n.authenticationFailedOrSessionExpired,
    403 => l10n.fileReadPermissionDenied,
    404 => l10n.itemNotFoundItMay,
    413 => l10n.uploadRejectedFileExceedsServer,
    423 => l10n.fileLockedOrInUse,
    429 => l10n.rateLimitedByServerHttp,
    524 => l10n.uploadTimedOutAtReverse,
    >= 400 && <= 599 => _formatUpstreamError(
      l10n,
      status: statusCode,
      detail: '',
      serverType: serverType,
    ),
    _ => null,
  };
}

/// Formats and sanitizes a runtime player backend error string (`libmpv` or
/// Android `Media3`) so HTTP 401/403/404/423/5xx map to localized copy and
/// loopback stream tokens can never leak to the player error overlay.
String? formatRuntimePlayerError(
  String? rawMessage,
  AppLocalizations l10n, {
  ServerType? serverType,
  bool isLocal = false,
}) {
  final trimmed = rawMessage?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final status = extractHttpStatusCode(trimmed);
  if (status != null) {
    final mapped = formatHttpStatusMessage(
      status,
      l10n,
      serverType: serverType,
      isLocal: isLocal,
    );
    if (mapped != null) return mapped;
  }
  final sanitized = sanitizeLoopbackProxyUrls(trimmed);
  return sanitized.isEmpty ? null : sanitized;
}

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
  bool isLocal = false,
}) {
  final detail = (message ?? '').trim();
  return switch (code) {
    CoreErrorCode.permissionDenied =>
      isLocal
          ? l10n.fileReadPermissionDenied
          : l10n.permissionDeniedThisAccountDoes,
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
          ? l10n.ioError(sanitizeLoopbackProxyUrls(detail))
          : l10n.operationFailedPleaseRetry,
    CoreErrorCode.invalidArgument =>
      detail.isNotEmpty
          ? sanitizeLoopbackProxyUrls(detail)
          : l10n.invalidServerUrl,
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
  if (status == 423 || detail.toLowerCase() == 'file_locked') {
    return l10n.fileLockedOrInUse;
  }
  if (status == 401) {
    return l10n.authenticationFailedOrSessionExpired;
  }
  if (status == 403) {
    return l10n.fileReadPermissionDenied;
  }
  if (status == 404) {
    return l10n.itemNotFoundItMay;
  }
  if (status == 413) {
    return l10n.uploadRejectedFileExceedsServer;
  }
  if (status == 429) {
    return l10n.rateLimitedByServerHttp;
  }
  if (status == 524) {
    return l10n.uploadTimedOutAtReverse;
  }
  if (status == 500 && serverType == ServerType.webDav) {
    return l10n.webdavServerReturnedHttp500;
  }
  final cleanDetail = sanitizeLoopbackProxyUrls(detail);
  if (status != null && status > 0) {
    return l10n.upstreamServerError(
      status,
      cleanDetail.isNotEmpty ? cleanDetail : l10n.operationFailedPleaseRetry,
    );
  }
  return cleanDetail.isNotEmpty ? cleanDetail : l10n.operationFailedPleaseRetry;
}

/// Translates typed [CoreFfiError], [ProxyHttpException],
/// [NetworkImageLoadException], or Dart platform/network exceptions into
/// concise, actionable localized end-user messages with zero loopback-token
/// leakage.
String formatCoreError(
  Object error,
  AppLocalizations l10n, {
  ServerType? serverType,
  bool isLocal = false,
}) {
  if (error is CoreFfiError) {
    return formatCoreErrorCode(
      error.code,
      l10n,
      message: error.message,
      status: error.status,
      retryAfterSecs: error.retryAfterSecs?.toInt(),
      serverType: serverType,
      isLocal: isLocal,
    );
  }
  if (error is ProxyHttpException) {
    return formatHttpStatusMessage(
          error.statusCode,
          l10n,
          errorCode: error.errorCode,
          serverType: serverType,
          isLocal: isLocal,
        ) ??
        l10n.operationFailedPleaseRetry;
  }
  if (error is NetworkImageLoadException) {
    return formatHttpStatusMessage(
          error.statusCode,
          l10n,
          serverType: serverType,
          isLocal: isLocal,
        ) ??
        l10n.operationFailedPleaseRetry;
  }
  if (error is HttpException) {
    final status = extractHttpStatusCode(error.message);
    if (status != null) {
      final mapped = formatHttpStatusMessage(
        status,
        l10n,
        serverType: serverType,
        isLocal: isLocal,
      );
      if (mapped != null) return mapped;
    }
    final sanitized = sanitizeLoopbackProxyUrls(error.message);
    return sanitized.isNotEmpty ? sanitized : l10n.operationFailedPleaseRetry;
  }
  if (error is TimeoutException || error is SocketException) {
    return l10n.networkConnectionFailedOrTimed;
  }
  var raw = error.toString().trim();
  if (raw.startsWith('Exception:')) {
    raw = raw.substring('Exception:'.length).trim();
  }
  if (raw.isEmpty) return l10n.operationFailedPleaseRetry;
  final status = extractHttpStatusCode(raw);
  if (status != null) {
    final mapped = formatHttpStatusMessage(
      status,
      l10n,
      serverType: serverType,
      isLocal: isLocal,
    );
    if (mapped != null) return mapped;
  }
  final lower = raw.toLowerCase();
  if (lower.contains('connection failed') || lower.contains('timed out')) {
    return l10n.networkConnectionFailedOrTimed;
  }
  final sanitized = sanitizeLoopbackProxyUrls(raw);
  return sanitized.isNotEmpty ? sanitized : l10n.operationFailedPleaseRetry;
}

/// Formats a persisted or live transfer failure, preferring the typed
/// [errorCode] when present and falling back to [errorMessage].
String formatTransferError({
  required CoreErrorCode? errorCode,
  required String? errorMessage,
  required AppLocalizations l10n,
  ServerType? serverType,
  bool isLocal = false,
}) {
  if (errorCode != null) {
    return formatCoreErrorCode(
      errorCode,
      l10n,
      message: errorMessage,
      serverType: serverType,
      isLocal: isLocal,
    );
  }
  if (errorMessage != null && errorMessage.trim().isNotEmpty) {
    return formatCoreError(
      errorMessage,
      l10n,
      serverType: serverType,
      isLocal: isLocal,
    );
  }
  return l10n.operationFailedPleaseRetry;
}
