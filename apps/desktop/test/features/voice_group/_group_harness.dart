import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../collaboration/_collab_harness.dart';
import '../session/_harness.dart' show FakeWindowControls, pumpSession;

/// People of the scenes, in the order they join.
const groupCast = [
  ('Mia Chen', CollaborationPlatform.windows),
  ('Ben Okafor', CollaborationPlatform.web),
  ('Ada Lin', CollaborationPlatform.android),
  ('Noah Fischer', CollaborationPlatform.linux),
];

/// The voice call of the mock, which writes down what the interface asked of it.
/// The mock keeps the call as the core does for a session of several people:
/// placing a call while others are in the call joins it at once, and the roster
/// follows the mute switch and the leaving of this side.
class RecordingVoiceSession implements VoiceSession {
  RecordingVoiceSession(this.inner);

  final MockVoiceSession inner;

  /// What was asked, in order: `call`, `answer 3`, `reject 3`, `hangUp 3`,
  /// `mute 3 true`, `request microphone`.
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

/// The voice interface of a client whose calls are those of the mock, in the room
/// of [session]; voice is allowed as long as the session grants it.
class GroupVoiceClient implements VoiceClient {
  GroupVoiceClient(this.session)
    : _mock = MockVoice(
        (id, hosted) => session.grantedPermissions.contains(SessionPermission.voice),
        roomFor: (id, hosted) => session.mockCollaboration,
      );

  final MockRemoteSession session;
  final MockVoice _mock;
  final Map<String, RecordingVoiceSession> _recording = {};

  /// The call of the session.
  RecordingVoiceSession get call => _of(session.sessionId);

  /// What the system answers about the microphone.
  set permission(MicrophonePermission value) => _mock.permission = value;

  RecordingVoiceSession _of(String sessionId) => _recording.putIfAbsent(
    sessionId,
    () => RecordingVoiceSession(_mock.sessionVoice(sessionId)),
  );

  @override
  VoiceSession sessionVoice(String sessionId, {bool hosted = false}) => _of(sessionId);

  @override
  Stream<IncomingVoiceCall> get incomingVoiceCalls => _mock.incomingVoiceCalls;

  @override
  Future<MicrophonePermission> microphonePermission() => _mock.microphonePermission();

  @override
  Future<MicrophonePermission> requestMicrophonePermission() => _mock.requestMicrophonePermission();
}

/// A session page of several people with a voice call.
class GroupScene {
  GroupScene(this.session, this.client, this.ids);

  final CollabSession session;
  final VoiceClient client;

  /// The others in the session, in the order of [groupCast].
  final List<int> ids;

  MockSessionCollaboration get room => session.mockCollaboration;

  /// The call of the session, when the scene has the one of the mock.
  RecordingVoiceSession get voice => (client as GroupVoiceClient).call;
  set permission(MicrophonePermission value) => (client as GroupVoiceClient).permission = value;
  int get me => session.selfId;
  CollaborationState get state => room.state;
}

/// Opens a session page with [others] other people in it and a voice call that
/// nobody is in yet. [brightness] and [locale] are the page's.
Future<GroupScene> pumpGroup(
  WidgetTester tester, {
  int others = 2,
  Size size = const Size(1100, 720),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  bool voiceAllowed = true,
  VoiceClient? voiceClient,
}) async {
  final session = CollabSession();
  addTearDown(session.close);
  final ids = [
    for (final (name, platform) in groupCast.take(others))
      session.mockCollaboration.simulateJoin(name, platform: platform),
  ];
  if (!voiceAllowed) {
    session.simulatePermissions(SessionPermission.values.toSet()..remove(SessionPermission.voice));
  }
  final client = voiceClient ?? GroupVoiceClient(session);
  await pumpGroupPage(
    tester,
    session,
    client,
    size: size,
    brightness: brightness,
    locale: locale,
  );
  return GroupScene(session, client, ids);
}

/// Opens the page of [session] with [client] as its voice interface.
Future<void> pumpGroupPage(
  WidgetTester tester,
  CollabSession session,
  VoiceClient client, {
  Size size = const Size(1100, 720),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  SessionViewState.of(session).toolbarPinned = true;
  await pumpSession(
    tester,
    SessionPage(session: session, voice: client),
    controls: FakeWindowControls(),
    size: size,
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Delivers what happened, then draws it. Not [pumpAndSettle]: a person who
/// talks keeps an animation going.
Future<void> settleGroup(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Makes the system ask for fewer animations for the rest of the test.
void calmMotionForTest(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
    disableAnimations: true,
  );
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}
