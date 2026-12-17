import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_layout.dart';

KvmScreen screen(String device, String display, double x, double y, [int w = 1000, int h = 500]) =>
    KvmScreen(deviceId: device, displayId: display, width: w, height: h, x: x, y: y);

String key(KvmScreen s) => kvmScreenKey(s);

void main() {
  group('lying next to each other', () {
    test('flush screens with a shared stretch of edge touch', () {
      final a = screen('a', '1', 0, 0).rect;
      expect(kvmTouchingEdge(a, screen('b', '1', 1000, 100).rect), KvmEdge.right);
      expect(kvmTouchingEdge(a, screen('b', '1', -1000, 0).rect), KvmEdge.left);
      expect(kvmTouchingEdge(a, screen('b', '1', 200, 500).rect), KvmEdge.bottom);
      expect(kvmTouchingEdge(a, screen('b', '1', 200, -500).rect), KvmEdge.top);
    });

    test('a gap of up to 8 pixels still counts, more does not', () {
      final a = screen('a', '1', 0, 0).rect;
      expect(kvmTouchingEdge(a, screen('b', '1', 1008, 0).rect), KvmEdge.right);
      expect(kvmTouchingEdge(a, screen('b', '1', 1009, 0).rect), isNull);
    });

    test('screens that only meet at a corner, or lie apart, do not', () {
      final a = screen('a', '1', 0, 0).rect;
      expect(kvmTouchingEdge(a, screen('b', '1', 1000, 500).rect), isNull);
      expect(kvmTouchingEdge(a, screen('b', '1', 1000, 600).rect), isNull);
    });

    test('screens that cover each other are not next to each other', () {
      final a = screen('a', '1', 0, 0).rect;
      final b = screen('b', '1', 900, 0).rect;
      expect(kvmTouchingEdge(a, b), isNull);
      expect(kvmCovers(a, b), isTrue);
      expect(kvmCovers(a, screen('b', '1', 1000, 0).rect), isFalse);
    });

    test('links name the edge and the stretch they share', () {
      final links = kvmLinks([screen('a', '1', 0, 0), screen('b', '1', 1000, 200)]);
      expect(links, hasLength(1));
      expect(links.single.edge, KvmEdge.right);
      expect(links.single.span.$1, const Offset(1000, 200));
      expect(links.single.span.$2, const Offset(1000, 500));
    });

    test('islands are counted', () {
      expect(
        kvmComponents([
          screen('a', '1', 0, 0),
          screen('b', '1', 1000, 0),
          screen('c', '1', 2000, 0),
        ]),
        1,
      );
      expect(kvmComponents([screen('a', '1', 0, 0), screen('b', '1', 1500, 0)]), 2);
      expect(kvmComponents([screen('a', '1', 0, 0)]), 1);
    });
  });

  group('snapping', () {
    final a = screen('a', '1', 0, 0);
    final b = screen('b', '1', 1000, 0);

    test('a screen let go near the right edge of another lands flush against it', () {
      final snap = kvmSnap([a, b], {key(b)}, const Offset(150, 30), alignSnap: 0);
      // b is at 1000; after the drag it is at 1150, so it goes back against a's right edge... or
      // stays flush: the nearest flush place with b's own height is where it was.
      expect(snap, isNotNull);
      expect(snap!.delta.dx, 0);
      expect(snap.links.single.edge, anyOf(KvmEdge.right, KvmEdge.left));
    });

    test('it comes to rest below another screen when dragged under it', () {
      final snap = kvmSnap([a, b], {key(b)}, const Offset(-900, 700), alignSnap: 0);
      expect(snap, isNotNull);
      // Flush under a: b.y becomes 500; b.x is kept as dragged (100), within the overlap.
      expect(snap!.delta, const Offset(-900, 500));
      expect(snap.links.single.edge, anyOf(KvmEdge.top, KvmEdge.bottom));
    });

    test('near a common edge it aligns tops, bottoms and middles', () {
      // Dragged 6 px below level with a; within the alignment range it levels the tops.
      final snap = kvmSnap([a, b], {key(b)}, const Offset(0, 6), alignSnap: 12);
      expect(snap!.delta.dy, 0);
      // Out of range it keeps where it was let go.
      final free = kvmSnap([a, b], {key(b)}, const Offset(0, 120), alignSnap: 12);
      expect(free!.delta.dy, 120);
    });

    test('it never lands on top of another screen', () {
      final c = screen('c', '1', 0, 500);
      final snap = kvmSnap([a, b, c], {key(b)}, const Offset(-1000, 400), alignSnap: 0);
      expect(snap, isNotNull);
      final moved = b.shifted(snap!.delta.dx, snap.delta.dy);
      expect(kvmCovers(moved.rect, a.rect), isFalse);
      expect(kvmCovers(moved.rect, c.rect), isFalse);
    });

    test('a dragged device moves its screens together', () {
      final c = screen('b', '2', 1000, 500);
      final snap = kvmSnap([a, b, c], {key(b), key(c)}, const Offset(0, 0), alignSnap: 0);
      expect(snap, isNotNull);
      expect(snap!.delta, Offset.zero);
      final moved = kvmApplyDelta([a, b, c], {key(b), key(c)}, const Offset(0, 0));
      expect(moved[2].y, 500);
    });

    test('with nothing to snap to there is no result', () {
      expect(kvmSnap([a], {key(a)}, const Offset(5, 5)), isNull);
    });
  });

  group('refusing an arrangement', () {
    final a = screen('a', '1', 0, 0);
    final b = screen('b', '1', 1000, 0);
    final c = screen('c', '1', 2000, 0);

    test('moving a screen next to another is fine', () {
      expect(kvmCheckMove([a, b, c], {key(c)}, const Offset(-1000, 500)), isNull);
    });

    test('a screen left on its own is refused', () {
      expect(kvmCheckMove([a, b, c], {key(c)}, const Offset(500, 900)), KvmLayoutIssue.floating);
    });

    test('taking the screen in the middle away cuts the group in two', () {
      // b joins a's bottom edge far from c: a-b stay together, c is cut off.
      expect(
        kvmCheckMove([a, b, c], {key(b)}, const Offset(-1000, 500)),
        KvmLayoutIssue.disconnected,
      );
    });

    test('a place already taken is refused', () {
      expect(kvmCheckMove([a, b, c], {key(c)}, const Offset(-1500, 0)), KvmLayoutIssue.noRoom);
    });

    test('an arrangement that was cut apart already may be mended in steps', () {
      final far = screen('d', '1', 4000, 3000);
      // Moving the far screen next to c joins it; the island count goes down.
      expect(kvmCheckMove([a, b, c, far], {key(far)}, const Offset(-1000, -2900)), isNull);
    });
  });

  test('lining up puts the devices in a row, this one first, tops level', () {
    final members = [
      KvmMember(
        deviceId: 'x',
        name: 'X',
        platform: 'windows',
        online: true,
        direct: true,
        swapCtrlCommand: false,
        screens: [screen('x', '1', 5000, 300), screen('x', '2', 6000, 300)],
      ),
      KvmMember(
        deviceId: 'me',
        name: 'Me',
        platform: 'macos',
        online: true,
        direct: true,
        swapCtrlCommand: false,
        screens: [screen('me', '1', -3000, -100)],
      ),
    ];
    final line = kvmLineUp(members, firstDeviceId: 'me');
    expect(line.first.deviceId, 'me');
    expect(line.first.x, 0);
    expect(line.first.y, 0);
    expect(line[1].x, 1000);
    expect(line[2].x, 2000);
    expect(line[1].y, 0);
    expect(kvmComponents(line), 1);
  });
}
