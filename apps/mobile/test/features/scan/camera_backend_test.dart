import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/scan/camera_scanner_backend.dart';
import 'package:kubedesk_mobile/features/scan/qr_decoder.dart';
import 'package:kubedesk_mobile/features/scan/scanner_backend.dart';

LumaFrame frame() => LumaFrame(bytes: Uint8List(16), stride: 4, width: 4, height: 4);

void main() {
  group('start', () {
    test('a device without cameras ends in noCamera', () async {
      final b = CameraScannerBackend(listCameras: () async => []);
      expect(b.status, ScannerStatus.stopped);
      await b.start();
      expect(b.status, ScannerStatus.noCamera);
      b.dispose();
    });

    for (final code in [
      'CameraAccessDenied',
      'CameraAccessDeniedWithoutPrompt',
      'CameraAccessRestricted',
    ]) {
      test('$code means the user refused access', () async {
        final b = CameraScannerBackend(listCameras: () async => throw CameraException(code, ''));
        await b.start();
        expect(b.status, ScannerStatus.denied);
        b.dispose();
      });
    }

    test('other camera errors and platform failures end in failed', () async {
      final a = CameraScannerBackend(
        listCameras: () async => throw CameraException('CameraAccessDeniedx', ''),
      );
      await a.start();
      expect(a.status, ScannerStatus.failed);
      a.dispose();
      final b = CameraScannerBackend(listCameras: () async => throw StateError('no plugin'));
      await b.start();
      expect(b.status, ScannerStatus.failed);
      b.dispose();
    });

    test('a camera that cannot be opened ends in failed, and start can be repeated', () async {
      // The test environment has no camera plugin, so initialising always fails.
      final b = CameraScannerBackend(
        listCameras: () async => const [
          CameraDescription(
            name: '0',
            lensDirection: CameraLensDirection.back,
            sensorOrientation: 90,
          ),
        ],
      );
      await b.start();
      expect(b.status, ScannerStatus.failed);
      await b.start();
      expect(b.status, ScannerStatus.failed);
      b.dispose();
    });

    test('stop returns to stopped and listeners hear about changes', () async {
      final b = CameraScannerBackend(listCameras: () async => []);
      var notified = 0;
      b.addListener(() => notified++);
      await b.start();
      await b.stop();
      expect(b.status, ScannerStatus.stopped);
      expect(notified, greaterThanOrEqualTo(3));
      b.dispose();
    });
  });

  group('frames', () {
    test('one decode runs at a time and the frame rate is limited', () async {
      var now = Duration.zero;
      final pending = <Completer<String?>>[];
      final b = CameraScannerBackend(
        framesPerSecond: 5,
        clock: () => now,
        decode: (f) {
          final c = Completer<String?>();
          pending.add(c);
          return c.future;
        },
      );
      final texts = <String>[];
      b.codes.listen(texts.add);

      b.handleFrame(frame());
      expect(pending, hasLength(1));
      now += const Duration(milliseconds: 250);
      b.handleFrame(frame()); // the first decode is still running
      expect(pending, hasLength(1));

      pending.single.complete('code-a');
      await Future<void>.delayed(Duration.zero);
      expect(texts, ['code-a']);

      b.handleFrame(frame()); // 250 ms after the first try: allowed
      expect(pending, hasLength(2));
      pending.last.complete(null);
      await Future<void>.delayed(Duration.zero);
      now += const Duration(milliseconds: 50);
      b.handleFrame(frame()); // too soon after the last try
      expect(pending, hasLength(2));
      now += const Duration(milliseconds: 200);
      b.handleFrame(frame());
      expect(pending, hasLength(3));
      pending.last.complete(null);
      await Future<void>.delayed(Duration.zero);
      expect(texts, ['code-a']);
      b.dispose();
    });

    test('the same code is reported once per burst', () async {
      var now = Duration.zero;
      final b = CameraScannerBackend(
        framesPerSecond: 10,
        clock: () => now,
        decode: (f) async => 'same',
      );
      final texts = <String>[];
      b.codes.listen(texts.add);
      for (var i = 0; i < 5; i++) {
        now += const Duration(milliseconds: 200);
        b.handleFrame(frame());
        await Future<void>.delayed(Duration.zero);
      }
      expect(texts, ['same']);
      b.dispose();
    });

    test('a decode that throws does not stop later frames', () async {
      var now = Duration.zero;
      var calls = 0;
      final b = CameraScannerBackend(
        framesPerSecond: 10,
        clock: () => now,
        decode: (f) async {
          calls++;
          if (calls == 1) throw StateError('bad frame');
          return 'ok';
        },
      );
      final texts = <String>[];
      b.codes.listen(texts.add);
      now += const Duration(milliseconds: 200);
      b.handleFrame(frame());
      await Future<void>.delayed(Duration.zero);
      now += const Duration(milliseconds: 200);
      b.handleFrame(frame());
      await Future<void>.delayed(Duration.zero);
      expect(texts, ['ok']);
      b.dispose();
    });

    test('frames after dispose are ignored', () async {
      var calls = 0;
      final b = CameraScannerBackend(
        clock: () => const Duration(seconds: 5),
        decode: (f) async {
          calls++;
          return null;
        },
      )..dispose();
      b.handleFrame(frame());
      expect(calls, 0);
    });
  });
}
