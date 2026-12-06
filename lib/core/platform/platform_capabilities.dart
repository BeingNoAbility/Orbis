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
    this.isTouchPrimary = false,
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

  /// True on touch-primary OSes (Android / iOS tablets & phones) so wide
  /// tablet layouts relax compact mouse hit targets to >= 44dp touch targets.
  final bool isTouchPrimary;

  /// Resolves capabilities for the given [formFactor] and [platform].
  factory PlatformCapabilities.resolve({
    required AppFormFactor formFactor,
    TargetPlatform? platform,
  }) {
    final os = platform ?? defaultTargetPlatform;
    final isDesktop = formFactor == AppFormFactor.desktop;
    final isTv = formFactor == AppFormFactor.tv;
    final isAndroid = os == TargetPlatform.android;
    final isIos = os == TargetPlatform.iOS;
    final isDesktopOs =
        os == TargetPlatform.windows ||
        os == TargetPlatform.linux ||
        os == TargetPlatform.macOS;

    return PlatformCapabilities(
      formFactor: formFactor,
      platform: os,
      supportsSystemTray: isDesktop && isDesktopOs,
      supportsDesktopShortcuts: isDesktop && isDesktopOs,
      supportsMedia3Engine: isAndroid,
      supportsTvQrPairing: isTv,
      supportsTouchPlayerGestures: !isTv && (isAndroid || isIos),
      supportsMultiTab: isDesktop,
      defaultBufferMb: isTv ? 32 : 128,
      isTouchPrimary: !isTv && (isAndroid || isIos),
    );
  }
}

/// Optional override for deterministic platform-capability tests.
final platformCapabilitiesOverrideProvider = Provider<PlatformCapabilities?>(
  (ref) => null,
);
