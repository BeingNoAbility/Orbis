import 'package:flutter/services.dart';

/// Bridges desktop window controls (Close to System Tray, Fullscreen & DWM
/// title bar theme fusion) to the native runner via `MethodChannel`, with
/// graceful fallback on unsupported platforms.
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

  /// Synchronizes the native Windows DWM title bar dark mode and caption color
  /// with Orbis's active light/dark chrome surface while preserving native Win11
  /// Snap Layouts, rounded corners, and DPI scaling.
  static Future<void> setTitleBarAppearance({
    required bool isDark,
    required int captionColorRgb,
    required int textColorRgb,
  }) async {
    try {
      await _channel.invokeMethod<void>(
        'setTitleBarAppearance',
        <String, Object>{
          'isDark': isDark,
          'captionColorRgb': captionColorRgb & 0xFFFFFF,
          'textColorRgb': textColorRgb & 0xFFFFFF,
        },
      );
    } on MissingPluginException {
      // Unsupported platform or headless test host.
    } catch (_) {
      // Non-fatal.
    }
  }
}
