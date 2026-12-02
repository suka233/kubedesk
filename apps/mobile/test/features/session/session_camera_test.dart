import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/camera_fakes.dart';
import '../../support/harness.dart';

const _entry = 'View camera';
final _row = find.byKey(const ValueKey('session-camera-entry'));
final _list = find.byKey(const ValueKey('camera-picker-list'));

class _Env {
  _Env(this.session, this.camera);

  final MockRemoteSession session;
  final FakeCameraSession camera;
}

Future<_Env> _pump(
  WidgetTester tester, {
  FakeCameraSession? camera,
  Size size = kPhone,
  Brightness brightness = Brightness.light,
  String language = 'en',
}) async {
  final session = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 'cam-1',
    peerId: 'office-pc',
    peerName: 'Office PC',
    peerPlatform: DevicePlatform.windows,
  );
  addTearDown(session.close);
  final client = FakeCameraClient();
  final fake = client.sessions[(false, 'cam-1')] = camera ?? FakeCameraSession();
  await pumpMobileApp(
    tester,
    SessionPage(session: session, camera: client),
    size: size,
    prefs: MobilePrefs(),
    settings: AppSettings(
      serverAddress: kTestServer,
      theme: brightness == Brightness.dark ? ThemeSetting.dark : ThemeSetting.light,
      language: language == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
    ),
    settle: false,
  );
  await tester.pump(const Duration(milliseconds: 500));
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
  if (find.text('知道了').evaluate().isNotEmpty) {
    await tester.tap(find.text('知道了'));
    await tester.pump(const Duration(milliseconds: 300));
  }
  return _Env(session, fake);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _openMore(WidgetTester tester, {Finder? to}) async {
  await tester.tap(find.byIcon(Icons.more_horiz_rounded));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.dragUntilVisible(
    to ?? find.byIcon(Icons.keyboard_command_key_rounded).last,
    find.byType(ListView).first,
    const Offset(0, -80),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

/// Opens the camera page through the row of the options sheet.
Future<void> _openCameraPage(WidgetTester tester) async {
  await _openMore(tester, to: _row);
  await tester.tap(_row);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<_Env> _inPage(
  WidgetTester tester, {
  FakeCameraSession? camera,
  Size size = kPhone,
  Brightness brightness = Brightness.light,
  String language = 'en',
}) async {
  final env = await _pump(
    tester,
    camera: camera,
    size: size,
    brightness: brightness,
    language: language,
  );
  await _openCameraPage(tester);
  return env;
}

void main() {
  setUp(resetSessionCoach);

  group('the row of the options sheet', () {
    testWidgets('is not there while the other side cannot show a camera', (tester) async {
      await _pump(tester, camera: FakeCameraSession(null));
      await _openMore(tester);
      expect(_row, findsNothing);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('is there when it can, and says that the other side has to agree', (tester) async {
      await _pump(tester);
      await _openMore(tester, to: _row);
      expect(_row, findsOneWidget);
      expect(find.text(_entry), findsOneWidget);
      expect(
        find.text('Look at a camera of the other computer. They have to agree each time.'),
        findsOneWidget,
      );
    });

    testWidgets('comes once the capability becomes known', (tester) async {
      final env = await _pump(tester, camera: FakeCameraSession(null));
      env.camera.emit(const CameraViewState());
      await tester.pump();
      await tester.pump();
      await _openMore(tester, to: _row);
      expect(_row, findsOneWidget);
    });

    testWidgets('goes when a rule of the other side forbids the camera', (tester) async {
      final env = await _pump(tester);
      env.camera.ended(CameraFailure.policyDisabled);
      await tester.pump();
      await tester.pump();
      await _openMore(tester);
      expect(_row, findsNothing);
    });

    testWidgets('does not turn up as a permission anywhere', (tester) async {
      await _pump(tester);
      await _openMore(tester, to: _row);
      expect(find.text('Camera'), findsNothing);
    });
  });

  group('the page of the camera', () {
    testWidgets('opens on the cameras of the other computer, with what each offers', (
      tester,
    ) async {
      await _inPage(tester);
      expect(_list, findsOneWidget);
      expect(find.text('FaceTime HD Camera'), findsOneWidget);
      expect(find.text('USB Webcam'), findsOneWidget);
      expect(find.text('Up to 1280×720'), findsOneWidget);
      expect(find.text('Up to 1920×1080'), findsOneWidget);
      expect(find.textContaining('agree every time'), findsOneWidget);
      expect(find.textContaining('no sound'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-bar-name')), findsOneWidget);
      expect(find.text('Camera'), findsWidgets);
    });

    testWidgets('says that it asks, while it waits for the other side', (tester) async {
      final fake = FakeCameraSession()..listGate = Completer<void>();
      await _inPage(tester, camera: fake);
      expect(find.byKey(const ValueKey('camera-picker-loading')), findsOneWidget);
      fake.listGate!.complete();
      await _settle(tester);
      expect(_list, findsOneWidget);
    });

    testWidgets('says there is no camera when the list is empty', (tester) async {
      await _inPage(tester, camera: FakeCameraSession()..devices = const []);
      expect(find.byKey(const ValueKey('camera-picker-empty')), findsOneWidget);
      expect(find.text('No camera found'), findsOneWidget);
    });

    testWidgets('says the listing failed, and tries again', (tester) async {
      final fake = FakeCameraSession()..listError = const KdError('camera_failed');
      await _inPage(tester, camera: fake);
      expect(find.byKey(const ValueKey('camera-picker-error')), findsOneWidget);
      fake.listError = null;
      await tester.tap(find.byKey(const ValueKey('camera-picker-retry')));
      await _settle(tester);
      expect(_list, findsOneWidget);
    });

    testWidgets('says a rule forbids it when the listing is refused', (tester) async {
      final fake = FakeCameraSession()..listError = const KdError('camera_policy_disabled');
      await _inPage(tester, camera: fake);
      expect(find.byKey(const ValueKey('camera-picker-policy')), findsOneWidget);
      expect(find.textContaining('administrator rule'), findsOneWidget);
    });

    testWidgets('choosing a camera asks for it, and says what it waits for', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-2')));
      await _settle(tester);
      expect(env.camera.log, ['list', 'open 2']);
      expect(find.text('Waiting for Office PC to agree…'), findsOneWidget);
      expect(find.textContaining('30 seconds'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-bar-name')), findsOneWidget);
    });

    testWidgets('a request that cannot be sent is said, and the list stays', (tester) async {
      final fake = FakeCameraSession()..openError = const KdError('camera_unavailable');
      await _inPage(tester, camera: fake);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      expect(find.text('The request to see the camera could not be sent.'), findsOneWidget);
    });

    testWidgets('the request can be cancelled', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-cancel')));
      await _settle(tester);
      expect(env.camera.log, contains('close'));
    });

    testWidgets('shows the progress of opening, then of the first picture, then the picture', (
      tester,
    ) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      env.camera.starting();
      await _settle(tester);
      expect(find.text('Opening the camera…'), findsOneWidget);
      env.camera.viewing(texture: null);
      await _settle(tester);
      expect(find.text('Waiting for the first picture…'), findsOneWidget);
      env.camera.viewing();
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-picture')), findsOneWidget);
      expect(find.text('Office PC  ·  1280×720'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-close')), findsOneWidget);
    });

    testWidgets('closing the camera says it is closed, and offers a choice again', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      env.camera.viewing();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-close')));
      await _settle(tester);
      expect(_list, findsOneWidget);
    });

    testWidgets('switching shows the list over the picture, and asks for the other camera', (
      tester,
    ) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      env.camera.viewing();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-switch')));
      await _settle(tester);
      expect(_list, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-device-2')));
      await _settle(tester);
      expect(env.camera.log.last, 'switch 2');
    });

    testWidgets('switching can be given up, and the picture is still there', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      env.camera.viewing();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-switch')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-picker-cancel')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-picture')), findsOneWidget);
    });

    testWidgets('going back closes the camera and returns to the session', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      env.camera.viewing();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-back')));
      // The page leaves with the transition of the route.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(env.camera.log.last, 'close');
      expect(find.byKey(const ValueKey('camera-bar-name')), findsNothing);
      // The session is as it was.
      expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
      expect(env.session.currentState.isClosed, isFalse);
    });

    testWidgets('the session ending leaves only the way back', (tester) async {
      final env = await _inPage(tester);
      env.session.mockEndSession('remote');
      await _settle(tester);
      expect(find.text('The connection ended'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-back-to-session')), findsOneWidget);
    });
  });

  group('why a request or a picture ended', () {
    final cases = <(CameraFailure, String, String)>[
      (CameraFailure.denied, 'They declined', 'Office PC did not agree'),
      (
        CameraFailure.permissionDenied,
        'KubeDesk has no camera access there',
        'Privacy & Security > Camera',
      ),
      (CameraFailure.busy, 'The camera is used by another program', 'video call'),
      (CameraFailure.revoked, 'They turned the camera off', 'closed the camera on their computer'),
      (CameraFailure.notFound, 'Camera not found', 'unplugged'),
      (CameraFailure.policyDisabled, 'Cameras are off by policy', 'administrator rule'),
      (CameraFailure.timeout, 'No answer', 'did not answer in time'),
      (CameraFailure.unavailable, 'The camera cannot be seen right now', 'does not support'),
      (CameraFailure.failed, 'The camera did not work', 'try again'),
    ];
    for (final (failure, title, part) in cases) {
      testWidgets('${failure.code} says so', (tester) async {
        final env = await _inPage(tester);
        await tester.tap(find.byKey(const ValueKey('camera-device-1')));
        await _settle(tester);
        env.camera.ended(failure);
        await _settle(tester);
        expect(find.text(title), findsOneWidget);
        expect(find.textContaining(part), findsOneWidget);
        expect(find.textContaining(failure.code), findsNothing);
      });
    }

    testWidgets('a camera that was busy can be asked for again', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-2')));
      await _settle(tester);
      env.camera.ended(CameraFailure.busy, 2);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-ask-again')));
      await _settle(tester);
      expect(env.camera.log.last, 'open 2');
    });

    testWidgets('a camera that is gone only offers another one', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      env.camera.ended(CameraFailure.notFound);
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-ask-again')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('camera-choose')));
      await _settle(tester);
      expect(_list, findsOneWidget);
    });

    testWidgets('a rule that forbids it offers nothing but the way back', (tester) async {
      final env = await _inPage(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      env.camera.ended(CameraFailure.policyDisabled);
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-choose')), findsNothing);
      expect(find.byKey(const ValueKey('camera-back-to-session')), findsOneWidget);
    });
  });

  group('layout and language', () {
    final states = <String, void Function(FakeCameraSession)>{
      'waiting': (c) => c.awaiting(),
      'starting': (c) => c.starting(),
      'viewing': (c) => c.viewing(),
      'no picture': (c) => c.viewing(texture: null),
      'denied': (c) => c.ended(CameraFailure.denied),
      'permission': (c) => c.ended(CameraFailure.permissionDenied),
      'busy': (c) => c.ended(CameraFailure.busy),
      'revoked': (c) => c.ended(CameraFailure.revoked),
      'policy': (c) => c.ended(CameraFailure.policyDisabled),
    };
    for (final (size, sizeName) in [(kSmallPhone, '320x640'), (const Size(320, 568), '320x568')]) {
      for (final (brightness, language) in [
        (Brightness.light, 'zh'),
        (Brightness.dark, 'en'),
      ]) {
        testWidgets('every state fits $sizeName, ${brightness.name}, $language', (tester) async {
          final env = await _inPage(
            tester,
            size: size,
            brightness: brightness,
            language: language,
          );
          expect(tester.takeException(), isNull, reason: 'list');
          await tester.tap(find.byKey(const ValueKey('camera-device-1')));
          await _settle(tester);
          for (final MapEntry(key: name, value: apply) in states.entries) {
            apply(env.camera);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: name);
          }
        });
      }
    }

    testWidgets('the words come in Chinese', (tester) async {
      final env = await _inPage(tester, language: 'zh');
      expect(find.text('最高 1280×720'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      expect(find.text('等待 Office PC 同意…'), findsOneWidget);
      env.camera.ended(CameraFailure.permissionDenied);
      await _settle(tester);
      expect(find.text('对方没有给 KubeDesk 摄像头权限'), findsOneWidget);
    });
  });
}
