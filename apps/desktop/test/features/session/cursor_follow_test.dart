import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding, RenderObject;
import 'package:flutter/services.dart' show SystemMouseCursor, SystemMouseCursors;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/native_cursor.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

/// A session whose host and viewer agreed on cursor follow.
class FollowSession extends FakeRemoteSession implements SessionCursorFollowAccess {
  FollowSession({super.displays});

  @override
  bool cursorFollow = true;
}

/// The operating system pointer, as the tests see it.
class FakeNativeCursor implements NativeCursor {
  /// What it was asked, for example `show 12x20 hotspot 2,3 scale 2.0`, `restore`.
  final List<String> calls = [];
  bool refuse = false;

  @override
  bool supported = true;

  @override
  Future<void> show({
    required ui.Image image,
    required ui.Offset hotspot,
    required double imageScale,
  }) async {
    calls.add(
      'show ${image.width}x${image.height} hotspot ${hotspot.dx.round()},${hotspot.dy.round()} '
      'scale $imageScale',
    );
    if (refuse) throw StateError('refused');
  }

  @override
  Future<void> restore() async => calls.add('restore');

  int get shown => calls.where((c) => c.startsWith('show')).length;
  int get restored => calls.where((c) => c == 'restore').length;
}

// A 2000x1000 display in a 1000x500 window: half size, so every position is
// exact. The picture fills the window.
const _display = RemoteDisplay(
  id: 1,
  name: 'Display 1',
  width: 2000,
  height: 1000,
  scale: 2,
  primary: true,
);
const _window = Size(1000, 500);
const _centre = Offset(500, 250);

Future<ui.Image> _image(WidgetTester tester, int w, int h) async =>
    (await tester.runAsync(() => createTestImage(width: w, height: h)))!;

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: at);
  addTearDown(g.removePointer);
  await g.moveTo(at);
  await tester.pump();
  return g;
}

SystemMouseCursor? _localPointer() =>
    RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) as SystemMouseCursor?;

RenderObject _cursorLayer(WidgetTester tester) => tester.renderObject(
  find.byWidgetPredicate((w) => w is CustomPaint && '${w.painter.runtimeType}' == '_CursorPainter'),
);

/// The cursor image is drawn once, into [rect].
Object _drawn(Rect rect) => paints..drawImageRect(destination: rect);

/// Nothing of the remote cursor is drawn in the picture.
final Object _notDrawn = paintsNothing;

