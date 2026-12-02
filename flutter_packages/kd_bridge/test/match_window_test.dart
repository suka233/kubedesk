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

MockRemoteSession viewer(MockOptions options) => MockRemoteSession(
  options: options,
  sessionId: 'one',
  peerId: 'example',
  peerName: 'Example Mac',
  peerPlatform: DevicePlatform.macos,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('matches, resizes in place, rebuilds, and returns to the prior subscription', () async {
    final session = viewer(const MockOptions.test(remoteVirtualDisplays: true));
    addTearDown(session.close);
    final match = (session as RemoteSession).displayAccess!.matchWindow!;
    expect(match.matchWindowState.available, isTrue);
    final states = match.matchWindowChanges.take(5).toList();
    final previous = session.subscribedDisplayIds;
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
    expect(session.subscribedDisplayIds, previous);
    expect((await states).map((state) => state.enabled), [true, true, true, true, false]);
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
