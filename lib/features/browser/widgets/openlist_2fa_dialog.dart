import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/src/rust/models.dart';

/// Frosted 6-digit TOTP verification dialog for OpenList 2FA accounts.
///
/// Submits directly via [ServerListNotifier.submitTwoFactorCode] so invalid or
/// expired codes display inline feedback without dismissing the dialog, while
/// successful verification persists the newly minted JWT into the OS Keychain.
class OpenList2faDialog extends ConsumerStatefulWidget {
  /// Creates the 2FA verification dialog.
  const OpenList2faDialog({
    required this.serverId,
    required this.siteName,
    super.key,
  });

  /// Target OpenList server ID.
  final String serverId;

  /// Human-readable site display name shown in the prompt.
  final String siteName;

  /// Opens the dialog and returns `true` when 2FA succeeded.
  static Future<bool> show(
    BuildContext context, {
    required String serverId,
    required String siteName,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.42),
      builder: (_) => OpenList2faDialog(serverId: serverId, siteName: siteName),
    );
    return result == true;
  }

  @override
  ConsumerState<OpenList2faDialog> createState() => _OpenList2faDialogState();
}

class _OpenList2faDialogState extends ConsumerState<OpenList2faDialog> {
  final TextEditingController _codeController = TextEditingController();
  bool _submitting = false;
  String? _errorText;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _codeController.text.replaceAll(RegExp(r'\s+'), '');
    final strings = ref.read(appStringsProvider);
    if (code.isEmpty) {
      setState(() => _errorText = strings.l10n.twoFactorCodeHint);
      return;
    }
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      await ref
          .read(serverListProvider.notifier)
          .submitTwoFactorCode(serverId: widget.serverId, otpCode: code);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      final raw = error.toString();
      setState(() {
        _submitting = false;
        _errorText = raw.contains('[TWO_FACTOR_REQUIRED]')
            ? strings.l10n.twoFactorInvalidCode
            : formatCoreError(error, strings, serverType: ServerType.openList);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final theme = isTv ? AppTheme.dark() : Theme.of(context);
    final scheme = theme.colorScheme;

    final dialog = OrbisFrostedDialog(
      maxWidth: 420,
      padding: const EdgeInsets.all(22),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    Icons.verified_user_outlined,
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    strings.l10n.twoFactorRequiredTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              strings.l10n.twoFactorEnterCodePrompt(widget.siteName),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _codeController,
              autofocus: true,
              enabled: !_submitting,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.allow(RegExp(r'[0-9\s]')),
                LengthLimitingTextInputFormatter(8),
              ],
              decoration: InputDecoration(
                labelText: strings.l10n.twoFactorCodeLabel,
                hintText: strings.l10n.twoFactorCodeHint,
                prefixIcon: const Icon(Icons.pin_outlined, size: 19),
              ),
              onSubmitted: (_) => _submitting ? null : unawaited(_submit()),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(false),
                  child: Text(strings.cancel),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _submitting ? null : () => unawaited(_submit()),
                  icon: _submitting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.check_rounded, size: 17),
                  label: Text(
                    _submitting
                        ? strings.l10n.twoFactorVerifying
                        : strings.l10n.twoFactorVerify,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return isTv ? Theme(data: theme, child: dialog) : dialog;
  }
}
