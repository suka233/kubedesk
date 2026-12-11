import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:kd_bridge/kd_bridge.dart' show DisplayScale;

/// Geometry of the remote picture on the phone screen: the picture is fitted
/// into the viewport first, then the user can zoom and pan it.
///
/// All positions are logical pixels of the viewport (view space) or pixels of
/// the remote display (remote space). The controller holds no widgets; the
/// surface feeds it the viewport and the display size on every layout and
/// listens for changes caused by gestures.
class RemoteViewController extends ChangeNotifier {
  /// [initialScale] is how a new picture is first shown: fitted, or at one
  /// remote pixel per screen pixel. A phone always keeps the aspect ratio, so
  /// stretching to fill counts as fitting.
  RemoteViewController({this.initialScale = DisplayScale.fit});

  final DisplayScale initialScale;

  /// Largest view pixels per remote pixel the user can zoom to.
  static const double maxScale = 2.0;

  Size _viewport = Size.zero;
  Size _remote = Size.zero;
  double _zoom = 1;
  Offset _pan = Offset.zero;

  /// The picture was last moved with [panBy] or [zoomBy] in free mode, so it
  /// may lie off its usual range.
  bool _free = false;

  EdgeInsets _covered = EdgeInsets.zero;
  EdgeInsets _reach = EdgeInsets.zero;

  Size get viewport => _viewport;

  /// Size of the remote display in remote pixels.
  Size get remote => _remote;

  /// Zoom relative to the fitted picture; 1 shows the whole picture.
  double get zoom => _zoom;

  /// Offset of the picture centre from the viewport centre.
  Offset get pan => _pan;

  bool get hasPicture => !_remote.isEmpty && !_viewport.isEmpty;
  bool get isZoomed => _zoom > 1.0001;

  /// The picture is zoomed in or moved away from the middle: it is not the
  /// fitted one that [reset] brings back.
  bool get isAdjusted => isZoomed || _pan.distanceSquared > 0.25;

  /// The part of the picture (as a fraction of the smaller of the picture and
  /// the viewport, on each axis) that stays on screen when it is moved freely.
  static const double freeKeep = 0.25;

  /// The parts of the viewport that controls lie over (the toolbar). The picture
  /// can be moved far enough to bring its edges out from under them, and the
  /// cursor is kept out of them.
  EdgeInsets get covered => _covered;

  /// How far the drawn cursor reaches beyond its hotspot on each side.
  EdgeInsets get reach => _reach;

  /// The part of the viewport nothing lies over.
  Rect get visible => _shrink(covered);

  /// Where the hotspot of the cursor is when the whole cursor can be seen: the
  /// [visible] part, less what the cursor itself takes on each side. The picture
  /// moves on to keep the cursor in it where it can; at the edge of the picture
  /// the hotspot goes as far as [visible] (like a pointer at the edge of a real
  /// screen, only the tip shows there).
  Rect get cursorArea => _shrink(covered + reach);

  /// Sets what lies over the viewport and how far the cursor reaches. The
  /// picture is put back in range when the room it has changed (not while it was
  /// moved freely). Not during layout: it notifies.
  void setInsets({required EdgeInsets covered, required EdgeInsets reach}) {
    if (covered == _covered && reach == _reach) return;
    _covered = covered;
    _reach = reach;
    if (hasPicture && !_free) _pan = _clampPan(_pan);
    notifyListeners();
  }

  /// The viewport less [insets], and never less than a quarter of it on an axis,
  /// so that a large cursor or a tall toolbar on a small screen leaves room.
  Rect _shrink(EdgeInsets insets) {
    final size = _viewport;
    double side(double a, double b, double total) {
      final sum = a + b;
      final room = total * 0.75;
      return sum <= room || sum == 0 ? 1 : room / sum;
    }

    final kx = side(insets.left, insets.right, size.width);
    final ky = side(insets.top, insets.bottom, size.height);
    return Rect.fromLTRB(
      insets.left * kx,
      insets.top * ky,
      size.width - insets.right * kx,
      size.height - insets.bottom * ky,
    );
  }

