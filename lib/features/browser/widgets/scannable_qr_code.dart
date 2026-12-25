import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:qr/qr.dart';

/// Renders a real ISO 18004 scannable QR code using `package:qr` with proper
/// quiet zone so mobile cameras scan TV LAN pairing links reliably.
class ScannableQrCode extends StatelessWidget {
  /// Creates the scannable QR widget.
  const ScannableQrCode({
    required this.data,
    this.size = 168,
    this.foregroundColor = TvPalette.canvas,
    this.backgroundColor = Colors.white,
    this.semanticLabel,
    super.key,
  });

  /// Payload encoded into the QR matrix.
  final String data;

  /// Square visual dimension in logical pixels.
  final double size;

  /// Dark module color.
  final Color foregroundColor;

  /// Quiet-zone background color.
  final Color backgroundColor;

  /// Optional accessible label for screen readers.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final qrCode = QrCode(
      payload: QrPayload.fromString(data),
      errorCorrectLevel: QrErrorCorrectLevel.medium,
    );
    final qrImage = QrImage(qrCode);
    return Semantics(
      image: true,
      label: semanticLabel ?? context.l10n.qrCodeSemanticLabel,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(16),
        ),
        child: CustomPaint(
          size: Size.square(size),
          painter: _IsoQrPainter(qrImage, foregroundColor),
        ),
      ),
    );
  }
}

class _IsoQrPainter extends CustomPainter {
  _IsoQrPainter(this.qrImage, this.color);

  final QrImage qrImage;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final count = qrImage.moduleCount;
    if (count <= 0) return;
    final moduleSize = size.width / count;
    final paint = Paint()
      ..color = color
      ..isAntiAlias = false;

    for (var row = 0; row < count; row++) {
      for (var col = 0; col < count; col++) {
        if (qrImage.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH(
              col * moduleSize,
              row * moduleSize,
              moduleSize + 0.25,
              moduleSize + 0.25,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _IsoQrPainter oldDelegate) =>
      oldDelegate.qrImage != qrImage || oldDelegate.color != color;
}
