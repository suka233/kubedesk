import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderObject, RendererBinding;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/annotation/annotation_live.dart';
import 'package:kubedesk_desktop/features/annotation/ink.dart' show kHighlighterAlpha;
import 'package:kubedesk_desktop/features/annotation/ink_painters.dart';
import 'package:kubedesk_desktop/features/session/native_cursor.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../session/_harness.dart';
import '_annotation_fakes.dart';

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
const _second = RemoteDisplay(id: 2, name: 'Display 2', width: 1000, height: 500);
const _window = Size(1000, 500);

final _button = find.byKey(const ValueKey('annotate-toolbar-button'));
final _bar = find.byKey(const ValueKey('annotate-bar'));
Finder _tool(AnnotationTool tool) => find.byKey(ValueKey('annotate-tool-${tool.name}'));
Finder _color(AnnotationColor color) => find.byKey(ValueKey('annotate-color-${color.name}'));
Finder _width(AnnotationThickness w) => find.byKey(ValueKey('annotate-width-${w.name}'));
final _clear = find.byKey(const ValueKey('annotate-clear'));
final _fade = find.byKey(const ValueKey('annotate-fade'));
final _close = find.byKey(const ValueKey('annotate-close'));

const _cleared = 'The other side cleared the whiteboard. Annotation is closed.';
const _closed = 'The other side closed annotation, so it is closed here too.';
const _revoked = 'You are no longer allowed to annotate. Annotation is closed.';
const _failed = 'Your marks could not be sent, so the other side may not see them.';

Future<void> _pump(
  WidgetTester tester,
  RemoteSession session, {
  Size size = _window,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  VideoScaleMode? scale,
  FakeWindowControls? controls,
}) async {
  // The toolbar stays where the test taps it, however long the test waits.
  SessionViewState.of(session).toolbarPinned = true;
  if (scale != null) SessionViewState.of(session).scaleMode = scale;
  await pumpSession(
    tester,
    SessionPage(session: session),
    size: size,
    controls: controls ?? FakeWindowControls(),
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
}

Future<void> _settle(WidgetTester tester) async {
  // An animation counts from the first frame after it began, so it takes two.
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

/// Turns annotation on with the button of the toolbar.
Future<void> _enter(WidgetTester tester) async {
  await tester.tap(_button);
  await _settle(tester);
}

Future<void> _press(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

/// The fractions of the 2000x1000 display for a position over the 1000x500
/// picture, as the fake writes them.
String _at(Offset local) =>
    '${(local.dx * 2 / 1999).toStringAsFixed(4)},${(local.dy * 2 / 999).toStringAsFixed(4)}';

/// The one mouse of the test; the framework wants a pointer added only once.
TestGesture? _theMouse;

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  var g = _theMouse;
  if (g == null) {
    g = _theMouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: at);
    addTearDown(() {
      _theMouse = null;
      return g!.removePointer();
    });
  }
  await g.moveTo(at);
  await tester.pump();
  return g;
}

/// Drags the mouse over the picture through [points], then lets what is waiting
/// to be sent go.
Future<void> _draw(WidgetTester tester, List<Offset> points) async {
  final g = await _mouse(tester, points.first);
  await g.down(points.first);
  await tester.pump();
  for (final p in points.skip(1)) {
    await g.moveTo(p);
    await tester.pump();
  }
  await g.up();
  await tester.pump(const Duration(milliseconds: 40));
}

AnnotationLive _live(RemoteSession session) => AnnotationLive.of(session)!;

List<InkPainter> _painters(WidgetTester tester) => [
  for (final p in tester.widgetList<CustomPaint>(
    find.descendant(of: find.byType(InkLayer), matching: find.byType(CustomPaint)),
  ))
    p.painter! as InkPainter,
];

SystemMouseCursor? _pointer() =>
    RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) as SystemMouseCursor?;

