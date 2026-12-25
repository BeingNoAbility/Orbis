import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/servers/site_form_desktop_view.dart';
import 'package:orbis/features/servers/site_form_tv_view.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

/// Reusable OpenList / WebDAV site connection form shared by [ServerFormDialog]
/// and the first-run [OnboardingWizardPage].
///
/// Enhancements over a raw text form:
/// - Password visibility toggle (`obscureText` eye button)
/// - Protocol-aware URL placeholder & automatic `/dav` protocol suggestion chip
/// - Automatic Display Name inference from URL host when left empty
/// - Optional collapsible starting `rootPath` + self-signed TLS switch
/// - Color-coded localized connection test diagnostics with latency (`ms`)
class SiteConnectionForm extends ConsumerStatefulWidget {
  /// Creates the connection form.
  const SiteConnectionForm({
    required this.onSaved,
    this.existing,
    this.onCancel,
    this.saveLabel,
    this.compact = false,
    this.tvMode = false,
    this.onFieldEditingChanged,
    this.exitEditSignal,
    super.key,
  });

  /// Existing site when editing, or `null` when adding a new site.
  final ServerConfig? existing;

  /// Invoked with the saved [ServerConfig] after persistence succeeds.
  final ValueChanged<ServerConfig> onSaved;

  /// Optional cancel callback (renders a Cancel button when provided).
  final VoidCallback? onCancel;

  /// Optional custom label for the primary Save button.
  final String? saveLabel;

  /// Tighter spacing for modal dialogs and narrow mobile viewports.
  final bool compact;

  /// Enables 10-foot Android TV dark-cinema layout with two-stage D-pad fields
  /// (move focus first, OK to enter text edit, Back to exit edit mode).
  final bool tvMode;

  /// Notifies the enclosing TV dialog whenever any field enters/exits editing
  /// mode so `PopScope` intercepts TV BACK instead of dismissing the dialog.
  final ValueChanged<bool>? onFieldEditingChanged;

  /// External signal triggered when the enclosing dialog receives TV BACK
  /// while a text field is editing.
  final Listenable? exitEditSignal;

  /// Normalizes common full-width CJK punctuation and missing scheme in a URL.
  static String normalizeUrlInput(String raw) =>
      _SiteConnectionFormState.normalizeUrlInput(raw);

  /// Validates that [raw] normalizes to a well-formed `http://` or `https://` URL.
  static bool isValidServerUrl(String raw) =>
      _SiteConnectionFormState.isValidServerUrl(raw);

  @override
  ConsumerState<SiteConnectionForm> createState() => _SiteConnectionFormState();
}

