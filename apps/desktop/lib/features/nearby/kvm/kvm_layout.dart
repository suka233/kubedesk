import 'dart:math' as math;
import 'dart:ui';

import 'package:kd_bridge/kd_bridge.dart';

/// The widest gap, in group pixels, between two screens that still counts as lying next to
/// each other. It is the rule the core uses to decide whether the pointer may cross.
const double kKvmMaxGap = 8;

/// How much two screens must overlap along their shared edge to be neighbours.
const double _minTouch = 0.5;

/// Tolerance for the rounding of sums of doubles.
const double _eps = 1e-6;

/// Identifies a screen of the group: its device and its display.
String kvmScreenKey(KvmScreen screen) => '${screen.deviceId}\u0000${screen.displayId}';

extension KvmScreenGeometry on KvmScreen {
  Rect get rect => Rect.fromLTWH(x, y, width.toDouble(), height.toDouble());

  /// The same screen [dx] and [dy] further along.
  KvmScreen shifted(double dx, double dy) => KvmScreen(
    deviceId: deviceId,
    displayId: displayId,
    width: width,
    height: height,
    x: x + dx,
    y: y + dy,
  );
}

/// The edge of [a] that faces [b] when they lie next to each other (at most [kKvmMaxGap]
/// apart, overlapping along that edge), or null.
KvmEdge? kvmTouchingEdge(Rect a, Rect b) {
  final overlapY = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
  final overlapX = math.min(a.right, b.right) - math.max(a.left, b.left);
  if (overlapY > _minTouch) {
    final right = b.left - a.right;
    if (right >= -_eps && right <= kKvmMaxGap) return KvmEdge.right;
    final left = a.left - b.right;
    if (left >= -_eps && left <= kKvmMaxGap) return KvmEdge.left;
  }
  if (overlapX > _minTouch) {
    final bottom = b.top - a.bottom;
    if (bottom >= -_eps && bottom <= kKvmMaxGap) return KvmEdge.bottom;
    final top = a.top - b.bottom;
    if (top >= -_eps && top <= kKvmMaxGap) return KvmEdge.top;
  }
  return null;
}

/// Whether the two rectangles cover some area in common (lying side by side does not count).
bool kvmCovers(Rect a, Rect b) {
  final w = math.min(a.right, b.right) - math.max(a.left, b.left);
  final h = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
  return w > 0.01 && h > 0.01;
}

/// Two screens that lie next to each other: the pointer can cross between them.
class KvmLink {
  const KvmLink({required this.a, required this.b, required this.edge, required this.span});

  /// Keys of the two screens (see [kvmScreenKey]).
  final String a;
  final String b;

  /// The edge of [a] that faces [b].
  final KvmEdge edge;

  /// The stretch of the shared edge, in group coordinates.
  final (Offset, Offset) span;
}

/// Every pair of screens in [screens] that lie next to each other.
List<KvmLink> kvmLinks(List<KvmScreen> screens) {
  final links = <KvmLink>[];
  for (var i = 0; i < screens.length; i++) {
    for (var j = i + 1; j < screens.length; j++) {
      final a = screens[i].rect;
      final b = screens[j].rect;
      final edge = kvmTouchingEdge(a, b);
      if (edge == null) continue;
      final (Offset, Offset) span = switch (edge) {
        KvmEdge.left || KvmEdge.right => (
          Offset(
            edge == KvmEdge.right ? (a.right + b.left) / 2 : (a.left + b.right) / 2,
            math.max(a.top, b.top),
          ),
          Offset(
            edge == KvmEdge.right ? (a.right + b.left) / 2 : (a.left + b.right) / 2,
            math.min(a.bottom, b.bottom),
          ),
        ),
        KvmEdge.top || KvmEdge.bottom => (
          Offset(
            math.max(a.left, b.left),
            edge == KvmEdge.bottom ? (a.bottom + b.top) / 2 : (a.top + b.bottom) / 2,
          ),
          Offset(
            math.min(a.right, b.right),
            edge == KvmEdge.bottom ? (a.bottom + b.top) / 2 : (a.top + b.bottom) / 2,
          ),
        ),
      };
      links.add(
        KvmLink(a: kvmScreenKey(screens[i]), b: kvmScreenKey(screens[j]), edge: edge, span: span),
      );
    }
  }
  return links;
}

/// How many separate islands the screens form, when screens that lie next to each other are
/// one island. One means that the pointer can get from any screen to any other.
int kvmComponents(List<KvmScreen> screens) {
  final parent = List<int>.generate(screens.length, (i) => i);
  int find(int i) => parent[i] == i ? i : parent[i] = find(parent[i]);
  for (var i = 0; i < screens.length; i++) {
    for (var j = i + 1; j < screens.length; j++) {
      if (kvmTouchingEdge(screens[i].rect, screens[j].rect) != null) {
        parent[find(i)] = find(j);
      }
    }
  }
  return {for (var i = 0; i < screens.length; i++) find(i)}.length;
}

/// The screens with those of [moving] shifted by [delta].
List<KvmScreen> kvmApplyDelta(List<KvmScreen> screens, Set<String> moving, Offset delta) => [
  for (final screen in screens)
    moving.contains(kvmScreenKey(screen)) ? screen.shifted(delta.dx, delta.dy) : screen,
];

/// Where a dragged set of screens would land, and what it would touch there.
class KvmSnap {
  const KvmSnap({required this.delta, required this.links});