  /// View pixels per remote pixel when the picture is fitted (zoom 1).
  double get fitScale =>
      hasPicture ? math.min(_viewport.width / _remote.width, _viewport.height / _remote.height) : 1;

  /// View pixels per remote pixel now.
  double get scale => fitScale * _zoom;

  double get maxZoom => hasPicture ? math.max(1.0, maxScale / fitScale) : 1;

  /// Where the picture lies in view space.
  Rect get picture {
    if (!hasPicture) return Rect.zero;
    return Rect.fromCenter(
      center: _viewport.center(Offset.zero) + _pan,
      width: _remote.width * scale,
      height: _remote.height * scale,
    );
  }

  /// Sets the viewport and display size; keeps the picture inside the allowed
  /// range. Does not notify: it is called during layout.
  void configure({required Size viewport, required Size remote}) {
    if (viewport == _viewport && remote == _remote) return;
    final resized = remote != _remote;
    _viewport = viewport;
    _remote = remote;
    if (resized) {
      _zoom = 1;
      _pan = Offset.zero;
      _free = false;
      if (initialScale == DisplayScale.original && hasPicture) {
        _zoom = (1 / fitScale).clamp(1.0, maxZoom);
      }
    } else {
      _zoom = _zoom.clamp(1.0, maxZoom);
      _pan = _free ? _clampFree(_pan) : _clampPan(_pan);
    }
  }

  /// Converts a view point to remote pixels, clamped to the display.
  Offset toRemote(Offset view) {
    if (!hasPicture) return Offset.zero;
    final p = picture;
    final s = scale;
    return Offset(
      ((view.dx - p.left) / s).clamp(0.0, math.max(0, _remote.width - 1)).toDouble(),
      ((view.dy - p.top) / s).clamp(0.0, math.max(0, _remote.height - 1)).toDouble(),
    );
  }

  /// Converts remote pixels to a view point.
  Offset toView(Offset remote) {
    final p = picture;
    return Offset(p.left + remote.dx * scale, p.top + remote.dy * scale);
  }

  /// Whether a view point lies on the picture (not in the letterbox).
  bool hits(Offset view) => picture.contains(view);

  /// Multiplies the zoom by [factor], keeping the picture point under [focal]
  /// where it is. With [free] the picture may end up off its usual range (see
  /// [panBy]).
  void zoomBy(double factor, Offset focal, {bool free = false}) {
    if (!hasPicture || factor <= 0) return;
    final before = picture;
    final newZoom = (_zoom * factor).clamp(1.0, maxZoom);
    _free = free;
    if (newZoom == _zoom) return;
    final remoteX = (focal.dx - before.left) / scale;
    final remoteY = (focal.dy - before.top) / scale;
    _zoom = newZoom;
    final s = scale;
    final topLeft = Offset(focal.dx - remoteX * s, focal.dy - remoteY * s);
    final centre = topLeft + Offset(_remote.width * s / 2, _remote.height * s / 2);
    final pan = centre - _viewport.center(Offset.zero);
    _pan = free ? _clampFree(pan) : _clampPan(pan);
    notifyListeners();
  }

  /// Moves the picture by [delta], as far as it can go. Returns how far it
  /// went: less than [delta] on an axis where it reached its edge.
  ///
  /// The picture stays between its edges: no empty space shows on an axis on
  /// which it is larger than the viewport, and it stays centred on the other. A
  /// picture that lies outside that range (it was moved freely) is not pulled
  /// back; it can only move further in, never further out. With [free] it may
  /// go anywhere as long as a quarter of it stays on the screen ([freeKeep]).
  Offset panBy(Offset delta, {bool free = false}) {
    if (!hasPicture) return Offset.zero;
    if (free) _free = true;
    final next = free ? _clampFree(_pan + delta) : _stepWithin(delta);
    if (next == _pan) return Offset.zero;
    final moved = next - _pan;
    _pan = next;
    notifyListeners();
    return moved;
  }

