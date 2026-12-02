import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import 'collab_room.dart';
import 'harness.dart';
import 'voice_fakes.dart';

/// A room that records what the interface asks of it, and can let somebody join between the
/// question about a power action and its confirmation.
class SpyRoom extends MockSessionCollaboration {
  SpyRoom({super.viewerName, super.platform, super.canInput, super.onPower});

  /// What was asked, in order: `cancel`, `follow true`, `prepare restart`,
  /// `confirm restart 2 reconnect=true`.
  final List<String> calls = [];

  /// People who join just before the next confirmations, one list for each: the number the
  /// person was told is then not the number there is.
  final List<List<String>> joinBeforeConfirm = [];

  /// The next withdrawals of a request fail.
  bool failCancel = false;

  /// What the next confirmations of a power action fail with, one error for each.
  final List<KdError> failConfirm = [];

  /// While on, whoever starts listening to the operator's cursor samples hears none: only the
  /// snapshots say where the operator is.
  bool silentCursor = false;

  @override
  Stream<CollaborationPoint?> get holderPositions =>
      silentCursor ? const Stream.empty() : super.holderPositions;

  @override
  Future<void> cancelRequest() {
    calls.add('cancel');
    if (failCancel) throw const KdError('unavailable', 'The host did not answer');
    return super.cancelRequest();
  }

  @override
  Future<void> setFollowOperator(bool enabled) {
    calls.add('follow $enabled');
    return super.setFollowOperator(enabled);
  }

  bool _confirming = false;

  @override
  Future<CollaborationPowerConfirmation> preparePowerAction(RemotePowerAction action) {
    // The room asks itself again when it confirms: that is not the interface asking.
    if (!_confirming) calls.add('prepare ${action.name}');
    return super.preparePowerAction(action);
  }

  @override
  Future<void> confirmPowerAction(
    CollaborationPowerConfirmation confirmation, {
    bool reconnect = false,
  }) {
    calls.add(
      'confirm ${confirmation.action.name} ${confirmation.otherParticipants} '
      'reconnect=$reconnect',
    );
    if (failConfirm.isNotEmpty) return Future.error(failConfirm.removeAt(0));
    if (joinBeforeConfirm.isNotEmpty) {
      for (final name in joinBeforeConfirm.removeAt(0)) {
        simulateJoin(name);
      }
    }
    _confirming = true;
    return super
        .confirmPowerAction(confirmation, reconnect: reconnect)
        .whenComplete(() => _confirming = false);
  }
}

/// A phone session whose room is a [SpyRoom]; the power actions that reach the computer are
/// listed in [powered].
class SpySession extends CollabTestSession {
  SpySession({String me = 'Sam', bool canInput = true}) : this._(me, canInput, []);

  SpySession._(String me, bool canInput, this.powered)
    : super(
        me: me,
        canInput: canInput,
        room: SpyRoom(
          viewerName: me,
          platform: CollaborationPlatform.android,
          canInput: canInput,
          onPower: (action, reconnect) async => powered.add('${action.name} reconnect=$reconnect'),
        ),
      );

  /// `restart reconnect=true` and the like: what reached the computer.
  final List<String> powered;

  SpyRoom get spy => mockCollaboration as SpyRoom;
}

/// Notes what the interface asks of a voice call, in order (`call`, `answer 3`, `reject 3`,
/// `hangUp 3`, `mute 3 true`, `request microphone`), and hands every question on to [inner].
class RecordingVoiceSession implements VoiceSession {
  RecordingVoiceSession(this.inner);

  final VoiceSession inner;
  final List<String> log = [];

  @override
  VoiceCallState? get state => inner.state;

  @override
  Stream<VoiceCallState?> get changes => inner.changes;

  @override
  Future<VoiceCallState?> refresh() => inner.refresh();

  @override
  Future<MicrophonePermission> microphonePermission() => inner.microphonePermission();

  @override
  Future<MicrophonePermission> requestMicrophonePermission() {
    log.add('request microphone');
    return inner.requestMicrophonePermission();
  }

