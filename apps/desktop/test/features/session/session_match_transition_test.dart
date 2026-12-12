// What the controller shows while the other computer catches up with the
// matching of the window: the picture from before while the screen has none, and
// the picture stretched over the window while the screen still has the old size.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_match_notices.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

import '_harness.dart';
import '_held_pictures.dart';

/// The picture that is there before anything happens, and the one that is
/// there in the middle of a change.
const _old = Color(0xFFD32F2F);

/// The picture the other computer sends once it has caught up.
const _next = Color(0xFF1976D2);

const _pill = ValueKey('match-opening-text');
const _pillBox = ValueKey('match-opening');

final _shot = GlobalKey();

/// The colours of the pixels of the page, as it is drawn.
class _Pixels {
  _Pixels(this._data, this._width);

  final ByteData _data;
  final int _width;

  Color at(double x, double y) {
    final i = (y.round() * _width + x.round()) * 4;
    return Color.fromARGB(
      _data.getUint8(i + 3),
      _data.getUint8(i),
      _data.getUint8(i + 1),
      _data.getUint8(i + 2),
    );
  }
}

Future<_Pixels> _pixels(WidgetTester tester) async {
  await tester.pump();
  return (await tester.runAsync(() async {
    final boundary = _shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final data = await image.toByteData();
    return _Pixels(data!, image.width);
  }))!;
}

bool _is(Color color, Color expected) =>
    (color.r - expected.r).abs() < 0.02 &&
    (color.g - expected.g).abs() < 0.02 &&
    (color.b - expected.b).abs() < 0.02;

Color _backdrop(WidgetTester tester) =>
    tester.element(find.byType(RemoteVideoView)).kd.videoBackdrop;

/// The window is [size] big, on a screen of 1920x1080, and shows the picture of
/// the display the other computer has before it matches anything.
Future<HeldPictureMac> _pump(
  WidgetTester tester, {
  HeldPictureMac? session,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final s = session ?? HeldPictureMac();
  addTearDown(s.close);
  tester.view.display.size = const Size(1920, 1080);
  s.show(solidPicture(_old, 1920, 1080));
  await pumpSession(
    tester,
    RepaintBoundary(
      key: _shot,
      child: SessionPage(session: s),
    ),
    controls: FakeWindowControls(),
    size: size,
    brightness: brightness,
    locale: locale,
  );
  // Nothing but the picture is on the page.
  SessionViewState.of(s).toolbarHidden = true;
  await tester.pump();
  await tester.pump();
  return s;
}

SessionMatchWindow _match(HeldPictureMac s) => SessionMatchWindow.of(s)!;

RemoteVideoView _view(WidgetTester tester) =>
    tester.widget<RemoteVideoView>(find.byType(RemoteVideoView));

Future<void> _window(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pump();
  await tester.pump();
}

/// A mouse over the page, for the clicks of one test.
class _Mouse {
  _Mouse._(this._tester, this._gesture);

  final WidgetTester _tester;
  final TestGesture _gesture;

  static Future<_Mouse> over(WidgetTester tester) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(2, 2));
    addTearDown(gesture.removePointer);
    return _Mouse._(tester, gesture);
  }

  Future<void> click(Offset at) async {
    await _gesture.moveTo(at);
    await _gesture.down(at);
    await _gesture.up();
    await _tester.pump();
  }
}

/// A test that ends while the picture is still waited for lets the wait run out
/// (30 s, and the 3 s of stretching that follow), so that no timer is left behind.
Future<void> _giveUpWaiting(WidgetTester tester) => tester.pump(const Duration(seconds: 35));

