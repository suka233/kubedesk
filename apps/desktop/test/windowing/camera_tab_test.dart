import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/camera/camera_live.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../features/camera/_camera_fakes.dart';
import 'fake_window_host.dart';
import 'pump.dart';
import 'test_session.dart';

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  setUp(() async {
    host = FakeWindowHost();
    host.addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
  });

  List<String> ids(WindowState w) => w.tabs.map((t) => t.id).toList();

  test('a camera tab opens right after the tab of its session and comes forward', () {
    final a = TestSession('a');
    ws
      ..openSession(a)
      ..openSession(TestSession('b'));
    final tab = ws.openCamera(a, title: 'Camera · Peer', onClose: () {});
    expect(ids(ws.mainWindow), ['home', 'tab-a', 'camera-a', 'tab-b']);
    expect(ws.mainWindow.activeTabId, tab.id);
    expect(tab.kind, TabKind.camera);
    expect(tab.title, 'Camera · Peer');
    expect(tab.session, a);
    // It is not a session: quitting or closing windows does not count it.
    expect(ws.mainWindow.sessionTabs.map((t) => t.id), ['tab-a', 'tab-b']);
  });

  test('asking again only brings the open camera tab forward', () {
    final a = TestSession('a');
    ws.openSession(a);
    final first = ws.openCamera(a, title: 'Camera', onClose: () {});
    ws.activateTab('tab-a');
    final second = ws.openCamera(a, title: 'Camera', onClose: () {});
    expect(second, same(first));
    expect(ids(ws.mainWindow), ['home', 'tab-a', 'camera-a']);
    expect(ws.mainWindow.activeTabId, 'camera-a');
  });

  test('closing the camera tab closes the camera and leaves the session as it is', () async {
    final a = TestSession('a');
    ws.openSession(a);
    var closedCamera = 0;
    ws.openCamera(a, title: 'Camera', onClose: () => closedCamera++);
    await ws.closeTab('camera-a');
    await Future<void>.delayed(Duration.zero);
    expect(closedCamera, 1);
    expect(a.closed, isFalse);
    expect(ids(ws.mainWindow), ['home', 'tab-a']);
  });

  test('a camera that fails to close does not break closing the tab', () async {
    final a = TestSession('a');
    ws.openSession(a);
    ws.openCamera(a, title: 'Camera', onClose: () => throw const KdError('unavailable'));
    await ws.closeTab('camera-a');
    await Future<void>.delayed(Duration.zero);
    expect(ids(ws.mainWindow), ['home', 'tab-a']);
  });

  test('closing the session takes its camera tab with it', () async {
    final a = TestSession('a');
    final b = TestSession('b');
    ws
      ..openSession(a)
      ..openSession(b);
    var closedA = 0;
    var closedB = 0;
    ws
      ..openCamera(a, title: 'Camera', onClose: () => closedA++)
      ..openCamera(b, title: 'Camera', onClose: () => closedB++);
    await ws.closeTab('tab-a');
    await Future<void>.delayed(Duration.zero);
    expect(a.closed, isTrue);
    expect(closedA, 1);
    expect(closedB, 0);
    expect(ids(ws.mainWindow), ['home', 'tab-b', 'camera-b']);
  });

  test('the camera tab has its own place in the tab strip', () async {
    final a = TestSession('a', peerName: 'Office PC');
    ws.openSession(a);
    ws.openCamera(a, title: 'Camera · Office PC', onClose: () {});
    expect(ws.sessionsAffectedByClosing(ws.mainWindow), 1);
  });

  group('in the window', () {
    testWidgets('the tab shows a camera icon and its title', (tester) async {
      final a = TestSession('a', peerName: 'Office PC');
      ws.openSession(a);
      ws.openCamera(a, title: 'Camera · Office PC', onClose: () {});
      await pumpShell(tester, ws, ws.mainWindow);
      expect(find.text('Camera · Office PC'), findsOneWidget);
      expect(find.byIcon(Icons.videocam_outlined), findsOneWidget);
      // The session's own tab keeps its icon.
      expect(find.byIcon(Icons.desktop_windows_outlined), findsOneWidget);
    });

    testWidgets('a dot tells when a picture is on, and when one is being asked for', (
      tester,
    ) async {
      final a = TestSession('a', peerName: 'Office PC');
      ws.openSession(a);
      final fake = FakeCameraSession();
      CameraLive.of(a, fake);
      ws.openCamera(a, title: 'Camera · Office PC', onClose: () {});
      await pumpShell(tester, ws, ws.mainWindow);
      final dots = find.descendant(
        of: find
            .ancestor(of: find.byIcon(Icons.videocam_outlined), matching: find.byType(Stack))
            .first,
        matching: find.byType(KdStatusDot),
      );
      final before = dots.evaluate().length;
      fake.awaiting();
      await tester.pump();
      await tester.pump();
      expect(dots.evaluate().length, before + 1);
      fake.viewing();
      await tester.pump();
      await tester.pump();
      expect(dots.evaluate().length, before + 1);
      fake.ended();
      await tester.pump();
      await tester.pump();
      expect(dots.evaluate().length, before);
    });
  });
}