  @override
  Future<int> call() {
    log.add('call');
    return inner.call();
  }

  @override
  Future<void> answer(int callId) {
    log.add('answer $callId');
    return inner.answer(callId);
  }

  @override
  Future<void> reject(int callId) {
    log.add('reject $callId');
    return inner.reject(callId);
  }

  @override
  Future<void> hangUp(int callId) {
    log.add('hangUp $callId');
    return inner.hangUp(callId);
  }

  @override
  Future<void> setMuted(int callId, bool muted) {
    log.add('mute $callId $muted');
    return inner.setMuted(callId, muted);
  }
}

/// The voice interface of a phone in a room: the mock's, over the room of the session, with the
/// call of the page noted. With [works] off the other computer has no voice at all, which the
/// mock cannot say, so the call then reports no state.
class RecordingVoice implements VoiceClient {
  RecordingVoice(MockSessionCollaboration room, {String sessionId = 's1', bool works = true})
    : mock = MockVoice((id, hosted) => true, roomFor: (id, hosted) => room) {
    session = RecordingVoiceSession(
      works ? mock.sessionVoice(sessionId) : (FakeVoiceSession()..emit(null)),
    );
  }

  final MockVoice mock;
  late final RecordingVoiceSession session;

  /// What the page asked of the call.
  List<String> get log => session.log;

  /// The call as the page sees it.
  VoiceCallState? get state => session.state;

  /// The call as the mock keeps it, for what happens on the other side.
  MockVoiceSession get peerSide => session.inner as MockVoiceSession;

  /// What the system answers about the microphone.
  set permission(MicrophonePermission value) => mock.permission = value;

  @override
  VoiceSession sessionVoice(String sessionId, {bool hosted = false}) => session;

  @override
  Stream<IncomingVoiceCall> get incomingVoiceCalls => mock.incomingVoiceCalls;

  @override
  Future<MicrophonePermission> microphonePermission() => mock.microphonePermission();

  @override
  Future<MicrophonePermission> requestMicrophonePermission() => mock.requestMicrophonePermission();
}

/// What a test of the session page gets.
class SessionEnv {
  SessionEnv(this.session, this.voice, this.prefs);

  final SpySession session;
  final RecordingVoice voice;
  final MobilePrefs prefs;

  SpyRoom get room => session.spy;
  int get meId => session.meId;

  RemoteSurface surface(WidgetTester tester) =>
      tester.widget<RemoteSurface>(find.byType(RemoteSurface));

  RemoteViewController view(WidgetTester tester) => surface(tester).view;
}

/// Opens the session page of a phone in a room of [others] people. [prepare] runs before the
/// page is built, so that the room is as the test wants it from the start.
Future<SessionEnv> openGroup(
  WidgetTester tester, {
  int others = 2,
  bool canInput = true,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  bool voiceWorks = true,
  void Function(SpySession s, Map<String, int> ids)? prepare,
}) async {
  skipSessionCoach();
  final prefs = MobilePrefs();
  await prefs.setTouchMode(TouchMode.touchpad);
  final session = SpySession(canInput: canInput);
  addTearDown(session.close);
  final ids = fillRoom(session, others: others);
  prepare?.call(session, ids);
  final voice = RecordingVoice(session.room, works: voiceWorks);
  await pumpMobileApp(
    tester,
    SessionPage(session: session, voice: voice),
    prefs: prefs,
    size: size,
    textScale: textScale,
    settings: settings,
    settle: false,
  );
  await tester.pump(const Duration(milliseconds: 500));
  return SessionEnv(session, voice, prefs);
}

/// An animation starts its clock at the second frame after a change.
Future<void> later(WidgetTester tester, [int millis = 300]) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump(Duration(milliseconds: millis));
}

/// Takes the page away so that its timers and tickers end.
Future<void> leavePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

int idOf(CollabTestSession s, String name) =>
    s.room.state.participants.firstWhere((p) => p.displayName == name).id;

Finder get pill => find.byKey(const ValueKey('collab-pill'));
