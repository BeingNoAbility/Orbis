import 'package:flutter/services.dart';

/// Bridges desktop window controls (Close to System Tray & Fullscreen) to the
/// native runner via `MethodChannel`, with graceful fallback on unsupported platforms.
abstract final class WindowControlBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/window_control',
  );

  /// Tells the desktop runner whether clicking window close (`×`) should hide
  /// the window to the taskbar system tray instead of exiting.
  static Future<void> setCloseToTray({required bool enabled}) async {
    try {
      await _channel.invokeMethod<void>('setCloseToTray', <String, Object>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Unsupported platform or headless test host.
    } catch (_) {
      // Non-fatal.
    }
  }

  /// Toggles native window fullscreen on desktop, and immersive system UI on mobile/TV.
  static Future<void> setFullscreen({required bool enabled}) async {
    if (enabled) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky)
          .catchError((_) {});
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
          .catchError((_) {});
    }
    try {
      await _channel.invokeMethod<void>('setFullscreen', <String, Object>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Unsupported platform or headless test host.
    } catch (_) {
      // Non-fatal.
    }
  }
}
