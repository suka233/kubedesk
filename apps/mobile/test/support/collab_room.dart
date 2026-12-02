import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/collab/session_collab.dart';

/// A mock session whose own participant has a name of the test's choosing (the
/// stock mock calls it "You"). [room] is the collaboration it runs on; the session ends it
/// when it is closed.
class CollabTestSession extends MockRemoteSession {
  CollabTestSession({
    this.me = 'Sam',
    this.mePlatform = CollaborationPlatform.android,
    this.canInput = true,
    this.chatNow,
    super.peerPlatform = DevicePlatform.windows,
    MockSessionCollaboration? room,
  }) : super(
         options: const MockOptions.test(platform: DevicePlatform.android),
         sessionId: 's1',
         peerId: 'office-pc',
         peerName: 'Office PC',
         collaboration:
             room ??
             MockSessionCollaboration(viewerName: me, platform: mePlatform, canInput: canInput),
       );

  final String me;
  final CollaborationPlatform mePlatform;
  final bool canInput;

  /// The time the group chat stamps its messages and counts its rate limit by; the wall clock
  /// when null.
  final DateTime Function()? chatNow;

  /// Whether the group chat accepts what this phone sends (it answers "not allowed" when off).
  bool chatAccepts = true;

  // The mock has no way to hand its group chat a clock or a refusal.
  @override
  // ignore: overridden_fields
  late final MockGroupChat mockGroupChat = MockGroupChat(
    () => mockCollaboration.state,
    granted: grantedPermissions.contains(SessionPermission.chat),
    canSend: () => chatAccepts,
    now: chatNow,
  );

  /// The room as the mock keeps it.
  MockSessionCollaboration get room => mockCollaboration;

  /// This phone's participant ID.
  int get meId => room.state.selfId!;
}

/// Adds the people of a typical room and returns their IDs by name.
Map<String, int> fillRoom(CollabTestSession session, {int others = 2}) {
  const people = [
    ('Mira', CollaborationPlatform.macos),
    ('Jun', CollaborationPlatform.windows),
    ('Dev laptop', CollaborationPlatform.linux),
    ('Ana', CollaborationPlatform.web),
    ('Kit', CollaborationPlatform.ios),
    ('Noor', CollaborationPlatform.android),
    ('Leo', CollaborationPlatform.windows),
  ];
  return {
    for (final (name, platform) in people.take(others))
      name: session.room.simulateJoin(name, platform: platform),
  };
}

/// A clock the test advances by hand.
class HandClock {
  Duration now = Duration.zero;

  Duration read() => now;

  void advance(Duration by) => now += by;
}

/// Makes the next sessions' pointers and indications keep time by [clock].
void useHandClock(HandClock clock) {
  collabClockOverride = clock.read;
  addTearDown(() => collabClockOverride = null);
}
