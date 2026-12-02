import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/camera/camera_live.dart';
import 'package:kubedesk_desktop/features/camera/camera_page.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../session/_harness.dart';
import '_camera_fakes.dart';

const _sessionId = 'fake-1';
const _entry = 'View camera';

class _Env {
  _Env(this.client, this.camera, this.session, this.controls, [this.tab]);

  final TabState? tab;
  final FakeCameraClient client;
  final FakeCameraSession camera;
  final FakeRemoteSession session;
  final FakeWindowControls controls;
}

Future<_Env> _pumpSession(
  WidgetTester tester, {
  FakeCameraSession? camera,
  bool withClient = true,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final client = FakeCameraClient();
  final session = FakeRemoteSession();
  final fake = client.sessions[(false, _sessionId)] = camera ?? FakeCameraSession();
  final controls = FakeWindowControls();
  SessionViewState.of(session).toolbarPinned = true;
  await pumpSession(
    tester,
    SessionPage(session: session, camera: withClient ? client : null),
    size: size,
    controls: controls,
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
  return _Env(client, fake, session, controls);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _openPicker(WidgetTester tester) async {
  await chooseFromToolbarMore(tester, _entry);
  await _settle(tester);
}

/// A camera tab as the workspace holds it, around [CameraPage].
Future<_Env> _pumpPage(
  WidgetTester tester, {
  FakeCameraSession? camera,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  FakeRemoteSession? session,
}) async {
  final client = FakeCameraClient();
  final s = session ?? FakeRemoteSession();
  final fake = client.sessions[(false, _sessionId)] = camera ?? FakeCameraSession();
  final controls = FakeWindowControls();
  final tab = TabState(id: 'camera-$_sessionId', kind: TabKind.camera, session: s);
  await pumpSession(
    tester,
    CameraPage(
      session: s,
      client: client,
      pictureBuilder: (context, state) => ColoredBox(
        key: const ValueKey('test-picture'),
        color: Colors.teal,
        child: Center(child: Text('${state.width}x${state.height}')),
      ),
    ),
    size: size,
    controls: controls,
    tab: tab,
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
  return _Env(client, fake, s, controls, tab);
}

final _picker = find.byKey(const ValueKey('camera-picker-list'));

void main() {
  group('the entry in the "more" menu', () {
    testWidgets('is not there without a camera interface', (tester) async {
      await _pumpSession(tester, withClient: false);
      await openToolbarMore(tester);
      expect(find.text('Send Ctrl+Alt+Del'), findsOneWidget);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('is not there while the other side cannot show a camera', (tester) async {
      await _pumpSession(tester, camera: FakeCameraSession(null));
      await openToolbarMore(tester);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('is there when the other side supports it, and says what it does', (tester) async {
      await _pumpSession(tester);
      await openToolbarMore(tester);
      expect(find.text(_entry), findsOneWidget);
      final tip = tester.widget<Tooltip>(
        find.ancestor(of: find.text(_entry), matching: find.byType(Tooltip)).first,
      );
      expect(tip.message, 'Look at a camera of the other computer in a tab of its own.');
    });

    testWidgets('comes once the capability becomes known', (tester) async {
      final env = await _pumpSession(tester, camera: FakeCameraSession(null));
      env.camera.emit(const CameraViewState());
      await _settle(tester);
      await openToolbarMore(tester);
      expect(find.text(_entry), findsOneWidget);
    });

    testWidgets('goes when a rule of the other side forbids the camera', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.listError = const KdError('camera_policy_disabled');
      await _openPicker(tester);
      // The dialog says why; closing it, the entry is gone.
      expect(find.byKey(const ValueKey('camera-picker-policy')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-picker-cancel')));
      await _settle(tester);
      await openToolbarMore(tester);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('goes when the state says the policy forbids it', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.ended(CameraFailure.policyDisabled);
      await _settle(tester);
      await openToolbarMore(tester);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('goes when the session ends', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.end();
      await _settle(tester);
      await openToolbarMore(tester);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('does not put the camera among the permission switches', (tester) async {
      await _pumpSession(tester);
      await openToolbarMore(tester);
      expect(find.text('Camera'), findsNothing);
    });
  });

  group('the list of cameras', () {
    testWidgets('names the other computer, and lists what it has', (tester) async {
      await _pumpSession(tester);
      await _openPicker(tester);
      expect(find.text('Camera of Office PC'), findsOneWidget);
      expect(_picker, findsOneWidget);
      expect(find.text('FaceTime HD Camera'), findsOneWidget);
      expect(find.text('USB Webcam'), findsOneWidget);
      // The largest size each one offers.
      expect(find.text('Up to 1280×720'), findsOneWidget);
      expect(find.text('Up to 1920×1080'), findsOneWidget);
      // Consent and sound are said before anything is chosen.
      expect(find.textContaining('agree every time'), findsOneWidget);
      expect(find.textContaining('no sound'), findsOneWidget);
    });

    testWidgets('shows that it asks, while it waits for the other side', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.listGate = Completer<void>();
      await chooseFromToolbarMore(tester, _entry);
      expect(find.byKey(const ValueKey('camera-picker-loading')), findsOneWidget);
      env.camera.listGate!.complete();
      await _settle(tester);
      expect(_picker, findsOneWidget);
      expect(find.byKey(const ValueKey('camera-picker-loading')), findsNothing);
    });

    testWidgets('says there is no camera when the list is empty', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.devices = const [];
      await _openPicker(tester);
      expect(find.byKey(const ValueKey('camera-picker-empty')), findsOneWidget);
      expect(find.text('No camera found'), findsOneWidget);
    });

    testWidgets('says the listing failed, and tries again', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.listError = const KdError('camera_failed');
      await _openPicker(tester);
      expect(find.byKey(const ValueKey('camera-picker-error')), findsOneWidget);
      env.camera.listError = null;
      await tester.tap(find.byKey(const ValueKey('camera-picker-retry')));
      await _settle(tester);
      expect(_picker, findsOneWidget);
      expect(env.camera.log.where((e) => e == 'list').length, 2);
    });

    testWidgets('asks for the chosen camera and opens its tab', (tester) async {
      final env = await _pumpSession(tester);
      await _openPicker(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-2')));
      await _settle(tester);
      expect(env.camera.log, ['list', 'open 2']);
      expect(env.controls.cameraTabs.length, 1);
      // The tab says that it is a camera, and whose.
      expect(env.controls.cameraTabs.single.$1, env.session);
      expect(env.controls.cameraTabs.single.$2, 'Camera · Office PC');
      expect(_picker, findsNothing);
    });

    testWidgets('closing the tab closes the camera and nothing else', (tester) async {
      final env = await _pumpSession(tester);
      await _openPicker(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      await env.controls.cameraTabClosers.single();
      expect(env.camera.log.last, 'close');
      expect(env.session.log, isNot(contains('close')));
    });

    testWidgets('tells when the request cannot be sent, and opens no tab', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.openError = const KdError('camera_unavailable');
      await _openPicker(tester);
      await tester.tap(find.byKey(const ValueKey('camera-device-1')));
      await _settle(tester);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('The request to see the camera could not be sent.'),
        ),
        findsOneWidget,
      );
      expect(env.controls.cameraTabs, isEmpty);
    });

    testWidgets('can be closed without choosing', (tester) async {
      final env = await _pumpSession(tester);
      await _openPicker(tester);
      await tester.tap(find.byKey(const ValueKey('camera-picker-cancel')));
      await _settle(tester);
      expect(_picker, findsNothing);
      expect(env.camera.log, ['list']);
      expect(env.controls.cameraTabs, isEmpty);
    });

    testWidgets('while a camera is open the entry goes to its tab instead', (tester) async {
      final env = await _pumpSession(tester);
      env.camera.viewing();
      await _settle(tester);
      await chooseFromToolbarMore(tester, _entry);
      await _settle(tester);
      expect(_picker, findsNothing);
      expect(env.controls.cameraTabs.length, 1);
      expect(env.camera.log, isNot(contains('list')));
    });

    testWidgets('reads in Chinese', (tester) async {
      await _pumpSession(tester, locale: const Locale('zh'));
      await chooseFromToolbarMore(tester, '查看摄像头');
      await _settle(tester);
      expect(find.text('Office PC 的摄像头'), findsOneWidget);
      expect(find.text('最高 1280×720'), findsOneWidget);
    });
  });

  group('the camera tab', () {
    testWidgets('names the camera, the other computer and the picture size', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.viewing();
      await _settle(tester);
      await tester.pump();
      expect(find.byKey(const ValueKey('camera-picture')), findsOneWidget);
      expect(find.byKey(const ValueKey('test-picture')), findsOneWidget);
      expect(find.text('1280x720'), findsOneWidget);
      expect(find.text('Office PC  ·  1280×720'), findsOneWidget);
    });

    testWidgets('puts "Camera · name" on the tab', (tester) async {
      final env = await _pumpPage(tester);
      await tester.pump();
      expect(env.tab!.title, 'Camera · Office PC');
    });

    testWidgets('puts the title in Chinese when the language is', (tester) async {
      final env = await _pumpPage(tester, locale: const Locale('zh'));
      await tester.pump();
      expect(env.tab!.title, '摄像头 · Office PC');
    });

    testWidgets('closing asks the workspace to close the tab', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.viewing();
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-close')));
      await tester.pump();
      expect(env.controls.closedTabs, ['camera-$_sessionId']);
    });

    testWidgets('switching lists the cameras, marks the one shown and asks for another', (
      tester,
    ) async {
      final env = await _pumpPage(tester);
      // A camera was opened through the list, so its name is known.
      final live = CameraLive.forSession(env.session, client: env.client)!;
      await live.loadDevices();
      await live.open(cameraDevices[0]);
      env.camera.viewing();
      await _settle(tester);
      expect(find.text('FaceTime HD Camera'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-switch')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-switch-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-switch-2')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('camera-switch-1')),
          matching: find.byIcon(Icons.check_rounded),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('camera-switch-2')));
      await _settle(tester);
      expect(env.camera.log.last, 'switch 2');
      expect(find.text('Waiting for Office PC to agree…'), findsOneWidget);
    });

    testWidgets('has no switch where a rule forbids the camera', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.ended(CameraFailure.policyDisabled);
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-switch')), findsNothing);
    });
  });

  group('what the tab says while the request goes', () {
    testWidgets('sending the request', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.emit(const CameraViewState(deviceId: 1, phase: CameraPhase.requesting));
      await _settle(tester);
      expect(find.text('Sending the request…'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-cancel')), findsOneWidget);
    });

    testWidgets('waiting for the other side to agree, with a way to cancel', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.awaiting();
      await _settle(tester);
      expect(find.text('Waiting for Office PC to agree…'), findsOneWidget);
      expect(find.textContaining('30 seconds'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-cancel')));
      await tester.pump();
      expect(env.camera.log, contains('close'));
    });

    testWidgets('opening the camera, with the system question in mind', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.starting();
      await _settle(tester);
      expect(find.text('Opening the camera…'), findsOneWidget);
      expect(find.textContaining('whether KubeDesk may use the camera'), findsOneWidget);
    });

    testWidgets('waiting for the first picture', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.viewing(texture: null);
      await _settle(tester);
      expect(find.text('Waiting for the first picture…'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-picture')), findsNothing);
    });

    testWidgets('the picture, once there is a texture', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.viewing(texture: null);
      await _settle(tester);
      env.camera.viewing();
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-picture')), findsOneWidget);
    });

    testWidgets('closed on purpose: choose again', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.ended();
      await _settle(tester);
      expect(find.text('Camera closed'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-choose')), findsOneWidget);
    });

    testWidgets('the session ended: only closing the tab is left', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.viewing();
      await _settle(tester);
      env.session.emitState(
        const SessionState(SessionStateKind.closed, closeReason: 'remote'),
      );
      await _settle(tester);
      expect(find.text('The connection ended'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-picture')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('camera-close-tab')));
      await tester.pump();
      expect(env.controls.closedTabs, ['camera-$_sessionId']);
    });
  });

  group('why a request or a picture ended', () {
    // Failure, the title, and a part of the line under it.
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
        final env = await _pumpPage(tester);
        env.camera.ended(failure);
        await _settle(tester);
        expect(find.text(title), findsOneWidget);
        expect(find.textContaining(part), findsOneWidget);
        expect(find.byKey(ValueKey('camera-status-${failure.name}')), findsOneWidget);
        // The code itself is never shown.
        expect(find.textContaining(failure.code), findsNothing);
      });
    }

    testWidgets('a camera the system will not open can be asked for again', (tester) async {
      final env = await _pumpPage(tester);
      final live = CameraLive.forSession(env.session, client: env.client)!;
      await live.loadDevices();
      await live.open(cameraDevices[1]);
      env.camera.ended(CameraFailure.busy, 2);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-ask-again')));
      await _settle(tester);
      expect(env.camera.log.last, 'open 2');
      expect(find.text('Waiting for Office PC to agree…'), findsOneWidget);
    });

    testWidgets('a camera that is gone only offers another one', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.ended(CameraFailure.notFound);
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-ask-again')), findsNothing);
      expect(find.byKey(const ValueKey('camera-choose')), findsOneWidget);
    });

    testWidgets('a rule that forbids it offers nothing but closing the tab', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.ended(CameraFailure.policyDisabled);
      await _settle(tester);
      expect(find.byKey(const ValueKey('camera-ask-again')), findsNothing);
      expect(find.byKey(const ValueKey('camera-choose')), findsNothing);
      expect(find.byKey(const ValueKey('camera-close-tab')), findsOneWidget);
    });

    testWidgets('choosing another camera from the card asks for it', (tester) async {
      final env = await _pumpPage(tester);
      env.camera.ended(CameraFailure.revoked);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('camera-choose')));
      await _settle(tester);
      expect(_picker, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-device-2')));
      await _settle(tester);
      expect(env.camera.log.last, 'open 2');
    });
  });

  group('layout', () {
    final states = <String, void Function(FakeCameraSession)>{
      'requesting': (c) =>
          c.emit(const CameraViewState(deviceId: 1, phase: CameraPhase.requesting)),
      'waiting': (c) => c.awaiting(),
      'starting': (c) => c.starting(),
      'viewing': (c) => c.viewing(),
      'no picture': (c) => c.viewing(texture: null),
      'closed': (c) => c.ended(),
      'denied': (c) => c.ended(CameraFailure.denied),
      'permission': (c) => c.ended(CameraFailure.permissionDenied),
      'busy': (c) => c.ended(CameraFailure.busy),
      'revoked': (c) => c.ended(CameraFailure.revoked),
      'policy': (c) => c.ended(CameraFailure.policyDisabled),
    };
    final sizes = {
      'a desktop window of 480 wide': const Size(480, 640),
      'a phone-sized window of 320x568': const Size(320, 568),
    };
    for (final MapEntry(key: sizeName, value: size) in sizes.entries) {
      for (final (brightness, locale) in [
        (Brightness.light, const Locale('zh')),
        (Brightness.dark, const Locale('en')),
      ]) {
        testWidgets('every state fits in $sizeName, ${brightness.name}, ${locale.languageCode}', (
          tester,
        ) async {
          for (final MapEntry(key: name, value: apply) in states.entries) {
            final env = await _pumpPage(
              tester,
              size: size,
              brightness: brightness,
              locale: locale,
            );
            apply(env.camera);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: name);
          }
        });
      }
    }

    testWidgets('the list of cameras fits in 320x568', (tester) async {
      await _pumpSession(
        tester,
        size: const Size(320, 568),
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      await chooseFromToolbarMore(tester, '查看摄像头');
      await _settle(tester);
      expect(_picker, findsOneWidget);
    });
  });
}
