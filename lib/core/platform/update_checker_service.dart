import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/platform/android_platform_bridge.dart';

/// Compile-time distribution gate (`--dart-define=ORBIS_FLAVOR=play` strips
/// manual GitHub Releases update-checking UI and endpoints from Play AABs).
const bool kAllowManualUpdateCheck =
    String.fromEnvironment('ORBIS_FLAVOR', defaultValue: 'github') != 'play';

/// Official GitHub Releases latest API endpoint (manual user tap only).
const String kGithubLatestReleaseApiUrl =
    'https://api.github.com/repos/BeingNoAbility/Orbis/releases/latest';

/// Allowed release page URL prefix preventing open-redirect spoofing.
const String kAllowedReleaseHtmlPrefix =
    'https://github.com/BeingNoAbility/Orbis/releases/';

/// Maximum HTTP response payload accepted from the GitHub Releases API (256 KiB).
const int kMaxUpdateCheckResponseBytes = 256 * 1024;

/// Status returned by [UpdateCheckerService.checkForUpdates].
enum UpdateCheckStatus {
  /// Running build matches or exceeds the latest published release.
  upToDate,

  /// A strictly newer release is available on GitHub Releases.
  updateAvailable,

  /// Manual update checking is disabled for this distribution channel (`play`).
  disabled,

  /// Network, timeout, or response-parsing error occurred.
  error,
}

/// Structured outcome of a manual GitHub Releases check.
class UpdateCheckResult {
  /// Creates an update-check result.
  const UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    this.latestVersion,
    this.releaseUrl,
    this.errorDetail,
  });

  /// High-level check status.
  final UpdateCheckStatus status;

  /// Normalized current application version label (e.g. `v3.2.0`).
  final String currentVersion;

  /// Latest release version label when available (e.g. `v3.3.0`).
  final String? latestVersion;

  /// Validated GitHub Releases web page URL (opened externally; never an APK download).
  final String? releaseUrl;

  /// Short diagnostic message when [status] is [UpdateCheckStatus.error].
  final String? errorDetail;
}

/// Evaluates the fail-closed dual distribution gate:
/// 1. Compile-time `--dart-define=ORBIS_FLAVOR=play` unconditionally disables.
/// 2. On Android, also requires native `BuildConfig.ALLOW_MANUAL_UPDATE_CHECK`
///    to explicitly confirm `true` (failing closed to `false` otherwise).
Future<bool> isManualUpdateCheckAllowed({
  bool compileTimeAllowed = kAllowManualUpdateCheck,
  bool? isAndroidOverride,
  Future<bool> Function()? androidAllowedReader,
}) async {
  if (!compileTimeAllowed) return false;
  final isAndroid = isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
  if (!isAndroid) return true;
  final reader =
      androidAllowedReader ?? AndroidPlatformBridge.allowManualUpdateCheck;
  return reader();
}

/// Compares two semantic version strings (accepting optional leading `v`/`V`,
/// ignoring `+build` metadata, and ordering `-prerelease` before stable).
///
/// Returns `< 0` when [a] < [b], `0` when equal, and `> 0` when [a] > [b].
int compareSemver(String a, String b) {
  final pa = _ParsedSemver.tryParse(a);
  final pb = _ParsedSemver.tryParse(b);
  if (pa == null && pb == null) return 0;
  if (pa == null) return -1;
  if (pb == null) return 1;

  if (pa.major != pb.major) return pa.major.compareTo(pb.major);
  if (pa.minor != pb.minor) return pa.minor.compareTo(pb.minor);
  if (pa.patch != pb.patch) return pa.patch.compareTo(pb.patch);

  final preA = pa.prerelease;
  final preB = pb.prerelease;
  if (preA.isEmpty && preB.isEmpty) return 0;
  if (preA.isEmpty) return 1;
  if (preB.isEmpty) return -1;

  final len = preA.length < preB.length ? preA.length : preB.length;
  for (var i = 0; i < len; i++) {
    final segA = preA[i];
    final segB = preB[i];
    if (segA == segB) continue;
    final numA = int.tryParse(segA);
    final numB = int.tryParse(segB);
    if (numA != null && numB != null) {
      return numA.compareTo(numB);
    }
    if (numA != null) return -1;
    if (numB != null) return 1;
    return segA.compareTo(segB);
  }
  return preA.length.compareTo(preB.length);
}

class _ParsedSemver {
  const _ParsedSemver({
    required this.major,
    required this.minor,
    required this.patch,
    required this.prerelease,
  });

  final int major;
  final int minor;
  final int patch;
  final List<String> prerelease;

  static _ParsedSemver? tryParse(String raw) {
    var clean = raw.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1).trim();
    }
    final plusIdx = clean.indexOf('+');
    if (plusIdx >= 0) {
      clean = clean.substring(0, plusIdx);
    }
    if (clean.isEmpty) return null;

    var prerelease = const <String>[];
    final dashIdx = clean.indexOf('-');
    if (dashIdx >= 0) {
      final preRaw = clean.substring(dashIdx + 1).trim();
      clean = clean.substring(0, dashIdx);
      if (preRaw.isNotEmpty) {
        prerelease = preRaw.split('.');
      }
    }

    final parts = clean.split('.');
    if (parts.isEmpty || parts.length > 3) return null;
    final major = int.tryParse(parts[0]);
    final minor = parts.length > 1 ? int.tryParse(parts[1]) : 0;
    final patch = parts.length > 2 ? int.tryParse(parts[2]) : 0;
    if (major == null || minor == null || patch == null) return null;
    if (major < 0 || minor < 0 || patch < 0) return null;
    return _ParsedSemver(
      major: major,
      minor: minor,
      patch: patch,
      prerelease: prerelease,
    );
  }
}

