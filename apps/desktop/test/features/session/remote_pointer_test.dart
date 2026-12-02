import 'dart:ui';

import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/remote_pointer.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';

import '_harness.dart';

const _remote = Size(1920, 1080);

RemotePointer make(
  FakeRemoteSession s, {
  VideoScaleMode mode = VideoScaleMode.fit,
  Size viewport = const Size(1000, 600),
  Offset scroll = Offset.zero,
  bool Function(Offset)? accepts,
  ValueChanged<Offset>? onMoveSent,
}) {
  final layout = VideoLayout.compute(
    remote: _remote,
    viewport: viewport,
    mode: mode,
  );
  return RemotePointer(
    session: s,
    layout: () => layout,
    scrollOffset: () => scroll,
    acceptsPosition: accepts ?? (_) => true,
    onMoveSent: onMoveSent,
  );
}

PointerEvent down(Offset p, {int buttons = kPrimaryButton, int pointer = 1}) => PointerDownEvent(
  pointer: pointer,
  position: p,
  buttons: buttons,
  kind: PointerDeviceKind.mouse,
);
PointerEvent move(Offset p, {int buttons = kPrimaryButton, int pointer = 1}) => PointerMoveEvent(
  pointer: pointer,
  position: p,
  buttons: buttons,
  kind: PointerDeviceKind.mouse,
);
PointerEvent up(Offset p, {int pointer = 1}) => PointerUpEvent(
  pointer: pointer,
  position: p,
  kind: PointerDeviceKind.mouse,
);
PointerEvent hover(Offset p) => PointerHoverEvent(position: p, kind: PointerDeviceKind.mouse);

