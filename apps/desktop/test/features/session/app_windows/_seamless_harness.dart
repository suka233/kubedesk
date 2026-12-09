import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/features/session/app_windows/session_app_windows.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/windowing/remote_app_windows.dart';

import '../../../windowing/fake_window_host.dart';
import '../_harness.dart';

const browser = WorkspaceApp(
  id: 2,
  name: 'Google Chrome',
  running: true,
  launchable: true,
  identifier: 'com.google.Chrome',
);

/// A window of the remote app as the other computer lists it. Sizes are given in
/// physical pixels of a screen with two pixels to the point; [stream] is 0 where the
/// mock host is to give the window a stream, null for a window that has none.
/// [titleBar] and [buttons] are the regions of the system's title bar and window buttons, in
/// points from the corner of the window.
AppViewWindow window(
  int id, {
  AppViewWindowKind kind = AppViewWindowKind.normal,
  int? parent,
  String title = '',
  int width = 800,
  int height = 600,
  double x = 40,
  double y = 24,
  int z = 0,
  bool active = false,
  int? stream = 0,
  double radius = 0,
  Rect? titleBar,
  Rect? buttons,
}) => AppViewWindow(
  windowId: id,
  kind: kind,
  parentWindowId: parent,
  title: title.isEmpty ? 'Window $id' : title,
  widthPx: width,
  heightPx: height,
  widthPoints: width / 2,
  heightPoints: height / 2,
  xPoints: x,
  yPoints: y,
  zOrder: z,
  active: active,
  cornerRadiusPoints: radius,
  streamId: stream,
  titleBar: titleBar,
  windowButtons: buttons,
);

/// A menu that belongs to window [parent]: [x] and [y] are points on the stage.
AppViewWindow popup(
  int id, {
  required int parent,
  double x = 0,
  double y = 0,
  int width = 160,
  int height = 120,
}) => window(
  id,
  kind: AppViewWindowKind.popup,
  parent: parent,
  title: '',
  width: width,
  height: height,
  x: x,
  y: y,
  stream: null,
);

/// A mock Mac that records what the remote app asked of it.
class SeamlessMac extends MockRemoteSession {
  SeamlessMac({
    MockAppViewOptions? appView,
    int titleBar = 0,
    super.peerName = 'Office Mac',
    super.peerId = 'office-mac',
    super.sessionId = 'seamless-1',
  }) : super(
         options: MockOptions.test(
           remoteVirtualDisplays: true,
           appView:
               appView ?? MockAppViewOptions(initialWindows: const [], nativeTitleBarPx: titleBar),
         ),
         peerPlatform: DevicePlatform.macos,
       );

  final startedSeamless = <bool>[];
  final started = <MatchWindowSize>[];
  final focus = <int?>[];
  final windowVisibility = <(int, int, bool)>[];
  int ended = 0;
  KdError? startError;
  bool answerAsSingleScreen = false;

  /// A window the app keeps when it is asked to close (it asks whether to save).
  bool keepOnClose = false;
  final keys = <(int, bool)>[];

  /// The start waits for this, once it is set.
  Completer<void>? startGate;

  @override
  Future<AppViewDisplay> startAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) async {
    started.add(size);
    startedSeamless.add(seamless);
    await startGate?.future;
    final error = startError;
    if (error != null) throw error;
    return super.startAppView(appId, size, seamless: seamless && !answerAsSingleScreen);
  }

  @override
  Future<AppViewWindow?> operateAppViewWindow(
    int windowId,
    AppViewWindowAction action, {
    int? widthPx,
    int? heightPx,
    int? appViewId,
  }) {
    if (action == AppViewWindowAction.close && keepOnClose) {
      appViewWindowLog.add('close $windowId');
      return Future.value(appViewWindows?.byId(windowId));
    }
    return super.operateAppViewWindow(
      windowId,
      action,
      widthPx: widthPx,
      heightPx: heightPx,
      appViewId: appViewId,
    );
  }

  @override
  Future<void> reportAppViewWindowVisibility(int windowId, int streamId, bool visible) async {
    windowVisibility.add((windowId, streamId, visible));
  }

  @override
  Future<void> endAppView({int? appViewId}) {
    ended++;
    return super.endAppView(appViewId: appViewId);
  }

  @override
  Future<void> focusAppViewDisplay(int? displayId) {
    focus.add(displayId);
    return super.focusAppViewDisplay(displayId);
  }

  @override
  void sendKey(int hidUsage, bool down, {String? character}) {
    keys.add((hidUsage, down));
    super.sendKey(hidUsage, down, character: character);
  }
}

/// Everything a test of the windows of a remote app needs.
class SeamlessRig {
  SeamlessRig._(this.session, this.host, this.controls, this.registry, this.app);

  final SeamlessMac session;
  final FakeWindowHost host;
  final FakeWindowControls controls;
  final RemoteAppViewRegistry registry;
  final SessionAppView app;

  SessionAppWindows get windows => app.windows!;

  /// The view of the native window of remote window [windowId].
  int view(int windowId) => windows.windowById(windowId)!.viewId!;

  /// A rig with the native layer in place; the app is not opened yet.
  static SeamlessRig create({SeamlessMac? session, FakeWindowHost? host, bool withHost = true}) {
    final s = session ?? SeamlessMac();
    addTearDown(s.close);
    final windowHost = host ?? FakeWindowHost(firstViewId: 40);
    final registry = RemoteAppViewRegistry();
    if (withHost) registry.windows = RemoteAppWindows(windowHost);
    final before = RemoteAppViewRegistry.instance;
    RemoteAppViewRegistry.instance = registry;
    addTearDown(() => RemoteAppViewRegistry.instance = before);
    final app = SessionAppView.of(s)!;
    return SeamlessRig._(s, windowHost, FakeWindowControls(), registry, app);
  }

  /// Opens the browser as windows, and lets the other computer answer.
  Future<void> open(WidgetTester tester, {bool takeOver = false}) async {
    unawaited(
      app.open(browser, controls: controls, title: (name) => '$name (remote)', takeOver: takeOver),
    );
    await settle(tester);
  }

  /// The host lists [windows]; they are made.
  Future<void> list(WidgetTester tester, List<AppViewWindow> windows) async {
    session.simulateAppViewWindows(windows);
    await settle(tester);
  }
}

/// Lets the futures and short timers of the remote app run.
Future<void> settle(WidgetTester tester, {Duration by = const Duration(milliseconds: 20)}) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(by);
  }
}

/// A test of the remote app's windows, which lets what it has running run out.
void seamlessTest(String description, Future<void> Function(WidgetTester tester) body) {
  testWidgets(description, (tester) async {
    await body(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 30));
  });
}
