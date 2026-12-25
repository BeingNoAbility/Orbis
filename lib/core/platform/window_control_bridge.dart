import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Bridges desktop window controls (Close to System Tray, localized tray menu
/// labels, Fullscreen & DWM title bar theme fusion) to the native runner via
/// `MethodChannel`, with graceful fallback on unsupported platforms.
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
      return;
    } on PlatformException catch (error) {
      debugPrint('WindowControlBridge.setCloseToTray failed: $error');
    }
  }

  /// Synchronizes localized system-tray menu labels (`showLabel` / `quitLabel`)
  /// with Linux, Windows, and macOS desktop runners.
  static Future<void> setTrayLabels({
    required String showLabel,
    required String quitLabel,
  }) async {
    try {
      await _channel.invokeMethod<void>('setTrayLabels', <String, Object>{
        'showLabel': showLabel,
        'quitLabel': quitLabel,
      });
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('WindowControlBridge.setTrayLabels failed: $error');
    }
  }

  /// Toggles native window fullscreen on desktop, and immersive system UI on mobile/TV.
  static Future<void> setFullscreen({required bool enabled}) async {
    try {
      await SystemChrome.setEnabledSystemUIMode(
        enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } on MissingPluginException {
      // Unsupported host.
    } on PlatformException catch (error) {
      debugPrint('SystemChrome.setEnabledSystemUIMode failed: $error');
    }
    try {
      await _channel.invokeMethod<void>('setFullscreen', <String, Object>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('WindowControlBridge.setFullscreen failed: $error');
    }
  }

  /// Synchronizes the native title bar dark mode and caption color with Orbis's
  /// active light/dark chrome surface.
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
      return;
    } on PlatformException catch (error) {
      debugPrint('WindowControlBridge.setTitleBarAppearance failed: $error');
    }
  }
}