void main() {
  const centre = Offset(
    500,
    300,
  ); // maps to remote (960, 540) in the fit layout

  testWidgets('a click sends the position, then the button down and up', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    final p = make(s)
      ..handle(down(centre))
      ..handle(up(centre));
    await tester.pump();
    expect(s.log, ['move 960.0,540.0', 'button left down', 'button left up']);
    p.dispose();
  });

  testWidgets('moves are coalesced to one per frame', (tester) async {
    final s = FakeRemoteSession();
    final p = make(s);
    for (var i = 0; i < 5; i++) {
      p.handle(hover(Offset(100.0 + i * 10, 200)));
    }
    expect(s.log, isEmpty);
    await tester.pump();
    expect(s.log.length, 1);
    expect(s.log.single, startsWith('move '));
    final x = double.parse(s.log.single.substring(5).split(',').first);
    expect(x, closeTo(140 / (1000 / 1920), 0.01)); // the last position wins
  });

  testWidgets('each move that is sent is reported, and one that is skipped is not', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    final sent = <Offset>[];
    final p = make(s, onMoveSent: sent.add);
    p.handle(hover(centre));
    await tester.pump();
    p.handle(hover(centre));
    await tester.pump();
    expect(sent, [const Offset(960, 540)]);
    expect(s.log, ['move 960.0,540.0']);
  });

  testWidgets('after forgetting where it was, the same place is sent again', (tester) async {
    final s = FakeRemoteSession();
    final p = make(s)..handle(hover(centre));
    await tester.pump();
    p
      ..forgetPosition()
      ..handle(hover(centre));
    await tester.pump();
    expect(s.log, ['move 960.0,540.0', 'move 960.0,540.0']);
  });

  testWidgets('hovering the letterbox does not move the remote pointer', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    make(s).handle(hover(const Offset(500, 4)));
    await tester.pump();
    expect(s.log, isEmpty);
  });

  testWidgets(
    'a press that starts in the letterbox is ignored together with its release',
    (tester) async {
      final s = FakeRemoteSession();
      make(s)
        ..handle(down(const Offset(500, 4)))
        ..handle(move(const Offset(500, 300)))
        ..handle(up(const Offset(500, 300)));
      await tester.pump();
      expect(s.log, isEmpty);
    },
  );

  testWidgets('dragging outside the picture clamps to the display edge', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    make(s)
      ..handle(down(centre))
      ..handle(move(const Offset(5000, 5000)))
      ..handle(up(const Offset(5000, 5000)));
    await tester.pump();
    expect(s.log, contains('move 1919.0,1079.0'));
    expect(s.log.last, 'button left up');
  });

  testWidgets('right, middle, back and forward buttons are mapped', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    for (final (mask, name) in [
      (kSecondaryButton, 'right'),
      (kMiddleMouseButton, 'middle'),
      (kBackMouseButton, 'back'),
      (kForwardMouseButton, 'forward'),
    ]) {
      s.log.clear();
      make(s)
        ..handle(down(centre, buttons: mask))
        ..handle(up(centre));
      await tester.pump();
      expect(s.log, [
        'move 960.0,540.0',
        'button $name down',
        'button $name up',
      ]);
    }
  });

  testWidgets(
    'a second button pressed during a drag, and released first, is tracked',
    (tester) async {
      final s = FakeRemoteSession();
      make(s)
        ..handle(down(centre))
        ..handle(move(centre, buttons: kPrimaryButton | kSecondaryButton))
        ..handle(move(centre, buttons: kSecondaryButton))
        ..handle(up(centre));
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('button')).toList(), [
        'button left down',
        'button right down',
        'button left up',
        'button right up',
      ]);
    },
  );

  testWidgets('cancel releases held buttons', (tester) async {
    final s = FakeRemoteSession();
    make(s)
      ..handle(down(centre))
      ..handle(const PointerCancelEvent(pointer: 1));
    expect(s.log.last, 'button left up');
  });

  testWidgets('releaseButtons and dispose release held buttons', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    final p = make(s)..handle(down(centre));
    p.releaseButtons();
    expect(s.log.last, 'button left up');
    expect(p.heldButtons, 0);
    final s2 = FakeRemoteSession();
    make(s2)
      ..handle(down(centre))
      ..dispose();
    expect(s2.log.last, 'button left up');
  });

  testWidgets('touch contact acts as the left button', (tester) async {
    final s = FakeRemoteSession();
    make(s)
      ..handle(
        const PointerDownEvent(
          pointer: 2,
          position: centre,
          kind: PointerDeviceKind.touch,
        ),
      )
      ..handle(
        const PointerUpEvent(
          pointer: 2,
          position: centre,
          kind: PointerDeviceKind.touch,
        ),
      );
    expect(s.log, ['move 960.0,540.0', 'button left down', 'button left up']);
  });

  testWidgets('positions over a scrollbar do not start a click', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    make(s, accepts: (p) => p.dx < 990).handle(down(const Offset(995, 300)));
    await tester.pump();
    expect(s.log, isEmpty);
  });

  group('wheel', () {
    testWidgets('positive dy scrolls down and is scaled to remote pixels', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      make(s).handle(
        const PointerScrollEvent(position: centre, scrollDelta: Offset(0, 52)),
      );
      await tester.pump();
      expect(s.log.first, 'move 960.0,540.0');
      final dy = double.parse(s.log.last.substring(6).split(',').last);
      expect(s.log.last, startsWith('wheel 0.0,'));
      expect(dy, closeTo(52 / (1000 / 1920), 0.01));
    });

    testWidgets('several deltas in one frame are summed', (tester) async {
      final s = FakeRemoteSession();
      final layout = VideoLayout.compute(
        remote: _remote,
        viewport: _remote,
        mode: VideoScaleMode.fit,
      );
      RemotePointer(
          session: s,
          layout: () => layout,
          scrollOffset: () => Offset.zero,
          acceptsPosition: (_) => true,
        )
        ..handle(
          const PointerScrollEvent(
            position: Offset(10, 10),
            scrollDelta: Offset(0, 10),
          ),
        )
        ..handle(
          const PointerScrollEvent(
            position: Offset(10, 10),
            scrollDelta: Offset(5, 20),
          ),
        );
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('wheel')).toList(), [
        'wheel 5.0,30.0',
      ]);
    });

    testWidgets('trackpad pan follows the fingers: moving up scrolls down', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      final layout = VideoLayout.compute(
        remote: _remote,
        viewport: _remote,
        mode: VideoScaleMode.fit,
      );
      final p = RemotePointer(
        session: s,
        layout: () => layout,
        scrollOffset: () => Offset.zero,
        acceptsPosition: (_) => true,
      );
      p
        ..handle(const PointerPanZoomStartEvent(position: Offset(10, 10)))
        ..handle(
          const PointerPanZoomUpdateEvent(
            position: Offset(10, 10),
            pan: Offset(0, -12),
            panDelta: Offset(0, -12),
          ),
        );
      await tester.pump();
      expect(s.log.last, 'wheel 0.0,12.0');
    });

    testWidgets('a wheel over the letterbox is ignored', (tester) async {
      final s = FakeRemoteSession();
      make(s).handle(
        const PointerScrollEvent(
          position: Offset(500, 3),
          scrollDelta: Offset(0, 40),
        ),
      );
      await tester.pump();
      expect(s.log, isEmpty);
    });
  });

  group('scroll offset (original size)', () {
    testWidgets(
      'the viewport position is shifted by the scroll before mapping',
      (tester) async {
        final s = FakeRemoteSession();
        make(s, mode: VideoScaleMode.original, scroll: const Offset(300, 200))
          ..handle(down(const Offset(10, 20)))
          ..handle(up(const Offset(10, 20)));
        await tester.pump();
        expect(s.log.first, 'move 310.0,220.0');
      },
    );

    testWidgets('wheel deltas are not rescaled at 1:1', (tester) async {
      final s = FakeRemoteSession();
      make(s, mode: VideoScaleMode.original).handle(
        const PointerScrollEvent(
          position: Offset(10, 20),
          scrollDelta: Offset(0, 40),
        ),
      );
      await tester.pump();
      expect(s.log.last, 'wheel 0.0,40.0');
    });
  });
}
