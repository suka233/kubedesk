import 'dart:ui';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart' show MockAppViewOptions;
import 'package:kubedesk_desktop/features/session/app_windows/session_app_windows.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart' show MatchArea;
import 'package:kubedesk_desktop/windowing/window_host.dart';

import '../../../windowing/fake_window_host.dart';
import '_seamless_harness.dart';

const _area = MatchArea(size: Size(1000, 600), pixelRatio: 1, screen: Size(1920, 1080));

class _FailingWindowHost extends FakeWindowHost {
  @override
  Future<int> createWindow(CreateWindowSpec spec) async {
    throw PlatformException(code: 'create_failed', details: {'stage': 'create_view_controller'});
  }
}

void main() {
  group('opening the app as windows', () {
    seamlessTest('asks the other computer for windows, and makes none before it lists them', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      expect(rig.session.startedSeamless, [true]);
      // A size to stand on: the window of a common size, as far as the screen goes.
      expect(rig.session.started.single.width, 1280);
      expect(rig.session.started.single.height, 800);
      expect(rig.app.phase, AppViewPhase.active);
      expect(rig.app.seamless, isTrue);
      expect(rig.host.calls, isEmpty);
      expect(rig.controls.appViewWindows, isEmpty, reason: 'no one-window app window');
    });

    seamlessTest('a window for each window the other computer lists, the foremost last', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [
        window(1, title: 'Notes', z: 1, width: 1000, height: 700),
        window(2, title: 'Settings', z: 0, active: true, width: 600, height: 400),
      ]);
      expect(rig.host.calls, [
        'create:40:quiet',
        'create:41:quiet',
        'focus:41',
      ]);
      // The one at the back came first.
      expect(rig.host.remoteAppSpecs[40]!.title, 'Notes');
      expect(rig.host.remoteAppSpecs[41]!.title, 'Settings');
      expect(rig.host.remoteAppSpecs[40]!.size, const Size(1000, 700));
      expect(rig.host.remoteAppSpecs[41]!.size, const Size(600, 400));
      expect(rig.host.remoteAppSpecs[40]!.kind, WindowKind.remoteApp);
      // The window the other computer has the keyboard in is the one that is in front.
      expect(rig.windows.focusedWindow?.id, 2);
    });

    seamlessTest('the corners are cut to a window of a Mac, in pixels of the picture', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1)]);
      // 16 points, two pixels to the point.
      expect(rig.host.remoteAppSpecs[40]!.cornerRadiusPx, 32);
      // What the other computer reports wins.
      await rig.list(tester, [window(1, radius: 10), window(2, radius: 10)]);
      expect(rig.host.remoteAppSpecs[40]!.cornerRadiusPx, 20);
    });

    seamlessTest('the title is the window\'s own, and the icon is the app\'s', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, title: 'Inbox')]);
      expect(rig.host.remoteAppSpecs[40]!.title, 'Inbox');
      await rig.list(tester, [window(1, title: 'Inbox (3)')]);
      expect(rig.host.remoteAppSpecs[40]!.title, 'Inbox (3)');
      expect(rig.host.calls, ['create:40:quiet', 'update:40']);
    });

    seamlessTest('a window that leaves the list is closed, and a new one is opened', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, z: 1), window(2, z: 0)]);
      expect(rig.host.remoteAppSpecs.length, 2);
      await rig.list(tester, [window(2, z: 1), window(3, z: 0)]);
      expect(rig.host.calls, [
        'create:40:quiet',
        'create:41:quiet',
        'close:40',
        'create:42:quiet',
      ]);
      expect(rig.host.remoteAppSpecs.keys.toSet(), {41, 42});
    });

    seamlessTest('a window that does not change is left alone', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1)]);
      await rig.list(tester, [window(1)]);
      await rig.list(tester, [window(1, active: true)]);
      expect(rig.host.calls, ['create:40:quiet']);
    });

    seamlessTest('visibility follows the native view and its current video stream', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, stream: null)]);
      final view = rig.view(1);
      rig.host.emit(WindowVisibilityChanged(view, false));
      await settle(tester);
      expect(rig.session.windowVisibility, isEmpty);

      await rig.list(tester, [window(1, stream: 71)]);
      rig.host.emit(WindowVisibilityChanged(view, false));
      await settle(tester);
      expect(rig.session.windowVisibility, [(1, 71, false)]);

      await rig.list(tester, [window(1, stream: 92)]);
      rig.host.emit(WindowVisibilityChanged(view, true));
      await settle(tester);
      expect(rig.session.windowVisibility, [(1, 71, false), (1, 92, false), (1, 92, true)]);
    });

    seamlessTest('what each native window shows is known to the shell, for as long as it is up', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      var changes = 0;
      rig.registry.addListener(() => changes++);
      await rig.open(tester);
      await rig.list(tester, [window(1, z: 1), window(2, z: 0)]);
      expect(rig.registry.builderFor(rig.view(1)), isNotNull);
      expect(rig.registry.builderFor(rig.view(2)), isNotNull);
      expect(rig.registry.builderFor(999), isNull, reason: 'not a window of a remote app');
      final gone = rig.view(1);
      await rig.list(tester, [window(2, z: 0)]);
      expect(rig.registry.builderFor(gone), isNull);
      expect(changes, greaterThanOrEqualTo(3));
    });

    seamlessTest('native destruction removes the view and its popup from the registry', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1), popup(7, parent: 1, x: 100, y: 300)]);
      final owner = rig.view(1);
      final menu = rig.windows.popups.single.viewId!;
      await rig.host.closeWindow(owner);
      await settle(tester);
      expect(rig.registry.builderFor(owner), isNull);
      expect(rig.registry.builderFor(menu), isNull);
      expect(rig.windows.windows, isEmpty);
      expect(rig.windows.popups, isEmpty);
      expect(rig.session.appViewWindowLog, isEmpty);
    });

    seamlessTest('when the app ends the windows go', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1), window(2)]);
      rig.session.simulateAppViewEnd(AppViewEndReason.appExited);
      await settle(tester);
      expect(rig.host.remoteAppSpecs, isEmpty);
      expect(rig.windows.windows, isEmpty);
    });

    seamlessTest('a window that is paused has a window of its own without a picture', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, z: 1), window(2, z: 0, stream: null)]);
      expect(rig.host.remoteAppSpecs.length, 2);
      expect(rig.windows.windowById(1)!.paused, isFalse);
      expect(rig.windows.windowById(2)!.paused, isTrue);
      // Going to it makes the other computer take it up again: it comes with a stream.
      final view = rig.host.remoteViewsOf(WindowKind.remoteApp).last;
      rig.host.activatedBy(view);
      await settle(tester);
      expect(rig.session.appViewWindowLog, contains('activate 2'));
      await rig.list(tester, [window(1, z: 1), window(2, z: 0)]);
      expect(rig.windows.windowById(2)!.paused, isFalse);
      expect(rig.windows.windowById(2)!.info.streamId, isNotNull);
    });

    seamlessTest('the app that has no window in time is given up', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await tester.pump(kAppWindowsFirstWait + const Duration(seconds: 1));
      await settle(tester);
      expect(rig.session.ended, 1);
      final events = <AppViewEvent>[];
      expect(rig.app.phase, isNot(AppViewPhase.active));
      expect(events, isEmpty);
    });

    seamlessTest('a listed window whose native creation fails does not satisfy opening', (
      tester,
    ) async {
      final rig = SeamlessRig.create(host: _FailingWindowHost());
      final events = <AppViewEvent>[];
      addTearDown(rig.app.events.listen(events.add).cancel);
      await rig.open(tester);
      await rig.list(tester, [window(1)]);
      expect(rig.windows.windows, isEmpty);
      expect(rig.session.ended, 0);

      await tester.pump(kAppWindowsFirstWait);
      await settle(tester);
      expect(rig.session.ended, 1);
      expect(events.last.kind, AppViewEventKind.openFailed);
      expect(events.last.code, 'app_view_no_window');
    });

    seamlessTest('the last window closing ends the app, unless another takes its place', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1)]);
      await rig.list(tester, []);
      await tester.pump(const Duration(milliseconds: 600));
      await rig.list(tester, [window(2)]);
      await tester.pump(kAppWindowsEmptyEnd * 2);
      expect(rig.session.ended, 0, reason: 'another window came in time');
      await rig.list(tester, []);
      await tester.pump(kAppWindowsEmptyEnd + const Duration(milliseconds: 100));
      await settle(tester);
      expect(rig.session.ended, 1);
    });
  });

  group('when it cannot be windows', () {
    seamlessTest('a host that has only the one screen gets the app in one window', (tester) async {
      final rig = SeamlessRig.create(
        session: SeamlessMac(
          appView: const MockAppViewOptions(windowsSupported: false),
        ),
      );
      await rig.open(tester);
      expect(rig.app.seamless, isFalse);
      expect(rig.controls.appViewWindows.length, 1);
      // The window is asked for first, and tells the area the app is to have.
      rig.app.updateArea(_area);
      await settle(tester);
      expect(rig.session.startedSeamless, [false]);
      expect(rig.host.calls, isEmpty);
    });

    seamlessTest('without the native window layer it is one window too', (tester) async {
      final rig = SeamlessRig.create(withHost: false);
      await rig.open(tester);
      rig.app.updateArea(_area);
      await settle(tester);
      expect(rig.session.startedSeamless, [false]);
      expect(rig.controls.appViewWindows.length, 1);
    });

    seamlessTest('a host that answers with one screen after all gets the one window', (
      tester,
    ) async {
      final rig = SeamlessRig.create(session: SeamlessMac()..answerAsSingleScreen = true);
      await rig.open(tester);
      expect(rig.session.startedSeamless, [true]);
      expect(rig.app.seamless, isFalse);
      expect(rig.controls.appViewWindows.length, 1);
      expect(rig.app.phase, AppViewPhase.active);
      expect(rig.host.calls, isEmpty);
    });

    seamlessTest('a start that fails is told in an event, and there is nothing to close', (
      tester,
    ) async {
      final session = SeamlessMac()..startError = const KdError('app_view_launch_failed', 'no');
      final rig = SeamlessRig.create(session: session);
      final events = <AppViewEvent>[];
      rig.app.events.listen(events.add);
      await rig.open(tester);
      expect(rig.app.phase, AppViewPhase.failed);
      expect(events.map((e) => e.kind), [AppViewEventKind.opening, AppViewEventKind.openFailed]);
      expect(events.last.code, 'app_view_launch_failed');
      expect(events.last.name, 'Google Chrome');
    });
  });

  group('the pictures of the windows among the displays', () {
    seamlessTest('are no display of the tab, and the tab leaves them subscribed', (tester) async {
      final rig = SeamlessRig.create();
      final views = SessionDisplayViews.of(rig.session)!..attachMain();
      addTearDown(views.detachMain);
      await rig.open(tester);
      await rig.list(tester, [window(1, z: 1), window(2, z: 0)]);
      final streams = rig.windows.windows.map((w) => w.info.streamId!).toSet();
      expect(streams.length, 2);
      final normal = SessionDisplayViews.normalDisplays(rig.session.currentDisplays);
      expect(normal.every((d) => !streams.contains(d.id)), isTrue);
      expect(rig.session.subscribedDisplayIds, containsAll(streams));
      // The tab syncs what it wants (a change of its own, or of the match): the windows are
      // not dropped for it.
      await views.selectMain(normal.first.id);
      await settle(tester);
      expect(rig.session.subscribedDisplayIds, containsAll(streams));
      expect(rig.session.subscribedDisplayIds, contains(normal.first.id));
      expect(rig.host.calls, ['create:40:quiet', 'create:41:quiet']);
    });
  });

  group('menus that reach out of their window', () {
    seamlessTest('one that is inside the window is part of its picture, and has no window', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      // Window at (40, 24) points, 400x300 points; the menu at (100, 60), inside.
      await rig.list(tester, [window(1), popup(7, parent: 1, x: 100, y: 60)]);
      expect(rig.host.calls, ['create:40:quiet']);
      expect(rig.windows.windowById(1)!.children.single.windowId, 7);
    });

    seamlessTest('one that reaches out has a window at its place on the screen', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      // The menu hangs 50 points below the bottom of the window (window bottom is at 324).
      await rig.list(tester, [window(1), popup(7, parent: 1, x: 100, y: 300)]);
      expect(rig.windows.windowById(1)!.screenPosition, const Offset(100, 100));
      expect(rig.host.calls, ['create:40:quiet', 'create:41:quiet']);
      final spec = rig.host.remoteAppSpecs[41]!;
      expect(spec.kind, WindowKind.remoteAppPopup);
      expect(spec.ownerViewId, 40);
      expect(spec.size, const Size(160, 120));
      // 60 points right of the window and 276 down, two pixels to the point.
      expect(spec.topLeft, const Offset(100 + 120, 100 + 552));
    });

    seamlessTest('it follows its window, and goes when the menu closes', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1), popup(7, parent: 1, x: 100, y: 300)]);
      rig.host.moved(40, const Offset(500, 300));
      await settle(tester);
      rig.host.moved(40, const Offset(540, 320));
      await settle(tester);
      expect(rig.host.remoteAppSpecs[41]!.topLeft, const Offset(540 + 120, 320 + 552));
      await rig.list(tester, [window(1)]);
      expect(rig.host.calls.last, 'close:41');
      expect(rig.host.remoteAppSpecs.keys, [40]);
    });

    seamlessTest('a menu that moves in or out of the window comes and goes', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1), popup(7, parent: 1, x: 100, y: 60)]);
      rig.host.moved(40, const Offset(500, 300));
      await settle(tester);
      expect(rig.host.remoteViewsOf(WindowKind.remoteAppPopup), isEmpty);
      await rig.list(tester, [window(1), popup(7, parent: 1, x: 100, y: 300)]);
      expect(rig.host.remoteViewsOf(WindowKind.remoteAppPopup).length, 1);
      await rig.list(tester, [window(1), popup(7, parent: 1, x: 100, y: 60)]);
      expect(rig.host.remoteViewsOf(WindowKind.remoteAppPopup), isEmpty);
    });
  });

  group('what the user does to a window', () {
    seamlessTest('the size is asked for once the user stops, in pixels', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, width: 800, height: 600)]);
      rig.host.resized(40, const Size(850, 620));
      await tester.pump(const Duration(milliseconds: 50));
      rig.host.resized(40, const Size(900, 650));
      await tester.pump(const Duration(milliseconds: 50));
      rig.host.resized(40, const Size(960, 680));
      expect(rig.session.appViewWindowLog, isEmpty, reason: 'the user is still at it');
      await tester.pump(kAppWindowResizeDebounce + const Duration(milliseconds: 10));
      await settle(tester);
      expect(rig.session.appViewWindowLog, ['resize 1 960x680']);
      // What the other computer says now is the window's size, and nothing is repeated.
      expect(rig.host.calls, ['create:40:quiet']);
      await settle(tester);
      expect(rig.session.appViewWindowLog.length, 1);
    });

    seamlessTest('a size the app cannot have is the size it gives', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, width: 800, height: 600)]);
      // The window is set below the smallest the mock host takes (160 by 120).
      rig.host.resized(40, const Size(100, 100));
      await tester.pump(kAppWindowResizeDebounce + const Duration(milliseconds: 10));
      await settle(tester);
      expect(rig.session.appViewWindowLog, ['resize 1 100x100']);
      expect(rig.host.remoteAppSpecs[40]!.size, const Size(160, 120));
      expect(rig.host.calls.last, 'update:40');
    });

    seamlessTest('the size the other computer gives the window by itself is followed', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, width: 800, height: 600)]);
      await rig.list(tester, [window(1, width: 1000, height: 700)]);
      expect(rig.host.remoteAppSpecs[40]!.size, const Size(1000, 700));
      // A snapshot that has the size the window has changes nothing.
      final calls = rig.host.calls.length;
      await rig.list(tester, [window(1, width: 1000, height: 700, title: 'x')]);
      expect(rig.host.calls.length, calls + 1, reason: 'the title, and only that');
    });

    seamlessTest('the user\'s size is not overwritten while they drag', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, width: 800, height: 600)]);
      rig.host.resized(40, const Size(900, 650));
      await tester.pump(const Duration(milliseconds: 30));
      await rig.list(tester, [window(1, width: 820, height: 610)]);
      expect(rig.host.remoteAppSpecs[40]!.size, const Size(800, 600), reason: 'not told back');
    });

    seamlessTest('maximising asks to zoom with the size it got, and putting back resizes', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, width: 800, height: 600)]);
      rig.host.stateChanged(40, RemoteAppWindowState.maximized);
      rig.host.resized(40, const Size(1920, 1040));
      await tester.pump(kAppWindowResizeDebounce + const Duration(milliseconds: 10));
      await settle(tester);
      expect(rig.session.appViewWindowLog, ['zoom 1 1920x1040']);
      expect(rig.host.calls, ['create:40:quiet']);
      rig.host.stateChanged(40, RemoteAppWindowState.normal);
      rig.host.resized(40, const Size(800, 600));
      await tester.pump(kAppWindowResizeDebounce + const Duration(milliseconds: 10));
      await settle(tester);
      expect(rig.session.appViewWindowLog, ['zoom 1 1920x1040', 'resize 1 800x600']);
      expect(rig.host.calls, ['create:40:quiet']);
      expect(rig.host.remoteAppSpecs[40]!.cornerRadiusPx, 32);
    });

    seamlessTest('minimising tells the other computer, and coming back brings the window up', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, z: 1), window(2, z: 0)]);
      rig.host.stateChanged(40, RemoteAppWindowState.minimized);
      await settle(tester);
      expect(rig.session.appViewWindowLog, ['minimize 1']);
      expect(rig.host.remoteAppSpecs.length, 2, reason: 'the window is still there');
      rig.host.stateChanged(40, RemoteAppWindowState.normal);
      await settle(tester);
      expect(rig.session.appViewWindowLog, ['minimize 1', 'activate 1']);
    });

    seamlessTest('the window controls can minimize, maximize, restore, and close', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1), window(2)]);
      final local = rig.windows.windowById(1)!;
      final viewId = local.viewId!;
      rig.windows.toggleMaximized(local);
      await settle(tester);
      expect(rig.host.remoteAppStates[viewId], RemoteAppWindowState.maximized);
      rig.windows.toggleMaximized(local);
      await settle(tester);
      expect(rig.host.remoteAppStates[viewId], RemoteAppWindowState.normal);
      await rig.windows.minimize(local);
      await settle(tester);
      expect(rig.host.remoteAppStates[viewId], RemoteAppWindowState.minimized);
      expect(rig.windows.windowById(1), isNotNull);
      await rig.windows.closeRemote(local);
      await settle(tester);
      expect(rig.windows.windowById(1), isNull);
      expect(rig.windows.windowById(2), isNotNull);
    });

    seamlessTest('closing asks the app, and the window goes when the app has closed it', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, z: 1), window(2, z: 0)]);
      rig.host.closeRequested(40);
      await settle(tester);
      // The mock host closes it at once; the list that follows is what closes ours.
      expect(rig.session.appViewWindowLog, ['close 1']);
      expect(rig.host.remoteAppSpecs.keys, [41]);
    });

    seamlessTest('a window the app keeps (to ask to save) stays', (tester) async {
      final rig = SeamlessRig.create(session: SeamlessMac()..keepOnClose = true);
      await rig.open(tester);
      await rig.list(tester, [window(1)]);
      rig.host.closeRequested(40);
      await settle(tester);
      expect(rig.host.remoteAppSpecs.keys, [40]);
    });

    seamlessTest('the window the user goes to is the one the keyboard and the app go to', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1, z: 1), window(2, z: 0)]);
      rig.host.activatedBy(41);
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      expect(rig.session.appViewWindowLog, ['activate 2']);
      expect(rig.session.focus.last, rig.windows.windowById(2)!.info.streamId);
      rig.host.activatedBy(41, active: false);
      rig.host.activatedBy(40);
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      expect(rig.session.focus.last, rig.windows.windowById(1)!.info.streamId);
      expect(rig.windows.focusedWindow!.id, 1);
    });
  });

  group('a window the other computer drags', () {
    seamlessTest('the window here moves by what the drag has moved, a step at a time', (
      tester,
    ) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1)]);
      final stream = rig.windows.windowById(1)!.info.streamId!;
      AppViewDrag drag(AppViewDragPhase phase, double dx, double dy) =>
          AppViewDrag(windowId: 1, streamId: stream, phase: phase, dxPoints: dx, dyPoints: dy);
      rig.session.simulateAppViewDrag(drag(AppViewDragPhase.start, 0, 0));
      rig.session.simulateAppViewDrag(drag(AppViewDragPhase.move, 10, 5));
      await settle(tester);
      expect(rig.host.calls, contains('moveBy:40:20,10'));
      expect(rig.windows.windowById(1)!.dragShift, const Offset(20, 10));
      rig.session.simulateAppViewDrag(drag(AppViewDragPhase.move, 35, 15));
      await settle(tester);
      // Cumulative: the step is the difference.
      expect(rig.host.calls.last, 'moveBy:40:50,20');
      expect(rig.windows.windowById(1)!.dragShift, const Offset(70, 30));
      rig.session.simulateAppViewDrag(drag(AppViewDragPhase.end, 35, 15));
      await settle(tester);
      expect(rig.host.calls.where((e) => e.startsWith('moveBy:')), hasLength(2));
      // It is over: the pointer is told its place in the window as it is now.
      expect(rig.windows.windowById(1)!.dragShift, Offset.zero);
    });

    seamlessTest('a drag of a window that is not there is nothing', (tester) async {
      final rig = SeamlessRig.create();
      await rig.open(tester);
      await rig.list(tester, [window(1)]);
      rig.session.simulateAppViewDrag(
        const AppViewDrag(
          windowId: 99,
          streamId: 9,
          phase: AppViewDragPhase.move,
          dxPoints: 5,
          dyPoints: 5,
        ),
      );
      await settle(tester);
      expect(rig.host.calls, ['create:40:quiet']);
    });
  });
}
