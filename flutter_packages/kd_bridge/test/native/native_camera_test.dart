import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/native_camera.dart';

void main() {
  test(
    'camera commands retain device and request numbers and expose the independent texture',
    () async {
      final requests = <Map<String, dynamic>>[];
      final native = NativeCamera((json) async {
        final request = jsonDecode(json) as Map<String, dynamic>;
        requests.add(request);
        return switch (request['camera']['action']) {
          'list' => '[{"id":5,"name":"Camera","resolutions":[{"width":640,"height":480}]}]',
          'state' => '{"id":3,"device_id":5,"phase":"viewing","error":null}',
          _ => 'null',
        };
      });
      addTearDown(native.dispose);

      final viewer = native.sessionCamera('session');
      final devices = await viewer.listCameras();
      expect(devices.single.id, 5);
      expect(devices.single.resolutions.single.height, 480);
      await viewer.open(5);
      await viewer.switchCamera(6);
      native.receive(
        'session',
        hosted: false,
        json: '{"id":3,"device_id":5,"phase":"viewing","texture_id":42,"width":640,"height":480}',
      );
      expect((await viewer.refresh())!.textureId, 42);
      await viewer.close();

      final event = native.incomingCameraRequests.first;
      native.receive(
        'session',
        hosted: true,
        json: '{"id":19,"device_id":5,"phase":"awaiting_consent"}',
      );
      final request = await event;
      expect(request.deviceId, 5);
      await native.sessionCamera('session', hosted: true).answer(request.requestId, allow: false);
      expect(requests.map((value) => value['camera']), [
        {'action': 'list'},
        {'action': 'open', 'device_id': 5},
        {'action': 'switch', 'device_id': 6},
        {'action': 'state'},
        {'action': 'close'},
        {'action': 'answer', 'id': 19, 'allow': false},
      ]);
      expect(requests.last['hosted'], true);

      native.receive(
        'session',
        hosted: false,
        json: '{"id":3,"device_id":5,"phase":"idle","error":"revoked"}',
      );
      expect(viewer.state!.failure, CameraFailure.revoked);
      expect(viewer.state!.textureId, isNull);
    },
  );
}