  /// Back to the fitted picture.
  void reset() {
    _free = false;
    if (_zoom == 1 && _pan == Offset.zero) return;
    _zoom = 1;
    _pan = Offset.zero;
    notifyListeners();
  }

  /// Zooms to [zoom] (relative to fit) around the viewport centre.
  void setZoom(double zoom) {
    zoomBy(zoom / _zoom, _viewport.center(Offset.zero));
  }

  /// Pans the minimum needed to bring the remote point inside [cursorArea],
  /// [margin] away from its edges. Returns whether the view moved. The picture
  /// is moved within its usual range only (see [panBy]); that reaches far enough
  /// to bring its edges out from under what lies over the viewport.
  bool ensureVisible(Offset remotePoint, {double margin = 48}) {
    if (!hasPicture) return false;
    final v = toView(remotePoint);
    final inner = cursorArea;
    final area = inner.deflate(math.min(margin, math.min(inner.width, inner.height) / 4));
    var dx = 0.0;
    var dy = 0.0;
    if (v.dx < area.left) dx = area.left - v.dx;
    if (v.dx > area.right) dx = area.right - v.dx;
    if (v.dy < area.top) dy = area.top - v.dy;
    if (v.dy > area.bottom) dy = area.bottom - v.dy;
    if (dx == 0 && dy == 0) return false;
    final before = _pan;
    _pan = _stepWithin(Offset(dx, dy));
    final moved = _pan != before;
    if (moved) notifyListeners();
    return moved;
  }

  /// Whether [panBy] (not free) would move the picture by anything.
  bool canPanBy(Offset delta) => hasPicture && _stepWithin(delta) != _pan;

  /// The pan after moving by [delta] without leaving the usual range further
  /// than it is out of it already (see [panBy]).
  Offset _stepWithin(Offset delta) {
    final (loX, hiX, loY, hiY) = _range();
    double axis(double pan, double d, double lo, double hi) {
      if (d > 0) return math.min(pan + d, math.max(hi, pan));
      if (d < 0) return math.max(pan + d, math.min(lo, pan));
      return pan;
    }

    return Offset(axis(_pan.dx, delta.dx, loX, hiX), axis(_pan.dy, delta.dy, loY, hiY));
  }

  /// The usual range of the pan on each axis: the picture leaves no empty space
  /// inside the viewport on an axis on which it is larger than the viewport, and
  /// stays centred on the other. What lies over the viewport adds to the room:
  /// the picture can go that much further, so that its edges can be brought out
  /// from under it.
  (double, double, double, double) _range() {
    final area = visible;
    (double, double) axis(double picture, double view, double near, double far) {
      // The picture covers the free part of the viewport when its start is at or
      // before the near edge of it and its end at or after the far edge.
      final lo = view / 2 - far - picture / 2;
      final hi = near - view / 2 + picture / 2;
      return (math.min(0.0, lo), math.max(0.0, hi));
    }

    final (loX, hiX) = axis(
      _remote.width * scale,
      _viewport.width,
      area.left,
      _viewport.width - area.right,
    );
    final (loY, hiY) = axis(
      _remote.height * scale,
      _viewport.height,
      area.top,
      _viewport.height - area.bottom,
    );
    return (loX, hiX, loY, hiY);
  }

  /// A quarter of the picture (or of the viewport, whichever is smaller) has to
  /// stay on screen on each axis; otherwise the picture goes where it is put.
  Offset _clampFree(Offset pan) {
    double axis(double p, double picture, double view) {
      final limit = (picture + view) / 2 - freeKeep * math.min(picture, view);
      return p.clamp(-limit, limit).toDouble();
    }

    return Offset(
      axis(pan.dx, _remote.width * scale, _viewport.width),
      axis(pan.dy, _remote.height * scale, _viewport.height),
    );
  }

  /// Puts [pan] inside the usual range (see [_range]).
  Offset _clampPan(Offset pan) {
    final (loX, hiX, loY, hiY) = _range();
    return Offset(pan.dx.clamp(loX, hiX).toDouble(), pan.dy.clamp(loY, hiY).toDouble());
  }
}
