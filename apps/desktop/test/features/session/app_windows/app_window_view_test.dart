import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart' show MockAppViewOptions;
import 'package:kubedesk_desktop/features/session/app_view_cards.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';
import 'package:kubedesk_desktop/features/session/display_picture.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';

import '../_harness.dart';
import '_app_view_input_fake.dart';
import '_seamless_harness.dart';

final _boundary = GlobalKey();

class _CaretMac extends SeamlessMac implements AppViewInputAccess {
  @override
  final FakeAppViewInput appViewInput = FakeAppViewInput();
}

class _SlowDragProbe extends SeamlessMac {
  int probes = 0;

  @override
  Future<bool> probeAppViewDrag(int streamId, int x, int y) {
    probes++;
    return Future.delayed(const Duration(milliseconds: 630), () => true);
  }
}

/// The window with remote id [id], on a screen of two pixels to the logical pixel, in a
/// view as large as the window is.
Future<void> _pump(
  WidgetTester tester,
  SeamlessRig rig,
  int id, {
  Size px = const Size(800, 600),
  Locale locale = const Locale('en'),
}) async {
  tester.view
    ..devicePixelRatio = 2
    ..physicalSize = px;
  addTearDown(tester.view.reset);
  final w = rig.windows.windowById(id)!;
  await tester.pumpWidget(
    SessionHarness(
      locale: locale,
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: _boundary,
          child: SizedBox(
            width: px.width / 2,
            height: px.height / 2,
            child: AppWindowView(windows: rig.windows, window: w),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
}

Future<SeamlessRig> _rig(
  WidgetTester tester,
  List<AppViewWindow> windows, {
  SeamlessMac? session,
}) async {
  final rig = SeamlessRig.create(session: session);
  await rig.open(tester);
  await rig.list(tester, windows);
  return rig;
}

/// What the other computer was sent as input: stream, position, and what it was.
List<String> _input(SeamlessRig rig) => [
  for (final (_, x, y, event) in rig.session.appViewPointerLog)
    switch (event) {
      AppViewPointerMove() => 'move $x,$y',
      AppViewPointerButton(:final button, :final down) =>
        '${button.name} ${down ? 'down' : 'up'} $x,$y',
      AppViewPointerWheel(:final dx, :final dy) => 'wheel $x,$y by $dx,$dy',
    },
];

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: at);
  addTearDown(gesture.removePointer);
  await tester.pump();
  return gesture;
}

/// The colour of the pixel ([x], [y]) of the picture of the window, in physical pixels.
Future<Color> _pixel(WidgetTester tester, int x, int y) async {
  final bytes = (await tester.runAsync<ByteData>(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    return (await image.toByteData())!;
  }))!;
  final width = (tester.view.physicalSize.width).round();
  final i = (y * width + x) * 4;
  return Color.fromARGB(
    bytes.getUint8(i + 3),
    bytes.getUint8(i),
    bytes.getUint8(i + 1),
    bytes.getUint8(i + 2),
  );
}

