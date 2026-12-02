import 'dart:math' as math;
import 'dart:ui';

import 'package:kd_bridge/kd_bridge.dart';

/// One display of the other computer and where it sits in the combined picture.
class DisplayTile {
  const DisplayTile(this.display, this.rect);

  final RemoteDisplay display;

  /// Position and size in the units of [TiledLayout.size].
  final Rect rect;

  /// Pixels of the display per unit of the combined picture.
  double get pixelsPerUnit => rect.width <= 0 ? 1 : display.width / rect.width;
}

/// The displays of the other computer put together the way they are arranged
/// there, for showing all of them in one window.
///
/// Positions come from the host's arrangement. Where the host gave a position
/// in logical points (macOS with mixed scaling), those points and the logical
/// size of each display are used, so that a Retina display next to a plain one
/// keeps its real proportions; otherwise the pixel positions and sizes are.
/// A host that reports no usable arrangement (all displays at the same spot)
/// gets its displays in a row, in list order.
class TiledLayout {
  TiledLayout._(this.tiles, this.size);

  factory TiledLayout.of(List<RemoteDisplay> displays) {
    final logical =
        displays.isNotEmpty && displays.every((d) => d.logicalX != null && d.logicalY != null);
    var rects = [
      for (final d in displays)
        logical
            ? Rect.fromLTWH(
                d.logicalX!,
                d.logicalY!,
                d.width / _scaleOf(d),
                d.height / _scaleOf(d),
              )
            : Rect.fromLTWH(
                d.x.toDouble(),
                d.y.toDouble(),
                d.width.toDouble(),
                d.height.toDouble(),
              ),
    ];
    if (_overlap(rects)) {
      // No arrangement to go by: a row, as wide as the displays are.
      var left = 0.0;
      rects = [
        for (final d in displays)
          () {
            final w = logical ? d.width / _scaleOf(d) : d.width.toDouble();
            final h = logical ? d.height / _scaleOf(d) : d.height.toDouble();
            final r = Rect.fromLTWH(left, 0, w, h);
            left += w;
            return r;
          }(),
      ];
    }
    if (rects.isEmpty) return TiledLayout._(const [], Size.zero);
    final bounds = rects.reduce((a, b) => a.expandToInclude(b));
    final origin = bounds.topLeft;
    return TiledLayout._([
      for (var i = 0; i < displays.length; i++) DisplayTile(displays[i], rects[i].shift(-origin)),
    ], bounds.size);
  }

  static double _scaleOf(RemoteDisplay d) => d.scale > 0 ? d.scale : 1;

  static bool _overlap(List<Rect> rects) {
    for (var i = 0; i < rects.length; i++) {
      for (var j = i + 1; j < rects.length; j++) {
        final cut = rects[i].intersect(rects[j]);
        if (cut.width > 0.5 && cut.height > 0.5) return true;
      }
    }
    return false;
  }

  final List<DisplayTile> tiles;

  /// Size of the whole picture, in the same units as the tiles.
  final Size size;

  /// The display under [point] (the nearest one when the point is in a gap or
  /// outside), and the pointer position in that display's own pixels.
  ({RemoteDisplay display, Offset position})? route(Offset point) {
    if (tiles.isEmpty) return null;
    DisplayTile? best;
    var bestDistance = double.infinity;
    for (final tile in tiles) {
      final d = _distance(tile.rect, point);
      if (d < bestDistance) {
        best = tile;
        bestDistance = d;
      }
    }
    final tile = best!;
    final display = tile.display;
    final x = (point.dx - tile.rect.left) * tile.pixelsPerUnit;
    final y = (point.dy - tile.rect.top) * tile.pixelsPerUnit;
    return (
      display: display,
      position: Offset(
        x.clamp(0.0, math.max(0, display.width - 1)).toDouble(),
        y.clamp(0.0, math.max(0, display.height - 1)).toDouble(),
      ),
    );
  }

  static double _distance(Rect rect, Offset p) {
    final dx = math.max(math.max(rect.left - p.dx, 0), p.dx - rect.right);
    final dy = math.max(math.max(rect.top - p.dy, 0), p.dy - rect.bottom);
    return math.sqrt(dx * dx + dy * dy);
  }
}
