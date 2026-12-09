import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Abstraction for storing sensitive server credentials in the OS keychain
/// (Windows Credential Manager/DPAPI, Android Keystore, macOS/iOS Keychain,
/// Linux Secret Service / `libsecret`).
abstract interface class SecretStore {
  /// Stores the password for [serverId].
  Future<void> writePassword(String serverId, String password);

  /// Reads the stored password for [serverId], or `null` if absent.
  Future<String?> readPassword(String serverId);

  /// Deletes the stored password for [serverId].
  Future<void> deletePassword(String serverId);

  /// Whether secrets written via [writePassword] survive app restarts.
  ///
  /// Returns `false` only when running on a headless Linux desktop without an
  /// active `libsecret` keyring daemon and falling back to session RAM.
  bool get isPersistent;

  /// Human-readable backend status shown in Settings.
  String get backendLabel;
}

/// Localized credential storage label helper shared across Settings views.
extension SecretStoreL10n on SecretStore {
  /// Returns a localized description of whether secrets persist in OS Keychain
  /// or are running in temporary session-memory fallback mode.
  String localizedBackendLabel({required bool isZh}) {
    if (!isZh) return backendLabel;
    return isPersistent ? '系统密钥库（硬件级加密托管）' : '临时会话内存保护（未检测到系统密钥环）';
  }
}

/// Isolated OS Keychain slots for OpenList JWT session tokens and optional
/// RFC 6238 TOTP secrets without altering [SecretStore]'s core interface.
extension SecretStoreAuthExt on SecretStore {
  static String _tokenSlot(String serverId) => '$serverId::token';
  static String _totpSlot(String serverId) => '$serverId::totp';

  /// Reads the persisted OpenList JWT session token for [serverId].
  Future<String?> readAuthToken(String serverId) =>
      readPassword(_tokenSlot(serverId));

  /// Persists an OpenList JWT session token for [serverId] in OS Keychain.
  Future<void> writeAuthToken(String serverId, String token) =>
      writePassword(_tokenSlot(serverId), token);

  /// Deletes the stored OpenList JWT session token for [serverId].
  Future<void> deleteAuthToken(String serverId) =>
      deletePassword(_tokenSlot(serverId));

  /// Reads the optional TOTP secret (Base32 / `otpauth://`) for [serverId].
  Future<String?> readTotpSecret(String serverId) =>
      readPassword(_totpSlot(serverId));

  /// Persists the optional TOTP secret for [serverId] in OS Keychain.
  Future<void> writeTotpSecret(String serverId, String secret) =>
      writePassword(_totpSlot(serverId), secret);

  /// Deletes the stored TOTP secret for [serverId].
  Future<void> deleteTotpSecret(String serverId) =>
      deletePassword(_totpSlot(serverId));
}

/// Real OS keychain vault powered by `flutter_secure_storage` with a safe
/// session-memory fallback when running on headless hosts without a keyring.
class PlatformKeychainSecretStore implements SecretStore {
  /// Creates the store.
  PlatformKeychainSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage(),
      _nativeAvailable = !_isUnmockedFlutterTest(storage),
      _linuxProbeDone =
          storage != null ||
          _isUnmockedFlutterTest(storage) ||
          kIsWeb ||
          !Platform.isLinux;

  static const String _keyPrefix = 'orbis.server.';
  static const String _keySuffix = '.password';
  static const Duration _nativeTimeout = Duration(seconds: 4);
  static const MethodChannel _windowChannel = MethodChannel(
    'com.orbis.orbis/window_control',
  );

  final FlutterSecureStorage _storage;
  final Map<String, String> _fallback = <String, String>{};
  bool _nativeAvailable;
  bool _linuxProbeDone;

  static bool _isUnmockedFlutterTest(FlutterSecureStorage? customStorage) {
    if (customStorage != null || kIsWeb) return false;
    return Platform.environment.containsKey('FLUTTER_TEST');
  }

  /// On Linux, verify that D-Bus `org.freedesktop.secrets` is actually owned
  /// before touching `flutter_secure_storage_linux` (`libsecret`), preventing
  /// native crashes on lightweight desktops or headless sessions without a keyring.
  Future<bool> _ensureNativeAvailable() async {
    if (!_nativeAvailable) return false;
    if (_linuxProbeDone) return _nativeAvailable;
    _linuxProbeDone = true;
    final busAddr = Platform.environment['DBUS_SESSION_BUS_ADDRESS'] ?? '';
    if (busAddr.trim().isEmpty) {
      _nativeAvailable = false;
      return false;
    }
    try {
      final ok = await _windowChannel
          .invokeMethod<bool>('isSecretServiceAvailable')
          .timeout(const Duration(seconds: 2));
      if (ok != true) {
        _nativeAvailable = false;
      }
    } catch (_) {
      // If the native window channel is unavailable (e.g. unit test), fail safe
      // rather than crashing inside libsecret.
      _nativeAvailable = false;
    }
    return _nativeAvailable;
  }

  static String _keyFor(String serverId) => '$_keyPrefix$serverId$_keySuffix';

  @override
  bool get isPersistent => _nativeAvailable;

  @override
  String get backendLabel => _nativeAvailable
      ? 'OS Keychain (Hardware-backed)'
      : 'Session Memory Vault (Keychain fallback)';

  @override
  Future<void> writePassword(String serverId, String password) async {
    _fallback[serverId] = password;
    if (!await _ensureNativeAvailable()) return;
    try {
      await _storage
          .write(key: _keyFor(serverId), value: password)
          .timeout(_nativeTimeout);
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException {
      _nativeAvailable = false;
    } catch (_) {
      _nativeAvailable = false;
    }
  }

  @override
  Future<String?> readPassword(String serverId) async {
    if (await _ensureNativeAvailable()) {
      try {
        final value = await _storage
            .read(key: _keyFor(serverId))
            .timeout(_nativeTimeout);
        if (value != null) {
          _fallback[serverId] = value;
          return value;
        }
      } on MissingPluginException {
        _nativeAvailable = false;
      } on PlatformException {
        _nativeAvailable = false;
      } catch (_) {
        _nativeAvailable = false;
      }
    }
    return _fallback[serverId];
  }

  @override
  Future<void> deletePassword(String serverId) async {
    _fallback.remove(serverId);
    if (!await _ensureNativeAvailable()) return;
    try {
      await _storage.delete(key: _keyFor(serverId)).timeout(_nativeTimeout);
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException {
      _nativeAvailable = false;
    } catch (_) {
      _nativeAvailable = false;
    }
  }
}

/// Pure in-memory implementation for headless widget and unit tests.
class MemorySecretStore implements SecretStore {
  final Map<String, String> _secrets = <String, String>{};

  @override
  bool get isPersistent => true;

  @override
  String get backendLabel => 'OS Keychain (Test Vault)';

  @override
  Future<void> writePassword(String serverId, String password) async {
    _secrets[serverId] = password;
  }

  @override
  Future<String?> readPassword(String serverId) async => _secrets[serverId];

  @override
  Future<void> deletePassword(String serverId) async {
    _secrets.remove(serverId);
  }
}
