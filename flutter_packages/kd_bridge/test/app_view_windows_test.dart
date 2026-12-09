import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/src/native/native_app_view.dart';
import 'package:kd_bridge/src/native/native_app_view_windows.dart';

const size = MatchWindowSize(
  width: 1280,
  height: 800,
  hiDpi: false,
  maxWidth: 1920,
  maxHeight: 1080,
);

/// The list of windows as the other computer sends it, with a window and a menu.
String listJson({bool icon = false, List<int> subscribed = const [1, 6]}) => jsonEncode({
  'display_id': 3,
  if (icon) 'icon_png': base64Encode([9, 8, 7]),
  'subscribed_display_ids': subscribed,
  'windows': [
    {
      'window_id': 41,
      'kind': 'normal',
      'parent_window_id': null,
      'title': 'Document',
      'width_px': 800,
      'height_px': 600,
      'width_points': 400.0,
      'height_points': 300.0,
      'x_points': 40.0,
      'y_points': 24.0,
      'z_order': 1,
      'active': true,
      'corner_radius_points': 0.0,
      'stream_id': 6,
      'capture_x_px': -20,
      'capture_y_px': 0,
      'capture_width_px': 820,
      'capture_height_px': 600,
      'title_bar': {'x': 0, 'y': 0, 'width': 400, 'height': 28},
      'window_buttons': {'x': 8, 'y': 5, 'width': 58, 'height': 14},
    },
    {
      'window_id': 42,
      'kind': 'popup',
      'parent_window_id': 41,
      'title': '',
      'width_px': 120,
      'height_px': 80,
      'width_points': 60.0,
      'height_points': 40.0,
      'x_points': 30.0,
      'y_points': 70.0,
      'z_order': 0,
      'active': false,
      'corner_radius_points': 0.0,
      'stream_id': 6,
      'capture_x_px': 0,
      'capture_y_px': 0,
      'capture_width_px': 0,
      'capture_height_px': 0,
    },
  ],
});

MockRemoteSession mac([MockOptions? options]) => MockRemoteSession(
  options:
      options ??
      const MockOptions.test(
        remoteVirtualDisplays: true,
        appView: MockAppViewOptions(initialWindows: []),
      ),
  sessionId: 'windows',
  peerId: 'example',
  peerName: 'Example Mac',
  peerPlatform: DevicePlatform.macos,
);

