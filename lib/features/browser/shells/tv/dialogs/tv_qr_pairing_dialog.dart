import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Interactive LAN QR Pairing dialog displayed on Android TV.
class TvQrPairingDialog extends StatefulWidget {
  /// Creates the pairing dialog.
  const TvQrPairingDialog({
    required this.pairingUrl,
    required this.pin,
    this.l10n,
    this.pollPairedServer,
    super.key,
  });

  /// Ephemeral LAN URL hosted by Rust `PairingServer`.
  final String pairingUrl;

  /// One-time 6-digit PIN verified by `PairingServer`.
  final String pin;

  /// Optional explicit localizations bundle (falls back to `context.l10n`).
  final AppLocalizations? l10n;

  /// Optional poller returning the newly pushed site so the dialog closes
  /// automatically once pairing completes on the phone.
  final Future<ServerConfig?> Function()? pollPairedServer;

  @override
  State<TvQrPairingDialog> createState() => _TvQrPairingDialogState();
}

class _TvQrPairingDialogState extends State<TvQrPairingDialog> {
  final FocusNode _closeNode = FocusNode(debugLabel: 'tv-qr-close');
  Timer? _pollTimer;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _closeNode.context != null) {
        _closeNode.requestFocus();
      }
    });
    final poller = widget.pollPairedServer;
    if (poller != null) {
      _pollTimer = Timer.periodic(const Duration(milliseconds: 800), (_) {
        unawaited(_pollOnce(poller));
      });
    }
  }

  Future<void> _pollOnce(Future<ServerConfig?> Function() poller) async {
    if (!mounted || _polling) return;
    _polling = true;
    try {
      final paired = await poller();
      if (mounted && paired != null) {
        _pollTimer?.cancel();
        Navigator.of(context).pop(paired);
      }
    } catch (err) {
      debugPrint('TV pairing poll transient error: $err');
    } finally {
      _polling = false;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _closeNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n ?? context.l10n;
    final pin = widget.pin;
    final pairingUrl = widget.pairingUrl;
    final theme = AppTheme.dark();
    final formattedPin = pin.length == 6
        ? '${pin.substring(0, 3)} ${pin.substring(3)}'
        : pin;
    return Theme(
      data: theme,
      child: AlertDialog(
        backgroundColor: TvPalette.dialogSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        title: Row(
          children: [
            const Icon(
              Icons.qr_code_scanner_rounded,
              color: AppTheme.focusRing,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.scanToPairWithPhone,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Row(
            children: [
              ScannableQrCode(data: pairingUrl, size: 164),
              const SizedBox(width: 22),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.msg1ConnectPhoneToThe,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: CinemaPalette.textSecondary,
                        height: 1.55,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.oneTimePin,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: CinemaPalette.textSecondary,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      formattedPin,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        color: AppTheme.focusRing,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 4,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      pairingUrl,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: TvPalette.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TvFocusableSurface(
            focusNode: _closeNode,
            autofocus: true,
            height: 42,
            borderRadius: 12,
            borderWidth: 2,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            backgroundColor: AppTheme.focusRing.withValues(alpha: 0.24),
            focusedBackgroundColor: AppTheme.focusRing,
            borderColor: AppTheme.focusRing.withValues(alpha: 0.65),
            focusedBorderColor: Colors.white,
            clampUp: true,
            clampDown: true,
            clampLeft: true,
            clampRight: true,
            onPressed: () => Navigator.of(context).pop(),
            builder: (_, focused) => Center(
              child: Text(
                l10n.close,
                style: TextStyle(
                  color: focused ? TvPalette.canvas : Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