class _SiteConnectionFormState extends ConsumerState<SiteConnectionForm> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _username;
  late final TextEditingController _password;
  late final TextEditingController _rootPath;
  late final TextEditingController _otpCode;
  late final TextEditingController _totpSecret;
  final FocusNode _otpFocusNode = FocusNode(debugLabel: 'tv-form-otp');
  late ServerType _type;
  late bool _allowInsecureTls;
  bool _obscurePassword = true;
  bool _obscureTotpSecret = true;
  bool _showAdvanced = false;
  bool _showOtpField = false;
  bool _passwordEdited = false;
  bool _totpEdited = false;
  String? _verifiedAuthToken;
  bool _busy = false;
  bool? _testSucceeded;
  String? _testMessage;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _baseUrl = TextEditingController(text: existing?.baseUrl ?? '');
    _username = TextEditingController(text: existing?.username ?? '');
    _password = TextEditingController(text: existing?.password ?? '');
    _rootPath = TextEditingController(text: existing?.rootPath ?? '/');
    _otpCode = TextEditingController();
    _totpSecret = TextEditingController();
    _type = existing?.serverType ?? ServerType.openList;
    _allowInsecureTls = existing?.allowInsecureTls ?? false;
    _showAdvanced = existing != null && existing.rootPath != '/';
    if (existing != null && existing.id.isNotEmpty) {
      if (existing.password.isEmpty) {
        unawaited(_hydratePasswordFromVault(existing.id));
      }
      if (existing.serverType == ServerType.openList) {
        unawaited(_hydrateTotpFromVault(existing.id));
      }
    }
  }

  Future<void> _hydratePasswordFromVault(String serverId) async {
    try {
      final secret = await ref.read(secretStoreProvider).readPassword(serverId);
      if (!mounted || _passwordEdited || secret == null || secret.isEmpty) {
        return;
      }
      _password.text = secret;
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('Password vault hydration failed for $serverId: $error');
      }
    }
  }

  Future<void> _hydrateTotpFromVault(String serverId) async {
    try {
      final totp = await ref.read(secretStoreProvider).readTotpSecret(serverId);
      if (!mounted || _totpEdited || totp == null || totp.isEmpty) return;
      setState(() {
        _totpSecret.text = totp;
        _showAdvanced = true;
      });
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('TOTP vault hydration failed for $serverId: $error');
      }
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _username.dispose();
    _password.dispose();
    _rootPath.dispose();
    _otpCode.dispose();
    _totpSecret.dispose();
    _otpFocusNode.dispose();
    super.dispose();
  }

  static String normalizeUrlInput(String raw) {
    // Normalize common full-width CJK punctuation so users typing with a
    // Chinese IME do not hit opaque Rust reqwest `builder error` failures.
    var cleaned = raw
        .replaceAll('\u3000', ' ')
        .replaceAll('：', ':')
        .replaceAll('／', '/')
        .replaceAll('。', '.')
        .replaceAll('？', '?')
        .replaceAll('＃', '#')
        .replaceAll('＠', '@')
        .trim();
    if (cleaned.isEmpty) return '';
    final schemeMatch = RegExp(
      r'^(https?)://',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (schemeMatch != null) {
      final lowerScheme = schemeMatch.group(1)!.toLowerCase();
      cleaned = '$lowerScheme://${cleaned.substring(schemeMatch.end)}';
      return cleaned;
    }
    return 'http://$cleaned';
  }

  /// Validates that [raw] normalizes to a well-formed `http://` or `https://`
  /// URI with a non-empty host and no embedded whitespace.
  static bool isValidServerUrl(String raw) {
    final normalized = normalizeUrlInput(raw);
    if (normalized.isEmpty || RegExp(r'\s').hasMatch(normalized)) {
      return false;
    }
    final uri = Uri.tryParse(normalized);
    if (uri == null || !uri.hasScheme) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.host.trim().isEmpty) return false;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
    return true;
  }

  static String inferDisplayName(String rawUrl, ServerType type) {
    final normalized = normalizeUrlInput(rawUrl);
    final uri = Uri.tryParse(normalized);
    final host = uri?.host.trim() ?? '';
    if (host.isNotEmpty) {
      return host;
    }
    return type == ServerType.openList ? 'OpenList' : 'WebDAV';
  }

  bool get _looksLikeWebDavUrl {
    final lower = _baseUrl.text.trim().toLowerCase();
    return lower.endsWith('/dav') ||
        lower.endsWith('/dav/') ||
        lower.contains('/webdav');
  }

  Future<ServerConfig> _buildResolvedConfig() async {
    final existing = widget.existing;
    var pwd = _password.text;
    if (existing != null &&
        existing.id.isNotEmpty &&
        !_passwordEdited &&
        pwd.isEmpty) {
      pwd = await ref.read(secretStoreProvider).readPassword(existing.id) ?? '';
    }
    final normalizedUrl = normalizeUrlInput(_baseUrl.text);
    final resolvedName = _name.text.trim().isNotEmpty
        ? _name.text.trim()
        : inferDisplayName(normalizedUrl, _type);
    final rawRoot = _rootPath.text.trim();
    final normalizedRoot = rawRoot.isEmpty
        ? '/'
        : (rawRoot.startsWith('/') ? rawRoot : '/$rawRoot');
    final now = DateTime.now().millisecondsSinceEpoch;
    return ServerConfig(
      id: existing?.id ?? '',
      name: resolvedName,
      serverType: _type,
      baseUrl: normalizedUrl,
      username: _username.text.trim(),
      password: pwd,
      rootPath: normalizedRoot,
      allowInsecureTls: _allowInsecureTls,
      maxConcurrency: existing?.maxConcurrency ?? 4,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
  }

  String _friendlyError(Object error, AppLocalizations strings) {
    if (isCoreErrorCode(error, CoreErrorCode.twoFactorRequired)) {
      return _otpCode.text.trim().isNotEmpty
          ? strings.twoFactorInvalidCode
          : strings.twoFactorFormPrompt;
    }
    final formatted = formatCoreError(error, strings, serverType: _type);
    final detail = error is CoreFfiError ? error.message : formatted;
    final lower = detail.toLowerCase();
    if (isCoreErrorCode(error, CoreErrorCode.auth) ||
        lower.contains('401') ||
        lower.contains('unauthorized') ||
        lower.contains('auth')) {
      return strings.authenticationFailedCheckUsernameAnd;
    }
    if (isCoreErrorCode(error, CoreErrorCode.notFound) ||
        lower.contains('404') ||
        lower.contains('not_found')) {
      return strings.endpointReturned404VerifySubpath;
    }
    if (lower.contains('certificate') ||
        lower.contains('tls') ||
        lower.contains('ssl') ||
        lower.contains('handshake')) {
      return strings.tlsHandshakeFailedEnableAllow;
    }
    if (lower.contains('builder error') ||
        lower.contains('relative url without a base') ||
        lower.contains('empty host') ||
        lower.contains('invalid url') ||
        lower.contains('invalid port number')) {
      return strings.invalidServerUrl;
    }
    if (lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('connection refused') ||
        lower.contains('dns')) {
      return strings.couldNotReachServerCheck;
    }
    return formatted;
  }

  void _focusOtpIfNeeded(bool needs2fa) {
    if (!needs2fa || _type != ServerType.openList) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.tvMode) {
        TvLinearFocusHelper.focusAndReveal(_otpFocusNode);
      } else {
        _otpFocusNode.requestFocus();
      }
    });
  }

  Future<void> _testConnection() async {
    final strings = ref.read(appLocalizationsProvider);
    if (_baseUrl.text.trim().isEmpty) {
      setState(() {
        _testSucceeded = false;
        _testMessage = strings.pleaseEnterAServerUrl;
      });
      return;
    }
    if (!isValidServerUrl(_baseUrl.text)) {
      setState(() {
        _testSucceeded = false;
        _testMessage = strings.invalidServerUrl;
      });
      return;
    }
    setState(() {
      _busy = true;
      _testSucceeded = null;
      _testMessage = null;
    });
    final sw = Stopwatch()..start();
    try {
      final config = await _buildResolvedConfig();
      final cleanOtp = _otpCode.text.replaceAll(RegExp(r'\s+'), '');
      final cleanTotp = _type == ServerType.openList
          ? _totpSecret.text.trim()
          : '';
      final result = await ref
          .read(coreRepositoryProvider)
          .testServerConnectionWithOtp(
            config,
            otpCode: cleanOtp.isNotEmpty ? cleanOtp : null,
            totpSecret: cleanTotp.isNotEmpty ? cleanTotp : null,
          );
      final caps = result.capabilities;
      sw.stop();
      if (!mounted) return;
      final ms = sw.elapsedMilliseconds;
      setState(() {
        _verifiedAuthToken = result.authToken;
        _testSucceeded = true;
        final features = <String>[
          if (caps.supportsServerSearch) strings.capServerSearch,
          if (caps.supportsThumbnails) strings.capThumbnails,
          if (caps.supportsPagination) strings.capPagination,
        ];
        final suffix = features.isEmpty
            ? strings.connectionReadyWebDav
            : strings.connectionSupportsFeatures(features.join(' / '));
        _testMessage = strings.connectionSuccessSummary(ms, suffix);
      });
    } on Object catch (error) {
      if (!mounted) return;
      final needs2fa = isCoreErrorCode(error, CoreErrorCode.twoFactorRequired);
      setState(() {
        _verifiedAuthToken = null;
        if (needs2fa && _type == ServerType.openList) {
          _showOtpField = true;
        }
        _testSucceeded = false;
        _testMessage = _friendlyError(error, strings);
      });
      _focusOtpIfNeeded(needs2fa);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final strings = ref.read(appLocalizationsProvider);
    if (_baseUrl.text.trim().isEmpty) {
      setState(() {
        _testSucceeded = false;
        _testMessage = strings.serverUrlIsRequired;
      });
      return;
    }
    if (!isValidServerUrl(_baseUrl.text)) {
      setState(() {
        _testSucceeded = false;
        _testMessage = strings.invalidServerUrl;
      });
      return;
    }
    setState(() {
      _busy = true;
      _testMessage = null;
    });
    try {
      final config = await _buildResolvedConfig();
      final cleanOtp = _otpCode.text.replaceAll(RegExp(r'\s+'), '');
      final cleanTotp = _type == ServerType.openList
          ? _totpSecret.text.trim()
          : '';
      var authToken = _verifiedAuthToken;
      if (authToken == null &&
          _type == ServerType.openList &&
          cleanOtp.isNotEmpty) {
        final testResult = await ref
            .read(coreRepositoryProvider)
            .testServerConnectionWithOtp(
              config,
              otpCode: cleanOtp,
              totpSecret: cleanTotp.isNotEmpty ? cleanTotp : null,
            );
        authToken = testResult.authToken;
      }
      final existing = widget.existing;
      final credentialsChanged =
          existing != null &&
          existing.id.isNotEmpty &&
          (existing.baseUrl != config.baseUrl ||
              existing.username != config.username ||
              _passwordEdited ||
              existing.serverType != config.serverType);
      final stored = await ref
          .read(serverListProvider.notifier)
          .save(
            config,
            authToken: authToken,
            clearAuthToken: authToken == null && credentialsChanged,
            totpSecret: _totpEdited || cleanTotp.isNotEmpty ? cleanTotp : null,
            clearTotpSecret: _totpEdited && cleanTotp.isEmpty,
          );
      if (!mounted) return;
      setState(() => _busy = false);
      widget.onSaved(stored);
    } on Object catch (error) {
      if (!mounted) return;
      final needs2fa = isCoreErrorCode(error, CoreErrorCode.twoFactorRequired);
      setState(() {
        if (needs2fa && _type == ServerType.openList) {
          _showOtpField = true;
        }
        _testSucceeded = false;
        _testMessage = _friendlyError(error, strings);
        _busy = false;
      });
      _focusOtpIfNeeded(needs2fa);
    }
  }

  void _handleServerTypeChanged(ServerType next) {
    setState(() {
      _type = next;
      _testMessage = null;
      _verifiedAuthToken = null;
      if (next != ServerType.openList) {
        _showOtpField = false;
      }
    });
  }

  void _handleSwitchToWebDav() {
    _otpCode.clear();
    setState(() {
      _type = ServerType.webDav;
      _showOtpField = false;
      _verifiedAuthToken = null;
      _testMessage = null;
      _testSucceeded = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    if (widget.tvMode) {
      return SiteFormTvView(
        strings: strings,
        nameController: _name,
        baseUrlController: _baseUrl,
        usernameController: _username,
        passwordController: _password,
        rootPathController: _rootPath,
        otpCodeController: _otpCode,
        totpSecretController: _totpSecret,
        otpFocusNode: _otpFocusNode,
        serverType: _type,
        allowInsecureTls: _allowInsecureTls,
        obscurePassword: _obscurePassword,
        obscureTotpSecret: _obscureTotpSecret,
        showAdvanced: _showAdvanced,
        showOtpField: _showOtpField,
        looksLikeWebDavUrl: _looksLikeWebDavUrl,
        busy: _busy,
        testSucceeded: _testSucceeded,
        testMessage: _testMessage,
        saveLabel: widget.saveLabel,
        exitEditSignal: widget.exitEditSignal,
        onFieldEditingChanged: widget.onFieldEditingChanged,
        onServerTypeChanged: _handleServerTypeChanged,
        onSwitchToWebDav: _handleSwitchToWebDav,
        onBaseUrlChanged: () => setState(() => _verifiedAuthToken = null),
        onUsernameChanged: () => _verifiedAuthToken = null,
        onPasswordChanged: () {
          _passwordEdited = true;
          _verifiedAuthToken = null;
        },
        onTogglePasswordVisibility: () =>
            setState(() => _obscurePassword = !_obscurePassword),
        onToggleAllowInsecureTls: () =>
            setState(() => _allowInsecureTls = !_allowInsecureTls),
        onToggleAdvanced: () => setState(() => _showAdvanced = !_showAdvanced),
        onTotpChanged: () {
          _totpEdited = true;
          _verifiedAuthToken = null;
        },
        onToggleTotpVisibility: () =>
            setState(() => _obscureTotpSecret = !_obscureTotpSecret),
        onCancel: widget.onCancel,
        onTestConnection: () => unawaited(_testConnection()),
        onSave: () => unawaited(_save()),
      );
    }

    return SiteFormDesktopView(
      strings: strings,
      nameController: _name,
      baseUrlController: _baseUrl,
      usernameController: _username,
      passwordController: _password,
      rootPathController: _rootPath,
      otpCodeController: _otpCode,
      totpSecretController: _totpSecret,
      otpFocusNode: _otpFocusNode,
      serverType: _type,
      allowInsecureTls: _allowInsecureTls,
      obscurePassword: _obscurePassword,
      obscureTotpSecret: _obscureTotpSecret,
      showAdvanced: _showAdvanced,
      showOtpField: _showOtpField,
      looksLikeWebDavUrl: _looksLikeWebDavUrl,
      busy: _busy,
      testSucceeded: _testSucceeded,
      testMessage: _testMessage,
      compact: widget.compact,
      saveLabel: widget.saveLabel,
      onServerTypeChanged: _handleServerTypeChanged,
      onSwitchToWebDav: _handleSwitchToWebDav,
      onBaseUrlChanged: () => setState(() => _verifiedAuthToken = null),
      onUsernameChanged: () => _verifiedAuthToken = null,
      onPasswordChanged: () {
        _passwordEdited = true;
        _verifiedAuthToken = null;
      },
      onTogglePasswordVisibility: () =>
          setState(() => _obscurePassword = !_obscurePassword),
      onAllowInsecureTlsChanged: (v) => setState(() => _allowInsecureTls = v),
      onToggleAdvanced: () => setState(() => _showAdvanced = !_showAdvanced),
      onTotpChanged: () {
        _totpEdited = true;
        _verifiedAuthToken = null;
      },
      onToggleTotpVisibility: () =>
          setState(() => _obscureTotpSecret = !_obscureTotpSecret),
      onCancel: widget.onCancel,
      onTestConnection: () => unawaited(_testConnection()),
      onSave: () => unawaited(_save()),
    );
  }
}
