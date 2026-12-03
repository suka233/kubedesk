import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

const initial = MatchWindowSize(
  width: 640,
  height: 480,
  hiDpi: false,
  maxWidth: 1024,
  maxHeight: 768,
);

Matcher errorCode(String code) => isA<KdError>().having((error) => error.code, 'code', code);

MockRemoteSession viewer(MockOptions options) => MockRemoteSession(
  options: options,
  sessionId: 'one',
  peerId: 'example',
  peerName: 'Example Mac',
  peerPlatform: DevicePlatform.macos,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'mock client scripts an occupied match, a takeover and a later displacement',
    () async {
      final client = MockKubeDeskClient(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowOccupantName: 'Other viewer',
        ),
      );
      addTearDown(client.dispose);
      final session = await client.connect(
        const ConnectRequest(peerId: 'mac-mini'),
      );
      final match = session.displayAccess!.matchWindow!;
      final room = session.collaboration!;
      final occupant = room.state.participants.singleWhere(
        (entry) => entry.displayName == 'Other viewer',
      );

      expect(room.state.holderId, room.state.selfId);
      expect(match.matchWindowState.occupantParticipantId, occupant.id);
      expect(
        match.matchWindowState.unavailableCode,
        'virtual_display_occupied',
      );
      final shared = session.currentDisplays.singleWhere(
        (display) => display.isVirtual,
      );
      await session.selectDisplay(shared.id);
      final matched = await match.takeOverMatchWindow(initial);
      expect(matched.id, isNot(shared.id));
      expect((matched.width, matched.height), (initial.width, initial.height));
      expect(match.matchWindowState.occupantParticipantId, isNull);

      final displaced = match.matchWindowChanges.firstWhere(
        (state) => state.takenOverByParticipantId != null,
      );
      client.simulateMatchWindowTakenOver(session.sessionId, occupant.id);
      final state = await displaced;
      expect(state.enabled, isFalse);
      expect(state.failureCode, 'virtual_display_taken_over');
      expect(state.takenOverByParticipantId, occupant.id);
      expect(session.displayAccess!.subscribedDisplayIds, isEmpty);
      expect(state.occupantParticipantId, occupant.id);
      expect(
        session.currentDisplays.where((display) => display.isVirtual),
        hasLength(1),
      );
      await expectLater(
        match.resizeMatchWindow(initial),
        throwsA(errorCode('virtual_display_occupied')),
      );

      client.simulateMatchWindowOccupancy(session.sessionId, null);
      expect(match.matchWindowState.occupantParticipantId, isNull);
      expect(match.matchWindowState.takenOverByParticipantId, occupant.id);
      await session.selectDisplay(
        session.currentDisplays.singleWhere((display) => display.primary).id,
      );
      await match.startMatchWindow(initial);
      expect(match.matchWindowState.takenOverByParticipantId, isNull);
    },
  );

  for (final (legacy, code) in [
    (false, KdErrorCode.controlRequired),
    (true, 'virtual_display_unsupported'),
  ]) {
    test('mock takeover returns $code and preserves the occupant', () async {
      final session = viewer(
        MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowTakeoverSupported: !legacy,
          matchWindowOccupantName: 'Other viewer',
          matchWindowOccupantHoldsControl: true,
        ),
      );
      addTearDown(session.close);
      final occupant = session.matchWindowState.occupantParticipantId;
      expect(occupant, isNotNull);
      expect(session.mockCollaboration.state.holderId, occupant);
      await expectLater(
        session.takeOverMatchWindow(initial),
        throwsA(errorCode(code)),
      );
      expect(session.matchWindowState.occupantParticipantId, occupant);
      expect(session.matchWindowState.enabled, isFalse);
    });
  }

  test('matches, resizes in place, rebuilds, and removes the sole subscription on end', () async {
    final session = viewer(const MockOptions.test(remoteVirtualDisplays: true));
    addTearDown(session.close);
    final match = (session as RemoteSession).displayAccess!.matchWindow!;
    expect(match.matchWindowState.available, isTrue);
    expect(match.matchWindowState.multiDisplay, isTrue);
    final states = match.matchWindowChanges.take(5).toList();
    final first = await match.startMatchWindow(initial);
    expect(session.activeDisplayId, first.id);
    expect(session.latestFrameForDisplay(first.id)?.width, 640);
    final resized = await match.resizeMatchWindow(
      const MatchWindowSize(
        width: 800,
        height: 600,
        hiDpi: false,
        maxWidth: 1024,
        maxHeight: 768,
      ),
    );
    expect(resized.id, first.id);
    expect(session.latestFrameForDisplay(first.id)?.width, 800);
    final extended = await match.resizeMatchWindow(
      const MatchWindowSize(
        width: 1280,
        height: 720,
        hiDpi: false,
        maxWidth: 1920,
        maxHeight: 1080,
      ),
    );
    expect(extended.id, isNot(first.id));
    final scaled = await match.resizeMatchWindow(
      const MatchWindowSize(
        width: 1280,
        height: 720,
        hiDpi: true,
        maxWidth: 1920,
        maxHeight: 1080,
      ),
    );
    expect(scaled.id, isNot(extended.id));
    expect(session.currentDisplays.singleWhere((display) => display.id == scaled.id).scale, 2);
    session.simulateMatchWindowEnd();
    expect(session.subscribedDisplayIds, isEmpty);
    expect(session.activeDisplayId, isNull);
    final seen = await states;
    expect(seen.map((state) => state.enabled), [true, true, true, true, false]);
    expect(seen.every((state) => state.multiDisplay), isTrue);
  });

  test(
    'a legacy match limits subscriptions while ordinary multi-display stays available',
    () async {
      final session = viewer(
        const MockOptions.test(remoteVirtualDisplays: true, matchWindowMultiDisplay: false),
      );
      addTearDown(session.close);
      final displays = (session as RemoteSession).displayAccess!;
      final match = displays.matchWindow!;
      expect(displays.supportsMultipleDisplays, isTrue);
      expect(match.matchWindowState.available, isTrue);
      expect(match.matchWindowState.multiDisplay, isFalse);
      await displays.subscribeDisplays([2, 1]);

      final states = match.matchWindowChanges.take(2).toList();
      final matched = await match.startMatchWindow(initial);
      expect(displays.subscribedDisplayIds, [matched.id]);
      await displays.subscribeDisplays([1, matched.id]);
      expect(displays.subscribedDisplayIds, [matched.id]);

      await match.endMatchWindow();
      expect(displays.subscribedDisplayIds, [2, 1]);
      expect((await states).map((state) => state.multiDisplay), [false, false]);
    },
  );

  test('the demo can add a virtual display while matching without switching', () async {
    final session = viewer(const MockOptions(animate: false));
    addTearDown(session.close);
    expect(session.currentDisplays.map((display) => display.kind), [
      RemoteDisplayKind.physical,
      RemoteDisplayKind.physical,
    ]);
    await session.subscribeDisplays([2, 1]);
    final matched = await session.startMatchWindow(initial);
    expect(session.subscribedDisplayIds, [matched.id, 1]);
    expect(
      session.currentDisplays.singleWhere((display) => display.id == matched.id).kind,
      RemoteDisplayKind.windowMatch,
    );

    final remote = await session.addVirtualDisplay(width: 640, height: 480);
    expect(session.subscribedDisplayIds, [matched.id, 1]);
    final virtual = session.currentDisplays.singleWhere((display) => display.id == remote);
    expect((virtual.kind, virtual.virtualOrdinal), (RemoteDisplayKind.remoteVirtual, 1));
    await expectLater(
      session.addVirtualDisplay(width: 640, height: 480),
      throwsA(errorCode('virtual_display_session_limit')),
    );

    await session.subscribeDisplays([remote, matched.id, 2]);
    final resized = await session.resizeMatchWindow(
      const MatchWindowSize(
        width: 800,
        height: 600,
        hiDpi: true,
        maxWidth: 1024,
        maxHeight: 768,
      ),
    );
    expect(session.subscribedDisplayIds, [remote, resized.id, 2]);
    await session.endMatchWindow();
    expect(session.subscribedDisplayIds, [remote, 2]);
    expect(
      session.currentDisplays.singleWhere((display) => display.id == remote).virtualOrdinal,
      1,
    );
  });

  for (final (options, failure) in [
    (const MockOptions.test(matchWindowSupported: false), 'virtual_display_unsupported'),
    (const MockOptions.test(), 'virtual_display_disabled'),
    for (final code in ['occupied', 'accessibility_denied', 'move_failed', 'creation_failed'])
      (
        MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowFailureCode: 'virtual_display_$code',
        ),
        'virtual_display_$code',
      ),
  ]) {
    test('reports $failure and keeps the original display', () async {
      final session = viewer(options);
      addTearDown(session.close);
      final active = session.activeDisplayId;
      await expectLater(
        session.startMatchWindow(initial),
        throwsA(isA<KdError>().having((error) => error.code, 'code', failure)),
      );
      expect(session.matchWindowState.failureCode, failure);
      expect(session.matchWindowState.enabled, isFalse);
      expect(session.activeDisplayId, active);
    });
  }

  test('invalid resize keeps the match and permission revocation ends it', () async {
    final session = viewer(const MockOptions.test(remoteVirtualDisplays: true));
    addTearDown(session.close);
    final display = await session.startMatchWindow(initial);
    await expectLater(
      session.resizeMatchWindow(
        const MatchWindowSize(
          width: 321,
          height: 480,
          hiDpi: false,
          maxWidth: 1024,
          maxHeight: 768,
        ),
      ),
      throwsA(isA<KdError>().having((error) => error.code, 'code', 'virtual_display_invalid_size')),
    );
    expect(session.matchWindowState.display, display);
    session.simulatePermissions({SessionPermission.view});
    expect(session.matchWindowState.enabled, isFalse);
    expect(session.matchWindowState.failureCode, 'virtual_display_permission_denied');
  });
}
