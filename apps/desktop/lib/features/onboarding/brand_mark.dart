import 'package:flutter/widgets.dart';

import 'brand_mark_pixels.dart';

/// The brand mark: the app icon drawn as pixel bricks on a rounded plate.
///
/// It is the same picture as the launcher icon, so it keeps its own colours in
/// the light and the dark theme. The plate fades from the top colour to the
/// bottom colour of the icon.
///
/// It is drawn in a layer of its own: the picture is a few hundred bricks and
/// never changes, so a repaint of the page around it keeps the layer.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: size,
          child: CustomPaint(painter: _BrandMarkPainter(MediaQuery.devicePixelRatioOf(context))),
        ),
      ),
    );
  }
}

/// Corner radius of the plate, as a share of its side.
const double _plateRadius = 0.225;

const LinearGradient _plateGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(kBrandPixelPlateTop), Color(kBrandPixelPlateBottom)],
);

class _BrandMarkPainter extends CustomPainter {
  const _BrandMarkPainter(this.pixelRatio);

  final double pixelRatio;

  /// The grid to draw and the whole number of device pixels per cell: the most
  /// detailed grid that still fills 85% of the side with cells of at least two
  /// pixels, otherwise the one that fills the most.
  static (List<String>, int) _layout(double device) {
    (List<String>, int)? fitting;
    (List<String>, int)? widest;
    var widestSpan = 0;
    for (final grid in kBrandPixelGrids) {
      final cell = (device / grid.length).floor();
      if (cell < 1) continue;
      final span = cell * grid.length;
      if (cell >= 2 && span >= device * 0.85) fitting = (grid, cell);
      if (span >= widestSpan) {
        widest = (grid, cell);
        widestSpan = span;
      }
    }
    return fitting ?? widest ?? (kBrandPixelGrids.first, 1);
  }

  @override
  void paint(Canvas canvas, Size size) {
    // The first and last pixel rows get exactly the two stops, like the exported
    // icons, so the gradient spans the centres of those rows.
    final edge = 0.5 / pixelRatio;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(size.width * _plateRadius)),
      Paint()
        ..shader = _plateGradient.createShader(
          Rect.fromLTRB(0, edge, size.width, size.height - edge),
        ),
    );

    // Every cell is a whole number of device pixels wide and drawn without
    // anti-aliasing, so the edges stay sharp and neighbours leave no seam.
    final device = size.width * pixelRatio;
    final (grid, cell) = _layout(device);
    final n = grid.length;
    final inset = (device - n * cell) / 2 / pixelRatio;
    final step = cell / pixelRatio;

    final paint = Paint()..isAntiAlias = false;
    for (var y = 0; y < n; y++) {
      final row = grid[y];
      var x = 0;
      while (x < n) {
        var end = x + 1;
        while (end < n && row[end] == row[x]) {
          end++;
        }
        final color = kBrandPixelColors[row[x]];
        if (color != null) {
          paint.color = Color(color);
          canvas.drawRect(
            Rect.fromLTWH(inset + x * step, inset + y * step, (end - x) * step, step),
            paint,
          );
        }
        x = end;
      }
    }
  }

  @override
  bool shouldRepaint(_BrandMarkPainter old) => old.pixelRatio != pixelRatio;
}
