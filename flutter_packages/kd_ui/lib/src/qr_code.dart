import 'package:flutter/material.dart';
import 'package:qr/qr.dart';

/// Draws [data] as a QR code: black modules on a white tile with a quiet
/// zone, whatever the theme (scanners need dark-on-light contrast).
class KdQrCode extends StatelessWidget {
  const KdQrCode({super.key, required this.data, this.size = 220, this.semanticsLabel});

  final String data;

  /// Side length of the whole tile, quiet zone included.
  final double size;
  final String? semanticsLabel;

  /// Encodes [data] with medium error correction.
  static QrImage encode(String data) =>
      QrImage(QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M));

  @override
  Widget build(BuildContext context) {
    final image = encode(data);
    return Semantics(
      image: true,
      label: semanticsLabel,
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: EdgeInsets.all(size * 0.06),
            child: RepaintBoundary(child: CustomPaint(painter: _QrPainter(image))),
          ),
        ),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);

  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final cell = size.width / n;
    final paint = Paint()
      ..color = const Color(0xFF000000)
      ..isAntiAlias = false;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (!image.isDark(r, c)) continue;
        // Overlap by a hair so that no seams show between neighbouring modules.
        canvas.drawRect(Rect.fromLTWH(c * cell, r * cell, cell + 0.5, cell + 0.5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.image != image;
}
