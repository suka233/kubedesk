import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/remote_picture.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_live.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';

import '_touch_support.dart';

/// A canvas that only remembers what was drawn.
class _Canvas implements ui.Canvas {
  final List<({ui.Rect dst, ui.Rect src})> images = [];
  int paths = 0;

  @override
  void drawImageRect(ui.Image image, ui.Rect src, ui.Rect dst, ui.Paint paint) =>
      images.add((dst: dst, src: src));

  @override
  void drawPath(ui.Path path, ui.Paint paint) => paths++;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

ui.Image _shape(int w, int h) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint());
  final picture = recorder.endRecording();
  final image = picture.toImageSync(w, h);
  picture.dispose();
  return image;
}

/// How the cursor is drawn: where the engine says it is, as big as its picture is,
/// whatever the zoom, and as the other computer says (its shape, and whether it
/// is there at all).
void main() {
  late RemoteViewController view;
  late TouchEngine engine;
  late StreamController<RemoteCursor> remote;
  late StreamValue<RemoteCursor> reported;
  late ui.Image arrow;

  setUp(() {
    // 400 x 400 view of an 800 x 800 display: half a view pixel per remote pixel.
    view = newView();
    engine = TouchEngine(
      view: view,
      sink: RecordingSink(),
      config: plain,
      initialCursor: const Offset(400, 200),
    );
    arrow = _shape(24, 28);
    remote = StreamController<RemoteCursor>.broadcast();
    reported = StreamValue(
      remote.stream,
      RemoteCursor(shape: arrow, hotspot: const Offset(1, 1), position: const Offset(10, 10)),
    );
    addTearDown(() {
      engine.dispose();
      reported.dispose();
      unawaited(remote.close());
    });
  });

  _Canvas draw() {
    final canvas = _Canvas();
    CursorPainter(view: view, engine: engine, cursor: reported).paint(canvas, view.viewport);
    return canvas;
  }

  testWidgets('is drawn where the engine put it, not where the other side says it is', (
    tester,
  ) async {
    final c = draw();
    expect(c.images, hasLength(1));
    final at = view.toView(engine.cursor);
    expect(at, const Offset(200, 100));
    // The hotspot of the bitmap is on the cursor's place.
    final dst = c.images.single.dst;
    expect(dst.left, closeTo(200 - 1 * kMinCursorScale, 1e-9));
    expect(dst.top, closeTo(100 - 1 * kMinCursorScale, 1e-9));
  });

  testWidgets('is the other computer\'s while the phone\'s own pointer is apart from it', (
    tester,
  ) async {
    engine.independentPointer = true;
    final c = draw();
    // The cursor is where the other computer says it is (10, 10), not at the engine's pointer.
    expect(view.toView(const Offset(10, 10)), const Offset(5, 5));
    expect(c.images.single.dst.left, closeTo(5 - 1 * kMinCursorScale, 1e-9));
    expect(c.images.single.dst.top, closeTo(5 - 1 * kMinCursorScale, 1e-9));
    // Not drawn before the other computer has said where it is.
    remote.add(RemoteCursor(shape: arrow, hotspot: const Offset(1, 1)));
    await tester.pump();
    expect(draw().images, isEmpty);
  });

  testWidgets('follows the engine at once as the finger moves it', (tester) async {
    engine
      ..pointerDown(1, const Offset(100, 100))
      ..pointerMove(1, const Offset(140, 100));
    final c = draw();
    // 40 view pixels of the finger are 80 remote pixels, 40 view pixels of the cursor.
    expect(view.toView(engine.cursor).dx, 240);
    expect(c.images.single.dst.left, closeTo(240 - kMinCursorScale, 1e-9));
    engine.cancelAll();
  });

  testWidgets('is not drawn while the other computer says it is hidden', (tester) async {
    remote.add(RemoteCursor(shape: arrow, visible: false));
    await tester.pump();
    expect(draw().images, isEmpty);
    expect(draw().paths, 0);
    remote.add(RemoteCursor(shape: arrow, hotspot: const Offset(1, 1)));
    await tester.pump();
    expect(draw().images, hasLength(1));
  });

  testWidgets('is drawn once a finger moved it, whatever the other computer says of its pointer', (
    tester,
  ) async {
    remote.add(RemoteCursor(shape: arrow, visible: false));
    await tester.pump();
    expect(draw().images, isEmpty);
    engine
      ..pointerDown(1, const Offset(100, 100))
      ..pointerMove(1, const Offset(140, 100));
    expect(draw().images, hasLength(1));
    // It hides again when the other computer says so, until the next move.
    engine.remoteCursorHidden();
    expect(draw().images, isEmpty);
    engine.pointerMove(1, const Offset(150, 100));
    expect(draw().images, hasLength(1));
    // Not while the phone's own pointer is apart from it: what is drawn is theirs.
    engine.independentPointer = true;
    remote.add(RemoteCursor(shape: arrow, visible: false, position: const Offset(10, 10)));
    await tester.pump();
    expect(draw().images, isEmpty);
    engine.cancelAll();
  });

  testWidgets('has the shape the other computer reports', (tester) async {
    expect(draw().images.single.src, const Rect.fromLTWH(0, 0, 24, 28));
    remote.add(RemoteCursor(shape: _shape(10, 20), hotspot: const Offset(5, 10)));
    await tester.pump();
    final c = draw();
    expect(c.images.single.src, const Rect.fromLTWH(0, 0, 10, 20));
    expect(c.images.single.dst.width, closeTo(10 * kMinCursorScale, 1e-9));
    expect(c.images.single.dst.left, closeTo(200 - 5 * kMinCursorScale, 1e-9));
  });

  testWidgets('is a plain arrow when the shape is not known', (tester) async {
    remote.add(const RemoteCursor());
    await tester.pump();
    final c = draw();
    expect(c.images, isEmpty);
    expect(c.paths, 2, reason: 'the arrow and its outline');
  });

  testWidgets('does not change size with the zoom of the picture', (tester) async {
    final before = draw().images.single.dst.size;
    view.zoomBy(3, const Offset(200, 200));
    engine.resetCursor(const Offset(400, 400));
    final after = draw().images.single.dst.size;
    expect(after.width, closeTo(before.width, 1e-9));
    expect(after.height, closeTo(before.height, 1e-9));
    expect(before.width, closeTo(24 * kMinCursorScale, 1e-9));
    expect(before.height, closeTo(28 * kMinCursorScale, 1e-9));
    view.zoomBy(1 / 3, const Offset(200, 200));
    expect(draw().images.single.dst.width, closeTo(before.width, 1e-9));
  });

  testWidgets('has a smallest size, and grows only with a fit that is larger', (tester) async {
    expect(cursorDrawScale(view), kMinCursorScale);
    // A small display on a big screen: fitted it is shown 3 view pixels to one remote pixel.
    final big = RemoteViewController()
      ..configure(viewport: const Size(900, 900), remote: const Size(300, 300));
    expect(big.fitScale, 3);
    expect(cursorDrawScale(big), 3);
    // A pinch on that does not change it either.
    big.zoomBy(1.5, Offset.zero);
    expect(cursorDrawScale(big), 3);
  });

  testWidgets('is not drawn without a picture or far off the screen', (tester) async {
    engine.resetCursor(const Offset(400, 200));
    view.configure(viewport: const Size(400, 400), remote: Size.zero);
    expect(draw().images, isEmpty);
    view.configure(viewport: const Size(400, 400), remote: const Size(800, 800));
    view.zoomBy(8, Offset.zero);
    // The cursor is far out of sight now.
    engine.resetCursor(const Offset(700, 700));
    expect(draw().images, isEmpty);
  });

  testWidgets('shows in a single window too: a surface with a window size draws it', (
    tester,
  ) async {
    // The painter does not care what the picture is: display or window.
    view.configure(viewport: const Size(400, 400), remote: const Size(386, 720));
    engine.resetCursor(const Offset(193, 360));
    expect(draw().images, hasLength(1));
  });
}