/// Zero-telemetry manual GitHub Releases update checker (Desktop & `github`
/// sideload builds only; strictly disabled on `play` flavor).
class UpdateCheckerService {
  /// Creates an update checker with optional test overrides.
  const UpdateCheckerService({
    this.compileTimeAllowed = kAllowManualUpdateCheck,
    this.isAndroidOverride,
    this.androidAllowedReader,
    this.httpFetcher,
  });

  /// Compile-time allow flag (overridable for tests).
  final bool compileTimeAllowed;

  /// Optional Android host override for tests.
  final bool? isAndroidOverride;

  /// Optional native BuildConfig reader override for tests.
  final Future<bool> Function()? androidAllowedReader;

  /// Optional bounded HTTP GET override returning response JSON body.
  final Future<String> Function(Uri uri, String userAgent)? httpFetcher;

  /// Evaluates whether manual update checking is allowed on this build.
  Future<bool> isAllowed() => isManualUpdateCheckAllowed(
    compileTimeAllowed: compileTimeAllowed,
    isAndroidOverride: isAndroidOverride,
    androidAllowedReader: androidAllowedReader,
  );

  /// Performs a single user-initiated check against GitHub Releases.
  Future<UpdateCheckResult> checkForUpdates({
    required String currentVersion,
  }) async {
    final normalizedCurrent = _formatVersionLabel(currentVersion);
    if (!await isAllowed()) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.disabled,
        currentVersion: normalizedCurrent,
      );
    }
    try {
      final fetcher = httpFetcher ?? _defaultFetchReleaseJson;
      final body = await fetcher(
        Uri.parse(kGithubLatestReleaseApiUrl),
        'Orbis/${normalizedCurrent.replaceFirst('v', '')}',
      );
      return parseGithubLatestReleaseJson(
        body,
        currentVersion: normalizedCurrent,
      );
    } catch (error) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: normalizedCurrent,
        errorDetail: _shortError(error),
      );
    }
  }

  /// Parses a GitHub Releases `/releases/latest` JSON payload and compares it
  /// against [currentVersion].
  static UpdateCheckResult parseGithubLatestReleaseJson(
    String rawJson, {
    required String currentVersion,
  }) {
    final normalizedCurrent = _formatVersionLabel(currentVersion);
    final Object? decoded;
    try {
      decoded = jsonDecode(rawJson);
    } on FormatException {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: normalizedCurrent,
        errorDetail: 'Invalid release metadata',
      );
    }
    if (decoded is! Map<Object?, Object?>) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: normalizedCurrent,
        errorDetail: 'Unexpected release payload',
      );
    }
    final rawTag = decoded['tag_name'];
    final rawUrl = decoded['html_url'];
    if (rawTag is! String || rawTag.trim().isEmpty) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: normalizedCurrent,
        errorDetail: 'Missing release version tag',
      );
    }
    final latestLabel = _formatVersionLabel(rawTag);
    final validatedUrl =
        rawUrl is String && rawUrl.startsWith(kAllowedReleaseHtmlPrefix)
        ? rawUrl
        : '${kAllowedReleaseHtmlPrefix}latest';

    if (compareSemver(latestLabel, normalizedCurrent) > 0) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        currentVersion: normalizedCurrent,
        latestVersion: latestLabel,
        releaseUrl: validatedUrl,
      );
    }
    return UpdateCheckResult(
      status: UpdateCheckStatus.upToDate,
      currentVersion: normalizedCurrent,
      latestVersion: latestLabel,
      releaseUrl: validatedUrl,
    );
  }

  static Future<String> _defaultFetchReleaseJson(
    Uri uri,
    String userAgent,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 10));
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}', uri: uri);
      }
      if (response.contentLength > kMaxUpdateCheckResponseBytes) {
        throw const FormatException('Release response exceeds safety cap');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        if (builder.length + chunk.length > kMaxUpdateCheckResponseBytes) {
          throw const FormatException('Release response exceeds safety cap');
        }
        builder.add(chunk);
      }
      return utf8.decode(builder.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  static String _formatVersionLabel(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'v0.0.0';
    if (trimmed.startsWith('v') || trimmed.startsWith('V')) {
      return 'v${trimmed.substring(1).trim()}';
    }
    return 'v$trimmed';
  }

  static String _shortError(Object error) {
    if (error is TimeoutException) return 'Request timed out';
    if (error is SocketException) return error.message;
    if (error is HttpException) return error.message;
    if (error is FormatException) return error.message;
    return error.toString();
  }
}

/// Provider exposing the active [UpdateCheckerService].
final updateCheckerServiceProvider = Provider<UpdateCheckerService>(
  (ref) => const UpdateCheckerService(),
);

/// Fail-closed asynchronous provider indicating whether manual update checks
/// may be shown on this platform and distribution flavor.
final allowManualUpdateCheckProvider = FutureProvider<bool>((ref) {
  if (!kAllowManualUpdateCheck) return Future<bool>.value(false);
  return ref.watch(updateCheckerServiceProvider).isAllowed();
});
