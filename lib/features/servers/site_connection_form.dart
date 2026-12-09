import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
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
  final FocusNode _otpFocusNode = FocusNode(debugLabel: 'site-form-otp');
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
    if (existing != null) {
      if (existing.password.isEmpty) {
        unawaited(_hydratePasswordFromVault(existing.id));
      }
      if (existing.serverType == ServerType.openList) {
        unawaited(_hydrateTotpFromVault(existing.id));
      }
    }
  }

  Future<void> _hydratePasswordFromVault(String serverId) async {
    final secret = await ref.read(secretStoreProvider).readPassword(serverId);
    if (!mounted || _passwordEdited || secret == null || secret.isEmpty) return;
    _password.text = secret;
  }

  Future<void> _hydrateTotpFromVault(String serverId) async {
    final totp = await ref.read(secretStoreProvider).readTotpSecret(serverId);
    if (!mounted || _totpEdited || totp == null || totp.isEmpty) return;
    setState(() {
      _totpSecret.text = totp;
      _showAdvanced = true;
    });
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
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    return 'http://$trimmed';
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
    if (existing != null && !_passwordEdited && pwd.isEmpty) {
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

  String _friendlyError(Object error, AppStrings strings) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (raw.contains('[TWO_FACTOR_REQUIRED]')) {
      return _otpCode.text.trim().isNotEmpty
          ? strings.l10n.twoFactorInvalidCode
          : strings.l10n.twoFactorFormPrompt;
    }
    if (lower.contains('401') ||
        lower.contains('unauthorized') ||
        lower.contains('auth')) {
      return strings.l10n.authenticationFailedCheckUsernameAnd;
    }
    if (lower.contains('404') || lower.contains('not_found')) {
      return strings.l10n.endpointReturned404VerifySubpath;
    }
    if (lower.contains('certificate') ||
        lower.contains('tls') ||
        lower.contains('ssl') ||
        lower.contains('handshake')) {
      return strings.l10n.tlsHandshakeFailedEnableAllow;
    }
    if (lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('connection refused') ||
        lower.contains('dns')) {
      return strings.l10n.couldNotReachServerCheck;
    }
    return raw;
  }

  Future<void> _testConnection() async {
    final strings = ref.read(appStringsProvider);
    if (_baseUrl.text.trim().isEmpty) {
      setState(() {
        _testSucceeded = false;
        _testMessage = strings.l10n.pleaseEnterAServerUrl;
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
        if (strings.isZh) {
          final features = <String>[
            if (caps.supportsServerSearch) '服务端搜索',
            if (caps.supportsThumbnails) '缩略图',
            if (caps.supportsPagination) '分页',
          ];
          final suffix = features.isEmpty
              ? '通用 WebDAV 就绪'
              : '支持${features.join(' / ')}';
          _testMessage = '连接成功（$ms ms）· $suffix';
        } else {
          _testMessage =
              'Connected ($ms ms) · Search: ${caps.supportsServerSearch ? 'yes' : 'no'}, '
              'thumbnails: ${caps.supportsThumbnails ? 'yes' : 'no'}';
        }
      });
    } catch (error) {
      if (!mounted) return;
      final needs2fa = error.toString().contains('[TWO_FACTOR_REQUIRED]');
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
          if (mounted) _otpFocusNode.requestFocus();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final strings = ref.read(appStringsProvider);
    if (_baseUrl.text.trim().isEmpty) {
      setState(() {
        _testSucceeded = false;
        _testMessage = strings.l10n.serverUrlIsRequired;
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
      final stored = await ref
          .read(serverListProvider.notifier)
          .save(
            config,
            authToken: authToken,
            totpSecret: _totpEdited || cleanTotp.isNotEmpty ? cleanTotp : null,
            clearTotpSecret: _totpEdited && cleanTotp.isEmpty,
          );
      if (!mounted) return;
      setState(() => _busy = false);
      widget.onSaved(stored);
    } catch (error) {
      if (!mounted) return;
      final needs2fa = error.toString().contains('[TWO_FACTOR_REQUIRED]');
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
          if (mounted) _otpFocusNode.requestFocus();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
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
            hintText: strings.l10n.autoFilledFromHostIf,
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
              ? (strings.l10n.recommendedNativeServerSearchPagination)
              : (strings.l10n.universalCompatibleWithOpenlistDav),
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
                strings.l10n.detectedDavPathSwitchTo,
                style: theme.textTheme.labelMedium,
              ),
              onPressed: () => setState(() => _type = ServerType.webDav),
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
            hintText: strings.l10n.optionalForPublicSites,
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
                  ? (strings.l10n.showPassword)
                  : (strings.l10n.hidePassword),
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
              labelText: strings.l10n.twoFactorCodeLabel,
              hintText: strings.l10n.twoFactorCodeHint,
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
              strings.l10n.advancedRootPath,
              style: theme.textTheme.labelMedium,
            ),
          ),
        ),
        if (_showAdvanced) ...[
          const SizedBox(height: 6),
          TextField(
            controller: _rootPath,
            decoration: InputDecoration(
              labelText: strings.l10n.startingRootPath,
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
                labelText: strings.l10n.twoFactorTotpSecretLabel,
                hintText: strings.l10n.twoFactorTotpSecretHint,
                prefixIcon: const Icon(Icons.key_outlined, size: 19),
                suffixIcon: IconButton(
                  tooltip: _obscureTotpSecret
                      ? strings.l10n.showPassword
                      : strings.l10n.hidePassword,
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
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: (_testSucceeded == true ? Colors.green : scheme.error)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(
                color: (_testSucceeded == true ? Colors.green : scheme.error)
                    .withValues(alpha: 0.35),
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
                  color: _testSucceeded == true ? Colors.green : scheme.error,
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