  /// How far to move from where the screens started.
  final Offset delta;

  /// The links of the moved screens to the others at the new place.
  final List<KvmLink> links;
}

/// Finds where the screens in [moving] (a drag of [tentative] away from their start) should
/// come to rest: flush against an edge of another screen, overlapping it along that edge, and
/// not covering any screen. The nearest such place wins. Within [alignSnap] of an alignment
/// (tops, bottoms or middles level) the aligned place is preferred. Null when there is none.
KvmSnap? kvmSnap(
  List<KvmScreen> screens,
  Set<String> moving,
  Offset tentative, {
  double alignSnap = 0,
  double minOverlap = 16,
}) {
  final movers = [
    for (final screen in screens)
      if (moving.contains(kvmScreenKey(screen))) screen,
  ];
  final others = [
    for (final screen in screens)
      if (!moving.contains(kvmScreenKey(screen))) screen,
  ];
  if (movers.isEmpty || others.isEmpty) return null;

  Offset? best;
  var bestScore = double.infinity;

  bool valid(Offset delta) {
    var touches = false;
    for (final m in movers) {
      final mr = m.rect.shift(delta);
      for (final o in others) {
        final or = o.rect;
        if (kvmCovers(mr, or)) return false;
        if (kvmTouchingEdge(mr, or) != null) touches = true;
      }
    }
    return touches;
  }

  void consider(Offset delta, {required bool aligned}) {
    if (!valid(delta)) return;
    final score = (delta - tentative).distance - (aligned ? alignSnap : 0);
    if (score < bestScore) {
      bestScore = score;
      best = delta;
    }
  }

  // The places along an edge: where the drag is, kept so that the screens still overlap
  // along the edge, and the three alignments.
  List<(double, bool)> along(
    double drag,
    double mStart,
    double mLength,
    double oStart,
    double oLength,
  ) {
    final overlap = math.min(minOverlap, math.min(mLength, oLength));
    final low = oStart - mLength + overlap - mStart;
    final high = oStart + oLength - overlap - mStart;
    return [
      (drag.clamp(low, high).toDouble(), false),
      (oStart - mStart, true),
      (oStart + oLength - (mStart + mLength), true),
      (oStart + oLength / 2 - (mStart + mLength / 2), true),
    ];
  }

  for (final m in movers) {
    final mr = m.rect;
    for (final o in others) {
      final or = o.rect;
      for (final dx in [or.right - mr.left, or.left - mr.right]) {
        for (final (dy, aligned) in along(tentative.dy, mr.top, mr.height, or.top, or.height)) {
          consider(Offset(dx, dy), aligned: aligned);
        }
      }
      for (final dy in [or.bottom - mr.top, or.top - mr.bottom]) {
        for (final (dx, aligned) in along(tentative.dx, mr.left, mr.width, or.left, or.width)) {
          consider(Offset(dx, dy), aligned: aligned);
        }
      }
    }
  }
  final delta = best;
  if (delta == null) return null;
  final moved = kvmApplyDelta(screens, moving, delta);
  return KvmSnap(
    delta: delta,
    links: [
      for (final link in kvmLinks(moved))
        if (moving.contains(link.a) != moving.contains(link.b)) link,
    ],
  );
}

/// Why a rearrangement was refused.
enum KvmLayoutIssue {
  /// The moved screens touch no other screen.
  floating,

  /// Some screens would be cut off from the rest.
  disconnected,

  /// There is no place for them next to any other screen.
  noRoom,
}

/// Whether moving [moving] by [delta] leaves an arrangement the core can use: the moved
/// screens touch another one, and no more islands exist than before. Null when it is fine.
KvmLayoutIssue? kvmCheckMove(List<KvmScreen> before, Set<String> moving, Offset delta) {
  final after = kvmApplyDelta(before, moving, delta);
  final movers = [
    for (final screen in after)
      if (moving.contains(kvmScreenKey(screen))) screen,
  ];
  final others = [
    for (final screen in after)
      if (!moving.contains(kvmScreenKey(screen))) screen,
  ];
  if (others.isEmpty) return null;
  for (final m in movers) {
    for (final o in others) {
      if (kvmCovers(m.rect, o.rect)) return KvmLayoutIssue.noRoom;
    }
  }
  final touches = movers.any(
    (m) => others.any((o) => kvmTouchingEdge(m.rect, o.rect) != null),
  );
  if (!touches) return KvmLayoutIssue.floating;
  if (kvmComponents(after) > kvmComponents(before)) return KvmLayoutIssue.disconnected;
  return null;
}

/// All the screens of the group in a row, device after device (the one with [firstDeviceId]
/// first), tops level. Each device keeps the arrangement of its own screens.
List<KvmScreen> kvmLineUp(List<KvmMember> members, {String? firstDeviceId}) {
  final ordered = [
    ...members.where((m) => m.deviceId == firstDeviceId),
    ...members.where((m) => m.deviceId != firstDeviceId),
  ];
  final out = <KvmScreen>[];
  var cursor = 0.0;
  for (final member in ordered) {
    if (member.screens.isEmpty) continue;
    final left = member.screens.map((s) => s.x).reduce(math.min);
    final top = member.screens.map((s) => s.y).reduce(math.min);
    final right = member.screens.map((s) => s.x + s.width).reduce(math.max);
    for (final screen in member.screens) {
      out.add(screen.shifted(cursor - left, -top));
    }
    cursor += right - left;
  }
  return out;
}
