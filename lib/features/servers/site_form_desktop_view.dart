import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Desktop and Mobile presentation view for [SiteConnectionForm].
class SiteFormDesktopView extends StatelessWidget {
  /// Creates the desktop/mobile site connection form view.
  const SiteFormDesktopView({
    required this.strings,
    required this.nameController,
    required this.baseUrlController,
    required this.usernameController,
    required this.passwordController,
    required this.rootPathController,
    required this.otpCodeController,
    required this.totpSecretController,
    required this.otpFocusNode,
    required this.serverType,
    required this.allowInsecureTls,
    required this.obscurePassword,
    required this.obscureTotpSecret,
    required this.showAdvanced,
    required this.showOtpField,
    required this.looksLikeWebDavUrl,
    required this.busy,
    required this.testSucceeded,
    required this.testMessage,
    required this.compact,
    required this.saveLabel,
    required this.onServerTypeChanged,
    required this.onSwitchToWebDav,
    required this.onBaseUrlChanged,
    required this.onUsernameChanged,
    required this.onPasswordChanged,
    required this.onTogglePasswordVisibility,
    required this.onAllowInsecureTlsChanged,
    required this.onToggleAdvanced,
    required this.onTotpChanged,
    required this.onToggleTotpVisibility,
    required this.onCancel,
    required this.onTestConnection,
    required this.onSave,
    super.key,
  });

