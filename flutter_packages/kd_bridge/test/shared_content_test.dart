import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('two authors draw at once and a mobile viewer receives their snapshot', () async {
    final controller = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'controller',
      peerId: 'example',
      peerName: 'Example',
      peerPlatform: DevicePlatform.macos,
    );
    addTearDown(controller.close);
    final room = controller.mockCollaboration;
    final own = room.state.selfId!;
    final other = room.simulateJoin('Other');
    expect(room.state.myColorIndex, isNot(room.state.participants.last.colorIndex));
    final ink = controller.mockSharedAnnotations;
    const red = AnnotationStyle(tool: AnnotationTool.pen, rgba: 0x4267aaff, widthPx: 5);
    const green = AnnotationStyle(tool: AnnotationTool.pen, rgba: 0x338855ff, widthPx: 5);
    const first = AnnotationPoint(0.25, 0.5);
    const second = AnnotationPoint(0.5, 0.75);
    await controller.startAnnotation(displayId: 1, style: red, point: first);
    final stroke = ink.simulateStart(other, displayId: 1, style: green, point: second);
    await controller.addAnnotationPoints([second]);
    ink.simulatePoints(other, stroke, [first]);
    await controller.endAnnotation();
    ink.simulateEnd(other, stroke);
    expect(ink.snapshot.map((value) => value.participantId), [own, other]);
    expect(ink.snapshot.map((value) => value.style.rgba), [red.rgba, green.rgba]);
    expect(ink.snapshot.map((value) => value.points.length), [2, 2]);

    final phone = MockRemoteSession(
      options: const MockOptions.test(platform: DevicePlatform.android),
      sessionId: 'mobile',
      peerId: 'example',
      peerName: 'Example',
      peerPlatform: DevicePlatform.macos,
    );
    addTearDown(phone.close);
    final reader = phone.sharedAnnotations!;
    expect(reader.supported, isTrue);
    expect(phone.annotation!.annotationState.available, isFalse);
    final snapshot = reader.updates.first;
    phone.mockSharedAnnotations.simulateSnapshot(ink.snapshot);
    expect((await snapshot as SharedAnnotationSnapshot).strokes.map((s) => s.participantId), [
      own,
      other,
    ]);

    room.simulateHolder(other);
    await expectLater(
      controller.clearAnnotations(),
      throwsA(isA<KdError>().having((error) => error.code, 'code', 'control_required')),
    );
    await controller.clearMyAnnotations();
    expect(ink.snapshot.single.participantId, other);
    room.simulateHolder(own);
    await controller.clearAnnotations();
    expect(ink.snapshot, isEmpty);
  });

  test(
    'group chat mock includes the host, reports its join boundary and limits one sender',
    () async {
      final roster = MockSessionCollaboration(viewerName: 'You');
      addTearDown(roster.dispose);
      final alice = roster.simulateJoin('Alice');
      final legacy = roster.simulateJoin('Legacy', platform: CollaborationPlatform.cli);
      final now = DateTime.utc(2026);
      final chat = MockGroupChat(() => roster.state, now: () => now, granted: false);
      addTearDown(chat.dispose);
      chat.simulateMessage(alice, 'before joining');
      chat.simulateJoin();
      expect(chat.state.joined!.afterSequence, 1);
      expect(chat.state.joined!.at, now);
      expect(chat.messages, isEmpty);

      chat.simulateLegacyController(legacy);
      chat.simulateMessage(0, 'local message');
      chat.simulateMessage(legacy, 'legacy message');
      expect(chat.legacyReceived(legacy), ['Local：local message']);
      expect(chat.messages.map((message) => message.sender.id), [0, legacy]);
      for (var index = 0; index < 5; index++) {
        await chat.send('message $index');
      }
      await expectLater(
        chat.send('dropped'),
        throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.rateLimited)),
      );
      chat.simulateMessage(alice, 'another sender is still allowed');
      expect(chat.messages.last.sender.displayName, 'Alice');
      expect(
        chat.messages.last.sender.colorIndex,
        roster.state.participants.firstWhere((p) => p.id == alice).colorIndex,
      );
      expect(chat.messages.map((message) => message.text), isNot(contains('dropped')));
    },
  );

  test('host mock combines per-session messages and local sends in one group', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final a = client.simulateHostSession();
    final b = client.simulateHostSession();
    client.simulateHostChatMessage(a.sessionId, 'from A');
    client.simulateHostChatMessage(b.sessionId, 'from B');
    await client.hostGroupChat!.send('from the host');
    expect(client.hostChat(a.sessionId).messages.single.text, 'from A');
    final group = client.hostGroupChat!.messages;
    expect(group.map((message) => message.text), ['from A', 'from B', 'from the host']);
    expect(group.map((message) => message.sender.id).toSet().length, 3);
    expect(group.last.sender.id, 0);
  });
}
