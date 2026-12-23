import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/src/mock/mock_desktop.dart';

MockRemoteSession newSession({
  bool viewOnly = false,
  MockOptions options = const MockOptions.test(),
  DevicePlatform peerPlatform = DevicePlatform.windows,
}) => MockRemoteSession(
  options: options,
  sessionId: 'test-1',
  peerId: 'office-pc',
  peerName: 'Office PC',
  peerPlatform: peerPlatform,
  viewOnly: viewOnly,
);

void main() {
  test('demo raster scale applies to desktop tiles without changing display sizes', () async {
    for (final scale in [1, 2]) {
      final session = newSession(options: MockOptions.demo(rasterScale: scale));
      addTearDown(session.close);
      final displays = session.currentDisplays;
      final desktop = session.latestFrame!;
      expect(desktop.width, displays.first.width * scale);
      expect(desktop.height, displays.first.height * scale);

      await session.subscribeDisplays(displays.map((display) => display.id).toList());
      expect(displays.length, greaterThan(1));
      for (final display in displays) {
        final tile = session.latestFrameForDisplay(display.id)!;
        expect(tile.width, display.width * scale);
        expect(tile.height, display.height * scale);
      }
      expect(session.currentDisplays, displays);
    }
  });

  test('a session off screen keeps its last picture and lets go of the keys', () async {
    final session = newSession(
      options: const MockOptions(frameRate: 50),
    );
    addTearDown(session.close);
    var frames = 0;
    final sub = session.frames!.listen((_) => frames++);
    addTearDown(sub.cancel);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(frames, greaterThan(1));
    session.sendKey(0x70004, true);

    await session.setBackground(true);
    expect(session.debugInputLog.last, 'release-all');
    await pumpEventQueue();
    final before = frames;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(frames, before);
    expect(session.latestFrame, isNotNull);

    await session.setBackground(false);
    await pumpEventQueue();
    expect(frames, greaterThan(before));
    await session.close();
    await expectLater(session.setBackground(true), throwsA(isA<KdError>()));
  });

  test('a supersampled phone demo preserves the workspace and screenshot sizes', () async {
    final session = newSession(
      options: MockOptions.demo(platform: DevicePlatform.android, rasterScale: 2),
    );
    addTearDown(session.close);
    final display = session.currentDisplays.first;
    expect(session.latestFrame!.width, display.width * 2);
    expect(session.latestFrame!.height, display.height * 2);

    final workspace = session.workspace!;
    await workspace.reportScreen(
      const WorkspaceScreen(
        width: 660,
        height: 1430,
        scale: 2,
        orientation: WorkspaceOrientation.portrait,
      ),
    );
    expect((await workspace.selectWindow(10)).succeeded, isTrue);
    final target = workspace.currentTarget!;
    session.debugRenderFrame();
    expect(session.latestFrame!.width, target.width * 2);
    expect(session.latestFrame!.height, target.height * 2);

    final still = await workspace.screenshot();
    final codec = await ui.instantiateImageCodec(still.png!);
    addTearDown(codec.dispose);
    final image = (await codec.getNextFrame()).image;
    addTearDown(image.dispose);
    expect((image.width, image.height), (target.width, target.height));
    expect(workspace.currentTarget, target);
  });

  group('state', () {
    test('reports the platform supplied for the mock peer', () async {
      final RemoteSession s = newSession(peerPlatform: DevicePlatform.macos);
      addTearDown(s.close);
      expect(s.peerPlatform, DevicePlatform.macos);
    });

    test('close ends the session with reason local and stops input', () async {
      final s = newSession();
      final seen = <SessionState>[];
      s.state.listen(seen.add);
      expect(s.currentState.kind, SessionStateKind.connected);
      await s.close();
      expect(s.currentState, const SessionState(SessionStateKind.closed, closeReason: 'local'));
      await Future<void>.delayed(Duration.zero);
      expect(seen, [const SessionState(SessionStateKind.closed, closeReason: 'local')]);
      s.sendText('late');
      expect(s.debugInputLog, isEmpty);
      await s.close(); // idempotent
    });

    test('remote disconnect closes with reason remote', () async {
      final s = newSession();
      s.simulateRemoteDisconnect();
      expect(s.currentState.closeReason, 'remote');
      expect(s.isClosed, isTrue);
    });

    test('sas is stable and formatted', () {
      expect(newSession().sas, matches(RegExp(r'^[0-9A-F]{2}-[0-9A-F]{2}-[0-9A-F]{2}$')));
      expect(newSession().sas, newSession().sas);
    });
  });

  group('input', () {
    test(
      'Mac shortcuts release the mapped key before changing the mapping',
      () async {
        final s = newSession(
          options: const MockOptions.test(platform: DevicePlatform.windows),
          peerPlatform: DevicePlatform.macos,
        );
        addTearDown(s.close);
        s.sendKey(0x700e0, true);
        expect(s.debugKeysDown, {0x700e3});
        await s.setMacShortcutMapping(false);
        expect(s.debugKeysDown, isEmpty);
        s
          ..sendKey(0x700e0, false)
          ..sendKey(0x700e0, true)
          ..sendKey(0x700e0, false);
        expect(s.debugInputLog, [
          'key 0x700e3 down',
          'release-all',
          'key 0x700e0 down',
          'key 0x700e0 up',
        ]);
      },
    );

    test(
      'Mac input source switches and publishes changes in remote mode',
      () async {
        final s = newSession(peerPlatform: DevicePlatform.macos);
        addTearDown(s.close);
        final states = <String?>[];
        final subscription = s.remoteInputSourceChanges.listen(
          (source) => states.add(source?.id),
        );
        addTearDown(subscription.cancel);
        expect(s.inputMethodMode, InputMethodMode.local);
        expect(s.remoteInputSource?.asciiCapable, isTrue);
        await s.switchRemoteInputSource();
        expect(s.remoteInputSource?.id, 'abc');
        await s.setInputMethodMode(InputMethodMode.remote);
        expect(s.remoteInputSource?.asciiCapable, isFalse);
        s.sendText('本地组字');
        expect(s.debugInputLog, isEmpty);
        await s.switchRemoteInputSource();
        await s.switchRemoteInputSource();
        s.simulateRemoteDisconnect();
        await Future<void>.delayed(Duration.zero);
        expect(states, ['pinyin', 'abc', 'pinyin', null]);
      },
    );

    test('Windows has no reported input source', () async {
      final s = newSession();
      addTearDown(s.close);
      await s.setInputMethodMode(InputMethodMode.remote);
      await s.switchRemoteInputSource();
      expect(s.remoteInputSource, isNull);
    });

    test('pixel scroll records contact and momentum frames in order', () async {
      final s = newSession();
      addTearDown(s.close);
      s.sendMouseWheel(0, 1, pixels: false);
      s.sendScroll(0, 0, phase: ScrollPhase.began);
      s.sendScroll(0.25, 2.5, phase: ScrollPhase.changed);
      s.sendScroll(0, 0, phase: ScrollPhase.ended);
      s.sendScroll(0, 1.5, momentum: MomentumPhase.began);
      s.sendScroll(0, 0.75, momentum: MomentumPhase.continued);
      s.sendScroll(0, 0, momentum: MomentumPhase.ended);
      s.sendScroll(0, 0, phase: ScrollPhase.began);
      s.sendScroll(0, 0, phase: ScrollPhase.cancelled);
      await s.setViewOnly(true);
      s.sendScroll(0, 8, phase: ScrollPhase.changed);
      expect(
        s.debugScrollEvents.map((event) => (event.phase, event.momentum)),
        [
          (ScrollPhase.began, null),
          (ScrollPhase.changed, null),
          (ScrollPhase.ended, null),
          (null, MomentumPhase.began),
          (null, MomentumPhase.continued),
          (null, MomentumPhase.ended),
          (ScrollPhase.began, null),
          (ScrollPhase.cancelled, null),
        ],
      );
      expect(
        s.debugScrollEvents.map((event) => (event.dx, event.dy)).elementAt(1),
        (0.25, 2.5),
      );
    });

    test('events reach the fake remote machine', () async {
      final s = newSession();
      s.sendMouseMove(100.5, 200);
      s.sendMouseButton(MouseButton.left, true);
      s.sendMouseButton(MouseButton.left, false);
      s.sendMouseWheel(0, -120);
      s.sendMouseWheel(3, 0, pixels: false);
      s.sendKey(0x70004, true, character: 'a');
      s.sendKey(0x70004, false);
      s.sendText('你好');
      await s.sendCtrlAltDel();
      expect(s.debugInputLog, [
        'move 100.5,200.0',
        'button left down',
        'button left up',
        'wheel 0.0,-120.0 px',
        'wheel 3.0,0.0 lines',
        "key 0x70004 down 'a'",
        'key 0x70004 up',
        'text 你好',
        'ctrl-alt-del',
      ]);
      expect(s.debugMousePosition, const ui.Offset(100.5, 200));
      expect(s.debugTypedText, 'a你好');
      await s.close();
    });

    test('mouse position is clamped to the display', () async {
      final s = newSession();
      s.sendMouseMove(-50, 99999);
      expect(s.debugMousePosition, const ui.Offset(0, 1079));
      await s.close();
    });

    test('release all clears held keys', () async {
      final s = newSession();
      s.sendKey(0x700E1, true);
      s.sendKey(0x70004, true);
      expect(s.debugKeysDown, {0x700E1, 0x70004});
      await s.releaseAllKeys();
      expect(s.debugKeysDown, isEmpty);
      expect(s.debugInputLog.last, 'release-all');
      await s.close();
    });

    test('backspace and enter edit the typed line', () async {
      final s = newSession();
      s.sendKey(0x70004, true, character: 'a');
      s.sendKey(0x70005, true, character: 'b');
      s.sendKey(0x7002A, true);
      expect(s.debugTypedText, 'a');
      s.sendKey(0x70028, true);
      expect(s.debugTypedText, isEmpty);
      await s.close();
    });

    test('view only ignores all input and can be switched off again', () async {
      final s = newSession(viewOnly: true);
      s.sendMouseMove(10, 10);
      s.sendMouseButton(MouseButton.right, true);
      s.sendMouseWheel(0, 1);
      s.sendKey(0x70004, true, character: 'a');
      s.sendText('x');
      await s.sendCtrlAltDel();
      expect(s.debugInputLog, isEmpty);

      final changes = <bool>[];
      s.viewOnlyChanges.listen(changes.add);
      await s.setViewOnly(false);
      await Future<void>.delayed(Duration.zero);
      expect(changes, [false]);
      s.sendText('x');
      expect(s.debugInputLog, ['text x']);
      await s.setViewOnly(true);
      s.sendText('y');
      expect(s.debugInputLog, ['text x']);
      await s.close();
    });
  });

  group('screen', () {
    test('reports simulated display failures and recoveries', () async {
      final session = newSession();
      addTearDown(session.close);
      final failure = session.displayFailures.first;
      final recoveries = expectLater(session.displayRecoveries, emitsInOrder([2, emitsDone]));
      session.simulateDisplayFailure(2, 'decode_failed');
      final reported = await failure;
      expect((reported.displayId, reported.code), (2, 'decode_failed'));
      session.simulateDisplayRecovery(2);
      await session.close();
      await recoveries;
    });

    test('subscribed displays deliver independent images', () async {
      final session = newSession();
      addTearDown(session.close);
      await session.subscribeDisplays([1, 2]);
      expect(session.currentDisplays[1].x, 1920);
      final images = await Future.wait([
        session.framesForDisplay(1)!.first,
        session.framesForDisplay(2)!.first,
      ]);
      expect(images.map((image) => image.width), [1920, 1440]);
      await session.subscribeDisplays([2]);
      expect(session.framesForDisplay(1), isNull);
      expect(session.latestFrameForDisplay(2), same(images[1]));
      session.sendMouseMoveToDisplay(2, 12, 34);
      expect(session.currentCursor.displayId, 2);
      expect(session.currentCursor.position, const ui.Offset(12, 34));
    });

    test('mock Mac creates one marked display and removes it from the session', () async {
      final session = MockRemoteSession(
        options: const MockOptions.test(remoteVirtualDisplays: true),
        sessionId: 'display-check',
        peerId: 'example',
        peerName: 'Example',
        peerPlatform: DevicePlatform.macos,
      );
      addTearDown(session.close);
      expect(session.canAddVirtualDisplay, isTrue);
      final id = await session.addVirtualDisplay(width: 640, height: 480);
      await session.subscribeDisplays([1, id]);
      final frame = await session.framesForDisplay(id)!.first;
      expect((frame.width, frame.height), (640, 480));
      expect(session.currentDisplays.last.isVirtual, isTrue);
      await expectLater(
        session.addVirtualDisplay(width: 640, height: 480),
        throwsA(
          isA<KdError>().having((error) => error.code, 'code', 'virtual_display_session_limit'),
        ),
      );
      await session.removeVirtualDisplay(id);
      expect(session.subscribedDisplayIds, [1]);
      expect(session.currentDisplays.any((display) => display.isVirtual), isFalse);
    });

    test('latestFrame renders the active display', () async {
      final s = newSession();
      final f1 = s.latestFrame!;
      expect((f1.width, f1.height), (1920, 1080));
      await s.selectDisplay(2);
      s.debugRenderFrame();
      final f2 = s.latestFrame!;
      expect((f2.width, f2.height), (1440, 900));
      expect(s.activeDisplayId, 2);
      await s.close();
    });

    test('selectDisplay emits, recentres the mouse and rejects unknown ids', () async {
      final s = newSession();
      final seen = <int?>[];
      s.activeDisplayChanges.listen(seen.add);
      expect(s.currentDisplays.map((d) => d.id), [1, 2]);
      expect(s.currentDisplays.first.primary, isTrue);
      await s.selectDisplay(2);
      await Future<void>.delayed(Duration.zero);
      expect(seen, [2]);
      expect(s.debugMousePosition, const ui.Offset(720, 450));
      await expectLater(
        s.selectDisplay(9),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
      );
      await s.close();
    });

    test('the frame stream emits a frame as soon as somebody listens', () async {
      final s = newSession();
      final first = s.frames!.first;
      final image = await first;
      expect(image.width, 1920);
      expect(s.latestFrame, same(image));
      await s.close();
    });

    test('cursor shape follows the pointer position', () async {
      final s = newSession();
      final layout = DesktopLayout(const ui.Size(1920, 1080));
      expect(s.currentCursor.shape, isNotNull);
      expect(s.currentCursor.hotspot, const ui.Offset(1, 1));
      final shapes = <ui.Image?>[];
      s.cursor.listen((c) => shapes.add(c.shape));
      final inside = layout.notesInput.center;
      s.sendMouseMove(inside.dx, inside.dy);
      expect(s.currentCursor.hotspot, const ui.Offset(8, 14));
      expect(s.currentCursor.position, inside);
      s.sendMouseMove(5, 600);
      expect(s.currentCursor.hotspot, const ui.Offset(1, 1));
      await Future<void>.delayed(Duration.zero);
      expect(shapes, hasLength(2));
      await s.close();
    });

    test('the cursor shape can be made unknown, as for a host that cannot read it', () async {
      final s = newSession();
      expect(s.currentCursor.shape, isNotNull);
      final seen = <RemoteCursor>[];
      s.cursor.listen(seen.add);
      s.simulateUnknownCursorShape(true);
      expect(s.currentCursor.shape, isNull);
      // It stays unknown while the pointer moves.
      s.sendMouseMove(300, 300);
      expect(s.currentCursor.shape, isNull);
      expect(s.currentCursor.position, const ui.Offset(300, 300));
      expect(s.currentCursor.visible, isTrue);
      s.simulateUnknownCursorShape(false);
      expect(s.currentCursor.shape, isNotNull);
      await Future<void>.delayed(Duration.zero);
      expect(seen.map((c) => c.shape == null), [true, true, false]);
      await s.close();
    });

    test(
      'cursor follow reports remote movements and keeps shape updates independent',
      () async {
        final s = newSession(
          options: const MockOptions.test(cursorFollow: true),
        );
        addTearDown(s.close);
        final initial = s.currentCursor;
        final layout = DesktopLayout(const ui.Size(1920, 1080));
        final text = layout.notesInput.center;
        final shapeUpdate = s.cursor.first;
        s.sendMouseMove(text.dx, text.dy);
        final shape = await shapeUpdate;
        expect(shape.hotspot, const ui.Offset(8, 14));
        expect(shape.position, initial.position);
        expect(shape.movedExternally, isFalse);
        expect(s.debugMousePosition, text);

        const outside = ui.Offset(10, 20);
        final moved = s.cursor.first;
        s.simulateRemoteCursorMove(outside);
        final position = await moved;
        expect(position.position, outside);
        expect(position.displayId, s.activeDisplayId);
        expect(position.movedExternally, isTrue);

        s.sendMouseMove(30, 40);
        final snapshot = s.cursor.first;
        await s.setViewOnly(true);
        final watched = await snapshot;
        expect(watched.position, const ui.Offset(30, 40));
        expect(watched.movedExternally, isFalse);
      },
    );

    testWidgets('periodic mock cursor movement can be stopped', (tester) async {
      final s = newSession(options: const MockOptions.test(cursorFollow: true));
      final initial = s.currentCursor.position;
      s.setRemoteCursorMotion(true);
      await tester.pump(const Duration(seconds: 2));
      expect(s.currentCursor.position, isNot(initial));
      expect(s.currentCursor.movedExternally, isTrue);
      final last = s.currentCursor;
      s.setRemoteCursorMotion(false);
      await tester.pump(const Duration(seconds: 4));
      expect(s.currentCursor, same(last));
      await s.close();
    });
  });

  group('session settings', () {
    test('quality, keyboard mode and degraded stats', () async {
      final s = newSession();
      expect(s.quality, QualityPreset.auto);
      await s.setQuality(const QualityPreset.custom(fps: 15, kbps: 1200));
      expect(s.quality.kbps, 1200);
      expect(s.currentStats.bitrateKbps, 1200);
      await s.setKeyboardMode(KeyboardMode.translate);
      expect(s.keyboardMode, KeyboardMode.translate);
      expect(s.currentStats.path, LinkPath.direct);
      expect(s.currentStats.directRoute, DirectRoute.lan);
      final seen = <SessionStats>[];
      s.stats.listen(seen.add);
      s.simulateStatsDegrade();
      await Future<void>.delayed(Duration.zero);
      expect(s.currentStats.path, LinkPath.relayWs);
      expect(s.currentStats.directRoute, isNull);
      expect(s.currentStats.rttMs, 180);
      expect(seen, hasLength(1));
      await s.close();
    });

    testWidgets('traffic keeps growing when a mock viewer changes paths', (tester) async {
      final s = MockRemoteSession(
        options: const MockOptions(),
        sessionId: 'traffic',
        peerId: 'controller',
        peerName: 'Example',
      );
      final initial = s.currentStats;
      expect(initial.directRoute, DirectRoute.lan);
      await tester.pump(const Duration(seconds: 1));
      final lan = s.currentStats;
      expect(lan.bytesSent, greaterThan(initial.bytesSent));
      expect(lan.bytesReceived, greaterThan(initial.bytesReceived));
      s.simulateStatsDegrade(webSocket: false);
      expect(s.currentStats.path, LinkPath.relayQuic);
      expect(s.currentStats.bytesReceived, lan.bytesReceived);
      s.simulateStatsOverlay();
      expect(s.currentStats.directRoute, DirectRoute.overlay);
      expect(s.currentStats.bytesSent, lan.bytesSent);
      await tester.pump(const Duration(seconds: 1));
      expect(s.currentStats.bytesReceived, greaterThan(lan.bytesReceived));
      await s.close();
    });
  });

  group('clipboard and chat', () {
    test('clipboard events only flow while sync is on', () async {
      final s = newSession();
      final events = <ClipboardEvent>[];
      s.clipboard.events.listen(events.add);
      s.simulateClipboardReceived('hello');
      await s.clipboard.setEnabled(false);
      expect(s.clipboard.enabled, isFalse);
      s.simulateClipboardReceived('ignored');
      await s.clipboard.setEnabled(true);
      final prefix = '中' * 33;
      s.simulateClipboardReceived('$prefix\r\n🙂\n文\r末😀尾');
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(2));
      expect(events.first.summary, 'hello');
      expect(events.first.direction, ClipboardDirection.received);
      expect(events.last.summary, '$prefix 🙂 文 末😀');
      expect(s.clipboard.last, events.last);
      await s.close();
    });

    test('chat keeps messages in order and does not auto reply without animation', () async {
      final s = newSession();
      final lists = <List<ChatMessage>>[];
      s.chat.changes.listen(lists.add);
      await s.chat.send('hi');
      await s.chat.send('   ');
      s.simulateRemoteChat('hello back');
      await Future<void>.delayed(Duration.zero);
      expect(s.chat.messages.map((m) => (m.text, m.fromMe)), [('hi', true), ('hello back', false)]);
      expect(lists, hasLength(2));
      await s.close();
    });

    testWidgets('the peer answers about a second after a message when animated', (tester) async {
      final s = newSession(options: const MockOptions(animate: true, frameRate: 30));
      await s.chat.send('ping');
      expect(s.chat.messages, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1300));
      expect(s.chat.messages, hasLength(2));
      expect(s.chat.messages.last.fromMe, isFalse);
      await s.close();
    });

    testWidgets('animated sessions stop every timer when closed', (tester) async {
      final s = newSession(options: const MockOptions(animate: true, frameRate: 30));
      final sub = s.frames!.listen((_) {});
      await tester.pump(const Duration(milliseconds: 200));
      expect(s.currentStats.codec, 'VP9');
      unawaited(sub.cancel());
      await s.close();
      // testWidgets fails the test if a timer is still pending here.
    });
  });
  group('health', () {
    test('a new session reports a good link and working remote input', () async {
      final s = newSession();
      expect(s.health, isNotNull);
      expect(s.linkStatus, LinkStatus.good);
      expect(s.hostInputStatus.ok, isTrue);
      await s.close();
    });

    test('link trouble and recovery are announced in order', () async {
      final s = newSession();
      final seen = <LinkStatus>[];
      final sub = s.linkStatusChanges.listen(seen.add);
      final since = DateTime(2026, 11, 17, 10);

      s.simulateLinkStalled(since: since);
      s.simulateLinkStalled(since: since);
      s.simulateLinkReconnecting(attempt: 2, since: since);
      s.simulateLinkRecovered();
      await Future<void>.delayed(Duration.zero);

      expect(seen, [
        LinkStatus(LinkHealth.stalled, since: since),
        LinkStatus(LinkHealth.reconnecting, since: since, attempt: 2),
        LinkStatus.good,
      ]);
      expect(s.linkStatus, LinkStatus.good);
      await sub.cancel();
      await s.close();
    });

    test('every remote input issue can be raised and cleared', () async {
      final s = newSession();
      final seen = <HostInputStatus>[];
      final sub = s.hostInputStatusChanges.listen(seen.add);
      for (final issue in HostInputIssue.values) {
        s.simulateHostInputIssue(issue);
        expect(s.hostInputStatus.issue, issue);
        expect(s.hostInputStatus.ok, isFalse);
      }
      s.simulateHostInputIssue(null);
      expect(s.hostInputStatus.ok, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(HostInputIssue.values.length + 1));
      await sub.cancel();
      await s.close();
    });

    test('nothing changes after the session ended', () async {
      final s = newSession();
      await s.close();
      s.simulateLinkStalled();
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      expect(s.linkStatus, LinkStatus.good);
      expect(s.hostInputStatus.ok, isTrue);
    });

    test('the host can end the session in three new ways', () async {
      final reasons = <String>[];
      for (final end in <void Function(MockRemoteSession)>[
        (s) => s.simulateHostDisconnect(),
        (s) => s.simulateHostShutdown(),
        (s) => s.simulateEndedByPolicy(),
      ]) {
        final s = newSession();
        end(s);
        expect(s.isClosed, isTrue);
        reasons.add(s.currentState.closeReason!);
      }
      expect(reasons, [
        KdErrorCode.disconnectedByHost,
        KdErrorCode.hostShutdown,
        KdErrorCode.endedByPolicy,
      ]);
    });
  });
}