AppViewWindow win(int id, {int? parent, int? stream = 0, double x = 40, double y = 24}) =>
    AppViewWindow(
      windowId: id,
      kind: parent == null ? AppViewWindowKind.normal : AppViewWindowKind.popup,
      parentWindowId: parent,
      title: 'W$id',
      widthPx: parent == null ? 800 : 120,
      heightPx: parent == null ? 600 : 80,
      widthPoints: parent == null ? 400 : 60,
      heightPoints: parent == null ? 300 : 40,
      xPoints: x,
      yPoints: y,
      active: parent == null,
      streamId: parent == null ? stream : null,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the JSON the native session speaks', () {
    test('window chrome is optional and stays in uncropped window points', () async {
      final access = NativeAppViewWindows((_) async => null)..receive(listJson());
      addTearDown(access.dispose);
      final window = access.current!.byId(41)!;
      const title = Rect.fromLTWH(0, 0, 400, 28);
      const buttons = Rect.fromLTWH(8, 5, 58, 14);
      expect(window.titleBar, title);
      expect(window.windowButtons, buttons);
      expect(window.copyWith(active: false).titleBar, title);
      expect(window.copyWith(active: false).windowButtons, buttons);
      expect(access.current!.byId(42)!.titleBar, isNull);
      expect(access.current!.byId(42)!.windowButtons, isNull);
      final invalid = AppViewWindow.fromJson({
        'window_id': 1,
        'title_bar': {'x': 0, 'y': 0, 'width': double.infinity, 'height': 28},
      });
      expect(invalid.titleBar, isNull);
    });

    test('visibility uses its own command with the current window and stream ids', () async {
      final requests = <Map<String, Object?>>[];
      final windows = NativeAppViewWindows((request) async {
        requests.add(request);
        return null;
      });
      await windows.reportVisibility(41, 6, false);
      await windows.reportVisibility(41, 6, true);
      expect(requests, [
        {
          'kind': 'report_app_view_window_visibility',
          'window_id': 41,
          'stream_id': 6,
          'visible': false,
        },
        {
          'kind': 'report_app_view_window_visibility',
          'window_id': 41,
          'stream_id': 6,
          'visible': true,
        },
      ]);
      await windows.dispose();
    });

    test('replaces window inventories and remembers icons independently', () async {
      final requests = <Map<String, Object?>>[];
      final windows = NativeAppViewWindows((request) async {
        requests.add(request);
        return null;
      });
      addTearDown(windows.dispose);
      final first = (jsonDecode(listJson(icon: true)) as Map<String, dynamic>)..['app_view_id'] = 4;
      final second = (jsonDecode(listJson()) as Map<String, dynamic>)
        ..['app_view_id'] = 9
        ..['display_id'] = 7
        ..['icon_png'] = base64Encode([1, 2, 3])
        ..['stream_limit_reached'] = true;
      windows.receive(
        jsonEncode({
          'views': [first, second],
          'subscribed_display_ids': [1, 6],
        }),
      );
      expect(windows.lists[4]!.iconPng, [9, 8, 7]);
      expect(windows.lists[9]!.iconPng, [1, 2, 3]);
      expect(windows.lists[9]!.streamLimitReached, isTrue);

      second.remove('icon_png');
      windows.receive(
        jsonEncode({
          'views': [second],
        }),
      );
      expect(windows.lists.keys, [9]);
      expect(windows.lists[9]!.iconPng, [1, 2, 3]);
      await windows.operate(41, AppViewWindowAction.close, appViewId: 9);
      expect(requests.single['app_view_id'], 9);
    });

    test('takes the list of windows, the menu of a window with it', () async {
      final windows = NativeAppViewWindows((_) async => null);
      final seen = <AppViewWindows?>[];
      windows.changes.listen(seen.add);
      windows.receive(listJson());
      await Future<void>.value();
      final list = seen.single!;
      expect(list.displayId, 3);
      expect(list.subscribedDisplayIds, [1, 6]);
      expect(list.topLevel.map((w) => w.windowId), [41]);
      expect(list.childrenOf(41).single.windowId, 42);
      final window = list.byId(41)!;
      expect(window.kind, AppViewWindowKind.normal);
      expect(window.title, 'Document');
      expect(window.streamId, 6);
      expect(window.isTopLevel, isTrue);
      expect(window.paused, isFalse);
      expect(window.captureRect, const Rect.fromLTWH(-20, 0, 820, 600));
      expect(window.pixelsPerPoint, 2);
      final menu = list.byId(42)!;
      expect(menu.kind, AppViewWindowKind.popup);
      expect(menu.isTopLevel, isFalse);
      // 20 points left of the window and 46 below, in its pixels.
      expect(window.contentRectOf(menu), const Rect.fromLTWH(-20, 92, 120, 80));
    });

    test('the icon comes once and is kept for the lists that follow', () {
      final windows = NativeAppViewWindows((_) async => null);
      windows.receive(listJson(icon: true));
      expect(windows.current!.iconPng, [9, 8, 7]);
      windows.receive(listJson());
      expect(windows.current!.iconPng, [9, 8, 7]);
    });

    test('an empty icon is none, and null is the end', () async {
      final windows = NativeAppViewWindows((_) async => null);
      final seen = <AppViewWindows?>[];
      windows.changes.listen(seen.add);
      windows.receive(
        jsonEncode({...jsonDecode(listJson()) as Map<String, dynamic>, 'icon_png': ''}),
      );
      expect(windows.current!.iconPng, isNull);
      windows.receive('null');
      windows.receive('null');
      await Future<void>.delayed(Duration.zero);
      expect(windows.current, isNull);
      expect(seen.length, 2, reason: 'the end is told once');
      expect(seen.last, isNull);
    });

    test('a window with no stream is paused', () {
      final windows = NativeAppViewWindows((_) async => null);
      windows.receive(
        jsonEncode({
          'display_id': 3,
          'windows': [
            {
              'window_id': 5,
              'kind': 'dialog',
              'title': 'Prefs',
              'width_px': 400,
              'height_px': 300,
              'stream_id': null,
            },
          ],
        }),
      );
      final window = windows.current!.byId(5)!;
      expect(window.kind, AppViewWindowKind.dialog);
      expect(window.paused, isTrue);
      expect(window.captureRect, window.contentRect, reason: 'no rectangle: the window itself');
    });

    test('takes the drag the other computer carries out', () async {
      final windows = NativeAppViewWindows((_) async => null);
      final drags = <AppViewDrag>[];
      windows.drags.listen(drags.add);
      windows.receiveDrag(
        jsonEncode({
          'window_id': 41,
          'stream_id': 6,
          'phase': 'move',
          'dx_points': 35.0,
          'dy_points': 15.0,
        }),
      );
      windows.receiveDrag(
        jsonEncode({'window_id': 41, 'stream_id': 6, 'phase': 'sideways', 'dx_points': 1.0}),
      );
      await Future<void>.value();
      expect(drags.single.phase, AppViewDragPhase.move);
      expect(drags.single.dxPoints, 35);
      expect(drags.single.dyPoints, 15);
      expect(drags.single.windowId, 41);
      expect(drags.single.streamId, 6);
    });

    test('sends the requests the way the host reads them', () async {
      final sent = <Map<String, Object?>>[];
      final windows = NativeAppViewWindows((request) async {
        sent.add(request);
        return switch (request['kind']) {
          'probe_app_view_drag' => {'native_drag': request['y'] == 10},
          'app_view_window_operation' => {
            'window_id': 41,
            'kind': 'normal',
            'title': 'Document',
            'width_px': 820,
            'height_px': 600,
          },
          _ => null,
        };
      });
      final resized = await windows.operate(
        41,
        AppViewWindowAction.resize,
        widthPx: 820,
        heightPx: 600,
      );
      expect(resized!.widthPx, 820);
      await windows.operate(41, AppViewWindowAction.activate);
      expect(await windows.probeDrag(6, 42, 10), isTrue);
      expect(await windows.probeDrag(6, 42, 90), isFalse);
      await windows.sendPointer(6, 42, 10, const AppViewPointerMove());
      await windows.sendPointer(
        6,
        -3,
        10,
        const AppViewPointerButton(MouseButton.right, down: true),
      );
      await windows.sendPointer(6, 42, 10, const AppViewPointerWheel(0, 12));
      expect(sent[0], {
        'kind': 'app_view_window_operation',
        'window_id': 41,
        'action': 'resize',
        'width_px': 820,
        'height_px': 600,
      });
      expect(sent[1], {
        'kind': 'app_view_window_operation',
        'window_id': 41,
        'action': 'activate',
      });
      expect(sent[2], {'kind': 'probe_app_view_drag', 'stream_id': 6, 'x': 42, 'y': 10});
      expect(sent[4], {
        'kind': 'send_app_view_pointer',
        'stream_id': 6,
        'x': 42,
        'y': 10,
        'event': {'kind': 'move'},
      });
      expect(sent[5]['event'], {'kind': 'button', 'button': 1, 'down': true});
      expect(sent[5]['x'], -3);
      expect(sent[6]['event'], {'kind': 'wheel', 'dx': 0.0, 'dy': 12.0, 'pixels': true});
    });

    test('starts the app as windows only when asked to', () async {
      final sent = <Map<String, Object?>>[];
      final app = NativeAppView((request) async {
        sent.add(request);
        return {
          'id': 3,
          'width': 1280,
          'height': 800,
          'hi_dpi': false,
          'app_name': 'Editor',
          'seamless': request.containsKey('seamless'),
        };
      });
      final plain = await app.start('start_app_view', 7, size);
      final windows = await app.start('take_over_app_view', 7, size, seamless: true);
      expect(sent[0].containsKey('seamless'), isFalse);
      expect(sent[1]['seamless'], isTrue);
      expect(plain.seamless, isFalse);
      expect(windows.seamless, isTrue);
    });

    test('the state says whether windows are possible', () {
      final app = NativeAppView((_) async => null);
      app.receive(
        jsonEncode({
          'supported': true,
          'windows_supported': true,
          'available': true,
          'display': {
            'id': 3,
            'width': 1920,
            'height': 1080,
            'hi_dpi': false,
            'app_name': 'Chrome',
            'seamless': true,
          },
        }),
      );
      expect(app.state.windowsSupported, isTrue);
      expect(app.state.display!.seamless, isTrue);
      app.receive(jsonEncode({'supported': true, 'available': true}));
      expect(app.state.windowsSupported, isFalse);
    });
  });

  group('the mock host', () {
    test('shows each window of the app on a stream of its own', () async {
      final session = mac();
      addTearDown(session.close);
      final access = session.appViewAccess!;
      expect(access.appViewState.windowsSupported, isTrue);
      final shown = await access.startAppView(1, size, seamless: true);
      expect(shown.seamless, isTrue);
      session.simulateAppViewWindows([win(1), win(2, x: 100)]);
      final list = session.appViewWindowsAccess!.appViewWindows!;
      expect(list.topLevel.length, 2);
      final streams = list.topLevel.map((w) => w.streamId!).toSet();
      expect(streams.length, 2);
      for (final id in streams) {
        final display = session.currentDisplays.singleWhere((d) => d.id == id);
        expect(display.kind, RemoteDisplayKind.appViewWindow);
        expect(session.subscribedDisplayIds, contains(id));
        expect(session.displayAccess!.latestFrameForDisplay(id), isNotNull);
      }
      // The picture of a window is its capture rectangle.
      final one = list.topLevel.first;
      final frame = session.displayAccess!.latestFrameForDisplay(one.streamId!)!;
      expect(frame.width, one.captureRect.width.round());
      expect(frame.height, one.captureRect.height.round());
    });

    test('the picture of a window takes in a menu that reaches out of it', () async {
      final session = mac();
      addTearDown(session.close);
      await session.appViewAccess!.startAppView(1, size, seamless: true);
      // Hangs 50 points below the window.
      session.simulateAppViewWindows([win(1), win(7, parent: 1, x: 100, y: 24 + 275)]);
      final top = session.appViewWindowsAccess!.appViewWindows!.byId(1)!;
      expect(top.captureRect.top, 0);
      expect(top.captureRect.bottom, greaterThan(600));
      final menu = session.appViewWindowsAccess!.appViewWindows!.byId(7)!;
      expect(menu.streamId, top.streamId, reason: 'a menu is on the stream of its window');
      final frame = session.displayAccess!.latestFrameForDisplay(top.streamId!)!;
      expect(frame.height, top.captureRect.height.round());
    });

    test('a window that is closed, resized or activated is so in the next list', () async {
      final session = mac();
      addTearDown(session.close);
      final access = session.appViewWindowsAccess!;
      await session.appViewAccess!.startAppView(1, size, seamless: true);
      session.simulateAppViewWindows([win(1), win(2, x: 100)]);
      final lists = <AppViewWindows?>[];
      access.appViewWindowChanges.listen(lists.add);
      final resized = await access.operateAppViewWindow(
        1,
        AppViewWindowAction.resize,
        widthPx: 900,
        heightPx: 700,
      );
      expect(resized!.widthPx, 900);
      expect(resized.widthPoints, 450);
      await access.operateAppViewWindow(2, AppViewWindowAction.activate);
      expect(access.appViewWindows!.byId(2)!.active, isTrue);
      expect(access.appViewWindows!.byId(1)!.active, isFalse);
      expect(await access.operateAppViewWindow(1, AppViewWindowAction.close), isNull);
      expect(access.appViewWindows!.topLevel.map((w) => w.windowId), [2]);
      expect(lists.length, 3);
      await expectLater(
        access.operateAppViewWindow(1, AppViewWindowAction.close),
        throwsA(isA<KdError>().having((e) => e.code, 'code', 'app_view_window_not_found')),
      );
      // A stream that has no window any more is not a display any more.
      expect(
        session.currentDisplays.where((d) => d.kind == RemoteDisplayKind.appViewWindow).length,
        1,
      );
    });

    test(
      'the input of a window is kept, and the title bar of the system is told from the rest',
      () async {
        final session = mac(
          const MockOptions.test(
            remoteVirtualDisplays: true,
            appView: MockAppViewOptions(initialWindows: [], nativeTitleBarPx: 60),
          ),
        );
        addTearDown(session.close);
        final access = session.appViewWindowsAccess!;
        expect(await access.probeAppViewDrag(1, 10, 20), isTrue);
        expect(await access.probeAppViewDrag(1, 10, 80), isFalse);
        await access.sendAppViewPointer(4, 10, 20, const AppViewPointerMove());
        expect(session.appViewPointerLog.single.$1, 4);
      },
    );

    test('the end of the app ends its windows', () async {
      final session = mac();
      addTearDown(session.close);
      final access = session.appViewWindowsAccess!;
      await session.appViewAccess!.startAppView(1, size, seamless: true);
      session.simulateAppViewWindows([win(1)]);
      final ended = <AppViewWindows?>[];
      access.appViewWindowChanges.listen(ended.add);
      await session.appViewAccess!.endAppView();
      expect(access.appViewWindows, isNull);
      expect(ended.last, isNull);
      expect(
        session.currentDisplays.where((d) => d.kind == RemoteDisplayKind.appViewWindow),
        isEmpty,
      );
    });

    test('a host that has only the one screen starts the app on it', () async {
      final session = mac(
        const MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(windowsSupported: false),
        ),
      );
      addTearDown(session.close);
      expect(session.appViewAccess!.appViewState.windowsSupported, isFalse);
      final shown = await session.appViewAccess!.startAppView(1, size, seamless: true);
      expect(shown.seamless, isFalse);
    });

    test('a default window comes with the app where the options leave it to the host', () async {
      final session = mac(const MockOptions.test(remoteVirtualDisplays: true));
      addTearDown(session.close);
      await session.appViewAccess!.startAppView(1, size, seamless: true);
      await Future<void>.delayed(Duration.zero);
      final list = session.appViewWindowsAccess!.appViewWindows!;
      expect(list.topLevel.single.title, 'Safari');
    });
  });
}
