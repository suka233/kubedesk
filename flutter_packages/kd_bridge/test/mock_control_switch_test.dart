import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('outgoing switch reports availability, decline and successful role reversal', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final viewer = await client.connect(const ConnectRequest(peerId: 'office-pc'));
    final unsupported = await client.connect(const ConnectRequest(peerId: 'build-box'));
    final access = (client as KubeDeskClient).controlSwitch!;
    expect((await access.controlSwitchAvailability(viewer.sessionId)).available, isTrue);
    expect(
      (await access.controlSwitchAvailability(unsupported.sessionId)).reason,
      ControlSwitchReason.peerUnsupported,
    );

    client.nextControlSwitchFailure = ControlSwitchReason.declined;
    final rejected = access.controlSwitchEvents.firstWhere(
      (event) => event.phase == ControlSwitchPhase.failed,
    );
    await access.requestControlSwitch(viewer.sessionId);
    expect((await rejected).reason, ControlSwitchReason.declined);
    expect(viewer.currentState.kind, SessionStateKind.connected);
    expect(client.currentHostSessions, isEmpty);

    final completed = access.controlSwitchEvents.firstWhere(
      (event) => event.phase == ControlSwitchPhase.completed,
    );
    await access.requestControlSwitch(viewer.sessionId);
    final result = await completed;
    final host = client.currentHostSessions.single;
    expect(result.newSessionId, host.sessionId);
    expect(host.permissions, {Permission.view, Permission.input, Permission.clipboard});
    expect(viewer.currentState.isClosed, isTrue);
  });

  test('incoming acceptance returns a viewer and retires the original host session', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final host = client.simulateHostSession(controllerId: 'mac-mini');
    final incoming = client.controlSwitchEvents.first;
    final id = client.simulateControlSwitchRequest(host.sessionId);
    expect((await incoming).peerId, 'mac-mini');

    final finished = client.controlSwitchEvents.firstWhere(
      (event) => event.phase == ControlSwitchPhase.completed,
    );
    await client.answerControlSwitch(host.sessionId, id, allow: true);
    final event = await finished;
    final viewer = event.newSession!;
    expect(viewer.sessionId, event.newSessionId);
    expect(viewer.peerId, 'mac-mini');
    expect(client.currentHostSessions, isEmpty);
    expect((viewer as MockRemoteSession).grantedPermissions, {
      SessionPermission.view,
      SessionPermission.input,
      SessionPermission.clipboardRead,
      SessionPermission.clipboardWrite,
    });
  });

  test('incoming decline leaves the host active', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final host = client.simulateHostSession();
    final id = client.simulateControlSwitchRequest(host.sessionId);
    final failed = client.controlSwitchEvents.firstWhere(
      (event) => event.phase == ControlSwitchPhase.failed,
    );
    await client.answerControlSwitch(host.sessionId, id, allow: false);
    expect((await failed).reason, ControlSwitchReason.declined);
    expect(client.currentHostSessions.single.sessionId, host.sessionId);
  });
}
