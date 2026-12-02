import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  const style = AnnotationStyle(tool: AnnotationTool.pen, rgba: 0xcc4422ff, widthPx: 6);
  const point = AnnotationPoint(0.25, 0.75);

  test('remote revoke and close invalidate the controller canvas', () async {
    final session = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'annotation-test',
      peerId: 'example',
      peerName: 'Example',
      peerPlatform: DevicePlatform.windows,
    );
    final annotation = session.annotation!;
    final firstRevision = annotation.annotationState.revision;
    expect(annotation.annotationState.available, isTrue);
    await annotation.startAnnotation(displayId: 2, style: style, point: point);

    final revoked = annotation.annotationChanges.first;
    session.simulateAnnotationRevoked();
    expect((await revoked).revision, greaterThan(firstRevision));
    expect(annotation.annotationState.available, isFalse);
    expect(session.grantedPermissions, contains(SessionPermission.input));
    await expectLater(
      annotation.addAnnotationPoints([point]),
      throwsA(isA<KdError>().having((error) => error.code, 'code', KdErrorCode.permissionDenied)),
    );

    session.simulatePermissions({...session.grantedPermissions, SessionPermission.annotation});
    expect(annotation.annotationState.available, isTrue);
    await annotation.startAnnotation(displayId: 1, style: style, point: point);
    session.simulateRemoteAnnotationClosed();
    expect(annotation.annotationState.closed, isTrue);
    expect(annotation.annotationState.available, isFalse);
    await expectLater(annotation.endAnnotation(), throwsA(isA<KdError>()));
    await session.close();
  });

  test('clearing and closing from the host panel cover all drawing controllers', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    final first = client.simulateHostSession();
    final second = client.simulateHostSession();
    client.simulateHostAnnotating(first.sessionId);
    client.simulateHostAnnotating(second.sessionId);
    expect(client.currentHostSessions.every((session) => session.annotation!.active), isTrue);
    await client.hostAnnotation!.clearHostAnnotations();
    expect(client.currentHostSessions.every((session) => !session.annotation!.active), isTrue);
    expect(client.currentHostSessions.every((session) => session.annotation!.available), isTrue);
    await client.hostAnnotation!.closeHostAnnotations();
    expect(client.currentHostSessions.every((session) => session.annotation!.closed), isTrue);
    await client.dispose();
  });
}
