import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/platform/form_factor.dart';

/// Strict per-platform capability gate.
///
/// Prevents cross-platform UI leakage (e.g. Windows never sees Android's Media3
/// engine toggle; phones never see Desktop system tray or mouse/keyboard shortcuts).
@immutable
class PlatformCapabilities {
  /// Creates a capability bundle.
  const PlatformCapabilities({
    required this.formFactor,
    required this.platform,
    required this.supportsSystemTray,
    required this.supportsDesktopShortcuts,
    required this.supportsMedia3Engine,
    required this.supportsTvQrPairing,
    required this.supportsTouchPlayerGestures,
    required this.supportsMultiTab,
    required this.defaultBufferMb,
  });

  /// Active resolved form factor (`desktop` / `mobile` / `tv`).
  final AppFormFactor formFactor;

  /// Active target OS.
  final TargetPlatform platform;

  /// Desktop close-to-system-tray & native window controls.
  final bool supportsSystemTray;

  /// Desktop mouse side-buttons and customizable keyboard shortcuts.
  final bool supportsDesktopShortcuts;

  /// AndroidX Media3 hardware fallback (ONLY available on Android & Android TV).
  final bool supportsMedia3Engine;

  /// 10-foot LAN QR pairing flow (TV only).
  final bool supportsTvQrPairing;

  /// Mobile touch swipe brightness/volume/seek & long-press 2x speed.
  final bool supportsTouchPlayerGestures;

  /// Multi-tab desktop file browsing.
  final bool supportsMultiTab;

  /// Recommended default demuxer cache size in MiB.
  final int defaultBufferMb;

  /// Resolves capabilities for the given [formFactor] and [platform].
  factory PlatformCapabilities.resolve({
    required AppFormFactor formFactor,
    TargetPlatform? platform,
  }) {
    final os = platform ?? defaultTargetPlatform;
    final isDesktop = formFactor == AppFormFactor.desktop;
    final isMobile = formFactor == AppFormFactor.mobile;
    final isTv = formFactor == AppFormFactor.tv;
    final isAndroid = os == TargetPlatform.android;

    return PlatformCapabilities(
      formFactor: formFactor,
      platform: os,
      supportsSystemTray: isDesktop,
      supportsDesktopShortcuts: isDesktop,
      supportsMedia3Engine: isTv || (isMobile && isAndroid),
      supportsTvQrPairing: isTv,
      supportsTouchPlayerGestures: isMobile,
      supportsMultiTab: isDesktop,
      defaultBufferMb: isTv ? 32 : 128,
    );
  }
}

/// Optional override for deterministic platform-capability tests.
final platformCapabilitiesOverrideProvider = Provider<PlatformCapabilities?>(
  (ref) => null,
);