void main() {
  seamlessTest('the seamless window enables a drop target on its Flutter view', (tester) async {
    const channel = MethodChannel('kubedesk/app-view-files');
    final messenger = tester.binding.defaultBinaryMessenger;
    final configurations = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'configure') configurations.add(call.arguments);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final session = _CaretMac();
    addTearDown(session.appViewInput.dispose);
    final rig = await _rig(tester, [window(1, active: true)], session: session);
    await _pump(tester, rig, 1);

    expect(configurations.last, {
      'viewId': tester.view.viewId,
      'registered': true,
      'accept': true,
    });
  });

  seamlessTest('caret geometry follows its window and uses local logical pixels', (tester) async {
    final session = _CaretMac();
    addTearDown(session.appViewInput.dispose);
    final rig = await _rig(tester, [window(1, active: true), window(2)], session: session);
    await _pump(tester, rig, 1);
    final ime = tester.testTextInput;
    Object? markedRect() =>
        ime.log.lastWhere((call) => call.method == 'TextInput.setMarkedTextRect').arguments;
    expect(ime.hasAnyClients, isTrue);
    final fallback = markedRect();
    final firstStream = rig.windows.windowById(1)!.info.streamId!;
    final secondStream = rig.windows.windowById(2)!.info.streamId!;
    expect(firstStream, isNot(secondStream));

    session.appViewInput.carets.value = {
      0: (displayId: firstStream, windowId: 1, rect: const Rect.fromLTWH(160, 64, 6, 40)),
    };
    await settle(tester);
    expect(markedRect(), {'x': 80, 'y': 32, 'width': 3, 'height': 20});

    session.appViewInput.carets.value = {
      0: (displayId: secondStream, windowId: 2, rect: const Rect.fromLTWH(240, 80, 4, 32)),
    };
    await settle(tester);
    expect(markedRect(), fallback);

    await tester.pumpWidget(const SizedBox.shrink());
    rig.host.activatedBy(rig.view(2));
    await settle(tester);
    await _pump(tester, rig, 2);
    expect(ime.hasAnyClients, isTrue);
    expect(markedRect(), {'x': 120, 'y': 40, 'width': 2, 'height': 16});
  });

  group('the picture', () {
    seamlessTest('is drawn as large as it is: a pixel of the picture is a pixel of the screen', (
      tester,
    ) async {
      final rig = await _rig(tester, [
        window(1, active: true),
        // A menu that reaches 50 pixels out to the left, and down.
        popup(7, parent: 1, x: 40 - 25, y: 24 + 250, width: 300, height: 150),
      ]);
      await _pump(tester, rig, 1);
      final picture = find.byType(DisplayPicture).first;
      // 850 by 650 pixels of picture, in logical pixels: half.
      expect(tester.getSize(picture), const Size(425, 325));
      // The window is 50 pixels in from the left of the picture.
      expect(tester.getTopLeft(picture), const Offset(-25, 0));
    });

    seamlessTest('has no black in the corners of the window, and none at the top', (
      tester,
    ) async {
      final rig = await _rig(
        tester,
        [window(1, active: true)],
        session: SeamlessMac(
          appView: const MockAppViewOptions(initialWindows: [], windowCornerRadiusPoints: 20),
        ),
      );
      await _pump(tester, rig, 1);
      // The capture is rounded to 20 points. These pixels are inside the 16-point
      // local clip and outside the capture's rounded corners.
      for (final (x, y) in const [(7, 13), (13, 7), (792, 13), (7, 586), (792, 586)]) {
        final c = await _pixel(tester, x, y);
        expect(c.r + c.g + c.b, greaterThan(1.5), reason: 'pixel $x,$y is $c');
      }
      // Nothing of the stage over the top of the window: its title bar is the top row.
      final top = await _pixel(tester, 400, 0);
      expect(top.r + top.g + top.b, greaterThan(2));
    });

    seamlessTest('is cut to the corners the window has: outside them there is nothing', (
      tester,
    ) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      final clip = tester.widget<ClipRRect>(find.byType(ClipRRect).first);
      expect(clip.borderRadius, BorderRadius.circular(16));
      // The very corner is cut away: nothing is drawn there, not the black of the stage.
      final corner = await _pixel(tester, 1, 1);
      expect(corner.a, 0);
    });

    seamlessTest('a window that fills the screen is square', (tester) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      rig.host.stateChanged(rig.view(1), RemoteAppWindowState.maximized);
      await settle(tester);
      final clip = tester.widget<ClipRRect>(find.byType(ClipRRect).first);
      expect(clip.borderRadius, BorderRadius.zero);
      rig.host.stateChanged(rig.view(1), RemoteAppWindowState.normal);
      await settle(tester);
      expect(
        tester.widget<ClipRRect>(find.byType(ClipRRect).first).borderRadius,
        BorderRadius.circular(16),
      );
    });

    seamlessTest('a window that is paused says so, and sends nothing', (tester) async {
      final rig = await _rig(tester, [window(1, stream: null)]);
      await _pump(tester, rig, 1);
      expect(find.byKey(const ValueKey('app-window-paused')), findsOneWidget);
      expect(find.text('Paused'), findsOneWidget);
      expect(find.byType(DisplayPicture), findsNothing);
      await tester.tapAt(const Offset(100, 200));
      await settle(tester);
      expect(rig.session.appViewPointerLog, isEmpty);
    });

    seamlessTest('the words are in Chinese in a Chinese app', (tester) async {
      final rig = await _rig(tester, [window(1, stream: null)]);
      await _pump(tester, rig, 1, locale: const Locale('zh'));
      expect(find.text('已暂停'), findsOneWidget);
    });
  });

  group('the pointer in a window', () {
    seamlessTest('goes to the other computer in its pixels, from the corner of the content', (
      tester,
    ) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      // 50, 200 logical: 100, 400 pixels, below the part that may be a title bar.
      await tester.tapAt(const Offset(50, 200));
      await settle(tester);
      expect(_input(rig), ['left down 100,400', 'left up 100,400']);
      expect(rig.session.appViewPointerLog.first.$1, rig.windows.windowById(1)!.info.streamId);
    });

    seamlessTest('a move with no button, the other buttons, and the wheel', (tester) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      final mouse = await _mouse(tester, const Offset(10, 200));
      await mouse.moveTo(const Offset(60, 210));
      await settle(tester);
      expect(_input(rig).last, 'move 120,420');
      final right = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await right.down(const Offset(60, 210));
      await right.up();
      await settle(tester);
      expect(_input(rig).sublist(_input(rig).length - 2), [
        'right down 120,420',
        'right up 120,420',
      ]);
      rig.session.appViewPointerLog.clear();
      await tester.sendEventToBinding(
        const PointerScrollEvent(position: Offset(60, 210), scrollDelta: Offset(0, 12)),
      );
      await settle(tester);
      // 12 logical pixels of scrolling are 24 of the other computer's.
      expect(_input(rig), ['wheel 120,420 by 0.0,24.0']);
    });

    seamlessTest('the press that may be on a title bar waits to be told what it is', (
      tester,
    ) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      // 100, 10 logical is in the part of the window that may be one.
      final mouse = await _mouse(tester, const Offset(100, 10));
      await mouse.down(const Offset(100, 10));
      await settle(tester);
      // The other computer says it is not (it draws its own): the press goes as it is.
      await mouse.moveTo(const Offset(110, 10));
      await mouse.up();
      await settle(tester);
      expect(_input(rig), ['left down 200,20', 'move 220,20', 'left up 220,20']);
      expect(rig.host.calls, isNot(contains('drag:${rig.view(1)}')));
    });

    seamlessTest('the system\'s title bar is dragged by the system, and no press goes', (
      tester,
    ) async {
      final rig = await _rig(tester, [
        window(1, active: true),
      ], session: SeamlessMac(titleBar: 100));
      await _pump(tester, rig, 1);
      final mouse = await _mouse(tester, const Offset(100, 10));
      await mouse.down(const Offset(100, 10));
      await settle(tester);
      await mouse.moveTo(const Offset(101, 10));
      await settle(tester);
      expect(rig.host.calls, isNot(contains('drag:${rig.view(1)}')), reason: 'not yet a drag');
      await mouse.moveTo(const Offset(140, 30));
      await settle(tester);
      expect(rig.host.calls, contains('drag:${rig.view(1)}'));
      await mouse.moveTo(const Offset(400, 300));
      await mouse.up();
      rig.host.emit(WindowDragEnded(rig.view(1)));
      await settle(tester);
      expect(rig.session.appViewPointerLog, isEmpty);
    });

    seamlessTest('known title bar drags immediately and its buttons are the window\'s own', (
      tester,
    ) async {
      final session = _SlowDragProbe();
      final info = AppViewWindow.fromJson({
        'window_id': 1,
        'width_px': 800,
        'height_px': 600,
        'width_points': 400,
        'height_points': 300,
        'active': true,
        'stream_id': 0,
        'title_bar': {'x': 0, 'y': 0, 'width': 400, 'height': 28},
        'window_buttons': {'x': 8, 'y': 5, 'width': 58, 'height': 14},
      });
      final rig = await _rig(tester, [info], session: session);
      await _pump(tester, rig, 1);
      final mouse = await _mouse(tester, const Offset(100, 10));
      await mouse.down(const Offset(100, 10));
      await mouse.moveTo(const Offset(140, 30));
      await settle(tester);
      expect(rig.host.calls, contains('drag:${rig.view(1)}'));
      expect(session.probes, 0);
      expect(rig.session.appViewPointerLog, isEmpty);
      await mouse.up();
      rig.host.emit(WindowDragEnded(rig.view(1)));
      await settle(tester);

      // The window buttons are drawn here, over the other computer's: a press on one is
      // not sent, it closes the window.
      await mouse.down(const Offset(20, 10));
      await mouse.up();
      await settle(tester);
      expect(session.probes, 0);
      expect(_input(rig), isEmpty);
      expect(rig.session.appViewWindowLog, contains('close 1'));
    });

    seamlessTest('a title bar drawn by the app: the window follows, the pointer keeps its place', (
      tester,
    ) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      final stream = rig.windows.windowById(1)!.info.streamId!;
      final mouse = await _mouse(tester, const Offset(100, 10));
      await mouse.down(const Offset(100, 10));
      await settle(tester);
      await mouse.moveTo(const Offset(110, 10));
      await settle(tester);
      // The other computer drags its window, and tells how far it went (in points).
      rig.session
        ..simulateAppViewDrag(
          AppViewDrag(
            windowId: 1,
            streamId: stream,
            phase: AppViewDragPhase.start,
            dxPoints: 0,
            dyPoints: 0,
          ),
        )
        ..simulateAppViewDrag(
          AppViewDrag(
            windowId: 1,
            streamId: stream,
            phase: AppViewDragPhase.move,
            dxPoints: 10,
            dyPoints: 0,
          ),
        );
      await settle(tester);
      expect(rig.host.calls, contains('moveBy:${rig.view(1)}:20,0'));
      // The window is under the pointer again, so the pointer is at the same place in it;
      // the other computer is told where it is by where the window was when it began.
      rig.session.appViewPointerLog.clear();
      await mouse.moveTo(const Offset(110, 10));
      await mouse.moveTo(const Offset(112, 10));
      await settle(tester);
      expect(_input(rig).last, 'move ${112 * 2 + 20},20');
      await mouse.up();
      await settle(tester);
      expect(_input(rig).last, 'left up ${112 * 2 + 20},20');
    });

    seamlessTest('a window that sends nothing sends nothing', (tester) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await rig.session.setViewOnly(true);
      await _pump(tester, rig, 1);
      await tester.tapAt(const Offset(50, 200));
      await settle(tester);
      expect(rig.session.appViewPointerLog, isEmpty);
      // But it still has a title to drag by.
      final mouse = await _mouse(tester, const Offset(100, 10));
      await mouse.down(const Offset(100, 10));
      await mouse.moveTo(const Offset(150, 30));
      await settle(tester);
      expect(rig.host.calls, contains('drag:${rig.view(1)}'));
      await mouse.up();
      rig.host.emit(WindowDragEnded(rig.view(1)));
    });
  });

  group('a menu that reaches out', () {
    seamlessTest('is the part of the picture it is, and its pointer is the window\'s', (
      tester,
    ) async {
      final rig = await _rig(tester, [
        window(1, active: true),
        popup(7, parent: 1, x: 40 + 100, y: 24 + 290, width: 300, height: 150),
      ]);
      final owner = rig.windows.windowById(1)!;
      rig.host.moved(rig.view(1), const Offset(500, 300));
      await settle(tester);
      final menu = rig.windows.popups.single;
      tester.view
        ..devicePixelRatio = 2
        ..physicalSize = const Size(300, 150);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SessionHarness(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 150,
              height: 75,
              child: AppPopupView(windows: rig.windows, popup: menu),
            ),
          ),
        ),
      );
      await settle(tester);
      // The picture is 800 by 730 pixels, the menu its part from 200, 580.
      final picture = find.byType(DisplayPicture).first;
      expect(tester.getSize(picture), const Size(400, 365));
      expect(tester.getTopLeft(picture), const Offset(-100, -290));
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
      expect(_input(rig), ['left down 220,600', 'left up 220,600']);
      expect(rig.session.appViewPointerLog.first.$1, owner.info.streamId);
      expect(owner.focused, isTrue);
      expect(rig.host.calls, isNot(contains('focus:${menu.viewId}')));
    });
  });

  group('the keyboard', () {
    seamlessTest('is the window\'s once it is the one the user is in', (tester) async {
      final rig = await _rig(tester, [window(1)]);
      await _pump(tester, rig, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(rig.session.keys, isEmpty, reason: 'the window has not the keyboard');
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(rig.session.keys.map((k) => k.$2), [true, false]);
    });

    seamlessTest('goes nowhere while the window of another has it', (tester) async {
      final rig = await _rig(tester, [window(1, z: 1), window(2, z: 0, active: true)]);
      await _pump(tester, rig, 1);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      rig.host.activatedBy(rig.view(1), active: false);
      rig.host.activatedBy(rig.view(2));
      await settle(tester);
      rig.session.keys.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(rig.session.keys, isEmpty);
    });
  });

  group('the toolbar and the reminders', () {
    seamlessTest('are in the window the user is in, and not in the one they are not', (
      tester,
    ) async {
      final rig = await _rig(tester, [window(1)]);
      await _pump(tester, rig, 1);
      expect(find.byKey(const ValueKey('app-view-reveal-zone')), findsNothing);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      expect(find.byKey(const ValueKey('app-view-reveal-zone')), findsOneWidget);
    });

    seamlessTest('the toolbar comes out at the top of the window and ends the app', (tester) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      final mouse = await _mouse(tester, const Offset(10, 100));
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('app-view-reveal-zone'))));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('app-view-toolbar')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('app-view-end')));
      await settle(tester);
      expect(rig.session.ended, 1);
      // Nothing of that went to the other computer as a click.
      expect(rig.session.appViewPointerLog.where((e) => e.$4 is AppViewPointerButton), isEmpty);
    });

    seamlessTest('a reminder is told in the window the user was in last', (tester) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      rig.session.simulateAppViewNotice(
        AppViewNoticeKind.foregroundChanged,
        appName: 'Google Chrome',
        owner: 'Finder',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(AppViewNoticeCard), findsOneWidget);
      expect(find.textContaining('Finder'), findsWidgets);
    });
  });

  group('the tab of the session', () {
    seamlessTest('says the app is opening, and where it could not be opened', (tester) async {
      final session = SeamlessMac()
        ..startError = const KdError('app_view_launch_failed', 'no')
        ..startGate = Completer<void>();
      final rig = SeamlessRig.create(session: session);
      tester.view.display.size = const Size(1920, 1080);
      await pumpSession(tester, SessionPage(session: session), controls: rig.controls);
      unawaited(
        rig.app.open(browser, controls: rig.controls, title: (name) => name),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('Opening Google Chrome on Office Mac'), findsOneWidget);
      session.startGate!.complete();
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('Google Chrome could not be opened'), findsOneWidget);
    });
  });

  group('the other things the session is', () {
    seamlessTest('a window knows it is cut off when the session is', (tester) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      rig.session.simulateDisplayFailure(
        rig.windows.windowById(1)!.info.streamId!,
        'capture_failed',
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(ValueKey('display-failure-${rig.windows.windowById(1)!.info.streamId}')),
        findsOneWidget,
      );
    });

    seamlessTest('the bytes of the mock frame are not black where the window is', (tester) async {
      final rig = await _rig(tester, [window(1, active: true)]);
      await _pump(tester, rig, 1);
      final c = await _pixel(tester, 400, 300);
      expect(c, isNot(const Color(0xFF000000)));
      expect(c.a, 1);
    });
  });
}
