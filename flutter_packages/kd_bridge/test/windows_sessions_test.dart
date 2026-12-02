import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('mock chooses, switches and pauses the selected RDP login', () async {
    final session = MockRemoteSession(
      options: const MockOptions.test(windowsSessionSelection: true),
      sessionId: 'session-one',
      peerId: 'device-one',
      peerName: 'Example',
      peerPlatform: DevicePlatform.windows,
    );
    addTearDown(session.close);
    final windows = session as SessionWindowsAccess;
    expect(windows.windowsSessions.phase, WindowsSessionPhase.choosing);
    final console = windows.windowsSessions.candidates.first;
    final rdp = windows.windowsSessions.candidates.last;
    expect(console.kind, WindowsSessionKind.console);
    expect(console.username, isNull);
    expect(rdp.kind, WindowsSessionKind.rdp);
    expect(rdp.logonTime?.isUtc, isTrue);
    session.sendText('before selection');
    expect(session.debugTypedText, isEmpty);

    final choice = windows.windowsSessionChanges.first;
    await windows.selectWindowsSession(rdp);
    expect((await choice).current?.id, rdp.id);
    session.sendText('active');
    session.simulateRdpConnection(connected: false);
    expect(windows.windowsSessions.phase, WindowsSessionPhase.disconnected);
    expect(windows.windowsSessions.current?.unavailableReason, 'disconnected');
    session.sendText('while disconnected');
    expect(session.debugTypedText, 'active');
    await expectLater(
      windows.selectWindowsSession(rdp),
      throwsA(isA<KdError>().having((e) => e.code, 'code', 'disconnected')),
    );
    await windows.selectWindowsSession(console);
    expect(windows.windowsSessions.current?.id, console.id);
    session.simulateRdpConnection(connected: true);
    await windows.selectWindowsSession(rdp);
    expect(session.sessionId, 'session-one');
    session.simulateWindowsLogoff();
    expect(session.currentState.closeReason, KdErrorCode.windowsSessionEnded);
  });

  test('mock leaves other host types without this capability', () async {
    final session = MockRemoteSession(
      options: const MockOptions.test(windowsSessionSelection: true),
      sessionId: 'session-one',
      peerId: 'device-one',
      peerName: 'Example',
    );
    addTearDown(session.close);
    expect(session.windowsSessions.supported, isFalse);
    expect(session.windowsSessions.candidates, isEmpty);
  });
}
