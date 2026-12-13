// What the controller shows while the other computer catches up with the
// matching of the window: the picture from before while the screen has none, and
// the picture stretched over the window while the screen still has the old size.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_match_transition.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '../../windowing/pump.dart';
import '_harness.dart';
import '_held_pictures.dart';

/// The picture that is there before anything happens, and the one that is
/// there in the middle of a change.
const _old = Color(0xFFD32F2F);

/// The picture the other computer sends once it has caught up.
const _next = Color(0xFF1976D2);

const _card = ValueKey('match-transition-card');
const _layer = ValueKey('match-transition');
const _cancel = ValueKey('match-transition-cancel');
const _wait = ValueKey('match-transition-wait');

class _HeldEndMac extends HeldPictureMac {
  final endAnswer = Completer<void>();

  @override
  Future<void> endMatchWindow() async {
    await super.endMatchWindow();
    await endAnswer.future;
  }
}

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

/// What [color] looks like under the dark layer that is over the picture while
/// the screen of the match is made, resized or put back.
Color _dim(WidgetTester tester, Color color) =>
    Color.alphaBlend(tester.element(find.byType(RemoteVideoView)).kd.scrim, color);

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

/// Lets both the opening and ending deadlines expire in tests with no new picture.
Future<void> _giveUpWaiting(WidgetTester tester) => tester.pump(const Duration(seconds: 50));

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

    for (final (action, tooltip) in [
      ('toolbar disconnect', 'Disconnect'),
      ('tab close', 'Close'),
    ]) {
      testWidgets('$action suppresses a network error before the session closes', (tester) async {
        final s = _ClosingMac()..startAnswer = Completer<void>();
        final host = FakeWindowHost()
          ..addWindow(0, const Rect.fromLTWH(0, 0, 1000, 600), kind: WindowKind.main);
        final workspace = Workspace.instance = Workspace(host: host);
        await workspace.init();
        addTearDown(workspace.dispose);
        workspace.openSession(s);
        s.show(solidPicture(_old, 1920, 1080));
        SessionViewState.of(s).toolbarPinned = true;
        await pumpShell(
          tester,
          workspace,
          workspace.mainWindow,
          tabBuilder: (_, tab) =>
              tab.isHome ? const Text('Home content') : SessionPage(session: tab.session!),
        );
        final match = _match(s);
        final notices = <MatchWindowNotice>[];
        addTearDown(match.notices.listen(notices.add).cancel);
        try {
          final start = match.setOn(true);
          await tester.pump();
          expect(match.phase, MatchWindowPhase.opening);
          expect(match.starting, isTrue);

          await tester.tap(find.byTooltip(tooltip));
          expect(s.closeRequested, isTrue);
          s.startAnswer!.completeError(const KdError('network', 'Session is closing'));
          await start;
          await tester.pump();
          expect(s.currentState.kind, SessionStateKind.connected);
          expect(notices.map((notice) => notice.code), isEmpty);
          expect(find.byType(SnackBar), findsNothing);
        } finally {
          s.closeAnswer.complete();
          await s.close();
          await tester.pumpAndSettle();
        }

        expect(s.currentState.isClosed, isTrue);
        expect(find.text('Home content'), findsOneWidget);
        expect(notices, isEmpty);
        expect(find.byType(SnackBar), findsNothing);
      });
    }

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
      expect(find.byKey(_card), findsOneWidget);
      expect(find.text('Matching the window 1000×600…'), findsOneWidget);
      final view = _view(tester);
      expect(view.holdSize, const Size(1920, 1080));
      expect(view.scaleMode, VideoScaleMode.fit);

      // 1920x1080 in 1000x600: bars above and below, as before the match, and
      // all of it darkened by the layer that says what goes on.
      final pixels = await _pixels(tester);
      expect(_is(pixels.at(100, 100), _dim(tester, _old)), isTrue);
      expect(_is(pixels.at(100, 5), _dim(tester, _backdrop(tester))), isTrue);
      expect(_is(pixels.at(100, 595), _dim(tester, _backdrop(tester))), isTrue);
      expect(_is(pixels.at(5, 300), _dim(tester, _old)), isTrue);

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
      expect(find.byKey(_card), findsOneWidget);
      expect(_view(tester).holdSize, const Size(1920, 1080));
      expect(_is((await _pixels(tester)).at(100, 100), _dim(tester, _old)), isTrue);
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
      // The very next frame has the new picture, over the whole window, and
      // the layer on it goes out instead of cutting it off.
      expect(match.opening, isFalse);
      expect(_view(tester).holdSize, isNull);
      expect(find.byKey(_card), findsOneWidget);
      final before = await _pixels(tester);
      for (final at in const [Offset(5, 5), Offset(995, 5), Offset(5, 595)]) {
        final color = before.at(at.dx, at.dy);
        expect(_is(color, _old), isFalse, reason: '$at');
        expect(color.b, greaterThan(color.r), reason: '$at is of the new picture');
      }
      await tester.pump(const Duration(milliseconds: 300));
      final pixels = await _pixels(tester);
      for (final at in const [Offset(5, 5), Offset(995, 5), Offset(5, 595), Offset(300, 200)]) {
        expect(_is(pixels.at(at.dx, at.dy), _next), isTrue, reason: '$at');
      }
      expect(find.byKey(_card), findsNothing);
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
      expect(find.byKey(_card), findsNothing);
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
      expect(find.byKey(_card), findsNothing);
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
      expect(find.byKey(_card), findsOneWidget);
      s.startAnswer!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(match.opening, isFalse);
      expect(match.stretching, isFalse);
      expect(find.byKey(_card), findsNothing);
    });

    testWidgets('reads in Chinese, in the dark', (tester) async {
      final s = await _pump(tester, brightness: Brightness.dark, locale: const Locale('zh'));
      await _match(s).setOn(true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('正在匹配窗口 1000×600…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _giveUpWaiting(tester);
    });

    testWidgets('is a card in the middle of the picture, over all of it', (tester) async {
      final s = await _pump(tester);
      await _match(s).setOn(true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getRect(find.byKey(_layer)), const Rect.fromLTWH(0, 0, 1000, 600));
      final card = tester.getRect(find.byKey(_card));
      expect(card.center.dx, closeTo(500, 1));
      expect(card.center.dy, closeTo(300, 1));
      expect(card.width, lessThanOrEqualTo(400));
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
      await s.close();
      await tester.pump();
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
      // 1000x600 in 1200x600: the bars of before, and the picture in its shape,
      // under the layer that stays while the other computer has not answered.
      expect(_is(pixels.at(50, 300), _dim(tester, _backdrop(tester))), isTrue);
      expect(_is(pixels.at(1150, 300), _dim(tester, _backdrop(tester))), isTrue);
      expect(_is(pixels.at(300, 200), _dim(tester, _old)), isTrue);
      s.resizeAnswer!.complete();
      await s.close();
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
      await s.close();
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
      await s.close();
      await tester.pump();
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
      await s.close();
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
      await _giveUpWaiting(tester);
    });
  });

  group('the layer over the picture', () {
    /// An opening that waits for the other computer, in a window of [size].
    Future<HeldPictureMac> opening(
      WidgetTester tester, {
      Size size = const Size(1000, 600),
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
    }) async {
      final s = await _pump(tester, size: size, locale: locale, brightness: brightness);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      return s;
    }

    /// A match that is up, with a picture of the size of the window.
    Future<HeldPictureMac> matched(WidgetTester tester) async {
      final s = await _pump(tester);
      await _match(s).setOn(true);
      s.show(solidPicture(_old, 1000, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_match(s).phase, MatchWindowPhase.matched);
      expect(find.byKey(_layer), findsNothing);
      return s;
    }

    Future<void> done(WidgetTester tester, HeldPictureMac s) async {
      s.startAnswer?.complete();
      await _giveUpWaiting(tester);
    }

    testWidgets('says what goes on, with the size that was asked for, and has a way out', (
      tester,
    ) async {
      final s = await opening(tester);
      expect(find.text('Matching the window 1000×600…'), findsOneWidget);
      expect(
        find.text(
          'The other computer is preparing a screen the size of this window. '
          'Clicks and keys are not sent meanwhile.',
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(_cancel), matching: find.text('Cancel')),
        findsOneWidget,
      );
      expect(find.text('HiDPI'), findsNothing);
      expect(find.byKey(_wait), findsNothing);
      await done(tester, s);
    });

    testWidgets('says HiDPI where the size is of a sharper screen', (tester) async {
      final s = await _pump(tester);
      await _match(s).setHiDpi(MatchHiDpi.on);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.descendant(of: find.byKey(_card), matching: find.text('HiDPI')),
        findsOneWidget,
      );
      await done(tester, s);
    });

    testWidgets('reads in Chinese, in the dark', (tester) async {
      final s = await opening(tester, locale: const Locale('zh'), brightness: Brightness.dark);
      expect(find.text('正在匹配窗口 1000×600…'), findsOneWidget);
      expect(
        find.text('对方电脑正在准备一块和窗口一样大的屏幕。\n这期间的点击和按键不会发过去。'),
        findsOneWidget,
      );
      expect(find.descendant(of: find.byKey(_cancel), matching: find.text('取消')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await done(tester, s);
    });

    testWidgets('Cancel cancels, says so, and has no toast to say it again', (tester) async {
      final s = await _pump(tester);
      final match = _match(s);
      final notices = <MatchWindowNotice>[];
      addTearDown(match.notices.listen(notices.add).cancel);
      s.startAnswer = Completer<void>();
      final start = match.setOn(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(_cancel));
      await tester.pump();
      expect(match.phase, MatchWindowPhase.canceling);
      expect(s.ended, 1);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Canceling…'), findsOneWidget);
      expect(
        find.text('The other computer is stopping and putting back what it has already moved.'),
        findsOneWidget,
      );
      expect(find.text('Matching the window 1000×600…'), findsNothing);
      // Nothing left to press: it is on its way.
      expect(find.byKey(_cancel), findsNothing);

      s.startAnswer!.complete();
      await start;
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(match.phase, MatchWindowPhase.closed);
      expect(find.byKey(_layer), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(notices, isEmpty);
    });

    testWidgets('Esc cancels, from where the keyboard was: the keyboard is on Cancel', (
      tester,
    ) async {
      final s = await _pump(tester);
      final mouse = await _Mouse.over(tester);
      // The keyboard is on the picture.
      await mouse.click(const Offset(500, 300));
      expect(_view(tester).focusNode!.hasFocus, isTrue);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<OutlinedButton>(find.byKey(_cancel)).focusNode!.hasFocus, isTrue);
      expect(_view(tester).focusNode!.hasFocus, isFalse);

      // What is typed meanwhile is not sent either way.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_match(s).phase, MatchWindowPhase.canceling);
      expect(s.ended, 1);
      // And the keyboard is back on the picture, where it is wanted.
      expect(_view(tester).focusNode!.hasFocus, isTrue);
      s.startAnswer!.complete();
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump(const Duration(milliseconds: 300));
      await _giveUpWaiting(tester);
    });

    testWidgets('the keyboard goes back to the picture when the first picture is there', (
      tester,
    ) async {
      final s = await _pump(tester);
      final mouse = await _Mouse.over(tester);
      await mouse.click(const Offset(500, 300));
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_view(tester).focusNode!.hasFocus, isFalse);
      s.startAnswer!.complete();
      s.show(solidPicture(_next, 1000, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_match(s).phase, MatchWindowPhase.matched);
      expect(_view(tester).focusNode!.hasFocus, isTrue);
      expect(find.byKey(_layer), findsNothing);
    });

    testWidgets('closing says that the other computer is putting things back, with no Cancel', (
      tester,
    ) async {
      final s = await matched(tester);
      await _match(s).setOn(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_match(s).phase, MatchWindowPhase.closing);
      expect(find.text('Restoring…'), findsOneWidget);
      expect(
        find.text('The other computer is putting its windows and screen back the way they were.'),
        findsOneWidget,
      );
      expect(find.byKey(_cancel), findsNothing);
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_layer), findsNothing);
    });

    testWidgets('canceling times out while the end reply is pending', (tester) async {
      final s = _HeldEndMac();
      await _pump(tester, session: s);
      final match = _match(s);
      await match.setOn(true);
      expect(match.phase, MatchWindowPhase.opening);
      final end = match.cancel();
      await tester.pump();
      await tester.pump(const Duration(seconds: 14));
      expect(match.phase, MatchWindowPhase.canceling);
      expect(find.byKey(_layer), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 300));
      expect(match.phase, MatchWindowPhase.closed);
      expect(match.blocksInput, isFalse);
      expect(find.byKey(_layer), findsNothing);

      s.endAnswer.complete();
      await end;
      await tester.pump();
      expect(match.phase, MatchWindowPhase.closed);
      expect(s.ended, 1);
    });

    testWidgets('is over all of the picture: the pointer there says no, and a click goes nowhere', (
      tester,
    ) async {
      final s = await opening(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(40, 40));
      addTearDown(mouse.removePointer);
      await tester.pump();
      // The first (and only) mouse of the test.
      MouseCursor cursor() => RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1)!;
      expect(cursor(), SystemMouseCursors.forbidden);
      // On the card it is the plain pointer: this is where something can be done.
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('match-transition-title'))));
      await tester.pump();
      expect(cursor(), SystemMouseCursors.basic);

      // A click on the dark part is refused: the card shakes, and the other
      // computer hears nothing.
      final before = tester.getTopLeft(find.byKey(_card));
      await mouse.moveTo(const Offset(800, 500));
      await mouse.down(const Offset(800, 500));
      // The first frame starts the clock of the shake.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getTopLeft(find.byKey(_card)).dx, isNot(closeTo(before.dx, 0.01)));
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.getTopLeft(find.byKey(_card)), before);
      expect(s.moves, isEmpty);
      expect(s.buttons, isEmpty);
      await done(tester, s);
    });

    testWidgets('does not shake for whoever asked for less motion', (tester) async {
      final s = await _pump(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final before = tester.getTopLeft(find.byKey(_card));
      final mouse = await _Mouse.over(tester);
      await mouse._gesture.moveTo(const Offset(40, 40));
      await mouse._gesture.down(const Offset(40, 40));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getTopLeft(find.byKey(_card)), before);
      await mouse._gesture.up();
      await done(tester, s);
    });

    testWidgets('comes in at once and goes out with the first picture, giving the pointer back', (
      tester,
    ) async {
      final s = await _pump(tester);
      final mouse = await _Mouse.over(tester);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      // The first frame has it already, on its way in.
      expect(find.byKey(_card), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      s.startAnswer!.complete();
      s.show(solidPicture(_next, 1000, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      // Going out: it is still there, and nothing goes through it yet.
      await mouse.click(const Offset(500, 100));
      expect(s.buttons, isEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_layer), findsNothing);
      await mouse.click(const Offset(500, 100));
      expect(s.buttons, ['left down', 'left up']);
    });

    testWidgets('says that it is slow and closes if the restored picture never arrives', (
      tester,
    ) async {
      final s = await opening(tester);
      expect(find.byKey(_wait), findsNothing);
      await tester.pump(kMatchSlowAfter);
      expect(
        find.text(
          'This is taking longer than usual. The connection may be slow; still waiting for the '
          'other computer…',
        ),
        findsOneWidget,
      );
      // It can be cancelled: that is the way out, and it is there.
      await tester.pump(kMatchStuckAfter);
      expect(find.textContaining('Still nothing?'), findsNothing);
      expect(find.byKey(_cancel), findsOneWidget);
      await done(tester, s);

      final t = await matched(tester);
      await _match(t).setOn(false);
      expect(t.matchWindowState.enabled, isFalse);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_wait), findsNothing);
      await tester.pump(kMatchSlowAfter);
      expect(find.textContaining('longer than usual'), findsOneWidget);
      await tester.pump(
        const Duration(seconds: 15) - kMatchSlowAfter - const Duration(milliseconds: 301),
      );
      expect(_match(t).phase, MatchWindowPhase.closing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_match(t).phase, MatchWindowPhase.closed);
      expect(_match(t).blocksInput, isFalse);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_layer), findsNothing);
      t.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      expect(find.byKey(_layer), findsNothing);
    });

    testWidgets('fits a narrow and a short window', (tester) async {
      for (final size in const [Size(360, 640), Size(900, 220), Size(320, 180)]) {
        final s = await opening(tester, size: size);
        final card = tester.getRect(find.byKey(_card));
        final window = Offset.zero & size;
        expect(
          window.inflate(0.01).contains(card.topLeft) &&
              window.inflate(0.01).contains(card.bottomRight),
          isTrue,
          reason: '$size holds the card $card',
        );
        expect(tester.takeException(), isNull, reason: '$size');
        await done(tester, s);
        await tester.pumpWidget(const SizedBox());
      }
    });

    group('where the size is only adjusted', () {
      for (final hostReplied in [false, true]) {
        testWidgets('resumes input after 15 seconds with hostReplied=$hostReplied', (tester) async {
          final s = await matched(tester);
          final match = _match(s);
          final mouse = await _Mouse.over(tester);
          final before = s.latestFrame;
          s.resizeAnswer = Completer<void>();
          await _window(tester, const Size(1200, 600));
          await tester.pump(kMatchWindowDebounce);
          expect(match.phase, MatchWindowPhase.adjusting);
          if (hostReplied) {
            s.resizeAnswer!.complete();
            await tester.pump();
          }
          await tester.pump(const Duration(milliseconds: 550));
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.byKey(_layer), findsOneWidget);
          await mouse.click(const Offset(500, 100));
          expect(s.buttons, isEmpty);
          await tester.pump(const Duration(milliseconds: 14149));
          expect(match.phase, MatchWindowPhase.adjusting);
          await tester.pump(const Duration(milliseconds: 1));
          expect(match.phase, MatchWindowPhase.matched);
          expect(_view(tester).heldPicture, isFalse);
          expect(s.latestFrame, same(before));
          expect(s.matchWindowState.enabled, isTrue);
          expect(s.ended, 0);
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.byKey(_layer), findsNothing);
          await mouse.click(const Offset(500, 100));
          expect(s.buttons, ['left down', 'left up']);

          if (!hostReplied) s.resizeAnswer!.complete();
          s.show(solidPicture(_next, 1200, 600));
          await tester.pump(kMatchWindowDebounce);
          expect(match.phase, MatchWindowPhase.matched);
          expect(s.resized, hasLength(1));
          expect(find.byKey(_layer), findsNothing);
        });
      }

      testWidgets('a bridge resize timeout keeps the match without requesting End', (tester) async {
        final s = await matched(tester);
        final match = _match(s);
        final notices = <MatchWindowNotice>[];
        addTearDown(match.notices.listen(notices.add).cancel);
        s.resizeAnswer = Completer<void>();
        await _window(tester, const Size(1200, 600));
        await tester.pump(kMatchWindowDebounce);
        expect(match.phase, MatchWindowPhase.adjusting);
        s.resizeAnswer!.completeError(const KdError('timeout'));
        await tester.pump();
        expect(match.phase, MatchWindowPhase.matched);
        expect(match.blocksInput, isFalse);
        expect(s.matchWindowState.enabled, isTrue);
        expect(s.ended, 0);
        expect(notices, isEmpty);
      });

      testWidgets('shows nothing for one that is quickly done, and the card for one that is not', (
        tester,
      ) async {
        final s = await matched(tester);
        final match = _match(s);
        s.resizeAnswer = Completer<void>();
        await _window(tester, const Size(1200, 600));
        await tester.pump(kMatchWindowDebounce);
        expect(match.phase, MatchWindowPhase.adjusting);
        expect(match.blocksInput, isTrue);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(_layer), findsNothing);

        // Not done after half a second: it is not an adjustment that is gone
        // before it was seen.
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Adjusting to 1200×600…'), findsOneWidget);
        expect(
          find.text(
            'The other computer is changing the size of its screen. Clicks and keys are not '
            'sent meanwhile.',
          ),
          findsOneWidget,
        );
        expect(find.byKey(_cancel), findsNothing);

        s.resizeAnswer!.complete();
        s.show(solidPicture(_next, 1200, 600));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(match.phase, MatchWindowPhase.matched);
        expect(find.byKey(_layer), findsNothing);
        await tester.pump(const Duration(seconds: 4));
      });

      testWidgets('is not seen at all when the picture of the new size comes quickly', (
        tester,
      ) async {
        final s = await matched(tester);
        await _window(tester, const Size(1200, 600));
        await tester.pump(kMatchWindowDebounce);
        expect(_match(s).phase, MatchWindowPhase.adjusting);
        s.show(solidPicture(_next, 1200, 600));
        await tester.pump();
        expect(_match(s).phase, MatchWindowPhase.matched);
        await tester.pump(const Duration(seconds: 2));
        expect(find.byKey(_layer), findsNothing);
        expect(find.text('Adjusting to 1200×600…'), findsNothing);
      });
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

class _ClosingMac extends HeldPictureMac {
  final closeAnswer = Completer<void>();
  bool closeRequested = false;

  @override
  Future<void> close() async {
    closeRequested = true;
    await closeAnswer.future;
    await super.close();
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
