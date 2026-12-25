import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';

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
  final FocusNode _tvCodeNode = FocusNode(debugLabel: 'tv-2fa-code');
  final FocusNode _tvCancelNode = FocusNode(debugLabel: 'tv-2fa-cancel');
  final FocusNode _tvVerifyNode = FocusNode(debugLabel: 'tv-2fa-verify');
  final ValueNotifier<int> _exitEditSignal = ValueNotifier<int>(0);
  bool _submitting = false;
  bool _tvEditing = false;
  DateTime? _lastEditExitAt;
  String? _errorText;

  @override
  void dispose() {
    _codeController.dispose();
    _tvCodeNode.dispose();
    _tvCancelNode.dispose();
    _tvVerifyNode.dispose();
    _exitEditSignal.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _codeController.text.replaceAll(RegExp(r'\s+'), '');
    final strings = ref.read(appLocalizationsProvider);
    if (code.isEmpty) {
      setState(() => _errorText = strings.twoFactorCodeHint);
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
      setState(() {
        _submitting = false;
        _errorText = isCoreErrorCode(error, CoreErrorCode.twoFactorRequired)
            ? strings.twoFactorInvalidCode
            : formatCoreError(error, strings, serverType: ServerType.openList);
      });
      // Re-focus the TV code input after error clears `_submitting` because
      // disabling all controls during submission drops active D-pad focus.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tvCodeNode.context != null) {
          TvLinearFocusHelper.focusAndReveal(_tvCodeNode);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);

    if (isTv) {
      final l10n = strings;
      final actions = <FocusNode>[_tvCancelNode, _tvVerifyNode];
      return Theme(
        data: AppTheme.dark(),
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            final now = DateTime.now();
            if (_tvEditing) {
              _lastEditExitAt = now;
              _exitEditSignal.value++;
              return;
            }
            if (_lastEditExitAt != null &&
                now.difference(_lastEditExitAt!) <
                    const Duration(milliseconds: 300)) {
              return;
            }
            Navigator.of(context).pop(false);
          },
          child: Dialog(
            backgroundColor: const Color(0xFF141B29),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: AppTheme.focusRing.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.verified_user_outlined,
                            size: 20,
                            color: AppTheme.focusRing,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            l10n.twoFactorRequiredTitle,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      l10n.twoFactorEnterCodePrompt(widget.siteName),
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 13.5,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TvEditableField(
                      controller: _codeController,
                      focusNode: _tvCodeNode,
                      autofocus: true,
                      enabled: !_submitting,
                      label: l10n.twoFactorCodeLabel,
                      hintText: l10n.twoFactorCodeHint,
                      icon: Icons.pin_outlined,
                      keyboardType: TextInputType.number,
                      inputFormatters: <TextInputFormatter>[
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9\s]')),
                        LengthLimitingTextInputFormatter(8),
                      ],
                      editHint: l10n.tvPressOkToEdit,
                      editingHint: l10n.tvPressBackWhenDone,
                      exitEditSignal: _exitEditSignal,
                      onEditingChanged: (editing) {
                        if (!editing && _tvEditing) {
                          _lastEditExitAt = DateTime.now();
                        }
                        if (mounted && _tvEditing != editing) {
                          setState(() => _tvEditing = editing);
                        }
                      },
                      clampUp: true,
                      clampLeft: true,
                      clampRight: true,
                      onMoveDown: () =>
                          TvLinearFocusHelper.focusAndReveal(_tvVerifyNode),
                    ),
                    if (_errorText != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF7F1D1D)
                              .withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: const Color(0xFFF87171)
                                .withValues(alpha: 0.55),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.error_outline_rounded,
                              size: 17,
                              color: Color(0xFFFCA5A5),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _errorText!,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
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
                        Flexible(
                          child: TvFocusableSurface(
                            focusNode: _tvCancelNode,
                            enabled: !_submitting,
                            height: 42,
                            borderRadius: 12,
                            borderWidth: 2,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            backgroundColor: Colors.white.withValues(
                              alpha: 0.06,
                            ),
                            focusedBackgroundColor: Colors.white.withValues(
                              alpha: 0.16,
                            ),
                            borderColor: Colors.white.withValues(alpha: 0.14),
                            focusedBorderColor: Colors.white,
                            onDirectionalKey: (e) =>
                                TvLinearFocusHelper.handleRowKey(
                                  e,
                                  current: _tvCancelNode,
                                  nodes: actions,
                                  onMoveUp: () =>
                                      TvLinearFocusHelper.focusAndReveal(
                                        _tvCodeNode,
                                      ),
                                  clampHorizontal: true,
                                  clampDown: true,
                                ),
                            onPressed: _submitting
                                ? null
                                : () => Navigator.of(context).pop(false),
                            builder: (_, focused) => Center(
                              widthFactor: 1,
                              child: Text(
                                strings.cancel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: focused
                                      ? Colors.white
                                      : const Color(0xFFCBD5E1),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: TvFocusableSurface(
                            focusNode: _tvVerifyNode,
                            enabled: !_submitting,
                            height: 42,
                            borderRadius: 12,
                            borderWidth: 2,
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            backgroundColor: AppTheme.focusRing.withValues(
                              alpha: 0.28,
                            ),
                            focusedBackgroundColor: AppTheme.focusRing,
                            borderColor: AppTheme.focusRing.withValues(
                              alpha: 0.72,
                            ),
                            focusedBorderColor: Colors.white,
                            focusedGlow: true,
                            onDirectionalKey: (e) =>
                                TvLinearFocusHelper.handleRowKey(
                                  e,
                                  current: _tvVerifyNode,
                                  nodes: actions,
                                  onMoveUp: () =>
                                      TvLinearFocusHelper.focusAndReveal(
                                        _tvCodeNode,
                                      ),
                                  clampHorizontal: true,
                                  clampDown: true,
                                ),
                            onPressed: _submitting
                                ? null
                                : () => unawaited(_submit()),
                            builder: (_, focused) => Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_submitting)
                                  const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                else
                                  Icon(
                                    Icons.check_rounded,
                                    size: 17,
                                    color: focused
                                        ? const Color(0xFF07111F)
                                        : Colors.white,
                                  ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    _submitting
                                        ? l10n.twoFactorVerifying
                                        : l10n.twoFactorVerify,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: focused
                                          ? const Color(0xFF07111F)
                                          : Colors.white,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return OrbisFrostedDialog(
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
                    strings.twoFactorRequiredTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              strings.twoFactorEnterCodePrompt(widget.siteName),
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
                labelText: strings.twoFactorCodeLabel,
                hintText: strings.twoFactorCodeHint,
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
                        ? strings.twoFactorVerifying
                        : strings.twoFactorVerify,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
