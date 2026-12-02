import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/collab/collab_paint.dart';
import 'package:kubedesk_mobile/features/collab/ink_layer.dart';
import 'package:kubedesk_mobile/features/collab/ink_paint.dart';
import 'package:kubedesk_mobile/features/collab/session_collab.dart';
import 'package:kubedesk_mobile/features/collab/session_ink.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_live.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/collab_room.dart';
import '../../support/harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// An animation starts its clock at the second frame after a change.
Future<void> later(WidgetTester tester, [int millis = 300]) async {
  await tester.pump();
  await tester.pump(ms(16));
  await tester.pump(ms(millis));
}

const _red = 0xD7263DFF;
const _blue = 0x1B6CA8FF;
const _green = 0x2E9E5BFF;

AnnotationStyle style(
  int rgba, {
  AnnotationTool tool = AnnotationTool.pen,
  double width = 6,
  Duration fade = Duration.zero,
}) => AnnotationStyle(tool: tool, rgba: rgba, widthPx: width, fadeAfter: fade);

/// A stroke across the picture by [who]: its id.
int draw(
  CollabTestSession s,
  int who,
  AnnotationStyle style, {
  int display = 1,
  List<AnnotationPoint>? points,
  bool end = true,
}) {
  final path =
      points ??
      const [AnnotationPoint(0.2, 0.3), AnnotationPoint(0.5, 0.6), AnnotationPoint(0.7, 0.4)];
  final id = s.mockSharedAnnotations.simulateStart(
    who,
    displayId: display,
    style: style,
    point: path.first,
  );
  s.mockSharedAnnotations.simulatePoints(who, id, path.skip(1).toList());
  if (end) s.mockSharedAnnotations.simulateEnd(who, id);
  return id;
}

class Opened {
  Opened(this.session, this.clock, this.ids);

  final CollabTestSession session;
  final HandClock clock;
  final Map<String, int> ids;

  int get mira => ids['Mira']!;
  int get jun => ids['Jun']!;
}

Finder get inkPaint =>
    find.descendant(of: find.byType(InkLayer), matching: find.byType(CustomPaint));

SessionInk inkOf(WidgetTester tester) =>
    tester.widget<RemoteSurface>(find.byType(RemoteSurface)).ink!;

Future<Opened> open(
  WidgetTester tester, {
  int others = 2,
  Size size = kPhone,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  void Function(CollabTestSession s, Map<String, int> ids)? before,
  bool settle = true,
  TouchMode mode = TouchMode.touchpad,
}) async {
  skipSessionCoach();
  final clock = HandClock();
  useHandClock(clock);
  final prefs = MobilePrefs();
  await prefs.setTouchMode(mode);
  final session = CollabTestSession();
  final ids = fillRoom(session, others: others);
  before?.call(session, ids);
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    prefs: prefs,
    size: size,
    settings: settings,
    settle: settle,
  );
  return Opened(session, clock, ids);
}

Future<void> leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

Color fillOf(int index, {Brightness brightness = Brightness.light}) =>
    ParticipantPalette.solid(index, brightness);

/// The same colour to the eight bits that are drawn (the alpha within one step).
bool _same(Color a, Color b) =>
    (a.toARGB32() & 0xFFFFFF) == (b.toARGB32() & 0xFFFFFF) &&
    ((a.toARGB32() >> 24) - (b.toARGB32() >> 24)).abs() <= 1;

