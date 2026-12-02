import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('a viewer lists two cameras and switching clears the previous grant', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final viewer = await client.connect(const ConnectRequest(peerId: 'office-pc'));
    final camera = client.sessionCamera(viewer.sessionId);
    final devices = await camera.listCameras();
    expect(devices.map((device) => device.id), [1, 2]);

    await camera.open(1);
    client.simulateCameraAnswer(viewer.sessionId, allow: true);
    expect(camera.state!.width, 320);
    expect(viewer.assistance.grantedPermissions, contains(SessionPermission.camera));

    await camera.switchCamera(2);
    expect(camera.state!.phase, CameraPhase.awaitingConsent);
    expect(viewer.assistance.grantedPermissions, isNot(contains(SessionPermission.camera)));
    client.simulateCameraAnswer(viewer.sessionId, allow: true);
    expect(camera.state!.width, 640);
    await camera.close();
    expect(camera.state!.phase, CameraPhase.idle);
  });

  test('each incoming camera request needs consent and current access can be revoked', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final host = client.simulateHostSession(permissions: {Permission.view});
    final camera = client.camera!.sessionCamera(host.sessionId, hosted: true);
    expect(host.sessionPermissions, isNot(contains(SessionPermission.camera)));

    final events = client.camera!.incomingCameraRequests.first;
    final first = client.simulateIncomingCameraRequest(host.sessionId, 1);
    final request = await events;
    expect(request.requestId, first);
    expect(request.deviceId, 1);
    expect(camera.state!.phase, CameraPhase.awaitingConsent);
    await camera.answer(first, allow: false);
    expect(camera.state!.failure, CameraFailure.denied);

    final second = client.simulateIncomingCameraRequest(host.sessionId, 2);
    await expectLater(camera.answer(first, allow: true), throwsA(isA<KdError>()));
    await camera.answer(second, allow: true);
    expect(camera.state!.phase, CameraPhase.viewing);
    expect(camera.state!.width, 640);
    expect(
      client.currentHostSessions.single.sessionPermissions,
      contains(SessionPermission.camera),
    );
    await client.setHostPermissions(host.sessionId, {SessionPermission.view});
    expect(camera.state!.failure, CameraFailure.revoked);
    expect(
      client.currentHostSessions.single.sessionPermissions,
      isNot(contains(SessionPermission.camera)),
    );
  });

  test('busy and operating system refusal have distinct state and stable codes', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final host = client.simulateHostSession(permissions: {Permission.view});
    final camera = client.sessionCamera(host.sessionId, hosted: true);
    for (final failure in [CameraFailure.busy, CameraFailure.permissionDenied]) {
      client.mockCameraFailure = failure;
      final request = client.simulateIncomingCameraRequest(host.sessionId, 1);
      await camera.answer(request, allow: true);
      expect(camera.state!.phase, CameraPhase.idle);
      expect(camera.state!.failure, failure);
    }
    expect(CameraFailure.busy.code, 'camera_busy');
    expect(CameraFailure.permissionDenied.code, 'camera_permission_denied');
  });
}
