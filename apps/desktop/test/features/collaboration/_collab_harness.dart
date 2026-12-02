import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/session/native_cursor.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../session/_harness.dart';

/// A room of the mock that writes down which actions were asked of it, so that
/// tests can tell that a button called the right one.
class SpyCollaboration extends MockSessionCollaboration {
  SpyCollaboration({super.viewerName, super.platform, super.canInput, super.onPower});

  /// The actions in order, for example `request`, `lock true`, `answer 3 false`,
  /// `prepare restart`, `confirm restart 2`, `confirm restart 2 reconnect`,
  /// `pointer 1 0.5,0.5`.
  final List<String> log = [];

  int count(String prefix) => log.where((e) => e.startsWith(prefix)).length;

  // The room asks itself again when it confirms: that is not the interface asking.
  bool _confirming = false;

  @override
  Future<void> requestControl() {
    log.add('request');
    return super.requestControl();
  }

  @override
  Future<void> cancelRequest() {
    log.add('cancel');
    return super.cancelRequest();
  }

  @override
  Future<void> setFollowOperator(bool enabled) {
    log.add('follow $enabled');
    return super.setFollowOperator(enabled);
  }

  @override
  Future<void> giveBackControl() {
    log.add('giveBack');
    return super.giveBackControl();
  }

  @override
  Future<void> setLocked(bool locked) {
    log.add('lock $locked');
    return super.setLocked(locked);
  }

  @override
  Future<void> answerRequest(int participantId, {required bool accept}) {
    log.add('answer $participantId $accept');
    return super.answerRequest(participantId, accept: accept);
  }

  @override
  Future<void> movePointer(CollaborationPoint point) {
    log.add(
      'pointer ${point.displayId} ${point.x.toStringAsFixed(2)},${point.y.toStringAsFixed(2)}',
    );
    return super.movePointer(point);
  }

  @override
  Future<void> hidePointer() {
    log.add('hide');
    return super.hidePointer();
  }

  @override
  Future<void> signal(CollaborationPoint point) {
    log.add(
      'signal ${point.displayId} ${point.x.toStringAsFixed(2)},${point.y.toStringAsFixed(2)}',
    );
    return super.signal(point);
  }

  @override
  Future<CollaborationPowerConfirmation> preparePowerAction(RemotePowerAction action) {
    if (!_confirming) log.add('prepare ${action.name}');
    return super.preparePowerAction(action);
  }

  @override
  Future<void> confirmPowerAction(
    CollaborationPowerConfirmation confirmation, {
    bool reconnect = false,
  }) {
    log.add(
      'confirm ${confirmation.action.name} ${confirmation.otherParticipants}'
      '${reconnect ? ' reconnect' : ''}',
    );
    _confirming = true;
    return super
        .confirmPowerAction(confirmation, reconnect: reconnect)
        .whenComplete(() => _confirming = false);
  }
}

/// A mock session whose viewer has a name of its own, so that pictures and
/// tests read like a real group instead of "You". Its room is a
/// [SpyCollaboration], or the one given as [room].
class CollabSession extends MockRemoteSession {
  CollabSession({
    String selfName = 'Sam Rivera',
    CollaborationPlatform selfPlatform = CollaborationPlatform.macos,
    SpyCollaboration? room,
    MockOptions options = const MockOptions.test(remoteVirtualDisplays: true),
    String sessionId = 'collab-1',
    String peerId = '482 113 906',
    String peerName = 'Design Mac',
    DevicePlatform peerPlatform = DevicePlatform.macos,
  }) : this._(
         room ?? SpyCollaboration(viewerName: selfName, platform: selfPlatform),
         viewerName: selfName,
         options: options,
         sessionId: sessionId,
         peerId: peerId,
         peerName: peerName,
         peerPlatform: peerPlatform,
       );

  CollabSession._(
    SpyCollaboration room, {
    required super.viewerName,
    required super.options,
    required super.sessionId,
    required super.peerId,
    required super.peerName,
    required super.peerPlatform,
  }) : spy = room,
       super(collaboration: room);

  /// The room, and what the interface asked of it.
  final SpyCollaboration spy;

  /// The viewer's own ID on the roster.
  int get selfId => mockCollaboration.state.selfId!;
}

/// A clock that tests move by hand, which the pointers fade by.
class TestClock {
  Duration now = Duration.zero;

  Duration call() => now;
}

/// Opens a session page with the toolbar kept out, and returns once drawn.
Future<CollabSession> pumpCollabPage(
  WidgetTester tester, {
  CollabSession? session,
  TestClock? clock,
  Size size = const Size(1100, 720),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  FakeWindowControls? controls,
}) async {
  final s = session ?? CollabSession();
  addTearDown(s.close);
  // The live of a session is made on first use; this gives it the test clock.
  if (clock != null) CollaborationLive.of(s, clock: clock.call);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: controls ?? FakeWindowControls(),
    size: size,
    brightness: brightness,
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return s;
}

/// Delivers stream events, then draws what they changed.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// A session of the plain test double with a collaboration of its own, for the
/// tests that need to give it a cursor with a shape.
class CollabFake extends FakeRemoteSession
    implements SessionCollaborationProvider, SessionCursorFollowAccess {
  CollabFake({super.displays, this.selfName = 'Sam Rivera'});

  final String selfName;

  late final SpyCollaboration spy = SpyCollaboration(viewerName: selfName);
  MockSessionCollaboration get room => spy;

  int get selfId => spy.state.selfId!;

  @override
  SessionCollaborationAccess get sessionCollaboration => spy;

  @override
  bool cursorFollow = false;
}

/// An image to give a cursor a shape.
Future<ui.Image> testImage(WidgetTester tester, int w, int h) async =>
    (await tester.runAsync(() => createTestImage(width: w, height: h)))!;

/// The operating system pointer, as the tests see it: it writes down what it
/// was asked.
class CollabNativeCursor implements NativeCursor {
  final List<String> calls = [];

  @override
  bool supported = true;

  @override
  Future<void> show({
    required ui.Image image,
    required ui.Offset hotspot,
    required double imageScale,
  }) async => calls.add('show ${image.width}x${image.height}');

  @override
  Future<void> restore() async => calls.add('restore');

  int get shown => calls.where((c) => c.startsWith('show')).length;
  int get restored => calls.where((c) => c == 'restore').length;
}