  final AppLocalizations strings;
  final TextEditingController nameController;
  final TextEditingController baseUrlController;
  final TextEditingController usernameController;
  final TextEditingController passwordController;
  final TextEditingController rootPathController;
  final TextEditingController otpCodeController;
  final TextEditingController totpSecretController;
  final FocusNode otpFocusNode;
  final ServerType serverType;
  final bool allowInsecureTls;
  final bool obscurePassword;
  final bool obscureTotpSecret;
  final bool showAdvanced;
  final bool showOtpField;
  final bool looksLikeWebDavUrl;
  final bool busy;
  final bool? testSucceeded;
  final String? testMessage;
  final bool compact;
  final String? saveLabel;
  final ValueChanged<ServerType> onServerTypeChanged;
  final VoidCallback onSwitchToWebDav;
  final VoidCallback onBaseUrlChanged;
  final VoidCallback onUsernameChanged;
  final VoidCallback onPasswordChanged;
  final VoidCallback onTogglePasswordVisibility;
  final ValueChanged<bool> onAllowInsecureTlsChanged;
  final VoidCallback onToggleAdvanced;
  final VoidCallback onTotpChanged;
  final VoidCallback onToggleTotpVisibility;
  final VoidCallback? onCancel;
  final VoidCallback onTestConnection;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final gap = compact ? 6.0 : 12.0;
    final fieldPadding = compact
        ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ..._buildProtocolSection(
          theme: theme,
          scheme: scheme,
          gap: gap,
          fieldPadding: fieldPadding,
        ),
        SizedBox(height: gap),
        ..._buildCredentialsSection(gap: gap, fieldPadding: fieldPadding),
        const SizedBox(height: 2),
        ..._buildAdvancedSection(
          theme: theme,
          gap: gap,
          fieldPadding: fieldPadding,
        ),
        if (testMessage != null) ...[
          const SizedBox(height: 10),
          _buildTestBanner(theme, scheme),
        ],
        const SizedBox(height: 14),
        _buildActions(),
      ],
    );
  }

  List<Widget> _buildProtocolSection({
    required ThemeData theme,
    required ColorScheme scheme,
    required double gap,
    required EdgeInsetsGeometry? fieldPadding,
  }) {
    return <Widget>[
      TextField(
        controller: nameController,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          isDense: compact,
          contentPadding: fieldPadding,
          labelText: strings.displayName,
          hintText: strings.autoFilledFromHostIf,
          prefixIcon: const Icon(Icons.label_outline_rounded, size: 19),
        ),
      ),
      SizedBox(height: gap),
      OrbisSegmentedPill<ServerType>(
        compact: compact,
        selected: serverType,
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
        onChanged: onServerTypeChanged,
      ),
      const SizedBox(height: 6),
      Text(
        serverType == ServerType.openList
            ? strings.recommendedNativeServerSearchPagination
            : strings.universalCompatibleWithOpenlistDav,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      SizedBox(height: gap),
      TextField(
        controller: baseUrlController,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        onChanged: (_) => onBaseUrlChanged(),
        decoration: InputDecoration(
          isDense: compact,
          contentPadding: fieldPadding,
          labelText: strings.baseUrl,
          hintText: serverType == ServerType.openList
              ? 'https://nas.example.com/openlist'
              : 'https://nas.example.com/dav',
          prefixIcon: const Icon(Icons.link_rounded, size: 19),
        ),
      ),
      if (serverType == ServerType.openList && looksLikeWebDavUrl) ...[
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
            onPressed: onSwitchToWebDav,
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildCredentialsSection({
    required double gap,
    required EdgeInsetsGeometry? fieldPadding,
  }) {
    return <Widget>[
      TextField(
        controller: usernameController,
        textInputAction: TextInputAction.next,
        onChanged: (_) => onUsernameChanged(),
        decoration: InputDecoration(
          isDense: compact,
          contentPadding: fieldPadding,
          labelText: strings.username,
          hintText: strings.optionalForPublicSites,
          prefixIcon: const Icon(Icons.person_outline_rounded, size: 19),
        ),
      ),
      SizedBox(height: gap),
      TextField(
        controller: passwordController,
        obscureText: obscurePassword,
        textInputAction: showOtpField
            ? TextInputAction.next
            : TextInputAction.done,
        onChanged: (_) => onPasswordChanged(),
        onSubmitted: (_) {
          if (!busy) onSave();
        },
        decoration: InputDecoration(
          isDense: compact,
          contentPadding: fieldPadding,
          labelText: strings.password,
          prefixIcon: const Icon(Icons.lock_outline_rounded, size: 19),
          suffixIcon: IconButton(
            tooltip: obscurePassword
                ? strings.showPassword
                : strings.hidePassword,
            icon: Icon(
              obscurePassword
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: 19,
            ),
            onPressed: onTogglePasswordVisibility,
          ),
        ),
      ),
      if (serverType == ServerType.openList && showOtpField) ...[
        SizedBox(height: gap),
        TextField(
          controller: otpCodeController,
          focusNode: otpFocusNode,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.allow(RegExp(r'[0-9\s]')),
            LengthLimitingTextInputFormatter(8),
          ],
          onSubmitted: (_) {
            if (!busy) onTestConnection();
          },
          decoration: InputDecoration(
            isDense: compact,
            contentPadding: fieldPadding,
            labelText: strings.twoFactorCodeLabel,
            hintText: strings.twoFactorCodeHint,
            prefixIcon: const Icon(Icons.verified_user_outlined, size: 19),
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildAdvancedSection({
    required ThemeData theme,
    required double gap,
    required EdgeInsetsGeometry? fieldPadding,
  }) {
    return <Widget>[
      SwitchListTile(
        value: allowInsecureTls,
        onChanged: onAllowInsecureTlsChanged,
        title: Text(strings.allowInsecureTls),
        dense: true,
        visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
        contentPadding: EdgeInsets.zero,
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            visualDensity: VisualDensity.compact,
          ),
          onPressed: onToggleAdvanced,
          icon: Icon(
            showAdvanced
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
      if (showAdvanced) ...[
        const SizedBox(height: 6),
        TextField(
          controller: rootPathController,
          decoration: InputDecoration(
            labelText: strings.startingRootPath,
            hintText: '/',
            prefixIcon: const Icon(Icons.folder_open_outlined, size: 19),
          ),
        ),
        if (serverType == ServerType.openList) ...[
          SizedBox(height: gap),
          TextField(
            controller: totpSecretController,
            obscureText: obscureTotpSecret,
            onChanged: (_) => onTotpChanged(),
            decoration: InputDecoration(
              isDense: compact,
              contentPadding: fieldPadding,
              labelText: strings.twoFactorTotpSecretLabel,
              hintText: strings.twoFactorTotpSecretHint,
              prefixIcon: const Icon(Icons.key_outlined, size: 19),
              suffixIcon: IconButton(
                tooltip: obscureTotpSecret
                    ? strings.showPassword
                    : strings.hidePassword,
                icon: Icon(
                  obscureTotpSecret
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 19,
                ),
                onPressed: onToggleTotpVisibility,
              ),
            ),
          ),
        ],
      ],
    ];
  }

  Widget _buildTestBanner(ThemeData theme, ColorScheme scheme) {
    final successColor = theme.brightness == Brightness.dark
        ? OrbisPalettes.successDark
        : OrbisPalettes.successLight;
    final statusColor = testSucceeded == true ? successColor : scheme.error;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: statusColor.withValues(alpha: 0.42)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            testSucceeded == true
                ? Icons.check_circle_outline_rounded
                : Icons.error_outline_rounded,
            size: 18,
            color: statusColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              testMessage!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActions() {
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: [
        if (onCancel != null)
          TextButton(
            onPressed: busy ? null : onCancel,
            child: Text(strings.cancel),
          ),
        OutlinedButton.icon(
          onPressed: busy ? null : onTestConnection,
          icon: busy
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.wifi_tethering_rounded, size: 17),
          label: Text(strings.testConnection),
        ),
        FilledButton.icon(
          onPressed: busy ? null : onSave,
          icon: const Icon(Icons.check_rounded, size: 17),
          label: Text(saveLabel ?? strings.save),
        ),
      ],
    );
  }
}
