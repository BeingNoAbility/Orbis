import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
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

/// Translates raw Rust FFI / network exception strings into concise, actionable
/// end-user messages in Simplified Chinese or English.
String formatCoreError(
  Object error,
  AppStrings strings, {
  ServerType? serverType,
}) {
  var raw = error.toString().trim();
  if (raw.startsWith('Exception:')) {
    raw = raw.substring('Exception:'.length).trim();
  }
  final lower = raw.toLowerCase();

  if (raw.startsWith('[PERMISSION_DENIED]') ||
      lower.contains('permission denied') ||
      lower.contains('refresh without permission')) {
    return strings.l10n.permissionDeniedThisAccountDoes;
  }
  if (raw.startsWith('[CONFLICT]') ||
      lower.contains('already exists') ||
      (lower.contains('file [') && lower.contains('exists'))) {
    return strings.l10n.anItemWithTheSame;
  }
  if (raw.startsWith('[TWO_FACTOR_REQUIRED]')) {
    return strings.l10n.twoFactorRequiredError;
  }
  if (raw.startsWith('[AUTH]')) {
    return strings.l10n.authenticationFailedOrSessionExpired;
  }
  if (raw.startsWith('[PASSWORD_REQUIRED]')) {
    return strings.l10n.thisFolderIsPasswordProtected;
  }
  if (raw.startsWith('[NOT_FOUND]')) {
    return strings.l10n.itemNotFoundItMay;
  }
  if (raw.startsWith('[RATE_LIMITED]') || lower.contains('http 429')) {
    return strings.l10n.rateLimitedByServerHttp;
  }
  if (raw.startsWith('[UNSUPPORTED]')) {
    return strings.l10n.thisOperationIsNotSupported;
  }
  if (lower.contains('413') || lower.contains('payload too large')) {
    return strings.l10n.uploadRejectedFileExceedsServer;
  }
  if (lower.contains('524')) {
    return strings.l10n.uploadTimedOutAtReverse;
  }
  if ((lower.contains('(500)') || lower.contains('http 500')) &&
      serverType == ServerType.webDav) {
    return strings.l10n.webdavServerReturnedHttp500;
  }
  if (raw.startsWith('[ERROR]')) {
    raw = raw.substring('[ERROR]'.length).trim();
  }
  if (lower.contains('builder error') ||
      lower.contains('relative url without a base') ||
      lower.contains('empty host') ||
      lower.contains('invalid url') ||
      lower.contains('invalid port number')) {
    return strings.l10n.invalidServerUrl;
  }
  if (lower.contains('connection failed') || lower.contains('timed out')) {
    return strings.l10n.networkConnectionFailedOrTimed;
  }
  return raw.isEmpty ? (strings.l10n.operationFailedPleaseRetry) : raw;
}