void main() {
  late FakeNativeCursor native;

  setUp(() {
    native = FakeNativeCursor();
    NativeCursor.instance = native;
  });
  tearDown(() => NativeCursor.instance = const TextureNativeCursor());

  Future<FollowSession> openSession(
    WidgetTester tester, {
    ui.Image? shape,
    Offset hotspot = Offset.zero,
    FakeWindowControls? controls,
    bool follow = true,
  }) async {
    final s = FollowSession(displays: const [_display])..cursorFollow = follow;
    s.emitCursor(
      RemoteCursor(shape: shape, hotspot: hotspot, position: const Offset(100, 100), displayId: 1),
    );
    await pumpSession(
      tester,
      SessionPage(session: s),
      size: _window,
      controls: controls ?? FakeWindowControls(),
    );
    await tester.pump();
    return s;
  }

  group('the pointer', () {
    testWidgets('stays visible and follows the hand at once', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow);
      final g = await _mouse(tester, _centre);
      await g.moveTo(const Offset(520, 260));
      await tester.pump();
      // Not hidden: it is the system pointer, in the shape of the remote cursor.
      expect(_localPointer(), SystemMouseCursors.basic);
      expect(s.log.where((e) => e.startsWith('move')), isNotEmpty);
    });

    testWidgets('takes the shape of the remote cursor, scaled by the remote display', (
      tester,
    ) async {
      final arrow = await _image(tester, 12, 20);
      await openSession(tester, shape: arrow, hotspot: const Offset(2, 3));
      await _mouse(tester, _centre);
      expect(native.calls, ['show 12x20 hotspot 2,3 scale 2.0']);
    });

    testWidgets('changes with the remote shape, and only when it changes', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final beam = await _image(tester, 8, 24);
      final s = await openSession(tester, shape: arrow, hotspot: const Offset(2, 3));
      await _mouse(tester, _centre);
      s.emitCursor(RemoteCursor(shape: beam, hotspot: const Offset(4, 12), displayId: 1));
      await tester.pump();
      s.emitCursor(RemoteCursor(shape: beam, hotspot: const Offset(4, 12), displayId: 1));
      await tester.pump();
      expect(native.calls, [
        'show 12x20 hotspot 2,3 scale 2.0',
        'show 8x24 hotspot 4,12 scale 2.0',
      ]);
    });

    testWidgets('is the system arrow while the shape is unknown, and again if it is lost', (
      tester,
    ) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester);
      await _mouse(tester, _centre);
      expect(native.calls, isEmpty);
      expect(_localPointer(), SystemMouseCursors.basic);

      s.emitCursor(RemoteCursor(shape: arrow, displayId: 1));
      await tester.pump();
      expect(native.shown, 1);
      s.emitCursor(const RemoteCursor(displayId: 1));
      await tester.pump();
      expect(native.calls.last, 'restore');
    });

    testWidgets('stays the system arrow when the platform refuses the shape', (tester) async {
      native.refuse = true;
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow);
      await _mouse(tester, _centre);
      await tester.pump();
      // Asked once, then given back; the same shape is not offered again.
      expect(native.calls, ['show 12x20 hotspot 0,0 scale 2.0', 'restore']);
      s.emitCursor(RemoteCursor(shape: arrow, displayId: 1, position: const Offset(5, 5)));
      await tester.pump();
      expect(native.shown, 1);
    });

    testWidgets('is left alone on a platform without native pointer images', (tester) async {
      native.supported = false;
      final arrow = await _image(tester, 12, 20);
      await openSession(tester, shape: arrow);
      await _mouse(tester, _centre);
      expect(native.calls, isEmpty);
      expect(_localPointer(), SystemMouseCursors.basic);
    });

    testWidgets('a session without cursor follow keeps the old rules', (tester) async {
      final arrow = await _image(tester, 12, 20);
      await openSession(tester, shape: arrow, follow: false);
      await _mouse(tester, _centre);
      // The remote cursor stands in for the pointer, which is hidden.
      expect(_localPointer(), SystemMouseCursors.none);
      expect(native.calls, isEmpty);
    });

    testWidgets('respects the choice not to show the remote cursor', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow);
      await _mouse(tester, _centre);
      expect(native.shown, 1);
      SessionViewState.of(s).showRemoteCursor = false;
      await tester.pump();
      expect(native.calls.last, 'restore');
      expect(_localPointer(), SystemMouseCursors.basic);
      SessionViewState.of(s).showRemoteCursor = true;
      await tester.pump();
      expect(native.calls.last, startsWith('show'));
    });
  });

  group('the cursor somebody else moves', () {
    testWidgets('is drawn where it really is, and gone when the hand moves', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow, hotspot: const Offset(2, 3));
      final g = await _mouse(tester, _centre);
      // Nothing is drawn for the user's own pointer, nor for a snapshot.
      expect(_cursorLayer(tester), _notDrawn);
      s.emitCursor(
        RemoteCursor(
          shape: arrow,
          hotspot: const Offset(2, 3),
          position: const Offset(1000, 400),
          displayId: 1,
        ),
      );
      await tester.pump();
      expect(_cursorLayer(tester), _notDrawn);

      s.emitCursor(
        RemoteCursor(
          shape: arrow,
          hotspot: const Offset(2, 3),
          position: const Offset(1000, 400),
          displayId: 1,
          movedExternally: true,
        ),
      );
      await tester.pump();
      // (1000, 400) is (500, 200) in the picture; 12x20 at 0.75, hotspot 2,3.
      expect(_cursorLayer(tester), _drawn(const Rect.fromLTWH(498.5, 197.75, 9, 15)));

      await g.moveTo(const Offset(520, 260));
      await tester.pump();
      await tester.pump();
      expect(_cursorLayer(tester), _notDrawn);
    });

    testWidgets('follows a later shape, and a later move', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final beam = await _image(tester, 8, 24);
      final s = await openSession(tester, shape: arrow);
      await _mouse(tester, _centre);
      s.emitCursor(
        RemoteCursor(
          shape: arrow,
          position: const Offset(1000, 400),
          displayId: 1,
          movedExternally: true,
        ),
      );
      await tester.pump();
      // A shape update carries the position without a move: it stays put.
      s.emitCursor(
        RemoteCursor(shape: beam, position: const Offset(1000, 400), displayId: 1),
      );
      await tester.pump();
      expect(_cursorLayer(tester), _drawn(const Rect.fromLTWH(500, 200, 6, 18)));
      s.emitCursor(
        RemoteCursor(
          shape: beam,
          position: const Offset(400, 200),
          displayId: 1,
          movedExternally: true,
        ),
      );
      await tester.pump();
      expect(_cursorLayer(tester), _drawn(const Rect.fromLTWH(200, 100, 6, 18)));
    });

    testWidgets('is the default arrow when no shape is known', (tester) async {
      final s = await openSession(tester);
      await _mouse(tester, _centre);
      s.emitCursor(
        const RemoteCursor(position: Offset(1000, 400), displayId: 1, movedExternally: true),
      );
      await tester.pump();
      expect(_cursorLayer(tester), paintsExactlyCountTimes(#drawPath, 2));
    });

    testWidgets('goes away when the remote cursor is hidden', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow);
      await _mouse(tester, _centre);
      s.emitCursor(
        RemoteCursor(
          shape: arrow,
          position: const Offset(1000, 400),
          displayId: 1,
          movedExternally: true,
        ),
      );
      await tester.pump();
      expect(_cursorLayer(tester), paintsExactlyCountTimes(#drawImageRect, 1));
      s.emitCursor(RemoteCursor(shape: arrow, displayId: 1, visible: false));
      await tester.pump();
      expect(_cursorLayer(tester), _notDrawn);
    });

    testWidgets('is not drawn for another display', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow);
      await _mouse(tester, _centre);
      s.emitCursor(
        RemoteCursor(
          shape: arrow,
          position: const Offset(1000, 400),
          displayId: 2,
          movedExternally: true,
        ),
      );
      await tester.pump();
      expect(_cursorLayer(tester), _notDrawn);
    });

    testWidgets('is not drawn when the remote cursor is switched off', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow);
      SessionViewState.of(s).showRemoteCursor = false;
      await tester.pump();
      await _mouse(tester, _centre);
      s.emitCursor(
        RemoteCursor(
          shape: arrow,
          position: const Offset(1000, 400),
          displayId: 1,
          movedExternally: true,
        ),
      );
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && '${w.painter.runtimeType}' == '_CursorPainter',
        ),
        findsNothing,
      );
    });

    testWidgets('a move back to the place of the last one is sent again', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow);
      final g = await _mouse(tester, _centre);
      await g.moveTo(const Offset(300, 200));
      await tester.pump();
      s.log.clear();
      // The other side's cursor is somewhere else now.
      s.emitCursor(
        RemoteCursor(
          shape: arrow,
          position: const Offset(1500, 800),
          displayId: 1,
          movedExternally: true,
        ),
      );
      await tester.pump();
      // The pointer wanders off and returns within one frame: it is at the
      // place it was sent to before, but the remote cursor is not.
      await g.moveTo(const Offset(310, 200));
      await g.moveTo(const Offset(300, 200));
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('move')).toList(), ['move 600.0,400.0']);
    });
  });

  group('the system pointer comes back', () {
    Future<(FollowSession, TestGesture)> shown(
      WidgetTester tester, {
      FakeWindowControls? controls,
    }) async {
      final arrow = await _image(tester, 12, 20);
      final s = await openSession(tester, shape: arrow, controls: controls);
      final g = await _mouse(tester, _centre);
      expect(native.calls, ['show 12x20 hotspot 0,0 scale 2.0']);
      native.calls.clear();
      return (s, g);
    }

    testWidgets('when the pointer leaves the picture, and the shape returns with it', (
      tester,
    ) async {
      // The picture only covers the window when the display's shape fits: use a
      // wide window so there is a letterbox.
      final arrow = await _image(tester, 12, 20);
      final s = FollowSession(displays: const [_display])
        ..emitCursor(RemoteCursor(shape: arrow, displayId: 1));
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: const Size(1000, 700),
        controls: FakeWindowControls(),
      );
      await tester.pump();
      // 1000x500 picture, centred: letterbox above y = 100.
      final g = await _mouse(tester, const Offset(500, 350));
      expect(native.shown, 1);
      native.calls.clear();
      await g.moveTo(const Offset(50, 40));
      await tester.pump();
      expect(native.calls, ['restore']);
      await g.moveTo(const Offset(500, 350));
      await tester.pump();
      expect(native.calls, ['restore', 'show 12x20 hotspot 0,0 scale 2.0']);
    });

    testWidgets('when the window loses focus, and the shape returns with it', (tester) async {
      final controls = FakeWindowControls();
      await shown(tester, controls: controls);
      controls.focusedValue.value = false;
      await tester.pump();
      expect(native.calls, ['restore']);
      controls.focusedValue.value = true;
      await tester.pump();
      await tester.pump();
      expect(native.calls, ['restore', 'show 12x20 hotspot 0,0 scale 2.0']);
    });

    testWidgets('when the tab is no longer the visible one', (tester) async {
      final arrow = await _image(tester, 12, 20);
      final s = FollowSession(displays: const [_display])
        ..emitCursor(RemoteCursor(shape: arrow, displayId: 1));
      final controls = FakeWindowControls();
      final tab = TabState(id: 't1', kind: TabKind.session, session: s);
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: _window,
        controls: controls,
        tab: tab,
      );
      await tester.pump();
      await _mouse(tester, _centre);
      expect(native.shown, 1);
      native.calls.clear();
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: _window,
        controls: controls,
        tab: tab,
        tabActive: false,
      );
      await tester.pump();
      expect(native.calls, ['restore']);
    });

    testWidgets('with view-only mode, which draws the cursor where the host reports it', (
      tester,
    ) async {
      final (s, _) = await shown(tester);
      await s.setViewOnly(true);
      await tester.pump();
      await tester.pump();
      expect(native.calls, ['restore']);
      expect(_localPointer(), SystemMouseCursors.basic);
      // View-only has no hand to follow: the position the host reports is drawn.
      s.emitCursor(
        RemoteCursor(
          shape: s.currentCursor.shape,
          position: const Offset(1000, 400),
          displayId: 1,
        ),
      );
      await tester.pump();
      expect(_cursorLayer(tester), paintsExactlyCountTimes(#drawImageRect, 1));
    });

    testWidgets('when the session ends', (tester) async {
      final (s, _) = await shown(tester);
      s.emitState(const SessionState(SessionStateKind.closed, closeReason: 'remote'));
      await tester.pump();
      await tester.pump();
      expect(native.calls, ['restore']);
    });

    testWidgets('when the picture goes away', (tester) async {
      await shown(tester);
      await tester.pumpWidget(const SizedBox());
      expect(native.calls, ['restore']);
    });

    testWidgets('when the other side hides its cursor', (tester) async {
      final (s, _) = await shown(tester);
      s.emitCursor(const RemoteCursor(displayId: 1, visible: false));
      await tester.pump();
      expect(native.calls, ['restore']);
    });
  });

  group('without input permission', () {
    testWidgets('the pointer stays the system one and the host position is drawn', (
      tester,
    ) async {
      final client = MockKubeDeskClient(options: const MockOptions.test(cursorFollow: true));
      await client.start(dataDir: '.');
      final session =
          (await tester.runAsync(() => client.connect(const ConnectRequest(peerId: 'demo'))))!
              as MockRemoteSession;
      addTearDown(session.close);
      await pumpSession(
        tester,
        SessionPage(session: session),
        controls: FakeWindowControls(),
      );
      await tester.pump();
      final g = await _mouse(tester, const Offset(500, 300));
      // Input is live: the pointer wears the remote shape, nothing else is drawn.
      expect(native.shown, 1);
      expect(_cursorLayer(tester), _notDrawn);

      native.calls.clear();
      session.simulatePermissions({SessionPermission.view});
      await tester.pump();
      await tester.pump();
      expect(native.calls, ['restore']);
      await g.moveTo(const Offset(510, 300));
      await tester.pump();
      expect(_localPointer(), SystemMouseCursors.basic);
      expect(_cursorLayer(tester), paintsExactlyCountTimes(#drawImageRect, 1));
    });
  });
}