/// A name tag in [fill], with its corner at [at] when that is given.
PaintPatternPredicate tag(Color fill, {Offset? at}) => (method, arguments) {
  if (method != #drawRRect) return false;
  final r = arguments[0] as RRect;
  final p = arguments[1] as Paint;
  if (p.style != PaintingStyle.fill || !_same(p.color, fill)) return false;
  return at == null || ((r.left - at.dx).abs() < 0.5 && (r.top - at.dy).abs() < 0.5);
};

void main() {
  group('what is drawn', () {
    testWidgets('each author in their own colour, in the order they started', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red));
      draw(o.session, o.jun, style(_blue));
      await tester.pump();
      expect(
        inkPaint,
        paints
          ..path(color: const Color(0xFFD7263D))
          ..path(color: const Color(0xFF1B6CA8)),
      );
      expect(inkOf(tester).strokes.map((s) => s.participantId), [o.mira, o.jun]);
      await leave(tester);
    });

    testWidgets('an author who changed the colour is drawn in the colour they chose', (
      tester,
    ) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_green));
      await tester.pump();
      expect(inkPaint, paints..path(color: const Color(0xFF2E9E5B)));
      await leave(tester);
    });

    testWidgets('a highlighter keeps 96 of 255 of its colour', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(0xFFD400FF, tool: AnnotationTool.highlighter, width: 20));
      await tester.pump();
      expect(
        inkPaint,
        paints..path(color: const Color(0xFFFFD400).withValues(alpha: 96 / 255)),
      );
      await leave(tester);
    });

    testWidgets('an arrow, a rectangle and a dot each make a mark', (tester) async {
      final o = await open(tester);
      draw(
        o.session,
        o.mira,
        style(_red, tool: AnnotationTool.arrow),
        points: const [AnnotationPoint(0.1, 0.1), AnnotationPoint(0.4, 0.4)],
      );
      draw(
        o.session,
        o.mira,
        style(_blue, tool: AnnotationTool.rectangle),
        points: const [AnnotationPoint(0.5, 0.5), AnnotationPoint(0.9, 0.8)],
      );
      draw(o.session, o.jun, style(_green), points: const [AnnotationPoint(0.5, 0.2)]);
      await tester.pump();
      expect(
        inkPaint,
        paints
          ..path(color: const Color(0xFFD7263D))
          ..path(color: const Color(0xFF1B6CA8))
          ..circle(color: const Color(0xFF2E9E5B)),
      );
      await leave(tester);
    });

    testWidgets('an eraser leaves nothing, and a removed stroke goes', (tester) async {
      final o = await open(tester);
      final id = draw(o.session, o.mira, style(_red));
      draw(o.session, o.jun, style(_blue, tool: AnnotationTool.eraser));
      await tester.pump();
      expect(inkOf(tester).strokes, hasLength(1));
      o.session.mockSharedAnnotations.apply(SharedAnnotationRemoved(o.mira, [id]));
      await tester.pump();
      expect(inkOf(tester).strokes, isEmpty);
      expect(inkPaint, paintsNothing);
      await leave(tester);
    });

    testWidgets('a shape keeps its first and its latest point only', (tester) async {
      final o = await open(tester);
      final id = o.session.mockSharedAnnotations.simulateStart(
        o.mira,
        displayId: 1,
        style: style(_red, tool: AnnotationTool.rectangle),
        point: const AnnotationPoint(0.1, 0.1),
      );
      for (final x in [0.2, 0.3, 0.4]) {
        o.session.mockSharedAnnotations.simulatePoints(o.mira, id, [AnnotationPoint(x, x)]);
      }
      await tester.pump();
      final stroke = inkOf(tester).strokes.single;
      expect(stroke.points.map((p) => p.x), [0.1, 0.4]);
      await leave(tester);
    });

    testWidgets('clearing one person wipes theirs, clearing all wipes everything', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red));
      draw(o.session, o.jun, style(_blue));
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: false);
      await tester.pump();
      expect(inkOf(tester).strokes.map((s) => s.participantId), [o.jun]);
      o.session.mockSharedAnnotations.simulateClear(o.jun, all: true);
      await tester.pump();
      expect(inkOf(tester).strokes, isEmpty);
      await leave(tester);
    });

    testWidgets('nothing at all draws nothing, and takes no touch', (tester) async {
      final o = await open(tester);
      expect(inkPaint, paintsNothing);
      // A tap goes through the layer to the picture.
      final g = await tester.startGesture(const Offset(195, 422));
      await tester.pump(ms(60));
      await g.up();
      await tester.pump();
      expect(o.session.debugInputLog.where((l) => l.startsWith('button')), isNotEmpty);
      await leave(tester);
    });

    testWidgets('is not in the semantics tree', (tester) async {
      final handle = tester.ensureSemantics();
      final o = await open(tester);
      draw(o.session, o.mira, style(_red));
      await tester.pump();
      expect(
        find.descendant(of: find.byType(InkLayer), matching: find.byType(Semantics)),
        findsNothing,
      );
      handle.dispose();
      await leave(tester);
    });
  });

  group('where it is drawn', () {
    testWidgets('on the picture: scaled to it, and following zoom and pan', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red));
      await tester.pump();
      final surface = tester.widget<RemoteSurface>(find.byType(RemoteSurface));
      final view = surface.view;
      var picture = view.picture;
      expect(
        inkPaint,
        paints
          ..save()
          ..translate(x: picture.left, y: picture.top)
          ..scale(x: picture.width / view.remote.width)
          ..path(color: const Color(0xFFD7263D)),
      );

      view.zoomBy(2, const Offset(300, 300));
      await tester.pump();
      picture = view.picture;
      expect(view.scale, greaterThan(0));
      expect(
        inkPaint,
        paints
          ..save()
          ..translate(x: picture.left, y: picture.top)
          ..scale(x: picture.width / view.remote.width)
          ..path(color: const Color(0xFFD7263D)),
      );
      await leave(tester);
    });

    testWidgets('a fraction is of the pixels from the first to the last', (tester) async {
      final stroke = InkStroke(
        strokeId: 1,
        participantId: 2,
        displayId: 1,
        style: style(_red),
        points: const [AnnotationPoint(0, 0), AnnotationPoint(1, 1)],
      );
      final path = strokePath(stroke, const Size(1919, 1079))!;
      expect(path.getBounds(), const Rect.fromLTRB(0, 0, 1919, 1079));
    });

    testWidgets('an arrow has wings of min(max(4 widths, 12), 0.55 of its length) at 30 degrees', (
      tester,
    ) async {
      const from = Offset(0, 0);
      final long = arrowPath(from, const Offset(400, 0), 6).getBounds();
      // Wings of 24 px, 30 degrees back from the tip: they reach 24 * sin(30) = 12 to each side.
      expect(long.top, closeTo(-12, 0.01));
      expect(long.bottom, closeTo(12, 0.01));
      expect(long.right, 400);
      // A short arrow has short wings: 0.55 of 20 is 11.
      final short = arrowPath(from, const Offset(20, 0), 6).getBounds();
      expect(short.top, closeTo(-5.5, 0.01));
      // A thin pen gets the least wing, 12.
      final thin = arrowPath(from, const Offset(400, 0), 1).getBounds();
      expect(thin.top, closeTo(-6, 0.01));
    });

    test('a pen curves through the midpoints of its samples', () {
      final path = smoothPath(const [Offset(0, 0), Offset(10, 0), Offset(10, 10)]);
      final metric = path.computeMetrics().single;
      var nearest = double.infinity;
      for (var d = 0.0; d <= metric.length; d += 0.25) {
        nearest = nearest < (metric.getTangentForOffset(d)!.position - const Offset(10, 0)).distance
            ? nearest
            : (metric.getTangentForOffset(d)!.position - const Offset(10, 0)).distance;
      }
      // The corner is cut, and the line still ends where the pen went last.
      expect(nearest, greaterThan(2));
      expect(metric.getTangentForOffset(metric.length)!.position, const Offset(10, 10));
    });

    testWidgets('only what belongs to the display on screen', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red), display: 1);
      draw(o.session, o.jun, style(_blue), display: 2);
      await tester.pump();
      expect(inkPaint, paints..path(color: const Color(0xFFD7263D)));
      expect(inkPaint, isNot(paints..path(color: const Color(0xFF1B6CA8))));

      await o.session.selectDisplay(2);
      await later(tester);
      expect(inkPaint, paints..path(color: const Color(0xFF1B6CA8)));
      expect(inkPaint, isNot(paints..path(color: const Color(0xFFD7263D))));
      await leave(tester);
    });

    testWidgets('thin ink is kept visible on a small picture', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red, width: 2));
      await tester.pump();
      // The picture is a fifth of the display: two pixels would be less than half a pixel.
      final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
      expect(2 * view.scale, lessThan(kInkMinWidth));
      final scale = view.picture.width / view.remote.width;
      final wanted = Float32List.fromList([kInkMinWidth / scale])[0];
      expect(inkPaint, paints..path(color: const Color(0xFFD7263D), strokeWidth: wanted));
      await leave(tester);
    });

    testWidgets('not in a window: the strokes are those of a display', (tester) async {
      final session = CollabTestSession();
      fillRoom(session);
      final live = SessionLive(session);
      final view = RemoteViewController();
      final engine = TouchEngine(view: view, sink: SessionMouseSink(session));
      final ink = SessionInk(session.sharedAnnotations!);
      addTearDown(() {
        engine.dispose();
        ink.dispose();
        view.dispose();
        live.dispose();
      });
      draw(session, 2, style(_red));
      Widget surface({Size? window}) => Scaffold(
        body: RemoteSurface(
          session: session,
          live: live,
          view: view,
          engine: engine,
          ink: ink,
          windowSize: window,
        ),
      );
      await pumpMobileApp(tester, surface());
      expect(find.byType(InkLayer), findsOneWidget);
      expect(inkPaint, paints..path(color: const Color(0xFFD7263D)));
      await tester.pumpWidget(KdApp(home: surface(window: const Size(800, 600))));
      await tester.pump();
      expect(find.byType(InkLayer), findsNothing);
      engine.cancelAll();
    });
  });

  group('the first frame', () {
    testWidgets('has the ink that was there before, with nobody drawing it', (tester) async {
      final o = await open(
        tester,
        settle: false,
        before: (s, ids) {
          draw(s, ids['Mira']!, style(_red));
          draw(
            s,
            ids['Jun']!,
            style(_blue),
            points: const [AnnotationPoint(0.1, 0.1), AnnotationPoint(0.9, 0.9)],
          );
        },
      );
      // No pump after the first frame: it is already there.
      expect(
        inkPaint,
        paints
          ..path(color: const Color(0xFFD7263D))
          ..path(color: const Color(0xFF1B6CA8)),
      );
      expect(inkOf(tester).authors, isEmpty);
      await tester.pumpAndSettle();
      await leave(tester);
      expect(o.session, isNotNull);
    });

    testWidgets('ink that was still being drawn is there too, and keeps growing', (tester) async {
      late int id;
      final o = await open(
        tester,
        settle: false,
        before: (s, ids) {
          id = draw(s, ids['Mira']!, style(_red), end: false);
        },
      );
      expect(inkPaint, paints..path(color: const Color(0xFFD7263D)));
      final before = inkOf(tester).strokes.single.points.length;
      o.session.mockSharedAnnotations.simulatePoints(o.mira, id, const [AnnotationPoint(0.9, 0.9)]);
      await tester.pump();
      expect(inkOf(tester).strokes.single.points.length, before + 1);
      await tester.pumpAndSettle();
      await leave(tester);
    });

    testWidgets('a new snapshot replaces what was there', (tester) async {
      final o = await open(tester, before: (s, ids) => draw(s, ids['Mira']!, style(_red)));
      expect(inkOf(tester).strokes, hasLength(1));
      o.session.mockSharedAnnotations.simulateSnapshot(const []);
      await tester.pump();
      expect(inkOf(tester).strokes, isEmpty);
      await leave(tester);
    });

    testWidgets('a session without a shared whiteboard has no layer at all', (tester) async {
      skipSessionCoach();
      final session = CollabTestSession(peerPlatform: DevicePlatform.android);
      fillRoom(session);
      await pumpMobileApp(tester, SessionPage(session: session));
      expect(session.sharedAnnotations!.supported, isFalse);
      expect(inkPaint, paintsNothing);
      await leave(tester);
    });
  });

  group('who is drawing', () {
    testWidgets('a name hangs by the pen while they draw, and stays 1.2 seconds after', (
      tester,
    ) async {
      final o = await open(tester);
      final ink = inkOf(tester);
      expect(ink.authors, isEmpty);
      final id = draw(o.session, o.mira, style(_red), end: false);
      await tester.pump();
      expect(ink.authors.map((a) => a.participantId), [o.mira]);
      // A tag in the colour of the author, not of the stroke.
      expect(
        inkPaint,
        paints
          ..path(color: const Color(0xFFD7263D))
          ..something(tag(fillOf(1))),
      );

      // Still drawing: as long as it takes.
      o.clock.advance(const Duration(seconds: 20));
      await tester.pump(ms(16));
      expect(ink.authors, hasLength(1));

      o.session.mockSharedAnnotations.simulateEnd(o.mira, id);
      await tester.pump();
      o.clock.advance(const Duration(milliseconds: 1150));
      await tester.pump(ms(16));
      expect(ink.authors.single.alphaAt(o.clock.now), 1);
      expect(inkPaint, paints..something(tag(fillOf(1))));

      // Then it fades within 0.4 s.
      o.clock.advance(const Duration(milliseconds: 250));
      await tester.pump(ms(16));
      final half = ink.authors.single.alphaAt(o.clock.now);
      expect(half, closeTo(0.5, 0.05));
      expect(inkPaint, paints..something(tag(fillOf(1).withValues(alpha: half))));

      o.clock.advance(const Duration(milliseconds: 300));
      await tester.pump(ms(16));
      expect(ink.authors, isEmpty);
      // The stroke itself stays.
      expect(ink.strokes, hasLength(1));
      await leave(tester);
    });

    testWidgets('the tag follows the tip of the pen', (tester) async {
      final o = await open(tester);
      final id = draw(o.session, o.mira, style(_red), end: false);
      await tester.pump();
      final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
      Offset tip(AnnotationPoint p) =>
          view.toView(Offset(p.x * (view.remote.width - 1), p.y * (view.remote.height - 1)));
      final last = inkOf(tester).strokes.single.points.last;
      final first = tip(last) + InkLabels.gap;
      expect(inkPaint, paints..something(tag(fillOf(1), at: first)));

      o.session.mockSharedAnnotations.simulatePoints(o.mira, id, const [AnnotationPoint(0.3, 0.8)]);
      await tester.pump();
      final moved = tip(const AnnotationPoint(0.3, 0.8)) + InkLabels.gap;
      expect(inkPaint, paints..something(tag(fillOf(1), at: moved)));
      await leave(tester);
    });

    testWidgets('one name for each person, two people at once have two', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red), end: false);
      draw(o.session, o.jun, style(_blue), end: false);
      // Mira starts another stroke while the first is still there: still one name.
      draw(o.session, o.mira, style(_red), end: false);
      await tester.pump();
      final ink = inkOf(tester);
      expect(ink.authors.map((a) => a.participantId), unorderedEquals([o.mira, o.jun]));
      expect(
        inkPaint,
        paints
          ..something(tag(fillOf(1)))
          ..something(tag(fillOf(2))),
      );
      await leave(tester);
    });

    testWidgets('not for my own ink, not for the ink of a snapshot', (tester) async {
      final o = await open(tester);
      draw(o.session, o.session.meId, style(_red), end: false);
      await tester.pump();
      expect(inkOf(tester).authors, isEmpty);

      final other = CollabTestSession();
      fillRoom(other);
      draw(other, 2, style(_blue), end: false);
      o.session.mockSharedAnnotations.simulateSnapshot(other.mockSharedAnnotations.snapshot);
      await tester.pump();
      expect(inkOf(tester).strokes, hasLength(1));
      expect(inkOf(tester).authors, isEmpty);
      await leave(tester);
    });

    testWidgets('goes when the stroke is wiped, or the person leaves', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red), end: false);
      draw(o.session, o.jun, style(_blue), end: false);
      await tester.pump();
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: false);
      await tester.pump();
      expect(inkOf(tester).authors.map((a) => a.participantId), [o.jun]);
      o.session.room.simulateLeave(o.jun);
      await later(tester);
      // The stroke is the host's to remove; a name with nobody behind it is not drawn.
      expect(inkPaint, isNot(paints..something(tag(fillOf(2)))));
      await leave(tester);
    });

    testWidgets('turns to the other side of the pen near the edge, and stays on screen', (
      tester,
    ) async {
      final o = await open(tester);
      draw(
        o.session,
        o.mira,
        style(_red),
        points: const [AnnotationPoint(0.9, 0.5), AnnotationPoint(0.99, 0.95)],
        end: false,
      );
      await tester.pump();
      final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
      final tip = view.toView(
        Offset(0.99 * (view.remote.width - 1), 0.95 * (view.remote.height - 1)),
      );
      // Not to the right of the tip, where it would be cut off: to its left, inside the view.
      final width = TagPainter(const TextStyle()).widthOf('Mira');
      expect(width, greaterThan(0));
      var seen = false;
      expect(
        inkPaint,
        paints..something((method, arguments) {
          if (method != #drawRRect) return false;
          final r = arguments[0] as RRect;
          final p = arguments[1] as Paint;
          if (p.style != PaintingStyle.fill || !_same(p.color, fillOf(1))) return false;
          seen = true;
          return r.right <= 390 - InkLabels.edge + 0.5 && r.right < tip.dx && r.top > tip.dy;
        }),
      );
      expect(seen, isTrue);
      await leave(tester);
    });

    test('the tag sits right and below the tip, and goes round it near an edge', () {
      const view = Size(390, 800);
      Rect at(Offset tip) => InkLabels.place(tip, view, 60);
      expect(at(const Offset(100, 100)).topLeft, const Offset(112, 114));
      // Too close to the right edge: to the left of the tip.
      expect(at(const Offset(370, 100)).right, lessThan(370));
      // Too close to the bottom: above the tip.
      expect(at(const Offset(100, 790)).bottom, lessThan(790));
      // In a corner: both, and never out of the view.
      final corner = at(const Offset(389, 799));
      expect(corner.right, lessThanOrEqualTo(view.width - InkLabels.edge));
      expect(corner.bottom, lessThanOrEqualTo(view.height - InkLabels.edge));
      // A tip at the top left is not pushed out either.
      expect(at(const Offset(-10, -10)).left, greaterThanOrEqualTo(InkLabels.edge));
    });

    testWidgets('with reduced motion it goes at once and does not fade', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final o = await open(tester);
      draw(o.session, o.mira, style(_red));
      await tester.pump();
      final ink = inkOf(tester);
      o.clock.advance(const Duration(milliseconds: 1100));
      await tester.pump(ms(16));
      expect(ink.authors, hasLength(1));
      expect(ink.authors.single.alphaAt(o.clock.now, reduced: true), 1);
      o.clock.advance(const Duration(milliseconds: 150));
      await tester.pump(ms(16));
      expect(ink.authors, isEmpty);
      await leave(tester);
    });

    testWidgets('is drawn in the colour of the theme', (tester) async {
      final o = await open(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, theme: ThemeSetting.dark),
      );
      draw(o.session, o.mira, style(_red), end: false);
      await tester.pump();
      expect(inkPaint, paints..something(tag(fillOf(1, brightness: Brightness.dark))));
      await leave(tester);
    });
  });

  group('ink that fades', () {
    testWidgets('waits, then goes within 0.4 seconds, and a plain stroke stays', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red, fade: const Duration(seconds: 2)));
      draw(o.session, o.jun, style(_blue));
      await tester.pump();
      final ink = inkOf(tester);
      expect(ink.strokes, hasLength(2));
      expect(ink.animating, isTrue);

      o.clock.advance(const Duration(milliseconds: 1900));
      await tester.pump(ms(16));
      expect(inkPaint, paints..path(color: const Color(0xFFD7263D)));

      o.clock.advance(const Duration(milliseconds: 300));
      await tester.pump(ms(16));
      // 200 ms into the fade of 400: half.
      expect(
        inkPaint,
        paints
          ..path(color: const Color(0xFFD7263D).withValues(alpha: 0.5))
          ..path(color: const Color(0xFF1B6CA8)),
      );

      o.clock.advance(const Duration(milliseconds: 300));
      await tester.pump(ms(16));
      expect(ink.strokes.map((s) => s.participantId), [o.jun]);
      expect(ink.animating, isFalse);
      expect(inkPaint, paints..path(color: const Color(0xFF1B6CA8)));
      await leave(tester);
    });

    testWidgets('the frames stop once nothing is left to fade', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red, fade: const Duration(milliseconds: 500)));
      await tester.pump();
      o.clock.advance(const Duration(seconds: 2));
      await tester.pump(ms(16));
      expect(inkOf(tester).strokes, isEmpty);
      // Nothing asks for frames any more.
      await tester.pumpAndSettle();
      await leave(tester);
    });

    testWidgets('with reduced motion it goes when the fade would have begun', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final o = await open(tester);
      draw(o.session, o.mira, style(_red, fade: const Duration(seconds: 2)));
      await tester.pump();
      o.clock.advance(const Duration(milliseconds: 1900));
      await tester.pump(ms(16));
      expect(inkPaint, paints..path(color: const Color(0xFFD7263D)));
      o.clock.advance(const Duration(milliseconds: 200));
      await tester.pump(ms(16));
      expect(inkOf(tester).strokes, isEmpty);
      await leave(tester);
    });
  });

  group('when somebody wipes it all', () {
    testWidgets('says who, if there was ink to see, for three seconds', (tester) async {
      final o = await open(tester);
      draw(o.session, o.jun, style(_blue));
      await tester.pump();
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: true);
      await later(tester);
      expect(find.text('Mira cleared all ink'), findsOneWidget);
      expect(inkOf(tester).strokes, isEmpty);
      await tester.pump(ms(3200));
      expect(find.text('Mira cleared all ink'), findsNothing);
      await leave(tester);
    });

    testWidgets('says it in Chinese', (tester) async {
      final o = await open(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      draw(o.session, o.jun, style(_blue));
      await tester.pump();
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: true);
      await later(tester);
      expect(find.text('Mira 清空了全部笔迹'), findsOneWidget);
      await tester.pump(ms(3200));
      await leave(tester);
    });

    testWidgets('the computer itself is named as well', (tester) async {
      final o = await open(tester);
      draw(o.session, o.jun, style(_blue));
      await tester.pump();
      o.session.simulateRemoteAnnotationClear();
      await later(tester);
      expect(find.text('This computer cleared all ink'), findsOneWidget);
      await tester.pump(ms(3200));
      await leave(tester);
    });

    testWidgets('is quiet when nothing was on screen', (tester) async {
      final o = await open(tester);
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: true);
      await later(tester);
      expect(find.textContaining('cleared all ink'), findsNothing);

      // Ink on the display that is not shown does not count.
      draw(o.session, o.jun, style(_blue), display: 2);
      await tester.pump();
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: true);
      await later(tester);
      expect(find.textContaining('cleared all ink'), findsNothing);
      await leave(tester);
    });

    testWidgets('is quiet when the ink had faded already', (tester) async {
      final o = await open(tester);
      draw(o.session, o.jun, style(_blue, fade: const Duration(seconds: 1)));
      await tester.pump();
      o.clock.advance(const Duration(seconds: 2));
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: true);
      await later(tester);
      expect(find.textContaining('cleared all ink'), findsNothing);
      await leave(tester);
    });

    testWidgets('is quiet when somebody only clears their own, or is not in the room', (
      tester,
    ) async {
      final o = await open(tester);
      draw(o.session, o.jun, style(_blue));
      draw(o.session, o.mira, style(_red));
      await tester.pump();
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: false);
      await later(tester);
      expect(find.textContaining('cleared all ink'), findsNothing);

      o.session.mockSharedAnnotations.simulateClear(99, all: true);
      await later(tester);
      expect(find.textContaining('cleared all ink'), findsNothing);
      expect(inkOf(tester).strokes, isEmpty);
      await leave(tester);
    });

    testWidgets('is quiet for what this phone did itself', (tester) async {
      final o = await open(tester);
      draw(o.session, o.jun, style(_blue));
      await tester.pump();
      o.session.mockSharedAnnotations.simulateClear(o.session.meId, all: true);
      await later(tester);
      expect(find.textContaining('cleared all ink'), findsNothing);
      await leave(tester);
    });

    testWidgets('is read out as a note', (tester) async {
      final handle = tester.ensureSemantics();
      final o = await open(tester);
      draw(o.session, o.jun, style(_blue));
      await tester.pump();
      o.session.mockSharedAnnotations.simulateClear(o.mira, all: true);
      await later(tester);
      final note = find.byKey(const ValueKey('collab-toast-inkCleared'));
      final node = tester.getSemantics(note);
      expect(node.label, 'Mira cleared all ink');
      expect(node.flagsCollection.isLiveRegion, isTrue);
      await tester.pump(ms(3200));
      handle.dispose();
      await leave(tester);
    });
  });

  group('the model', () {
    ({
      SessionInk ink,
      SessionCollab collab,
      CollabTestSession session,
      HandClock clock,
      VoidCallback close,
    })
    model({
      bool Function()? canSee,
      int? Function()? shownDisplay,
    }) {
      final clock = HandClock();
      final session = CollabTestSession();
      fillRoom(session);
      final collab = SessionCollab(session.collaboration!, clock: clock.read);
      final ink = SessionInk(
        session.sharedAnnotations!,
        collab: collab,
        shownDisplay: shownDisplay ?? () => 1,
        canSee: canSee,
      );
      var closed = false;
      void close() {
        if (closed) return;
        closed = true;
        ink.dispose();
        collab.dispose();
      }

      addTearDown(close);
      return (ink: ink, collab: collab, session: session, clock: clock, close: close);
    }

    testWidgets('does not say anything about ink that is not on screen, a window for one', (
      tester,
    ) async {
      var window = true;
      final m = model(canSee: () => !window);
      draw(m.session, 3, style(_blue));
      m.session.mockSharedAnnotations.simulateClear(2, all: true);
      await tester.pump();
      expect(m.collab.toasts, isEmpty);

      window = false;
      draw(m.session, 3, style(_blue));
      m.session.mockSharedAnnotations.simulateClear(2, all: true);
      await tester.pump();
      expect(m.collab.toasts.single.kind, CollabToastKind.inkCleared);
      expect(m.collab.toasts.single.person!.displayName, 'Mira');
      m.close();
    });

    testWidgets('does not say anything while the display on screen is not known', (tester) async {
      final m = model(shownDisplay: () => null);
      draw(m.session, 3, style(_blue));
      m.session.mockSharedAnnotations.simulateClear(2, all: true);
      await tester.pump();
      expect(m.collab.toasts, isEmpty);
    });

    testWidgets('takes the age of the ink of a snapshot along: what faded already is not there', (
      tester,
    ) async {
      final m = model();
      final old = SharedAnnotationStroke(
        strokeId: 50,
        participantId: 3,
        displayId: 1,
        style: style(_blue, fade: const Duration(seconds: 1)),
        points: const [AnnotationPoint(0.1, 0.1), AnnotationPoint(0.4, 0.4)],
        endedAt: DateTime.now().subtract(const Duration(milliseconds: 1300)),
      );
      m.session.mockSharedAnnotations.simulateSnapshot([old]);
      await tester.pump();
      final stroke = m.ink.strokes.single;
      // 1.3 s since it ended, of which 1 s was the wait: 300 of the 400 ms of the fade are gone.
      expect(stroke.alphaAt(m.ink.now), closeTo(0.25, 0.05));
      m.clock.advance(const Duration(milliseconds: 200));
      m.ink.advance();
      expect(m.ink.strokes, isEmpty);
    });
  });

  group('the magnifier', () {
    testWidgets('shows the ink round the pointer too', (tester) async {
      final o = await open(tester);
      draw(o.session, o.mira, style(_red));
      await tester.pump();
      final engine = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;
      engine.resetCursor(const Offset(960, 540));
      final g = await tester.startGesture(const Offset(195, 600));
      await tester.pump(ms(700));
      expect(engine.magnifier, isNotNull);
      await tester.pump(ms(300));
      expect(find.byType(InkInLoupe), findsOneWidget);
      final loupe = find.descendant(
        of: find.byType(InkInLoupe),
        matching: find.byType(CustomPaint),
      );
      expect(loupe, paints..path(color: const Color(0xFFD7263D)));
      await g.up();
      await tester.pump(ms(300));
      await leave(tester);
    });
  });
}