void main() {
  group('the button in the toolbar', () {
    testWidgets('is not there for a session without annotation', (tester) async {
      await _pump(tester, FakeRemoteSession());
      expect(_button, findsNothing);
    });

    testWidgets('is not there while the other side cannot take annotations', (tester) async {
      await _pump(tester, FakeAnnotationSession(displays: const [_display], supported: false));
      expect(_button, findsNothing);
    });

    testWidgets('is not there when this session may not annotate, and follows the grants', (
      tester,
    ) async {
      final s = FakeAnnotationSession(
        displays: const [_display],
        grants: {SessionPermission.input},
      );
      await _pump(tester, s);
      expect(_button, findsNothing);
      s.emitGrants({SessionPermission.input, SessionPermission.annotation});
      await _settle(tester);
      expect(_button, findsOneWidget);
      s.emitGrants({SessionPermission.input});
      await _settle(tester);
      expect(_button, findsNothing);
    });

    testWidgets('is not there once the other side closed annotation', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      expect(_button, findsOneWidget);
      s.emitAnnotation(closed: true, available: false, bump: true);
      await _settle(tester);
      expect(_button, findsNothing);
    });

    testWidgets('does not depend on the other permissions, such as keyboard and mouse', (
      tester,
    ) async {
      final s = FakeAnnotationSession(
        displays: const [_display],
        grants: {SessionPermission.annotation},
      );
      await _pump(tester, s);
      expect(_button, findsOneWidget);
    });

    testWidgets('turns annotation on and off', (tester) async {
      await _pump(tester, FakeAnnotationSession(displays: const [_display]));
      expect(_bar, findsNothing);
      await _enter(tester);
      expect(_bar, findsOneWidget);
      await _press(tester, _button);
      expect(_bar, findsNothing);
    });

    testWidgets('is greyed out, with the reason, while the other side is not ready', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display], available: false);
      await _pump(tester, s);
      expect(_button, findsOneWidget);
      await _press(tester, _button);
      expect(_bar, findsNothing);
      expect(find.byTooltip(RegExp('cannot take annotations right now')), findsOneWidget);
      s.emitAnnotation(available: true);
      await _settle(tester);
      await _press(tester, _button);
      expect(_bar, findsOneWidget);
    });

    testWidgets('closing the session takes annotation away without a word', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      s.emitState(const SessionState(SessionStateKind.closed, closeReason: 'remote'));
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(_live(s).board.hasInk, isFalse);
      expect(_live(s).notice, isNull);
    });
  });

  group('the tools', () {
    testWidgets('the pen is chosen at first, and a press chooses another', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      final live = _live(s);
      expect(live.tool, AnnotationTool.pen);
      for (final tool in AnnotationTool.values) {
        await _press(tester, _tool(tool));
        expect(live.tool, tool);
      }
    });

    testWidgets('the chosen one is marked, and not by colour alone', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      bool marked(Finder button) => tester
          .widgetList<Semantics>(find.descendant(of: button, matching: find.byType(Semantics)))
          .any((w) => w.properties.selected ?? false);
      expect(marked(_tool(AnnotationTool.pen)), isTrue);
      expect(marked(_tool(AnnotationTool.arrow)), isFalse);
      await _press(tester, _tool(AnnotationTool.arrow));
      expect(marked(_tool(AnnotationTool.arrow)), isTrue);
      expect(marked(_tool(AnnotationTool.pen)), isFalse);
      // The colour that is chosen has a check on it.
      Finder check(AnnotationColor c) =>
          find.descendant(of: _color(c), matching: find.byIcon(Icons.check_rounded));
      expect(check(AnnotationColor.red), findsOneWidget);
      await _press(tester, _color(AnnotationColor.blue));
      expect(check(AnnotationColor.red), findsNothing);
      expect(check(AnnotationColor.blue), findsOneWidget);
    });

    testWidgets('each tool is sent as itself, with the width that suits it', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      final starts = <String>[];
      for (final tool in AnnotationTool.values) {
        await _press(tester, _tool(tool));
        s.sent.clear();
        await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
        starts.add(s.sent.first.split(' @').first);
      }
      expect(starts, [
        'start 1 pen ff3b30ff w=6.0 fade=0',
        'start 1 highlighter ff3b30ff w=18.0 fade=0',
        'start 1 arrow ff3b30ff w=6.0 fade=0',
        'start 1 rectangle ff3b30ff w=6.0 fade=0',
        'start 1 eraser ff3b30ff w=24.0 fade=0',
      ]);
    });

    testWidgets('colour, thickness and fading go into what is sent', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      final seen = <String>[];
      Future<void> stroke() async {
        s.sent.clear();
        await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
        seen.add(s.sent.first.split(' @').first);
      }

      await _press(tester, _color(AnnotationColor.blue));
      await _press(tester, _width(AnnotationThickness.thick));
      await stroke();
      await _press(tester, _color(AnnotationColor.yellow));
      await _press(tester, _width(AnnotationThickness.thin));
      await _press(tester, _fade);
      await stroke();
      await _press(tester, _color(AnnotationColor.green));
      await _press(tester, _color(AnnotationColor.white));
      await _press(tester, _fade);
      await stroke();
      expect(seen, [
        'start 1 pen a84ffff w=11.0 fade=0',
        'start 1 pen ffcc00ff w=3.0 fade=3',
        'start 1 pen ffffffff w=3.0 fade=0',
      ]);
    });

    testWidgets('a mark is thicker on a display with more pixels, so it reads the same', (
      tester,
    ) async {
      const wide = RemoteDisplay(
        id: 1,
        name: 'Display 1',
        width: 3840,
        height: 2160,
        primary: true,
      );
      final s = FakeAnnotationSession(displays: const [wide]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      // Twice the height of 1080 pixels: twice as thick.
      expect(s.sent.first, contains('w=12.0'));
    });

    testWidgets('the bar has the colours, three thicknesses, fading, clear and close', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      for (final tool in AnnotationTool.values) {
        expect(_tool(tool), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('annotate-colors')), findsOneWidget);
      // The viewer's own colour is on offer only where there are people to tell
      // apart; this session has none.
      final offered = AnnotationColor.values.where((c) => c != AnnotationColor.mine);
      expect(offered, hasLength(5));
      for (final c in offered) {
        expect(_color(c), findsOneWidget);
      }
      expect(_color(AnnotationColor.mine), findsNothing);
      for (final w in AnnotationThickness.values) {
        expect(_width(w), findsOneWidget);
      }
      expect(_fade, findsOneWidget);
      expect(find.text('Fade after 3 s'), findsOneWidget);
      expect(_clear, findsOneWidget);
      expect(_close, findsOneWidget);
    });
  });

  group('drawing', () {
    testWidgets('a stroke is sent with the display and fractions of it', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250), Offset(500, 300)]);
      expect(s.sent.first, 'start 1 pen ff3b30ff w=6.0 fade=0 @${_at(const Offset(300, 200))}');
      expect(s.sent[1], 'points ${_at(const Offset(400, 250))} ${_at(const Offset(500, 300))}');
      expect(s.sent.last, 'end');
      expect(s.sent, hasLength(3));
    });

    testWidgets('the mark is on the board at once, without anything coming back', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      final g = await _mouse(tester, const Offset(300, 200));
      await g.down(const Offset(300, 200));
      await g.moveTo(const Offset(400, 250));
      await tester.pump();
      expect(_live(s).board.live?.points, hasLength(2));
      await g.up();
      await tester.pump();
      expect(_live(s).board.settled, hasLength(1));
    });

    testWidgets('samples that come close together are sent together, in order', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, [for (var i = 0; i < 100; i++) Offset(100 + i * 5.0, 200)]);
      // 99 samples after the first: in batches of at most 64.
      final batches = s.sent.where((e) => e.startsWith('points')).toList();
      expect(batches.map((b) => b.split(' ').length - 1).reduce((a, b) => a + b), 99);
      expect(batches.every((b) => b.split(' ').length - 1 <= 64), isTrue);
      expect(s.sent.first, startsWith('start'));
      expect(s.sent.last, 'end');
    });

    testWidgets('a rectangle and an arrow send where they end now, nothing between', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _press(tester, _tool(AnnotationTool.rectangle));
      await _draw(tester, const [
        Offset(300, 200),
        Offset(350, 220),
        Offset(400, 250),
        Offset(500, 300),
      ]);
      expect(s.sent, [
        'start 1 rectangle ff3b30ff w=6.0 fade=0 @${_at(const Offset(300, 200))}',
        'points ${_at(const Offset(500, 300))}',
        'end',
      ]);
    });

    testWidgets('the eraser removes marks here, and its pass is sent', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 250), Offset(600, 250)]);
      await _draw(tester, const [Offset(300, 400), Offset(600, 400)]);
      expect(_live(s).board.settled, hasLength(2));
      await _press(tester, _tool(AnnotationTool.eraser));
      s.sent.clear();
      await _draw(tester, const [Offset(450, 200), Offset(450, 300)]);
      expect(_live(s).board.settled, hasLength(1));
      expect(s.sent.first, startsWith('start 1 eraser'));
      expect(s.sent.last, 'end');
    });

    testWidgets('a stroke that is dragged beyond the picture stops at its edge', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(1500, 900)]);
      expect(s.sent[1], 'points 1.0000,1.0000');
    });

    testWidgets('does not start outside the picture', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      // 1000x500 of picture in 1000x700: bars of 100 pixels above and below.
      await _pump(tester, s, size: const Size(1000, 700));
      await _enter(tester);
      await _draw(tester, const [Offset(500, 80), Offset(500, 90)]);
      expect(s.sent, isEmpty);
      await _draw(tester, const [Offset(500, 300), Offset(510, 310)]);
      expect(s.sent.first, startsWith('start 1'));
    });

    testWidgets('only the main button draws', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      final g = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      await g.addPointer(location: const Offset(300, 200));
      addTearDown(g.removePointer);
      await g.down(const Offset(300, 200));
      await g.moveTo(const Offset(400, 250));
      await g.up();
      await tester.pump(const Duration(milliseconds: 40));
      expect(s.sent, isEmpty);
    });

    testWidgets('nothing is sent while the other side is not ready, and nothing is drawn', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      s.emitAnnotation(available: false);
      await _settle(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      expect(s.sent, isEmpty);
      expect(_live(s).board.hasInk, isFalse);
    });

    testWidgets('on the other display the stroke has its number and its fractions', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display, _second]);
      await _pump(tester, s);
      await _enter(tester);
      await s.selectDisplay(2);
      await _settle(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      // 1000x500 pixels shown in 1000x500: a pixel to a pixel.
      expect(s.sent.first, startsWith('start 2 pen'));
      expect(
        s.sent.first,
        endsWith('@${(300 / 999).toStringAsFixed(4)},${(200 / 499).toStringAsFixed(4)}'),
      );
    });

    testWidgets('a stroke ends when another display is shown', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display, _second]);
      await _pump(tester, s);
      await _enter(tester);
      final g = await _mouse(tester, const Offset(300, 200));
      await g.down(const Offset(300, 200));
      await g.moveTo(const Offset(400, 250));
      await tester.pump();
      await s.selectDisplay(2);
      await _settle(tester);
      expect(s.sent.last, 'end');
      await g.moveTo(const Offset(450, 260));
      await g.up();
      await tester.pump(const Duration(milliseconds: 40));
      // Nothing of the old stroke goes on to the new display.
      expect(s.sent.where((e) => e.startsWith('start')), hasLength(1));
    });

    testWidgets('in the original size the position is where the picture is', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s, scale: VideoScaleMode.original);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      // A pixel to a pixel, not half.
      expect(
        s.sent.first,
        endsWith('@${(300 / 1999).toStringAsFixed(4)},${(200 / 999).toStringAsFixed(4)}'),
      );
    });

    testWidgets('the window losing focus ends the stroke', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      final controls = FakeWindowControls();
      await _pump(tester, s, controls: controls);
      await _enter(tester);
      final g = await _mouse(tester, const Offset(300, 200));
      await g.down(const Offset(300, 200));
      await g.moveTo(const Offset(400, 250));
      await tester.pump();
      controls.focusedValue.value = false;
      await tester.pump();
      expect(s.sent.last, 'end');
      expect(_live(s).drawing, isFalse);
    });

    testWidgets('a failed send tells the user, a refused permission does not', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      s.failWith = const KdError(KdErrorCode.permissionDenied, 'no');
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      expect(find.text(_failed), findsNothing);
      s.failWith = StateError('the link broke');
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      await _settle(tester);
      expect(find.text(_failed), findsOneWidget);
      // The mark stays here, and annotation goes on.
      expect(_bar, findsOneWidget);
    });
  });

  group('the mouse', () {
    testWidgets('is not forwarded to the other computer while annotating', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      final g = await _mouse(tester, const Offset(300, 200));
      await g.moveTo(const Offset(320, 210));
      await g.down(const Offset(320, 210));
      await g.moveTo(const Offset(420, 260));
      await g.up();
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(420, 260),
          scrollDelta: Offset(0, 40),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        s.log.where((e) => e.startsWith('move') || e.startsWith('button') || e.startsWith('wheel')),
        isEmpty,
      );
    });

    testWidgets('is forwarded again when annotation is closed', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _press(tester, _close);
      s.log.clear();
      final g = await _mouse(tester, const Offset(300, 200));
      await g.moveTo(const Offset(320, 210));
      await g.down(const Offset(320, 210));
      await g.up();
      await tester.pump();
      expect(s.log, contains('button left down'));
      expect(s.log.where((e) => e.startsWith('move')), isNotEmpty);
      // And it no longer draws.
      expect(s.sent.where((e) => e.startsWith('start')), isEmpty);
    });

    testWidgets('a button that was held when annotation began is let go', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      final g = await _mouse(tester, const Offset(300, 200));
      await g.down(const Offset(300, 200));
      await tester.pump();
      expect(s.log, contains('button left down'));
      _live(s).enter();
      await tester.pump();
      expect(s.log, contains('button left up'));
      await g.up();
    });

    testWidgets('the keyboard is not forwarded either, and Escape closes annotation', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('key')), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(s.log.where((e) => e.startsWith('key')), isEmpty);
      // Typing reaches the other computer again.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('key')), isNotEmpty);
    });

    testWidgets('Escape works from the bar too', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      // Put the keyboard in the bar, as a keyboard user does.
      FocusScope.of(tester.element(_tool(AnnotationTool.arrow))).requestFocus();
      await tester.pump();
      expect(FocusScope.of(tester.element(_tool(AnnotationTool.arrow))).hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_bar, findsNothing);
    });

    testWidgets('the pointer is a pen over the picture, and the system one elsewhere', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s, size: const Size(1000, 700));
      await _enter(tester);
      await _mouse(tester, const Offset(500, 300));
      expect(_pointer(), SystemMouseCursors.none);
      expect(find.byType(PenCursor), findsOneWidget);
      // Over a bar of the picture, which is not the picture.
      await _mouse(tester, const Offset(500, 60));
      expect(_pointer(), isNot(SystemMouseCursors.none));
      await _press(tester, _close);
      await _mouse(tester, const Offset(500, 300));
      expect(_pointer(), SystemMouseCursors.basic);
      expect(find.byType(PenCursor), findsNothing);
    });
  });

  group('cursor follow', () {
    late FakeNativeCursor native;

    setUp(() {
      native = FakeNativeCursor();
      NativeCursor.instance = native;
    });
    tearDown(() => NativeCursor.instance = const TextureNativeCursor());

    testWidgets('the remote shape gives way to the pen, and comes back with the mouse', (
      tester,
    ) async {
      final arrow = (await tester.runAsync(() => createTestImage(width: 12, height: 20)))!;
      final s = FollowAnnotationSession(displays: const [_display]);
      s.emitCursor(RemoteCursor(shape: arrow, position: const Offset(100, 100), displayId: 1));
      await _pump(tester, s);
      await _mouse(tester, const Offset(500, 300));
      expect(native.shown, 1);
      await _enter(tester);
      await tester.pump();
      // The system pointer is back, so that the pen is the only one there is.
      expect(native.restored, 1);
      expect(_pointer(), SystemMouseCursors.none);
      final g = await _mouse(tester, const Offset(520, 310));
      await g.moveTo(const Offset(540, 320));
      await tester.pump();
      expect(native.shown, 1);
      await _press(tester, _close);
      await g.moveTo(const Offset(560, 330));
      await tester.pump();
      expect(native.shown, 2);
      expect(_pointer(), SystemMouseCursors.basic);
    });
  });

  group('when the other side ends annotation', () {
    Future<FakeAnnotationSession> drawn(WidgetTester tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      expect(_live(s).board.hasInk, isTrue);
      return s;
    }

    testWidgets('clearing the whiteboard takes the marks away and closes annotation', (
      tester,
    ) async {
      final s = await drawn(tester);
      s.emitAnnotation(bump: true, active: false);
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(_live(s).board.hasInk, isFalse);
      expect(_live(s).active, isFalse);
      expect(find.text(_cleared), findsOneWidget);
      // It can be started again at once.
      expect(_button, findsOneWidget);
      await _enter(tester);
      expect(_bar, findsOneWidget);
      expect(find.text(_cleared), findsNothing);
    });

    testWidgets('closing annotation does the same, and the button goes', (tester) async {
      final s = await drawn(tester);
      s.emitAnnotation(closed: true, available: false, bump: true);
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(_live(s).board.hasInk, isFalse);
      expect(find.text(_closed), findsOneWidget);
      expect(_button, findsNothing);
    });

    testWidgets('taking the permission back does the same, and the button goes', (tester) async {
      final s = await drawn(tester);
      s.emitGrants({SessionPermission.input});
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(_live(s).board.hasInk, isFalse);
      expect(find.text(_revoked), findsOneWidget);
      expect(_button, findsNothing);
    });

    testWidgets('the exact reason wins when the change of revision comes first', (tester) async {
      final s = await drawn(tester);
      s.emitAnnotation(bump: true, available: false);
      await _settle(tester);
      s.emitGrants({SessionPermission.input});
      await _settle(tester);
      expect(find.text(_revoked), findsOneWidget);
      expect(find.text(_cleared), findsNothing);
    });

    testWidgets('a stroke that is being drawn goes too, and what follows draws nothing', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      final g = await _mouse(tester, const Offset(300, 200));
      await g.down(const Offset(300, 200));
      await g.moveTo(const Offset(400, 250));
      await tester.pump();
      s.emitAnnotation(bump: true);
      await _settle(tester);
      s.sent.clear();
      await g.moveTo(const Offset(450, 260));
      await g.up();
      await tester.pump(const Duration(milliseconds: 40));
      expect(s.sent, isEmpty);
      expect(_live(s).board.hasInk, isFalse);
    });

    testWidgets('the note can be dismissed, and goes by itself after a while', (tester) async {
      final s = await drawn(tester);
      s.emitAnnotation(bump: true);
      await _settle(tester);
      expect(find.text(_cleared), findsOneWidget);
      await _press(tester, find.byKey(const ValueKey('session-annotation-notice-dismiss')));
      expect(find.text(_cleared), findsNothing);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      s.emitAnnotation(bump: true);
      await _settle(tester);
      expect(find.text(_cleared), findsOneWidget);
      await tester.pump(AnnotationLive.noticeTime + const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(_cleared), findsNothing);
    });

    testWidgets('says nothing to somebody who was not annotating', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      s.emitAnnotation(bump: true);
      await _settle(tester);
      s.emitAnnotation(closed: true, available: false, bump: true);
      await _settle(tester);
      expect(find.text(_cleared), findsNothing);
      expect(find.text(_closed), findsNothing);
      expect(_live(s).notice, isNull);
    });

    testWidgets('the whiteboard the user clears and closes themselves is no news', (tester) async {
      final s = await drawn(tester);
      await _press(tester, _clear);
      expect(s.sent.last, 'clear');
      expect(_live(s).board.hasInk, isFalse);
      // The other side answers with a new revision: still annotating, no note.
      s.emitAnnotation(bump: true);
      await _settle(tester);
      expect(_bar, findsOneWidget);
      expect(find.text(_cleared), findsNothing);
      // The next one that comes is somebody else's.
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      s.emitAnnotation(bump: true);
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(find.text(_cleared), findsOneWidget);
    });

    testWidgets('clearing is sent also when the user drew nothing, for the marks of others', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _press(tester, _clear);
      expect(s.sent, ['clear']);
      expect(_bar, findsOneWidget);
    });

    testWidgets('closing annotation takes the marks over there away, and leaves no note', (
      tester,
    ) async {
      final s = await drawn(tester);
      await _press(tester, _close);
      expect(s.sent.last, 'close');
      expect(_bar, findsNothing);
      s.emitAnnotation(bump: true);
      await _settle(tester);
      expect(find.text(_cleared), findsNothing);
      expect(_live(s).notice, isNull);
    });

    testWidgets('closing annotation without having drawn sends nothing', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _press(tester, _close);
      expect(s.sent, isEmpty);
    });

    testWidgets('works with the session of the mock client', (tester) async {
      final session = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'annotation-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.windows,
      );
      addTearDown(session.close);
      await _pump(tester, session);
      expect(_button, findsOneWidget);
      await _enter(tester);
      expect(_bar, findsOneWidget);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      expect(_live(session).board.hasInk, isTrue);

      // Where the whiteboard is shared, whoever clears it is named in a note over
      // the picture, and the viewer stays in annotation and can go on drawing.
      session.simulateRemoteAnnotationClear();
      await _settle(tester);
      expect(_bar, findsOneWidget);
      expect(_live(session).board.hasInk, isFalse);
      expect(find.text('This computer cleared all ink'), findsOneWidget);
      expect(find.text(_cleared), findsNothing);

      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      session.simulateAnnotationRevoked();
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(find.text(_revoked), findsOneWidget);
      expect(_button, findsNothing);

      session.simulatePermissions({...session.grantedPermissions, SessionPermission.annotation});
      await _settle(tester);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      session.simulateRemoteAnnotationClosed();
      await _settle(tester);
      expect(_bar, findsNothing);
      expect(find.text(_closed), findsOneWidget);
      expect(_button, findsNothing);
    });
  });

  group('the marks follow the picture', () {
    testWidgets('the layer is laid on where the picture is, and moves with it', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s, size: const Size(1000, 700));
      await _enter(tester);
      await _draw(tester, const [Offset(300, 300), Offset(400, 350)]);
      expect(_painters(tester).first.layout.picture, const Rect.fromLTWH(0, 100, 1000, 500));
      // A narrower window: the picture is smaller, and so is the layer.
      tester.view.physicalSize = const Size(600, 700);
      await tester.pump();
      expect(_painters(tester).first.layout.picture, const Rect.fromLTWH(0, 200, 600, 300));
      // Stretched, it fills the window; the marks go with it.
      SessionViewState.of(s).scaleMode = VideoScaleMode.stretch;
      await tester.pump();
      expect(_painters(tester).first.layout.picture, const Rect.fromLTWH(0, 0, 600, 700));
      expect(_live(s).board.settled, hasLength(1));
    });

    testWidgets('are for one display, and come back with it', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display, _second]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      expect(_painters(tester).map((p) => p.displayId), [1, 1]);
      await s.selectDisplay(2);
      await _settle(tester);
      expect(_painters(tester).map((p) => p.displayId), [2, 2]);
      // Still on the board, though not on this display.
      expect(_live(s).board.settled.single.display.id, 1);
      await s.selectDisplay(1);
      await _settle(tester);
      expect(_painters(tester).map((p) => p.displayId), [1, 1]);
    });

    testWidgets('go when a display changes its size, as they do over there', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display, _second]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      s.emitDisplays(const [
        RemoteDisplay(id: 1, name: 'Display 1', width: 1600, height: 900, primary: true),
        _second,
      ]);
      await _settle(tester);
      expect(_live(s).board.hasInk, isFalse);
      // Annotation goes on.
      expect(_bar, findsOneWidget);
    });

    testWidgets('stay while the tab is not the one in front, and are drawn where they were', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      final tab = TabState(id: 't1', kind: TabKind.session, session: s);
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: _window,
        controls: FakeWindowControls(),
        tab: tab,
      );
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pump();
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: _window,
        controls: FakeWindowControls(),
        tab: tab,
        tabActive: false,
      );
      await tester.pump();
      // What it was, still there.
      expect(_live(s).board.settled, hasLength(1));
      expect(_live(s).active, isTrue);
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: _window,
        controls: FakeWindowControls(),
        tab: tab,
      );
      await tester.pump();
      expect(_bar, findsOneWidget);
      expect(_painters(tester).first.board.settled, hasLength(1));
    });

    testWidgets('survive the tab moving to another window', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      // The page is built anew, as in the other window.
      await _pump(tester, s, size: const Size(800, 400));
      expect(_bar, findsOneWidget);
      expect(_live(s).board.settled, hasLength(1));
      expect(_painters(tester).first.layout.picture, const Rect.fromLTWH(0, 0, 800, 400));
    });
  });

  group('the marks on the picture', () {
    /// The layer of the strokes that are done.
    RenderObject settledLayer(WidgetTester tester) => tester.renderObject(
      find.descendant(of: find.byType(InkLayer), matching: find.byType(CustomPaint)).first,
    );

    testWidgets('a pen is painted in its colour, a highlighter lets the picture through', (
      tester,
    ) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250), Offset(500, 300)]);
      expect(
        settledLayer(tester),
        paints..path(color: const Color(0xFFFF3B30)),
      );
      await _press(tester, _tool(AnnotationTool.highlighter));
      await _press(tester, _color(AnnotationColor.yellow));
      await _draw(tester, const [Offset(300, 400), Offset(500, 400)]);
      expect(
        settledLayer(tester),
        paints
          ..path(color: const Color(0xFFFF3B30))
          ..path(color: const Color(0xFFFFCC00).withValues(alpha: kHighlighterAlpha)),
      );
    });

    testWidgets('a mark fades after its delay, and is gone from the board', (tester) async {
      var now = Duration.zero;
      final s = FakeAnnotationSession(displays: const [_display]);
      AnnotationLive.of(s, clock: () => now);
      await _pump(tester, s);
      await _enter(tester);
      await _press(tester, _fade);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      final board = _live(s).board;
      expect(board.settled, hasLength(1));
      // Still whole while the delay runs.
      now = const Duration(milliseconds: 2900);
      await tester.pump(const Duration(milliseconds: 16));
      expect(board.settled, hasLength(1));
      expect(board.opacityOf(board.settled.single), 1);
      expect(
        settledLayer(tester),
        paints..path(color: const Color(0xFFFF3B30)),
      );
      // Then fainter, on its way out.
      now = const Duration(milliseconds: 3200);
      await tester.pump(const Duration(milliseconds: 16));
      expect(board.opacityOf(board.settled.single), closeTo(0.5, 1e-6));
      expect(
        settledLayer(tester),
        paints..path(color: const Color(0xFFFF3B30).withValues(alpha: 0.5)),
      );
      now = const Duration(milliseconds: 3500);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(board.hasInk, isFalse);
      // Annotation goes on, and nothing is left to run.
      expect(_bar, findsOneWidget);
    });

    testWidgets('a mark that does not fade stays however long it is left', (tester) async {
      var now = Duration.zero;
      final s = FakeAnnotationSession(displays: const [_display]);
      AnnotationLive.of(s, clock: () => now);
      await _pump(tester, s);
      await _enter(tester);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      now = const Duration(minutes: 5);
      await tester.pump(const Duration(seconds: 1));
      expect(_live(s).board.settled, hasLength(1));
    });
  });

  group('layout', () {
    for (final (name, brightness, locale) in [
      ('English, light', Brightness.light, const Locale('en')),
      ('Chinese, dark', Brightness.dark, const Locale('zh')),
    ]) {
      testWidgets('a 480 pixel wide window holds the bar and a note, $name', (tester) async {
        final s = FakeAnnotationSession(displays: const [_display]);
        await _pump(
          tester,
          s,
          size: const Size(480, 560),
          brightness: brightness,
          locale: locale,
        );
        await _enter(tester);
        await _press(tester, _fade);
        final rect = tester.getRect(_bar);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(480));
        // It wraps onto more lines rather than running off.
        expect(rect.height, greaterThan(60));
        await _draw(tester, const [Offset(100, 150), Offset(200, 250)]);
        s.emitAnnotation(bump: true);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('session-annotation-notice-remoteCleared')),
          findsOneWidget,
        );
        await _enter(tester);
        s.failWith = StateError('x');
        await _draw(tester, const [Offset(100, 150), Offset(200, 250)]);
        await _settle(tester);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a wide window keeps the bar on one line', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s, size: const Size(1100, 700));
      await _enter(tester);
      expect(tester.getRect(_bar).height, lessThan(60));
    });

    testWidgets('the text is in Chinese', (tester) async {
      final s = FakeAnnotationSession(displays: const [_display]);
      await _pump(tester, s, locale: const Locale('zh'));
      await _enter(tester);
      expect(find.text('3 秒后淡出'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);
      await _draw(tester, const [Offset(300, 200), Offset(400, 250)]);
      s.emitAnnotation(closed: true, available: false, bump: true);
      await _settle(tester);
      expect(find.text('对方关闭了批注，这边也已关闭。'), findsOneWidget);
    });
  });
}
