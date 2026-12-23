import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  testWidgets('mock exposes large rosters, handoff notices and continuous spectator motion', (
    tester,
  ) async {
    final room = MockSessionCollaboration(viewerName: 'Controller');
    addTearDown(room.dispose);
    final me = room.state.selfId!;
    final other = room.simulateJoin('Other', platform: CollaborationPlatform.web);
    for (var index = 0; index < 8; index++) {
      room.simulateJoin('Viewer $index', canInput: false);
    }
    expect(room.state.participants.length, 11);
    expect(room.state.participants[1].colorIndex, room.state.participants[9].colorIndex);

    final notices = <CollaborationNotice>[];
    final pointers = <CollaborationPointer>[];
    final signals = <CollaborationPointer>[];
    final subs = [
      room.notices.listen(notices.add),
      room.pointers.listen(pointers.add),
      room.signals.listen(signals.add),
    ];
    addTearDown(() async {
      for (final sub in subs) {
        await sub.cancel();
      }
    });

    room.simulateHolder(other, locked: true);
    room.simulateBlocked();
    await room.requestControl();
    expect(room.state.requestingIds, [me]);
    room.simulateRejection(other);
    room.simulateLocalActivity();
    expect(room.state.mode, CollaborationMode.local);
    room.startPointerAnimation(other, displayId: 1);
    await tester.pump(const Duration(milliseconds: 180));
    expect(pointers.where((sample) => sample.point != null).length, greaterThanOrEqualTo(2));
    expect(pointers.last.point!.displayId, 1);
    room.stopPointerAnimation(other);
    await room.signal(const CollaborationPoint(displayId: 1, x: 0.25, y: 0.75));
    room.simulateSharedAction(other, CollaborationSharedAction.virtualDisplay);
    await tester.pump(const Duration(milliseconds: 1320));
    expect(room.state.mode, CollaborationMode.locked);
    expect(signals.single.participantId, me);
    room.simulateLeave(other);
    await tester.pump();
    expect(room.state.mode, CollaborationMode.idle);
    expect(
      notices.map((notice) => notice.kind),
      containsAll([
        CollaborationNoticeKind.blocked,
        CollaborationNoticeKind.controlRequested,
        CollaborationNoticeKind.requestRejected,
        CollaborationNoticeKind.sharedAction,
        CollaborationNoticeKind.left,
      ]),
    );
  });

  test('host mock transfers control and preserves participant to session mapping', () async {
    final host = MockHostCollaboration(platform: CollaborationPlatform.windows);
    addTearDown(host.room.dispose);
    host.attach('session-one', 'Participant', CollaborationPlatform.android, true);
    final desktop = host.desktops.single;
    final participant = desktop.state.participants.last;
    expect(desktop.sessions[participant.id], 'session-one');
    await host.transfer(desktop.id, participant.id);
    expect(host.desktops.single.state.holderId, participant.id);
    await host.reclaim(desktop.id);
    expect(host.desktops.single.state.mode, CollaborationMode.local);
    host.detach('session-one');
    expect(host.desktops, isEmpty);
  });

  test('viewer can withdraw, follow the operator, and confirm a restart with reconnect', () async {
    final session = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'viewer',
      peerId: 'host',
      peerName: 'Host',
      viewerName: 'Casey',
    );
    addTearDown(session.close);
    final room = session.mockCollaboration;
    final me = room.state.selfId!;
    expect(room.state.participants.last.displayName, 'Casey');
    final other = room.simulateJoin('Operator');
    room.simulateHolder(other, locked: true);
    await room.requestControl();
    expect(room.state.requestingIds, [me]);
    await room.cancelRequest();
    await room.cancelRequest();
    expect(room.state.requestingIds, isEmpty);
    room.simulateHolderPosition(const CollaborationPoint(displayId: 1, x: 0.4, y: 0.6));
    expect(room.state.followTargetDisplayId, 1);
    room.simulateHolderPosition(const CollaborationPoint(displayId: 2, x: 0.2, y: 0.8));
    expect(room.state.followTargetDisplayId, 2);
    await room.setFollowOperator(false);
    expect(room.state.followTargetDisplayId, isNull);
    await room.setFollowOperator(true);
    room.simulateHolder(me);
    expect(room.state.followTargetDisplayId, isNull);

    session.simulatePermissions({
      SessionPermission.view,
      SessionPermission.input,
      SessionPermission.restart,
    });
    final confirmation = await room.preparePowerAction(RemotePowerAction.restart);
    final newcomer = room.simulateJoin('New viewer');
    await expectLater(
      room.confirmPowerAction(confirmation, reconnect: true),
      throwsA(
        isA<KdError>().having((error) => error.code, 'code', KdErrorCode.confirmationChanged),
      ),
    );
    expect(session.assistanceState.waitingRestart, isFalse);
    room.simulateLeave(newcomer);
    final release = Completer<void>();
    session.mockRestartGate = release.future;
    final restarted = room.confirmPowerAction(confirmation, reconnect: true);
    await Future<void>.delayed(Duration.zero);
    expect(session.assistanceState.waitingRestart, isTrue);
    release.complete();
    await restarted;
    expect(session.assistanceState.waitingRestart, isFalse);
  });

  test('viewer name, injected collaboration and simulated request withdrawal', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final connected = await client.connect(
      const ConnectRequest(peerId: 'example'),
      viewerName: 'Casey',
    );
    final connectedState = connected.collaboration!.state;
    expect(
      connectedState.participants
          .singleWhere((person) => person.id == connectedState.selfId)
          .displayName,
      'Casey',
    );

    final room = MockSessionCollaboration(viewerName: 'Holder');
    final session = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'viewer',
      peerId: 'host',
      peerName: 'Host',
      collaboration: room,
    );
    addTearDown(session.close);
    expect(session.collaboration, same(room));
    final other = room.simulateJoin('Requester');
    room.simulateHolder(room.state.selfId, locked: true);
    room.simulateControlRequest(other);
    expect(room.state.requestingIds, [other]);
    room.simulateCancelControlRequest(other);
    room.simulateCancelControlRequest(other);
    expect(room.state.requestingIds, isEmpty);
  });

  test('a trusted viewer disconnects others, whatever they locked', () async {
    final room = MockSessionCollaboration(viewerName: 'Viewer');
    addTearDown(room.dispose);
    final other = room.simulateJoin('Other');
    room.simulateHolder(other, locked: true);
    Matcher fails(String code) => throwsA(isA<KdError>().having((e) => e.code, 'code', code));
    await expectLater(room.disconnectParticipant(other), fails(KdErrorCode.permissionDenied));
    room.simulateDisconnectPermission(true);
    for (final id in [0, room.state.selfId!]) {
      await expectLater(room.disconnectParticipant(id), fails(KdErrorCode.permissionDenied));
    }
    await room.disconnectParticipant(other);
    expect(room.state.participants.map((p) => p.id), [0, room.state.selfId]);
    expect(room.state.mode, CollaborationMode.idle);
  });

  test('operator motion within one display only reaches the cursor stream', () async {
    final room = MockSessionCollaboration(viewerName: 'Viewer');
    addTearDown(room.dispose);
    room.simulateHolder(room.simulateJoin('Operator'));
    room.simulateHolderPosition(const CollaborationPoint(displayId: 1, x: 0.1, y: 0.5));
    final snapshots = <CollaborationState>[];
    final motion = <CollaborationPoint?>[];
    final roster = room.changes.listen(snapshots.add);
    final cursor = room.holderPositions.listen(motion.add);
    addTearDown(roster.cancel);
    addTearDown(cursor.cancel);
    const point = CollaborationPoint(displayId: 1, x: 0.2, y: 0.5);
    room.simulateHolderPosition(point);
    await Future<void>.delayed(Duration.zero);
    expect(snapshots, isEmpty);
    expect(motion, [point]);
    expect(room.holderPosition, point);
    room.simulateHolderPosition(const CollaborationPoint(displayId: 2, x: 0.1, y: 0.5));
    await Future<void>.delayed(Duration.zero);
    expect(snapshots.single.followTargetDisplayId, 2);
  });

  test('voice roster simulates levels, remote mute and departures', () async {
    final host = MockHostCollaboration(platform: CollaborationPlatform.windows);
    addTearDown(host.room.dispose);
    host.attach('a', 'A', CollaborationPlatform.ios, true);
    host.attach('b', 'B', CollaborationPlatform.android, true);
    final room = host.room;
    final ids = host.desktops.single.sessions.keys.toList();
    for (final id in ids) {
      room.simulateVoiceJoin(id);
      room.simulateVoiceLevel(id, 0.1);
      room.simulateVoiceLevel(id, 0.010);
    }
    expect(room.state.voiceActive, isTrue);
    expect(room.state.participants.first.inVoice, isFalse);
    await host.joinLocalVoice('0');
    await host.joinLocalVoice('0');
    expect(room.state.participants.first.inVoice, isTrue);
    expect(room.state.participants.where((person) => person.speaking).length, 2);
    await host.muteVoiceParticipant('0', ids.last);
    expect(room.state.participants.last.voiceMuted, isTrue);
    expect(room.state.participants.last.voiceMutedByHost, isTrue);
    expect(room.state.participants.last.speaking, isFalse);
    room.simulateVoiceMute(ids.last, false);
    expect(room.state.participants.last.voiceMutedByHost, isFalse);
    room.simulateVoiceLevel(ids.last, 0.1);
    expect(room.state.participants.last.speaking, isTrue);
    for (final id in ids) {
      room.simulateVoiceLeave(id);
    }
    expect(room.state.voiceActive, isFalse);
    await expectLater(
      host.joinLocalVoice('0'),
      throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.noActiveGroupVoice)),
    );
  });
}