void main() {
  tearDown(() => MatchWindowMemory.instance = null);

  group('match request generations', () {
    testWidgets('opening can be canceled while the start reply is pending', (tester) async {
      final s = await _pump(tester);
      final match = _match(s);
      final notices = <MatchWindowNotice>[];
      addTearDown(match.notices.listen(notices.add).cancel);
      s.startAnswer = Completer<void>();
      final start = match.setOn(true);
      await tester.pump();
      expect(match.phase, MatchWindowPhase.opening);
      expect(match.canCancel, isTrue);
      expect((match.target?.width, match.target?.height), (1000, 600));
      await match.setOn(false);
      expect(match.phase, MatchWindowPhase.canceling);
      expect(match.switchedOn, isFalse);
      expect(s.ended, 1);
      s.startAnswer!.complete();
      await start;
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closed);
      expect(match.blocksInput, isFalse);
      expect(notices, isEmpty);
    });

    testWidgets('the first picture applies the latest viewport and HiDPI once', (tester) async {
      final s = await _pump(tester);
      final match = _match(s);
      s.startAnswer = Completer<void>();
      final start = match.setOn(true);
      await tester.pump();
      final oldId = s.matchWindowState.display!.id;
      await _window(tester, const Size(1200, 600));
      await match.setHiDpi(MatchHiDpi.on);
      expect(s.resized, isEmpty);
      s.startAnswer!.complete();
      await start;
      expect(match.phase, MatchWindowPhase.opening);
      expect(s.started, hasLength(1));
      s.show(solidPicture(_next, 1000, 600));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.adjusting);
      expect((s.resized.single.width, s.resized.single.hiDpi), (1200, true));
      final replacement = s.matchWindowState.display!.id;
      expect(replacement, isNot(oldId));
      s.show(solidPicture(_next, 1200, 600));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.matched);
      expect(match.following, isTrue);
      expect(SessionDisplayViews.of(s)!.mainDisplayId, replacement);
      await _window(tester, const Size(1100, 600));
      await tester.pump(kMatchWindowDebounce);
      expect(s.resized.map((size) => size.width), [1200, 1100]);
      s.show(solidPicture(_next, 1100, 600));
      await tester.pump();
    });

    testWidgets('closing the session ignores a pending start without a notice', (tester) async {
      final s = await _pump(tester);
      final match = _match(s);
      final notices = <MatchWindowNotice>[];
      addTearDown(match.notices.listen(notices.add).cancel);
      s.startAnswer = Completer<void>();
      final start = match.setOn(true);
      await tester.pump();
      await s.close();
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closed);
      s.startAnswer!.completeError(const KdError('closed', 'Session closed'));
      await start;
      await tester.pump();
      expect(notices, isEmpty);
      expect(s.ended, 0);
    });

    testWidgets('a start success after timeout and cancellation is restored again', (tester) async {
      final s = _LateMatchMac();
      await _pump(tester, session: s);
      final match = _match(s);
      final notices = <MatchWindowNotice>[];
      addTearDown(match.notices.listen(notices.add).cancel);
      final start = match.setOn(true);
      await tester.pump(kMatchOpeningLimit);
      expect(match.phase, MatchWindowPhase.closed);
      expect(s.ended, 1);
      expect(notices.single.code, 'timeout');
      s.create.complete();
      await start;
      expect(s.ended, 2);
      expect(s.matchWindowState.enabled, isFalse);
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closed);
      expect(notices, hasLength(1));
    });

    testWidgets('desktop selections during opening cannot replace the match on the main tab', (
      tester,
    ) async {
      final s = await _pump(tester);
      final match = _match(s);
      final views = SessionDisplayViews.of(s)!;
      final physical = s.activeDisplayId!;
      s.startAnswer = Completer<void>();
      final start = match.setOn(true);
      await tester.pump();
      await views.selectMain(physical);
      await views.followMain(physical);
      await views.setTiled(true);
      expect(
        await views.openTab(physical, controls: FakeWindowControls(), title: 'Display'),
        isFalse,
      );
      s.startAnswer!.complete();
      await start;
      s.show(solidPicture(_next, 1000, 600));
      await tester.pump();
      expect(views.tiled, isFalse);
      expect(views.mainDisplayId, s.matchWindowState.display?.id);
      expect(match.following, isTrue);
    });

    testWidgets('closing holds the matched picture until a physical frame is presented', (
      tester,
    ) async {
      final s = await _pump(tester);
      final match = _match(s);
      await match.setOn(true);
      s.show(solidPicture(_old, 1000, 600));
      await tester.pump();
      await match.setOn(false);
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closing);
      expect(match.blocksInput, isTrue);
      expect(match.holdSize, const Size(1000, 600));
      expect(_is((await _pixels(tester)).at(300, 200), _old), isTrue);
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closed);
      expect(match.holdSize, isNull);
      expect(_is((await _pixels(tester)).at(300, 200), _next), isTrue);
    });

    testWidgets('a tiled view keeps its display layout until the physical frame', (tester) async {
      final s = await _pump(tester);
      final match = _match(s);
      final views = SessionDisplayViews.of(s)!;
      await match.setOn(true);
      s.show(solidPicture(_old, 1000, 600));
      await tester.pump();
      final matchedId = s.matchWindowState.display!.id;
      await views.setTiled(true);
      await tester.pump();
      await match.setOn(false);
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closing);
      expect(
        views.tileDisplays(s.currentDisplays).map((display) => display.id),
        contains(matchedId),
      );
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closed);
      expect(
        views.tileDisplays(s.currentDisplays).map((display) => display.id),
        isNot(contains(matchedId)),
      );
    });
  });

  group('while the screen of the match has no picture', () {
    testWidgets('the picture from before stays, in its own shape, and the notice says why', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      final match = _match(s);
      unawaited(match.setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // The screen is up, and it is the tab's, but nothing has come from it.
      expect(match.active, isTrue);
      expect(match.starting, isTrue);
      expect(match.opening, isTrue);
      expect(find.byKey(_pill), findsOneWidget);
      expect(find.text('Matching the window…'), findsOneWidget);
      final view = _view(tester);
      expect(view.holdSize, const Size(1920, 1080));
      expect(view.scaleMode, VideoScaleMode.fit);

      // 1920x1080 in 1000x600: bars above and below, as before the match.
      final pixels = await _pixels(tester);
      expect(_is(pixels.at(300, 200), _old), isTrue);
      expect(_is(pixels.at(100, 5), _backdrop(tester)), isTrue);
      expect(_is(pixels.at(100, 595), _backdrop(tester)), isTrue);
      expect(_is(pixels.at(5, 300), _old), isTrue);

      s.startAnswer!.complete();
      await _giveUpWaiting(tester);
    });

    testWidgets('still holds when the other computer has answered but nothing has come', (
      tester,
    ) async {
      final s = await _pump(tester);
      final match = _match(s);
      await match.setOn(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(match.starting, isFalse);
      expect(match.active, isTrue);
      expect(match.opening, isTrue);
      expect(find.byKey(_pill), findsOneWidget);
      expect(_view(tester).holdSize, const Size(1920, 1080));
      expect(_is((await _pixels(tester)).at(300, 200), _old), isTrue);
      await _giveUpWaiting(tester);
    });

    testWidgets('the first picture of the screen is shown at once, with no black between', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      final match = _match(s);
      unawaited(match.setOn(true));
      await tester.pump();
      s.startAnswer!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(match.opening, isTrue);

      s.show(solidPicture(_next, 1000, 600));
      await tester.pump();
      // The very next frame is the new picture, over the whole window.
      final pixels = await _pixels(tester);
      for (final at in const [Offset(5, 5), Offset(995, 5), Offset(5, 595), Offset(300, 200)]) {
        expect(_is(pixels.at(at.dx, at.dy), _next), isTrue, reason: '$at');
      }
      expect(match.opening, isFalse);
      expect(_view(tester).holdSize, isNull);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_pill), findsNothing);
    });

    testWidgets('the first picture can come before the other computer has answered', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      final match = _match(s);
      unawaited(match.setOn(true));
      await tester.pump();
      expect(match.opening, isTrue);
      s.show(solidPicture(_next, 1000, 600));
      await tester.pump();
      expect(match.starting, isTrue);
      expect(match.opening, isTrue);
      s.startAnswer!.complete();
      await tester.pump();
      expect(match.phase, MatchWindowPhase.matched);
      expect(_is((await _pixels(tester)).at(5, 5), _next), isTrue);
    });

    testWidgets('the picture from before is not live: the pointer is not sent, until the new one '
        'is', (tester) async {
      final s = await _pump(tester);
      final mouse = await _Mouse.over(tester);
      await _match(s).setOn(true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_view(tester).heldPicture, isTrue);

      await mouse.click(const Offset(500, 300));
      expect(s.moves, isEmpty);
      expect(s.buttons, isEmpty);

      s.show(solidPicture(_next, 1000, 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(_view(tester).heldPicture, isFalse);
      await mouse.click(const Offset(500, 300));
      expect(s.moves.last, const Offset(500, 300));
      expect(s.buttons, ['left down', 'left up']);
    });

    testWidgets('the cursor of the other computer is not drawn on the old picture', (tester) async {
      final s = await _pump(tester);
      await _match(s).setOn(true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_view(tester).heldPicture, isTrue);
      final cursor = find.descendant(
        of: find.byType(RemoteVideoView),
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter.runtimeType.toString() == '_CursorPainter',
        ),
      );
      expect(cursor, findsNothing);

      s.show(solidPicture(_next, 1000, 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(cursor, findsOneWidget);
    });

    testWidgets('an opening picture timeout restores the physical display', (tester) async {
      final s = await _pump(tester);
      final mouse = await _Mouse.over(tester);
      final match = _match(s);
      await match.setOn(true);
      await tester.pump(const Duration(seconds: 29));
      expect(match.opening, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(match.opening, isFalse);
      expect(match.phase, MatchWindowPhase.canceling);
      expect(match.blocksInput, isTrue);
      expect(s.ended, 1);
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closed);
      expect(_view(tester).holdSize, isNull);
      expect(_view(tester).heldPicture, isFalse);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_pill), findsNothing);
      await mouse.click(const Offset(500, 300));
      expect(s.moves, isNotEmpty);
    });

    testWidgets('a start that fails leaves the normal picture, with no notice about waiting', (
      tester,
    ) async {
      final s = await _pump(
        tester,
        session: HeldPictureMac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            matchWindowFailureCode: 'virtual_display_no_space',
          ),
        ),
      );
      final match = _match(s);
      await match.setOn(true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(match.active, isFalse);
      expect(match.opening, isFalse);
      expect(find.byKey(_pill), findsNothing);
      expect(_view(tester).holdSize, isNull);
      expect(_is((await _pixels(tester)).at(300, 200), _old), isTrue);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('where pictures cannot be seen the notice goes with the answer of the other '
        'computer', (tester) async {
      final s = await _pump(tester, session: _TextureMac());
      s.startAnswer = Completer<void>();
      final match = _match(s);
      unawaited(match.setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(match.opening, isTrue);
      expect(find.byKey(_pill), findsOneWidget);
      s.startAnswer!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(match.opening, isFalse);
      expect(match.stretching, isFalse);
      expect(find.byKey(_pill), findsNothing);
    });

    testWidgets('reads in Chinese, in the dark', (tester) async {
      final s = await _pump(tester, brightness: Brightness.dark, locale: const Locale('zh'));
      await _match(s).setOn(true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('正在匹配窗口…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _giveUpWaiting(tester);
    });

    testWidgets('sits at the bottom, small, and the pointer goes through it', (tester) async {
      final s = await _pump(tester);
      await _match(s).setOn(true);
      await tester.pump(const Duration(milliseconds: 300));
      final pill = tester.getRect(find.byKey(_pillBox));
      expect(pill.bottom, lessThan(600));
      expect(pill.center.dx, closeTo(500, 1));
      expect(pill.height, lessThan(48));
      final blocks = find.descendant(
        of: find.byKey(_pillBox),
        matching: find.byType(IgnorePointer),
      );
      expect(tester.widget(find.byKey(_pillBox)), isA<MatchOpeningPill>());
      expect(blocks, findsWidgets);
      await _giveUpWaiting(tester);
    });
  });

  group('while the window is of another shape than the screen', () {
    /// A match that is up with a picture of the size of the window.
    Future<HeldPictureMac> matched(WidgetTester tester, {Size size = const Size(1000, 600)}) async {
      final s = await _pump(tester, size: size);
      await _match(s).setOn(true);
      s.show(solidPicture(_old, 1000, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_match(s).opening, isFalse);
      expect(_match(s).stretching, isFalse);
      return s;
    }

    testWidgets('the picture there is covers the window, with no bars', (tester) async {
      final s = await matched(tester);
      s.resizeAnswer = Completer<void>();
      await _window(tester, const Size(1200, 600));
      final match = _match(s);

      expect(match.stretching, isTrue);
      expect(_view(tester).scaleMode, VideoScaleMode.stretch);
      final pixels = await _pixels(tester);
      for (final at in const [Offset(3, 3), Offset(1197, 3), Offset(3, 597), Offset(1197, 597)]) {
        expect(_is(pixels.at(at.dx, at.dy), _old), isTrue, reason: '$at');
      }

      // Also once the other computer has been asked, until it answers.
      await tester.pump(const Duration(milliseconds: 500));
      expect(s.resized.single.width, 1200);
      expect(match.stretching, isTrue);
      expect(_is((await _pixels(tester)).at(3, 300), _old), isTrue);
      s.resizeAnswer!.complete();
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('the picture of the new size is shown as it is, as soon as it comes', (
      tester,
    ) async {
      final s = await matched(tester);
      await _window(tester, const Size(1200, 600));
      await tester.pump(const Duration(milliseconds: 500));
      // The other computer has the new size, but its pictures are of the old.
      expect(s.resized.single.width, 1200);
      expect(_match(s).stretching, isTrue);

      s.show(solidPicture(_next, 1200, 600));
      await tester.pump();
      await tester.pump();
      expect(_match(s).stretching, isFalse);
      expect(_view(tester).scaleMode, VideoScaleMode.fit);
      final pixels = await _pixels(tester);
      expect(_is(pixels.at(3, 3), _next), isTrue);
      expect(_is(pixels.at(1197, 597), _next), isTrue);
    });

    testWidgets('the shape of the picture comes back after 3 s without the new one', (
      tester,
    ) async {
      final s = await matched(tester);
      // The other computer does not answer.
      s.resizeAnswer = Completer<void>();
      await _window(tester, const Size(1200, 600));
      await tester.pump(const Duration(milliseconds: 2900));
      expect(_match(s).stretching, isTrue);
      await tester.pump(const Duration(milliseconds: 200));
      expect(_match(s).stretching, isFalse);
      expect(_view(tester).scaleMode, VideoScaleMode.fit);
      final pixels = await _pixels(tester);
      // 1000x600 in 1200x600: the bars of before, and the picture in its shape.
      expect(_is(pixels.at(50, 300), _backdrop(tester)), isTrue);
      expect(_is(pixels.at(1150, 300), _backdrop(tester)), isTrue);
      expect(_is(pixels.at(300, 200), _old), isTrue);
      s.resizeAnswer!.complete();
      await tester.pump();
    });

    testWidgets('3 s are counted from the last change of the window', (tester) async {
      final s = await matched(tester);
      s.resizeAnswer = Completer<void>();
      await _window(tester, const Size(1200, 600));
      await tester.pump(const Duration(milliseconds: 2500));
      await _window(tester, const Size(1300, 600));
      await tester.pump(const Duration(milliseconds: 2500));
      expect(_match(s).stretching, isTrue);
      await tester.pump(const Duration(milliseconds: 600));
      expect(_match(s).stretching, isFalse);
      s.resizeAnswer!.complete();
      await tester.pump();
    });

    testWidgets('a window that has the shape again is not stretched', (tester) async {
      final s = await matched(tester);
      await _window(tester, const Size(1200, 600));
      expect(_match(s).stretching, isTrue);
      await _window(tester, const Size(1000, 600));
      expect(_match(s).stretching, isFalse);
      expect(_view(tester).scaleMode, VideoScaleMode.fit);
      await tester.pump(const Duration(milliseconds: 500));
      expect(s.resized, isEmpty);
    });

    testWidgets('the pointer goes where the stretched picture shows it', (tester) async {
      final s = await matched(tester);
      final mouse = await _Mouse.over(tester);
      s.resizeAnswer = Completer<void>();
      await _window(tester, const Size(1200, 600));
      expect(_match(s).stretching, isTrue);

      // 900 of 1200 pixels across the window is 750 of the 1000 of the screen
      // that the picture shows. Fitted, it would be 800.
      await mouse.click(const Offset(900, 300));
      expect(s.moves.last.dx, closeTo(750, 0.01));
      expect(s.moves.last.dy, closeTo(300, 0.01));
      expect(s.buttons, ['left down', 'left up']);

      // The edge of the window is the edge of the screen: no bar to miss it in.
      s.moves.clear();
      await mouse.click(const Offset(3, 300));
      expect(s.moves.last.dx, closeTo(2.5, 0.01));
      await mouse.click(const Offset(1197, 597));
      expect(s.moves.last.dx, closeTo(997.5, 0.01));
      expect(s.moves.last.dy, closeTo(597, 0.01));
      s.resizeAnswer!.complete();
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('and by the screen as it is, once it has the new size', (tester) async {
      final s = await matched(tester);
      final mouse = await _Mouse.over(tester);
      await _window(tester, const Size(1200, 600));
      await tester.pump(const Duration(milliseconds: 500));
      // The screen is 1200x600 now, with a picture that is not yet.
      expect(_match(s).stretching, isTrue);
      await mouse.click(const Offset(900, 300));
      expect(s.moves, isEmpty);
      expect(s.buttons, isEmpty);

      s.show(solidPicture(_next, 1200, 600));
      await tester.pump();
      expect(_match(s).phase, MatchWindowPhase.matched);
      await tester.pump();
      expect(_view(tester).heldPicture, isFalse);
      s.moves.clear();
      await mouse.click(const Offset(950, 320));
      expect(s.moves.last.dx, closeTo(950, 0.01));
    });

    testWidgets('stopping the stretch does not reopen input during a resize', (
      tester,
    ) async {
      final s = await matched(tester);
      final mouse = await _Mouse.over(tester);
      s.resizeAnswer = Completer<void>();
      await _window(tester, const Size(1200, 600));
      await tester.pump(const Duration(seconds: 4));
      expect(_match(s).stretching, isFalse);
      await mouse.click(const Offset(900, 300));
      expect(s.moves, isEmpty);
      expect(s.buttons, isEmpty);
      await mouse.click(const Offset(50, 300));
      expect(s.moves, isEmpty);
      s.resizeAnswer!.complete();
      await tester.pump();
    });

    testWidgets('a size that the screen of the window limits is the size that is waited for', (
      tester,
    ) async {
      final s = await matched(tester);
      tester.view.display.size = const Size(1100, 1080);
      await _window(tester, const Size(1200, 600));
      await tester.pump(const Duration(milliseconds: 500));
      expect(s.resized.single.width, 1100);
      expect(_match(s).stretching, isTrue);
      s.show(solidPicture(_next, 1100, 600));
      await tester.pump();
      await tester.pump();
      expect(_match(s).stretching, isFalse);
      expect(_view(tester).scaleMode, VideoScaleMode.fit);
    });

    testWidgets('not while the tab shows another display than the screen', (tester) async {
      final s = await matched(tester);
      await SessionDisplayViews.of(s)!.selectMain(1);
      await tester.pump();
      await tester.pump();
      expect(_match(s).following, isFalse);
      await _window(tester, const Size(1200, 600));
      expect(_match(s).stretching, isFalse);
      expect(_view(tester).scaleMode, isNot(VideoScaleMode.stretch));
    });

    testWidgets('switching it off ends it', (tester) async {
      final s = await matched(tester);
      s.resizeAnswer = Completer<void>();
      await _window(tester, const Size(1200, 600));
      expect(_match(s).stretching, isTrue);
      s.resizeAnswer!.complete();
      await tester.pump();
      await _match(s).setOn(false);
      await tester.pump();
      expect(_match(s).stretching, isFalse);
      await tester.pump(const Duration(seconds: 4));
    });
  });
}

class _LateMatchMac extends HeldPictureMac {
  final create = Completer<void>();

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) async {
    await create.future;
    return super.startMatchWindow(size);
  }
}

/// A mock whose picture comes as a texture, which cannot be looked at from here.
class _TextureMac extends HeldPictureMac {
  @override
  int? get textureId => 7;

  @override
  Stream<ui.Image>? get frames => null;

  @override
  ui.Image? get latestFrame => null;
}
