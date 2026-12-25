import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Bridge to Android-specific host capabilities implemented in `MainActivity.kt`
/// and `TransferAndDeviceBridge.kt`:
/// - `TransferForegroundService` (`dataSync` foreground notification for screen-off transfers)
/// - Native Android TV (`UI_MODE_TYPE_TELEVISION` / `android.software.leanback`) detection
abstract final class AndroidPlatformBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.orbis.orbis/transfer_service',
  );

  static bool? _cachedIsTv;

  /// Updates (or starts) the Android `dataSync` foreground notification while
  /// transfers are active. Safe no-op on non-Android hosts.
  static Future<void> updateTransferNotification({
    required String title,
    required String subtitle,
    required int activeCount,
    required int progress,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('update', <String, Object>{
        'title': title,
        'subtitle': subtitle,
        'activeCount': activeCount,
        'progress': progress,
      });
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.updateTransferNotification: $error');
    }
  }

  /// Stops the Android `dataSync` foreground notification once all transfers finish.
  static Future<void> stopTransferNotification() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.stopTransferNotification: $error');
    }
  }

  /// Returns `true` when running on an Android TV / Leanback device.
  static Future<bool> isAndroidTv() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    final cached = _cachedIsTv;
    if (cached != null) return cached;
    try {
      final result = await _channel.invokeMethod<bool>('isAndroidTv');
      _cachedIsTv = result ?? false;
      return _cachedIsTv!;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.isAndroidTv: $error');
      return false;
    }
  }

  /// Returns `true` if full local storage management (`MANAGE_EXTERNAL_STORAGE`
  /// on Android 11+, or legacy read/write permissions on Android 10-) is granted.
  /// Always returns `true` on Desktop platforms.
  static Future<bool> hasAllFilesPermission() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('hasAllFilesPermission') ??
          false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.hasAllFilesPermission: $error');
      return false;
    }
  }

  /// Opens Android's "All Files Access" settings page (or requests legacy storage
  /// permissions on Android 10-) and returns the resulting authorization state.
  static Future<bool> requestAllFilesPermission() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('requestAllFilesPermission') ??
          false;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.requestAllFilesPermission: $error');
      return false;
    }
  }

  /// Reads the current window screen brightness (`0.02`..`1.0`) on Android.
  static Future<double?> getScreenBrightness() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<double>('getScreenBrightness');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.getScreenBrightness: $error');
      return null;
    }
  }

  /// Sets per-window screen brightness on Android (`0.02`..`1.0`, or `-1.0` to
  /// restore OS automatic brightness). Requires zero dangerous system permissions.
  static Future<void> setScreenBrightness(double value) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setScreenBrightness', <String, Object>{
        'value': value,
      });
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.setScreenBrightness: $error');
    }
  }

  /// Reads Android `STREAM_MUSIC` hardware volume normalized to `0.0`..`1.0`.
  static Future<double?> getMediaVolume() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<double>('getMediaVolume');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.getMediaVolume: $error');
      return null;
    }
  }

  /// Sets Android `STREAM_MUSIC` hardware volume normalized to `0.0`..`1.0`.
  static Future<void> setMediaVolume(double value) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setMediaVolume', <String, Object>{
        'value': value.clamp(0.0, 1.0),
      });
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.setMediaVolume: $error');
    }
  }

  /// Queries Android `BuildConfig.ALLOW_MANUAL_UPDATE_CHECK` (`false` on Play
  /// flavor, `true` on GitHub sideload flavor). Fails closed to `false` on
  /// Android whenever the native channel is missing or returns an error.
  static Future<bool> allowManualUpdateCheck() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      final allowed = await _channel.invokeMethod<bool>(
        'allowManualUpdateCheck',
      );
      return allowed ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.allowManualUpdateCheck: $error');
      return false;
    }
  }

  /// Reads Android `BuildConfig.FLAVOR` (`"play"` or `"github"`), or `null` on
  /// non-Android hosts or when unavailable.
  static Future<String?> getDistributionFlavor() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('getDistributionFlavor');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('AndroidPlatformBridge.getDistributionFlavor: $error');
      return null;
    }
  }
}
