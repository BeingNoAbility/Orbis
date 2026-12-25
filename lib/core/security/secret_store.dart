import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/l10n/app_localizations.dart';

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

  /// Human-readable backend status fallback.
  String get backendLabel;
}

/// Localized credential storage label helper shared across Settings views.
extension SecretStoreL10n on SecretStore {
  /// Returns a localized description of whether secrets persist in OS Keychain
  /// or are running in temporary session-memory fallback mode.
  String localizedBackendLabel(AppLocalizations l10n) =>
      isPersistent ? l10n.credentialVaultHardware : l10n.credentialVaultSession;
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

/// Thrown when an available OS Keychain/Keystore encounters a transient I/O or
/// lock error (e.g. timeout or locked keystore). Callers must NOT treat this as
/// "secret missing" or permanently degrade to plaintext SQLite fallback.
class TransientSecretStoreException implements Exception {
  /// Creates a transient exception with a diagnostic [message].
  const TransientSecretStoreException(this.message);

  /// Human-readable error detail.
  final String message;

  @override
  String toString() => 'TransientSecretStoreException: $message';
}

/// Keychain slot storing the 64-hex (32-byte) AEAD key for encrypted folder
/// passwords persisted in SQLite (`enc:v2:` with AAD binding).
const String kFolderVaultKeySlot = '__folder_vault_key__';

/// Hydrates (or creates on first persistent run) the 32-byte OS Keychain folder
/// vault key and installs it into Rust before any folder-password write runs.
Future<void> hydrateFolderVaultKey({
  required CoreRepository repository,
  required SecretStore secretStore,
}) async {
  try {
    var hexKey = await secretStore.readPassword(kFolderVaultKeySlot);
    if (hexKey == null || hexKey.length != 64) {
      // Never fabricate an ephemeral RAM-only vault key when no persistent
      // OS Keychain is available — sealing rows with a volatile key would
      // render saved folder passwords permanently unreadable after restart.
      if (!secretStore.isPersistent) return;
      final rng = Random.secure();
      final buf = StringBuffer();
      for (var i = 0; i < 32; i++) {
        buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
      }
      hexKey = buf.toString();
      await secretStore.writePassword(kFolderVaultKeySlot, hexKey);
    }
    await repository.setFolderVaultKey(hexKey);
  } on TransientSecretStoreException catch (error) {
    // Transient Keystore/Keychain lock or timeout: NEVER regenerate and
    // overwrite the persisted folder vault key.
    debugPrint('Folder vault key deferred due to transient keychain: $error');
  } on Object catch (error) {
    debugPrint('Folder vault key hydration failed: $error');
  }
}

/// Real OS keychain vault powered by `flutter_secure_storage` with a safe
/// session-memory fallback when running on headless hosts without a keyring.
class PlatformKeychainSecretStore implements SecretStore {
  /// Creates the store.
  PlatformKeychainSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage(),
      _nativeAvailable = true,
      _needsLinuxProbe = storage == null && !kIsWeb && Platform.isLinux;

  static const String _keyPrefix = 'orbis.server.';
  static const String _keySuffix = '.password';
  static const Duration _nativeTimeout = Duration(seconds: 4);
  static const MethodChannel _windowChannel = MethodChannel(
    'com.orbis.orbis/window_control',
  );

  final FlutterSecureStorage _storage;
  final Map<String, String> _fallback = <String, String>{};
  bool _nativeAvailable;
  final bool _needsLinuxProbe;
  Future<bool>? _linuxProbeFuture;

  /// On Linux, verify that D-Bus `org.freedesktop.secrets` is actually owned
  /// before touching `flutter_secure_storage_linux` (`libsecret`), preventing
  /// native crashes on lightweight desktops or headless sessions without a keyring.
  /// Concurrent first callers share one in-flight probe future.
  Future<bool> _ensureNativeAvailable() {
    if (!_nativeAvailable) return Future<bool>.value(false);
    if (!_needsLinuxProbe) return Future<bool>.value(true);
    return _linuxProbeFuture ??= _probeLinuxSecretService();
  }

  Future<bool> _probeLinuxSecretService() async {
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
    } on MissingPluginException {
      _nativeAvailable = false;
    } on TimeoutException {
      _nativeAvailable = false;
    } on PlatformException {
      _nativeAvailable = false;
    } on Object catch (error) {
      debugPrint('Linux Secret Service probe failed: $error');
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
    if (!await _ensureNativeAvailable()) {
      _fallback[serverId] = password;
      return;
    }
    try {
      await _storage
          .write(key: _keyFor(serverId), value: password)
          .timeout(_nativeTimeout);
      _fallback[serverId] = password;
    } on MissingPluginException {
      _nativeAvailable = false;
      _fallback[serverId] = password;
    } on Object catch (err) {
      // Transient Keystore/Keychain error or timeout: keep `_nativeAvailable`
      // intact, do not poison `_fallback`, and surface symmetrically.
      throw TransientSecretStoreException(err.toString());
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
        return null;
      } on MissingPluginException {
        _nativeAvailable = false;
      } on Object catch (err) {
        if (_fallback.containsKey(serverId)) {
          return _fallback[serverId];
        }
        throw TransientSecretStoreException(err.toString());
      }
    }
    return _fallback[serverId];
  }

  @override
  Future<void> deletePassword(String serverId) async {
    if (!await _ensureNativeAvailable()) {
      _fallback.remove(serverId);
      return;
    }
    try {
      await _storage.delete(key: _keyFor(serverId)).timeout(_nativeTimeout);
      _fallback.remove(serverId);
    } on MissingPluginException {
      _nativeAvailable = false;
      _fallback.remove(serverId);
    } on Object catch (err) {
      throw TransientSecretStoreException(err.toString());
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
