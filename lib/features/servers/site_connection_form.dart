import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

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
  final FocusNode _tvNameNode = FocusNode(debugLabel: 'tv-form-name');
  final FocusNode _tvProtoOpenListNode = FocusNode(
    debugLabel: 'tv-form-proto-openlist',
  );
  final FocusNode _tvProtoWebDavNode = FocusNode(
    debugLabel: 'tv-form-proto-webdav',
  );
  final FocusNode _tvUrlNode = FocusNode(debugLabel: 'tv-form-url');
  final FocusNode _tvDavHintNode = FocusNode(debugLabel: 'tv-form-dav-hint');
  final FocusNode _tvUserNode = FocusNode(debugLabel: 'tv-form-user');
  final FocusNode _tvPassNode = FocusNode(debugLabel: 'tv-form-pass');
  final FocusNode _tvPassVisNode = FocusNode(debugLabel: 'tv-form-pass-vis');
  final FocusNode _tvTlsNode = FocusNode(debugLabel: 'tv-form-tls');
  final FocusNode _tvAdvNode = FocusNode(debugLabel: 'tv-form-adv');
  final FocusNode _tvRootNode = FocusNode(debugLabel: 'tv-form-root');
  final FocusNode _tvTotpNode = FocusNode(debugLabel: 'tv-form-totp');
  final FocusNode _tvTotpVisNode = FocusNode(debugLabel: 'tv-form-totp-vis');
  final FocusNode _tvCancelNode = FocusNode(debugLabel: 'tv-form-cancel');
  final FocusNode _tvTestNode = FocusNode(debugLabel: 'tv-form-test');
  final FocusNode _tvSaveNode = FocusNode(debugLabel: 'tv-form-save');
  int _tvEditingFieldCount = 0;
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
    } catch (_) {
      // Transient Keystore/Keychain error: keep the form responsive; saving
      // or testing will surface an explicit error if credentials cannot be read.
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
    } catch (_) {
      // Transient Keystore/Keychain error: do not crash unawaited hydration.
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
    _tvNameNode.dispose();
    _tvProtoOpenListNode.dispose();
    _tvProtoWebDavNode.dispose();
    _tvUrlNode.dispose();
    _tvDavHintNode.dispose();
    _tvUserNode.dispose();
    _tvPassNode.dispose();
    _tvPassVisNode.dispose();
    _tvTlsNode.dispose();
    _tvAdvNode.dispose();
    _tvRootNode.dispose();
    _tvTotpNode.dispose();
    _tvTotpVisNode.dispose();
    _tvCancelNode.dispose();
    _tvTestNode.dispose();
    _tvSaveNode.dispose();
    super.dispose();
  }

  static String normalizeUrlInput(String raw) {
    // Normalize common full-width CJK punctuation so users typing with a
    // Chinese IME (e.g. `HTTP：//media。example。com：5244／dav`) do not hit opaque
    // Rust reqwest `builder error` failures.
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
    final raw = error is CoreFfiError ? error.message : error.toString();
    final lower = raw.toLowerCase();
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
    return raw;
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
    } catch (error) {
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
      if (needs2fa && _type == ServerType.openList) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (widget.tvMode) {
            TvLinearFocusHelper.focusAndReveal(_otpFocusNode);
          } else {
            _otpFocusNode.requestFocus();
          }
        });
      }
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
      // If the user entered a 6-digit OTP code directly and tapped Save without
      // testing first, exchange it for a persistent OpenList JWT right away.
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
    } catch (error) {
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
      if (needs2fa && _type == ServerType.openList) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (widget.tvMode) {
            TvLinearFocusHelper.focusAndReveal(_otpFocusNode);
          } else {
            _otpFocusNode.requestFocus();
          }
        });
      }
    }
  }

  void _handleTvFieldEditingChanged(bool editing) {
    final next = editing
        ? _tvEditingFieldCount + 1
        : (_tvEditingFieldCount - 1).clamp(0, 99);
    if (next == _tvEditingFieldCount) return;
    _tvEditingFieldCount = next;
    widget.onFieldEditingChanged?.call(_tvEditingFieldCount > 0);
  }

  void _moveTvGridRow(
    List<List<FocusNode>> rows,
    int rowIndex,
    int colIndex,
    int deltaRow,
  ) {
    final nextRow = rowIndex + deltaRow;
    if (nextRow < 0 || nextRow >= rows.length) return;
    final targetRow = rows[nextRow];
    if (targetRow.isEmpty) return;
    final targetCol = colIndex.clamp(0, targetRow.length - 1);
    final target = targetRow[targetCol];
    if (target.context != null) {
      TvLinearFocusHelper.focusAndReveal(target);
    }
  }

  Widget _buildTvForm(BuildContext context, AppLocalizations strings) {
    final l10n = strings;
    final editHint = l10n.tvPressOkToEdit;
    final editingHint = l10n.tvPressBackWhenDone;
    final showDavHint = _type == ServerType.openList && _looksLikeWebDavUrl;
    final showOtp = _type == ServerType.openList && _showOtpField;
    final showTotp = _showAdvanced && _type == ServerType.openList;

    final rows = <List<FocusNode>>[
      <FocusNode>[_tvNameNode],
      <FocusNode>[_tvProtoOpenListNode, _tvProtoWebDavNode],
      <FocusNode>[_tvUrlNode],
      if (showDavHint) <FocusNode>[_tvDavHintNode],
      <FocusNode>[_tvUserNode],
      <FocusNode>[_tvPassNode, _tvPassVisNode],
      if (showOtp) <FocusNode>[_otpFocusNode],
      <FocusNode>[_tvTlsNode],
      <FocusNode>[_tvAdvNode],
      if (_showAdvanced) <FocusNode>[_tvRootNode],
      if (showTotp) <FocusNode>[_tvTotpNode, _tvTotpVisNode],
      <FocusNode>[
        if (widget.onCancel != null) _tvCancelNode,
        _tvTestNode,
        _tvSaveNode,
      ],
    ];

    int rowOf(FocusNode node) => rows.indexWhere((r) => r.contains(node));

    final nameRow = rowOf(_tvNameNode);
    final protoRow = rowOf(_tvProtoOpenListNode);
    final urlRow = rowOf(_tvUrlNode);
    final davHintRow = showDavHint ? rowOf(_tvDavHintNode) : -1;
    final userRow = rowOf(_tvUserNode);
    final passRow = rowOf(_tvPassNode);
    final otpRow = showOtp ? rowOf(_otpFocusNode) : -1;
    final tlsRow = rowOf(_tvTlsNode);
    final advRow = rowOf(_tvAdvNode);
    final rootRow = _showAdvanced ? rowOf(_tvRootNode) : -1;
    final totpRow = showTotp ? rowOf(_tvTotpNode) : -1;
    final actionsRow = rowOf(_tvSaveNode);
    final actionNodes = rows[actionsRow];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Row 0: Display Name
                TvEditableField(
                  controller: _name,
                  focusNode: _tvNameNode,
                  autofocus: true,
                  label: strings.displayName,
                  hintText: l10n.autoFilledFromHostIf,
                  icon: Icons.label_outline_rounded,
                  editHint: editHint,
                  editingHint: editingHint,
                  exitEditSignal: widget.exitEditSignal,
                  onEditingChanged: _handleTvFieldEditingChanged,
                  clampUp: true,
                  clampLeft: true,
                  clampRight: true,
                  onMoveDown: () => _moveTvGridRow(rows, nameRow, 0, 1),
                ),
                const SizedBox(height: 10),
                // Row 1: Protocol selector (OpenList / WebDAV)
                Row(
                  children: [
                    Expanded(
                      child: TvFocusableSurface(
                        focusNode: _tvProtoOpenListNode,
                        height: 44,
                        borderRadius: 12,
                        borderWidth: 2.2,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        backgroundColor: _type == ServerType.openList
                            ? AppTheme.seed.withValues(alpha: 0.28)
                            : const Color(0xFF0B1220),
                        focusedBackgroundColor: AppTheme.focusRing.withValues(
                          alpha: 0.28,
                        ),
                        borderColor: _type == ServerType.openList
                            ? AppTheme.focusRing.withValues(alpha: 0.65)
                            : Colors.white.withValues(alpha: 0.16),
                        focusedBorderColor: Colors.white,
                        focusedGlow: true,
                        selected: _type == ServerType.openList,
                        onMoveUp: () => _moveTvGridRow(rows, protoRow, 0, -1),
                        onMoveDown: () => _moveTvGridRow(rows, protoRow, 0, 1),
                        onMoveRight: () => TvLinearFocusHelper.focusAndReveal(
                          _tvProtoWebDavNode,
                        ),
                        clampLeft: true,
                        onPressed: () => setState(() {
                          _type = ServerType.openList;
                          _testMessage = null;
                          _verifiedAuthToken = null;
                        }),
                        builder: (context, focused) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.cloud_outlined,
                              size: 18,
                              color: focused || _type == ServerType.openList
                                  ? AppTheme.focusRing
                                  : Colors.white70,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'OpenList',
                              style: TextStyle(
                                color: focused || _type == ServerType.openList
                                    ? Colors.white
                                    : const Color(0xFFCBD5E1),
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TvFocusableSurface(
                        focusNode: _tvProtoWebDavNode,
                        height: 44,
                        borderRadius: 12,
                        borderWidth: 2.2,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        backgroundColor: _type == ServerType.webDav
                            ? AppTheme.seed.withValues(alpha: 0.28)
                            : const Color(0xFF0B1220),
                        focusedBackgroundColor: AppTheme.focusRing.withValues(
                          alpha: 0.28,
                        ),
                        borderColor: _type == ServerType.webDav
                            ? AppTheme.focusRing.withValues(alpha: 0.65)
                            : Colors.white.withValues(alpha: 0.16),
                        focusedBorderColor: Colors.white,
                        focusedGlow: true,
                        selected: _type == ServerType.webDav,
                        onMoveUp: () => _moveTvGridRow(rows, protoRow, 1, -1),
                        onMoveDown: () => _moveTvGridRow(rows, protoRow, 1, 1),
                        onMoveLeft: () => TvLinearFocusHelper.focusAndReveal(
                          _tvProtoOpenListNode,
                        ),
                        clampRight: true,
                        onPressed: () => setState(() {
                          _type = ServerType.webDav;
                          _testMessage = null;
                          _verifiedAuthToken = null;
                          _showOtpField = false;
                        }),
                        builder: (context, focused) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.dns_outlined,
                              size: 18,
                              color: focused || _type == ServerType.webDav
                                  ? AppTheme.focusRing
                                  : Colors.white70,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'WebDAV',
                              style: TextStyle(
                                color: focused || _type == ServerType.webDav
                                    ? Colors.white
                                    : const Color(0xFFCBD5E1),
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    _type == ServerType.openList
                        ? l10n.recommendedNativeServerSearchPagination
                        : l10n.universalCompatibleWithOpenlistDav,
                    style: const TextStyle(
                      color: Color(0xFFCBD5E1),
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // Row 2: Base URL
                TvEditableField(
                  controller: _baseUrl,
                  focusNode: _tvUrlNode,
                  label: strings.baseUrl,
                  hintText: _type == ServerType.openList
                      ? 'https://nas.example.com/openlist'
                      : 'https://nas.example.com/dav',
                  icon: Icons.link_rounded,
                  keyboardType: TextInputType.url,
                  editHint: editHint,
                  editingHint: editingHint,
                  exitEditSignal: widget.exitEditSignal,
                  onEditingChanged: _handleTvFieldEditingChanged,
                  onChanged: (_) => setState(() => _verifiedAuthToken = null),
                  clampLeft: true,
                  clampRight: true,
                  onMoveUp: () => _moveTvGridRow(rows, urlRow, 0, -1),
                  onMoveDown: () => _moveTvGridRow(rows, urlRow, 0, 1),
                ),
                if (showDavHint) ...[
                  const SizedBox(height: 8),
                  TvFocusableSurface(
                    focusNode: _tvDavHintNode,
                    height: 40,
                    borderRadius: 10,
                    borderWidth: 2,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    backgroundColor: AppTheme.focusRing.withValues(alpha: 0.14),
                    focusedBackgroundColor: AppTheme.focusRing.withValues(
                      alpha: 0.30,
                    ),
                    borderColor: AppTheme.focusRing.withValues(alpha: 0.45),
                    focusedBorderColor: Colors.white,
                    onMoveUp: () => _moveTvGridRow(rows, davHintRow, 0, -1),
                    onMoveDown: () => _moveTvGridRow(rows, davHintRow, 0, 1),
                    clampLeft: true,
                    clampRight: true,
                    onPressed: () {
                      _otpCode.clear();
                      setState(() {
                        _type = ServerType.webDav;
                        _showOtpField = false;
                        _verifiedAuthToken = null;
                        _testMessage = null;
                        _testSucceeded = null;
                      });
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && _tvUrlNode.context != null) {
                          TvLinearFocusHelper.focusAndReveal(_tvUrlNode);
                        }
                      });
                    },
                    builder: (context, focused) => Row(
                      children: [
                        const Icon(
                          Icons.auto_fix_high_rounded,
                          size: 16,
                          color: AppTheme.focusRing,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.detectedDavPathSwitchTo,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                // Row 3: Username
                TvEditableField(
                  controller: _username,
                  focusNode: _tvUserNode,
                  label: strings.username,
                  hintText: l10n.optionalForPublicSites,
                  icon: Icons.person_outline_rounded,
                  editHint: editHint,
                  editingHint: editingHint,
                  exitEditSignal: widget.exitEditSignal,
                  onEditingChanged: _handleTvFieldEditingChanged,
                  onChanged: (_) => _verifiedAuthToken = null,
                  clampLeft: true,
                  clampRight: true,
                  onMoveUp: () => _moveTvGridRow(rows, userRow, 0, -1),
                  onMoveDown: () => _moveTvGridRow(rows, userRow, 0, 1),
                ),
                const SizedBox(height: 10),
                // Row 4: Password + Show/Hide Eye button
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: TvEditableField(
                        controller: _password,
                        focusNode: _tvPassNode,
                        label: strings.password,
                        hintText: strings.password,
                        icon: Icons.lock_outline_rounded,
                        obscureText: _obscurePassword,
                        editHint: editHint,
                        editingHint: editingHint,
                        exitEditSignal: widget.exitEditSignal,
                        onEditingChanged: _handleTvFieldEditingChanged,
                        onChanged: (_) {
                          _passwordEdited = true;
                          _verifiedAuthToken = null;
                        },
                        clampLeft: true,
                        onMoveUp: () => _moveTvGridRow(rows, passRow, 0, -1),
                        onMoveDown: () => _moveTvGridRow(rows, passRow, 0, 1),
                        onMoveRight: () =>
                            TvLinearFocusHelper.focusAndReveal(_tvPassVisNode),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TvFocusableSurface(
                      focusNode: _tvPassVisNode,
                      width: 52,
                      height: 58,
                      borderRadius: 14,
                      borderWidth: 2.2,
                      tooltip: _obscurePassword
                          ? l10n.showPassword
                          : l10n.hidePassword,
                      backgroundColor: const Color(0xFF0B1220),
                      focusedBackgroundColor: const Color(0xFF1A2B49),
                      borderColor: Colors.white.withValues(alpha: 0.16),
                      focusedBorderColor: AppTheme.focusRing,
                      onMoveUp: () => _moveTvGridRow(rows, passRow, 1, -1),
                      onMoveDown: () => _moveTvGridRow(rows, passRow, 1, 1),
                      onMoveLeft: () =>
                          TvLinearFocusHelper.focusAndReveal(_tvPassNode),
                      clampRight: true,
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                      builder: (context, focused) => Center(
                        child: Icon(
                          _obscurePassword
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                          color: focused ? AppTheme.focusRing : Colors.white70,
                        ),
                      ),
                    ),
                  ],
                ),
                if (showOtp) ...[
                  const SizedBox(height: 10),
                  TvEditableField(
                    controller: _otpCode,
                    focusNode: _otpFocusNode,
                    label: l10n.twoFactorCodeLabel,
                    hintText: l10n.twoFactorCodeHint,
                    icon: Icons.verified_user_outlined,
                    keyboardType: TextInputType.number,
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9\s]')),
                      LengthLimitingTextInputFormatter(8),
                    ],
                    editHint: editHint,
                    editingHint: editingHint,
                    exitEditSignal: widget.exitEditSignal,
                    onEditingChanged: _handleTvFieldEditingChanged,
                    clampLeft: true,
                    clampRight: true,
                    onMoveUp: () => _moveTvGridRow(rows, otpRow, 0, -1),
                    onMoveDown: () => _moveTvGridRow(rows, otpRow, 0, 1),
                  ),
                ],
                const SizedBox(height: 10),
                // Row 5: Allow self-signed TLS switch row
                TvFocusableSurface(
                  focusNode: _tvTlsNode,
                  height: 48,
                  borderRadius: 12,
                  borderWidth: 2.2,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  backgroundColor: const Color(0xFF0B1220),
                  focusedBackgroundColor: const Color(0xFF1A2B49),
                  borderColor: Colors.white.withValues(alpha: 0.14),
                  focusedBorderColor: AppTheme.focusRing,
                  onMoveUp: () => _moveTvGridRow(rows, tlsRow, 0, -1),
                  onMoveDown: () => _moveTvGridRow(rows, tlsRow, 0, 1),
                  clampLeft: true,
                  clampRight: true,
                  onPressed: () =>
                      setState(() => _allowInsecureTls = !_allowInsecureTls),
                  builder: (context, focused) => Row(
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        size: 18,
                        color: focused ? AppTheme.focusRing : Colors.white70,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          strings.allowInsecureTls,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IgnorePointer(
                        child: ExcludeFocus(
                          child: Switch(
                            value: _allowInsecureTls,
                            onChanged: (_) {},
                            activeThumbColor: AppTheme.focusRing,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                // Row 6: Advanced settings toggle
                TvFocusableSurface(
                  focusNode: _tvAdvNode,
                  height: 42,
                  borderRadius: 12,
                  borderWidth: 2,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  backgroundColor: Colors.white.withValues(alpha: 0.04),
                  focusedBackgroundColor: const Color(0xFF1A2B49),
                  borderColor: Colors.white.withValues(alpha: 0.12),
                  focusedBorderColor: AppTheme.focusRing,
                  onMoveUp: () => _moveTvGridRow(rows, advRow, 0, -1),
                  onMoveDown: () => _moveTvGridRow(rows, advRow, 0, 1),
                  clampLeft: true,
                  clampRight: true,
                  onPressed: () =>
                      setState(() => _showAdvanced = !_showAdvanced),
                  builder: (context, focused) => Row(
                    children: [
                      Icon(
                        _showAdvanced
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 20,
                        color: focused
                            ? AppTheme.focusRing
                            : const Color(0xFFCBD5E1),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.advancedRootPath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: focused
                                ? Colors.white
                                : const Color(0xFFCBD5E1),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_showAdvanced) ...[
                  const SizedBox(height: 10),
                  TvEditableField(
                    controller: _rootPath,
                    focusNode: _tvRootNode,
                    label: l10n.startingRootPath,
                    hintText: '/',
                    icon: Icons.folder_open_outlined,
                    editHint: editHint,
                    editingHint: editingHint,
                    exitEditSignal: widget.exitEditSignal,
                    onEditingChanged: _handleTvFieldEditingChanged,
                    clampLeft: true,
                    clampRight: true,
                    onMoveUp: () => _moveTvGridRow(rows, rootRow, 0, -1),
                    onMoveDown: () => _moveTvGridRow(rows, rootRow, 0, 1),
                  ),
                  if (showTotp) ...[
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: TvEditableField(
                            controller: _totpSecret,
                            focusNode: _tvTotpNode,
                            label: l10n.twoFactorTotpSecretLabel,
                            hintText: l10n.twoFactorTotpSecretHint,
                            icon: Icons.key_outlined,
                            obscureText: _obscureTotpSecret,
                            editHint: editHint,
                            editingHint: editingHint,
                            exitEditSignal: widget.exitEditSignal,
                            onEditingChanged: _handleTvFieldEditingChanged,
                            onChanged: (_) {
                              _totpEdited = true;
                              _verifiedAuthToken = null;
                            },
                            clampLeft: true,
                            onMoveUp: () =>
                                _moveTvGridRow(rows, totpRow, 0, -1),
                            onMoveDown: () =>
                                _moveTvGridRow(rows, totpRow, 0, 1),
                            onMoveRight: () =>
                                TvLinearFocusHelper.focusAndReveal(
                                  _tvTotpVisNode,
                                ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TvFocusableSurface(
                          focusNode: _tvTotpVisNode,
                          width: 52,
                          height: 58,
                          borderRadius: 14,
                          borderWidth: 2.2,
                          tooltip: _obscureTotpSecret
                              ? l10n.showPassword
                              : l10n.hidePassword,
                          backgroundColor: const Color(0xFF0B1220),
                          focusedBackgroundColor: const Color(0xFF1A2B49),
                          borderColor: Colors.white.withValues(alpha: 0.16),
                          focusedBorderColor: AppTheme.focusRing,
                          onMoveUp: () => _moveTvGridRow(rows, totpRow, 1, -1),
                          onMoveDown: () => _moveTvGridRow(rows, totpRow, 1, 1),
                          onMoveLeft: () =>
                              TvLinearFocusHelper.focusAndReveal(_tvTotpNode),
                          clampRight: true,
                          onPressed: () => setState(
                            () => _obscureTotpSecret = !_obscureTotpSecret,
                          ),
                          builder: (context, focused) => Center(
                            child: Icon(
                              _obscureTotpSecret
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 20,
                              color: focused
                                  ? AppTheme.focusRing
                                  : Colors.white70,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
        Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
        if (_testMessage != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color:
                  (_testSucceeded == true
                          ? const Color(0xFF14532D)
                          : const Color(0xFF7F1D1D))
                      .withValues(alpha: 0.48),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color:
                    (_testSucceeded == true
                            ? const Color(0xFF4ADE80)
                            : const Color(0xFFF87171))
                        .withValues(alpha: 0.6),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _testSucceeded == true
                      ? Icons.check_circle_outline_rounded
                      : Icons.error_outline_rounded,
                  size: 18,
                  color: _testSucceeded == true
                      ? const Color(0xFF86EFAC)
                      : const Color(0xFFFCA5A5),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _testMessage!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      height: 1.38,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        // Bottom Action Row: Cancel | Test Connection | Save (wraps cleanly at 1.5x scale)
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 10,
          runSpacing: 8,
          children: [
            if (widget.onCancel != null)
              TvFocusableSurface(
                focusNode: _tvCancelNode,
                enabled: !_busy,
                borderRadius: 12,
                borderWidth: 2.2,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                backgroundColor: Colors.white.withValues(alpha: 0.06),
                focusedBackgroundColor: Colors.white.withValues(alpha: 0.16),
                borderColor: Colors.white.withValues(alpha: 0.16),
                focusedBorderColor: Colors.white,
                onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                  e,
                  current: _tvCancelNode,
                  nodes: actionNodes,
                  onMoveUp: () => _moveTvGridRow(rows, actionsRow, 0, -1),
                  clampHorizontal: true,
                  clampDown: true,
                ),
                onPressed: _busy ? null : widget.onCancel,
                builder: (context, focused) => Text(
                  strings.cancel,
                  style: TextStyle(
                    color: focused ? Colors.white : const Color(0xFFCBD5E1),
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            TvFocusableSurface(
              focusNode: _tvTestNode,
              enabled: !_busy,
              borderRadius: 12,
              borderWidth: 2.2,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              backgroundColor: Colors.white.withValues(alpha: 0.08),
              focusedBackgroundColor: AppTheme.focusRing.withValues(
                alpha: 0.24,
              ),
              borderColor: Colors.white.withValues(alpha: 0.22),
              focusedBorderColor: Colors.white,
              onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                e,
                current: _tvTestNode,
                nodes: actionNodes,
                onMoveUp: () => _moveTvGridRow(
                  rows,
                  actionsRow,
                  actionNodes.indexOf(_tvTestNode),
                  -1,
                ),
                clampHorizontal: true,
                clampDown: true,
              ),
              onPressed: _busy ? null : () => unawaited(_testConnection()),
              builder: (context, focused) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_busy)
                    const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppTheme.focusRing,
                      ),
                    )
                  else
                    Icon(
                      Icons.wifi_tethering_rounded,
                      size: 18,
                      color: focused ? Colors.white : AppTheme.focusRing,
                    ),
                  const SizedBox(width: 8),
                  Text(
                    strings.testConnection,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            TvFocusableSurface(
              focusNode: _tvSaveNode,
              enabled: !_busy,
              borderRadius: 12,
              borderWidth: 2.2,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              backgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
              focusedBackgroundColor: AppTheme.focusRing,
              borderColor: AppTheme.focusRing.withValues(alpha: 0.72),
              focusedBorderColor: Colors.white,
              focusedGlow: true,
              onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
                e,
                current: _tvSaveNode,
                nodes: actionNodes,
                onMoveUp: () => _moveTvGridRow(
                  rows,
                  actionsRow,
                  actionNodes.indexOf(_tvSaveNode),
                  -1,
                ),
                clampHorizontal: true,
                clampDown: true,
              ),
              onPressed: _busy ? null : () => unawaited(_save()),
              builder: (context, focused) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_rounded,
                    size: 18,
                    color: focused ? const Color(0xFF07111F) : Colors.white,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    widget.saveLabel ?? strings.save,
                    style: TextStyle(
                      color: focused ? const Color(0xFF07111F) : Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    if (widget.tvMode) {
      return _buildTvForm(context, strings);
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final gap = widget.compact ? 6.0 : 12.0;
    final fieldPadding = widget.compact
        ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Field 0: Display Name (auto-filled from host if left blank)
        TextField(
          controller: _name,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            isDense: widget.compact,
            contentPadding: fieldPadding,
            labelText: strings.displayName,
            hintText: strings.autoFilledFromHostIf,
            prefixIcon: const Icon(Icons.label_outline_rounded, size: 19),
          ),
        ),
        SizedBox(height: gap),
        OrbisSegmentedPill<ServerType>(
          compact: widget.compact,
          selected: _type,
          options: const <OrbisSegmentOption<ServerType>>[
            OrbisSegmentOption<ServerType>(
              value: ServerType.openList,
              icon: Icons.cloud_outlined,
              label: 'OpenList',
            ),
            OrbisSegmentOption<ServerType>(
              value: ServerType.webDav,
              icon: Icons.dns_outlined,
              label: 'WebDAV',
            ),
          ],
          onChanged: (next) => setState(() {
            _type = next;
            _testMessage = null;
            _verifiedAuthToken = null;
            if (next != ServerType.openList) {
              _showOtpField = false;
            }
          }),
        ),
        const SizedBox(height: 6),
        Text(
          _type == ServerType.openList
              ? (strings.recommendedNativeServerSearchPagination)
              : (strings.universalCompatibleWithOpenlistDav),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        SizedBox(height: gap),
        // Field 1: Base URL
        TextField(
          controller: _baseUrl,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          onChanged: (_) => setState(() => _verifiedAuthToken = null),
          decoration: InputDecoration(
            isDense: widget.compact,
            contentPadding: fieldPadding,
            labelText: strings.baseUrl,
            hintText: _type == ServerType.openList
                ? 'https://nas.example.com/openlist'
                : 'https://nas.example.com/dav',
            prefixIcon: const Icon(Icons.link_rounded, size: 19),
          ),
        ),
        if (_type == ServerType.openList && _looksLikeWebDavUrl) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              avatar: Icon(
                Icons.auto_fix_high_rounded,
                size: 16,
                color: scheme.primary,
              ),
              label: Text(
                strings.detectedDavPathSwitchTo,
                style: theme.textTheme.labelMedium,
              ),
              onPressed: () {
                _otpCode.clear();
                setState(() {
                  _type = ServerType.webDav;
                  _showOtpField = false;
                  _verifiedAuthToken = null;
                  _testMessage = null;
                  _testSucceeded = null;
                });
              },
            ),
          ),
        ],
        SizedBox(height: gap),
        // Field 2: Username
        TextField(
          controller: _username,
          textInputAction: TextInputAction.next,
          onChanged: (_) => _verifiedAuthToken = null,
          decoration: InputDecoration(
            isDense: widget.compact,
            contentPadding: fieldPadding,
            labelText: strings.username,
            hintText: strings.optionalForPublicSites,
            prefixIcon: const Icon(Icons.person_outline_rounded, size: 19),
          ),
        ),
        SizedBox(height: gap),
        // Field 3: Password with visibility toggle
        TextField(
          controller: _password,
          obscureText: _obscurePassword,
          textInputAction: _showOtpField
              ? TextInputAction.next
              : TextInputAction.done,
          onChanged: (_) {
            _passwordEdited = true;
            _verifiedAuthToken = null;
          },
          onSubmitted: (_) => _busy ? null : unawaited(_save()),
          decoration: InputDecoration(
            isDense: widget.compact,
            contentPadding: fieldPadding,
            labelText: strings.password,
            prefixIcon: const Icon(Icons.lock_outline_rounded, size: 19),
            suffixIcon: IconButton(
              tooltip: _obscurePassword
                  ? (strings.showPassword)
                  : (strings.hidePassword),
              icon: Icon(
                _obscurePassword
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                size: 19,
              ),
              onPressed: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
            ),
          ),
        ),
        if (_type == ServerType.openList && _showOtpField) ...[
          SizedBox(height: gap),
          TextField(
            controller: _otpCode,
            focusNode: _otpFocusNode,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(RegExp(r'[0-9\s]')),
              LengthLimitingTextInputFormatter(8),
            ],
            onSubmitted: (_) => _busy ? null : unawaited(_testConnection()),
            decoration: InputDecoration(
              isDense: widget.compact,
              contentPadding: fieldPadding,
              labelText: strings.twoFactorCodeLabel,
              hintText: strings.twoFactorCodeHint,
              prefixIcon: const Icon(Icons.verified_user_outlined, size: 19),
            ),
          ),
        ],
        const SizedBox(height: 2),
        SwitchListTile(
          value: _allowInsecureTls,
          onChanged: (value) => setState(() => _allowInsecureTls = value),
          title: Text(strings.allowInsecureTls),
          dense: true,
          visualDensity: widget.compact
              ? VisualDensity.compact
              : VisualDensity.standard,
          contentPadding: EdgeInsets.zero,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
            icon: Icon(
              _showAdvanced
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              size: 18,
            ),
            label: Text(
              strings.advancedRootPath,
              style: theme.textTheme.labelMedium,
            ),
          ),
        ),
        if (_showAdvanced) ...[
          const SizedBox(height: 6),
          TextField(
            controller: _rootPath,
            decoration: InputDecoration(
              labelText: strings.startingRootPath,
              hintText: '/',
              prefixIcon: const Icon(Icons.folder_open_outlined, size: 19),
            ),
          ),
          if (_type == ServerType.openList) ...[
            SizedBox(height: gap),
            TextField(
              controller: _totpSecret,
              obscureText: _obscureTotpSecret,
              onChanged: (_) {
                _totpEdited = true;
                _verifiedAuthToken = null;
              },
              decoration: InputDecoration(
                isDense: widget.compact,
                contentPadding: fieldPadding,
                labelText: strings.twoFactorTotpSecretLabel,
                hintText: strings.twoFactorTotpSecretHint,
                prefixIcon: const Icon(Icons.key_outlined, size: 19),
                suffixIcon: IconButton(
                  tooltip: _obscureTotpSecret
                      ? strings.showPassword
                      : strings.hidePassword,
                  icon: Icon(
                    _obscureTotpSecret
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 19,
                  ),
                  onPressed: () =>
                      setState(() => _obscureTotpSecret = !_obscureTotpSecret),
                ),
              ),
            ),
          ],
        ],
        if (_testMessage != null) ...[
          const SizedBox(height: 10),
          Builder(
            builder: (context) {
              final successColor = theme.brightness == Brightness.dark
                  ? const Color(0xFF34D399)
                  : const Color(0xFF15803D);
              final statusColor = _testSucceeded == true
                  ? successColor
                  : scheme.error;
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  border: Border.all(
                    color: statusColor.withValues(alpha: 0.42),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _testSucceeded == true
                          ? Icons.check_circle_outline_rounded
                          : Icons.error_outline_rounded,
                      size: 18,
                      color: statusColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _testMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
        const SizedBox(height: 14),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            if (widget.onCancel != null)
              TextButton(
                onPressed: _busy ? null : widget.onCancel,
                child: Text(strings.cancel),
              ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _testConnection,
              icon: _busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.wifi_tethering_rounded, size: 17),
              label: Text(strings.testConnection),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.check_rounded, size: 17),
              label: Text(widget.saveLabel ?? strings.save),
            ),
          ],
        ),
      ],
    );
  }
}
