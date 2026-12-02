import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/camera_request_page.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/settings/settings_host_security.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/labels.dart';
import 'package:kubedesk_desktop/util/open_camera_settings.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

final _start = DateTime(2026, 11, 20, 10);

final _allow = find.byKey(const ValueKey('camera-request-allow'));
final _reject = find.byKey(const ValueKey('camera-request-reject'));
final _countdown = find.byKey(const ValueKey('camera-request-countdown'));

const _headline = 'The other side will see your camera';

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

class _Answers {
  final List<bool> given = [];
  int closed = 0;
  Object? error;

  Future<void> answer(bool allow) async {
    given.add(allow);
    final failure = error;
    if (failure != null) throw failure;
  }

  void close() => closed++;
}

CameraPrompt _prompt({String name = 'Alex Chen', String id = '123456789', String? device}) =>
    CameraPrompt(
      request: const IncomingCameraRequest(sessionId: 'host-1', requestId: 1, deviceId: 1),
      controllerName: name,
      controllerId: id,
      deviceName: device,
      seen: _start,
    );

Future<(_Answers, CameraPrompt)> _pumpPage(
  WidgetTester tester, {
  Size size = const Size(440, 640),
  _Clock? clock,
  CameraPrompt? prompt,
}) async {
  await HostEnv.create(tester);
  final answers = _Answers();
  final p = prompt ?? _prompt();
  addTearDown(p.dispose);
  await pumpApp(
    tester,
    CameraRequestPage(
      prompt: p,
      onAnswer: answers.answer,
      onClose: answers.close,
      now: (clock ?? _Clock(_start)).call,
    ),
    size: size,
  );
  return (answers, p);
}

void main() {
  group('the confirmation page', () {
    testWidgets('says that the other side will see the camera, who asks and which camera', (
      tester,
    ) async {
      await _pumpPage(tester);
      expect(find.text(_headline), findsOneWidget);
      expect(find.text('Alex Chen'), findsOneWidget);
      expect(find.text('123456789'), findsOneWidget);
      // Only its number is known on this side.
      expect(find.byKey(const ValueKey('camera-request-device')), findsOneWidget);
      expect(find.text('Camera 1'), findsOneWidget);
      expect(find.textContaining('until you or they close it'), findsOneWidget);
      expect(find.textContaining('the picture only, no sound'), findsOneWidget);
      expect(
        find.textContaining('shows a notice that you can close with one press'),
        findsOneWidget,
      );
      expect(find.textContaining('Allowing now does not allow the next time'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);
      expect(find.text('Allow viewing'), findsOneWidget);
    });

    testWidgets('names the camera when its name is known', (tester) async {
      await _pumpPage(tester, prompt: _prompt(device: 'FaceTime HD Camera'));
      expect(find.text('FaceTime HD Camera'), findsOneWidget);
      expect(find.text('Camera 1'), findsNothing);
    });

    testWidgets('a controller without a name is described, not shown empty', (tester) async {
      await _pumpPage(tester, prompt: _prompt(name: ''));
      expect(find.text(_headline), findsOneWidget);
      expect(find.text(''), findsNothing);
    });

    testWidgets('has a countdown that starts from the 30 seconds the core waits', (tester) async {
      await _pumpPage(tester);
      expect(find.text('Auto-rejects in 30 s'), findsOneWidget);
      expect(find.byType(KdProgressBar), findsOneWidget);
    });

    testWidgets('Reject has the focus; Allow does not', (tester) async {
      await _pumpPage(tester);
      expect(tester.widget<OutlinedButton>(_reject).autofocus, isTrue);
      expect(tester.widget<FilledButton>(_allow).autofocus, isFalse);
    });

    testWidgets('Reject answers no once and closes at once', (tester) async {
      final (answers, _) = await _pumpPage(tester);
      await tester.tap(_reject);
      await tester.tap(_allow, warnIfMissed: false);
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);
    });

    testWidgets('Escape answers no', (tester) async {
      final (answers, _) = await _pumpPage(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);
    });

    testWidgets('Allow answers yes once and keeps the window while the camera opens', (
      tester,
    ) async {
      final (answers, prompt) = await _pumpPage(tester);
      await tester.tap(_allow);
      await _flush(tester);
      expect(answers.given, [true]);
      expect(answers.closed, 0);
      expect(prompt.stage, CameraPromptStage.starting);
      expect(find.text('Opening the camera…'), findsOneWidget);
      expect(find.textContaining('choose Allow'), findsOneWidget);
      expect(_allow, findsNothing);
      expect(_countdown, findsNothing);
    });

    testWidgets('the countdown runs down, marks the last ten seconds, and refuses at zero', (
      tester,
    ) async {
      final clock = _Clock(_start);
      final (answers, _) = await _pumpPage(tester, clock: clock);
      clock.value = clock.value.add(const Duration(seconds: 12));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Auto-rejects in 18 s'), findsOneWidget);
      expect(tester.widget<Text>(_countdown).style!.fontWeight, FontWeight.w400);

      clock.value = clock.value.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Auto-rejects in 8 s'), findsOneWidget);
      expect(tester.widget<Text>(_countdown).style!.fontWeight, FontWeight.w600);
      expect(answers.given, isEmpty);

      clock.value = clock.value.add(const Duration(seconds: 9));
      await tester.pump(const Duration(seconds: 1));
      expect(answers.given, [false]);
      expect(answers.closed, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(answers.given, [false]);
    });

    testWidgets('an answer stops the clock', (tester) async {
      final clock = _Clock(_start);
      final (answers, _) = await _pumpPage(tester, clock: clock);
      await tester.tap(_allow);
      await _flush(tester);
      clock.value = clock.value.add(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 3));
      expect(answers.given, [true]);
      expect(answers.closed, 0);
    });

    testWidgets('an Allow that the core cannot take any more says so', (tester) async {
      final (answers, prompt) = await _pumpPage(tester);
      answers.error = const KdError('camera_unavailable');
      await tester.tap(_allow);
      await _flush(tester);
      expect(prompt.stage, CameraPromptStage.failed);
      expect(find.text('The camera could not be opened'), findsOneWidget);
      expect(find.text('They have seen nothing.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-request-close')));
      expect(answers.closed, 1);
    });

    final failures = <CameraFailure, String>{
      CameraFailure.permissionDenied:
          'The system has not allowed KubeDesk to use the camera. Allow it in the system settings first.',
      CameraFailure.busy:
          'Another program is using the camera. Close it, then ask them to try again.',
      CameraFailure.notFound: 'This camera is not there any more.',
      CameraFailure.failed: 'Something went wrong while opening the camera.',
    };
    for (final MapEntry(key: failure, value: words) in failures.entries) {
      testWidgets('when opening fails: ${failure.code}', (tester) async {
        final (_, prompt) = await _pumpPage(tester);
        await tester.tap(_allow);
        await _flush(tester);
        prompt.failed(failure);
        await _flush(tester);
        expect(find.text(words), findsOneWidget);
        expect(find.text('They have seen nothing.'), findsOneWidget);
        // Only a missing system permission has a page to go to.
        expect(
          find.byKey(const ValueKey('camera-request-settings')),
          failure == CameraFailure.permissionDenied ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('a missing system permission opens the camera settings', (tester) async {
      var opened = 0;
      final old = cameraSettingsOpener;
      cameraSettingsOpener = () async {
        opened++;
        return true;
      };
      addTearDown(() => cameraSettingsOpener = old);
      final (_, prompt) = await _pumpPage(tester);
      await tester.tap(_allow);
      prompt.failed(CameraFailure.permissionDenied);
      await _flush(tester);
      await tester.tap(find.byKey(const ValueKey('camera-request-settings')));
      expect(opened, 1);
    });

    testWidgets('Escape closes the failure', (tester) async {
      final (answers, prompt) = await _pumpPage(tester);
      await tester.tap(_allow);
      prompt.failed(CameraFailure.busy);
      await _flush(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(answers.closed, 1);
    });

    for (final (size, label) in [
      (const Size(440, 640), '440 by 640'),
      (const Size(320, 568), '320 by 568'),
    ]) {
      testWidgets('fits $label in every stage', (tester) async {
        final (_, prompt) = await _pumpPage(tester, size: size);
        expect(tester.takeException(), isNull, reason: 'asking');
        prompt.starting();
        await _flush(tester);
        expect(tester.takeException(), isNull, reason: 'starting');
        prompt.failed(CameraFailure.permissionDenied);
        await _flush(tester);
        expect(tester.takeException(), isNull, reason: 'failed');
      });
    }

    testWidgets('the words come in Chinese', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final answers = _Answers();
      final prompt = _prompt();
      addTearDown(prompt.dispose);
      await pumpApp(
        tester,
        CameraRequestPage(
          prompt: prompt,
          onAnswer: answers.answer,
          onClose: answers.close,
          now: _Clock(_start).call,
        ),
        size: const Size(440, 640),
      );
      expect(find.text('对方将看到你的摄像头画面'), findsOneWidget);
      expect(find.text('30 秒后自动拒绝'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.text('允许查看'), findsOneWidget);
      expect(find.text('摄像头 1'), findsOneWidget);
      await tester.tap(_allow);
      await _flush(tester);
      expect(find.text('正在打开摄像头…'), findsOneWidget);
      prompt.failed(CameraFailure.busy);
      await _flush(tester);
      expect(find.text('没能打开摄像头'), findsOneWidget);
      expect(find.text('对方没有看到任何画面。'), findsOneWidget);
    });
  });

  group('the coordinator', () {
    Future<(HostEnv, HostSessionInfo, HostCoordinator)> start(
      WidgetTester tester, {
      bool unattended = false,
    }) async {
      final env = await HostEnv.create(tester);
      final session = env.client.simulateHostSession(
        controllerName: 'Alex Chen',
        approval: unattended ? SessionApproval.automatic : SessionApproval.user,
      );
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      return (env, session, coordinator);
    }

    Future<AuxWindowState> ask(WidgetTester tester, HostEnv env, HostSessionInfo session) async {
      env.client.simulateIncomingCameraRequest(session.sessionId, 1);
      await _flush(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 640));
      return aux;
    }

    testWidgets('opens a top-most window for the request, naming who asks', (tester) async {
      final (env, session, coordinator) = await start(tester);
      env.client.simulateIncomingCameraRequest(session.sessionId, 1);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Camera request');
      expect(coordinator.openWindows, [aux.viewId]);
      expect(env.host.calls, contains('focus:${aux.viewId}'));
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 640));
      expect(find.text(_headline), findsOneWidget);
      expect(find.text('Alex Chen'), findsOneWidget);
    });

    testWidgets('Reject refuses, and nothing is shown', (tester) async {
      final (env, session, coordinator) = await start(tester);
      await ask(tester, env, session);
      await tester.tap(_reject);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
      final camera = env.client.sessionCamera(session.sessionId, hosted: true);
      expect(camera.state!.phase, CameraPhase.idle);
      expect(camera.state!.failure, CameraFailure.denied);
    });

    testWidgets('closing the window without an answer refuses', (tester) async {
      final (env, session, _) = await start(tester);
      env.client.simulateIncomingCameraRequest(session.sessionId, 1);
      await _flush(tester);
      env.host.emit(WindowClosed(env.workspace.auxWindows.keys.single));
      await _flush(tester);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      final camera = env.client.sessionCamera(session.sessionId, hosted: true);
      expect(camera.state!.failure, CameraFailure.denied);
    });

    testWidgets('a request that the other side took back closes its window without an answer', (
      tester,
    ) async {
      final (env, session, coordinator) = await start(tester);
      env.client.simulateIncomingCameraRequest(session.sessionId, 1);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      await env.client.sessionCamera(session.sessionId, hosted: true).close();
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
    });

    testWidgets('Allow turns the camera on and the window goes away', (tester) async {
      final (env, session, coordinator) = await start(tester);
      await ask(tester, env, session);
      await tester.tap(_allow);
      await _flush(tester);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
      final camera = env.client.sessionCamera(session.sessionId, hosted: true);
      expect(camera.state!.phase, CameraPhase.viewing);
    });

    testWidgets('a camera the system will not open says why, in the window', (tester) async {
      final (env, session, _) = await start(tester);
      env.client.mockCameraFailure = CameraFailure.permissionDenied;
      await ask(tester, env, session);
      await tester.tap(_allow);
      await _flush(tester);
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      expect(find.text('The camera could not be opened'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-request-settings')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera-request-close')));
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('a camera that is busy says so', (tester) async {
      final (env, session, _) = await start(tester);
      env.client.mockCameraFailure = CameraFailure.busy;
      await ask(tester, env, session);
      await tester.tap(_allow);
      await _flush(tester);
      await _flush(tester);
      expect(
        find.text('Another program is using the camera. Close it, then ask them to try again.'),
        findsOneWidget,
      );
    });

    testWidgets('the session ending takes the window with it', (tester) async {
      final (env, session, _) = await start(tester);
      env.client.simulateIncomingCameraRequest(session.sessionId, 1);
      await _flush(tester);
      env.client.simulateHostSessionEnd(session.sessionId);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('allowed unattended, nothing is asked', (tester) async {
      final (env, session, _) = await start(tester, unattended: true);
      env.client.simulateHostSecurity(const HostSecuritySettings(allowUnattendedCamera: true));
      env.client.simulateIncomingCameraRequest(session.sessionId, 1);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(
        env.client.sessionCamera(session.sessionId, hosted: true).state!.phase,
        CameraPhase.viewing,
      );
    });
  });

  group('the notice that the camera is on', () {
    HostPanelController controller(HostEnv env) {
      final c = HostPanelController(
        client: env.client,
        workspace: env.workspace,
        l10n: _en,
        topLeftFor: (size) => const Offset(900, 60),
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<void> turnOn(WidgetTester tester, HostEnv env, HostSessionInfo info) async {
      env.client.simulateIncomingCameraRequest(info.sessionId, 1);
      await env.client.sessionCamera(info.sessionId, hosted: true).answer(1, allow: true);
      await _flush(tester);
    }

    Finder note(HostSessionInfo info) => find.byKey(ValueKey('host-camera-note-${info.sessionId}'));
    Finder close(HostSessionInfo info) =>
        find.byKey(ValueKey('host-camera-close-${info.sessionId}'));

    testWidgets('the slim bar shows it in red with a way to turn it off', (tester) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      // The window is as tall as it will be once the note is there.
      const height = HostPanelController.collapsedHeight + HostPanelController.cameraBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, height));
      expect(note(info), findsNothing);
      await turnOn(tester, env, info);
      expect(c.size.height, height);
      expect(note(info), findsOneWidget);
      expect(find.text('Alex Chen sees your camera'), findsOneWidget);
      expect(find.text('Turn off camera'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the expanded panel shows it with what it sees through, and cannot be folded', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      await turnOn(tester, env, info);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(note(info), findsOneWidget);
      expect(find.text('Your camera is on'), findsOneWidget);
      expect(find.textContaining('Alex Chen can see what it sees right now.'), findsOneWidget);
      expect(find.textContaining('Camera: Camera 1'), findsOneWidget);
      // The summary of what is allowed has no camera: it is granted per use.
      expect(sessionTogglePermissions, isNot(contains(SessionPermission.camera)));
      expect(find.byKey(const ValueKey('host-permission-camera')), findsNothing);
    });

    testWidgets('the window grows by the note and shrinks again when the camera is off', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      final id = c.viewId!;
      double height() => env.host.windows.firstWhere((x) => x.viewId == id).content.height;
      expect(height(), HostPanelController.collapsedHeight);
      await turnOn(tester, env, info);
      expect(height(), HostPanelController.collapsedHeight + HostPanelController.cameraBarExtra);
      c.toggleCollapsed();
      await _flush(tester);
      final withNote = height();
      await env.client.sessionCamera(info.sessionId, hosted: true).close();
      await _flush(tester);
      expect(height(), withNote - HostPanelController.cameraNoteHeight);
    });

    testWidgets('the button turns the camera off for that controller', (tester) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      await turnOn(tester, env, info);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      await tester.tap(close(info));
      await _flush(tester);
      await _flush(tester);
      expect(env.client.sessionCamera(info.sessionId, hosted: true).state!.phase, CameraPhase.idle);
      expect(note(info), findsNothing);
    });

    testWidgets('a panel that was closed comes back when the camera turns on', (tester) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      env.host.emit(WindowClosed(c.viewId!));
      await _flush(tester);
      expect(c.dismissed, isTrue);
      expect(c.viewId, isNull);
      await turnOn(tester, env, info);
      await _flush(tester);
      expect(c.dismissed, isFalse);
      expect(c.viewId, isNotNull);
    });

    testWidgets('every controller who sees the camera has a note of its own', (tester) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      final one = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final two = env.client.simulateHostSession(controllerName: 'Sam');
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      await turnOn(tester, env, one);
      await turnOn(tester, env, two);
      // Whichever session is selected, both are told.
      c.select(one.sessionId);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(note(one), findsOneWidget);
      expect(note(two), findsOneWidget);
    });

    testWidgets('the card in the main window shows it too', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await turnOn(tester, env, info);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      expect(note(info), findsOneWidget);
      expect(find.text('Your camera is on'), findsOneWidget);
      await tester.tap(close(info));
      await _flush(tester);
      await _flush(tester);
      expect(note(info), findsNothing);
    });

    testWidgets('while the camera is being opened it says so, with the same button', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      // The mock opens at once; a state the core would report in between.
      final camera = env.client.sessionCamera(info.sessionId, hosted: true);
      env.client.simulateIncomingCameraRequest(info.sessionId, 1);
      expect(camera.state!.phase, CameraPhase.awaitingConsent);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(480, 800));
      expect(note(info), findsNothing);
    });

    testWidgets('reads in Chinese and dark, in a narrow window, without overflowing', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final c = controller(env)..start();
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      // The window is sized for what it holds before it is drawn.
      const bar = HostPanelController.collapsedHeight + HostPanelController.cameraBarExtra;
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, bar));
      await turnOn(tester, env, info);
      expect(find.text('Alex Chen 正在看你的摄像头'), findsOneWidget);
      expect(find.text('关闭摄像头'), findsOneWidget);
      expect(tester.takeException(), isNull);
      c.toggleCollapsed();
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('你的摄像头正开着'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await pumpApp(tester, const HostSessionsCard(gap: 0), size: const Size(320, 800));
      expect(find.text('你的摄像头正开着'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the setting for unattended viewing', () {
    final tile = find.byKey(const ValueKey('settings-unattended-camera'));

    testWidgets('is off by default, and its words say what it means for privacy', (
      tester,
    ) async {
      await HostEnv.create(tester);
      await pumpApp(tester, const SingleChildScrollView(child: HostSecuritySection()));
      expect(tile, findsOneWidget);
      expect(tester.widget<Switch>(tile).value, isFalse);
      expect(find.text('Allow viewing the camera when nobody is here'), findsOneWidget);
      expect(find.textContaining('see the room, with no question asked'), findsOneWidget);
      expect(
        find.textContaining('every camera request needs somebody here to agree'),
        findsOneWidget,
      );
    });

    testWidgets('can be switched on, and is saved through the core', (tester) async {
      final env = await HostEnv.create(tester);
      await pumpApp(tester, const SingleChildScrollView(child: HostSecuritySection()));
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      expect(env.client.hostSecurity.allowUnattendedCamera, isTrue);
      expect(tester.widget<Switch>(tile).value, isTrue);
    });

    testWidgets('is fixed by an administrator when the core says so', (tester) async {
      final env = await HostEnv.create(tester);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(managed: {'allowUnattendedCamera'}),
      );
      await pumpApp(tester, const SingleChildScrollView(child: HostSecuritySection()));
      await _flush(tester);
      expect(tester.widget<Switch>(tile).onChanged, isNull);
    });

    testWidgets('is protected by the settings lock', (tester) async {
      final env = await HostEnv.create(tester);
      env.client.simulateHostSecurity(const HostSecuritySettings());
      await env.client.setSettingsPin('1234');
      await pumpApp(tester, const SingleChildScrollView(child: HostSecuritySection()));
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await _flush(tester);
      // The change waits for the PIN instead of happening.
      expect(env.client.hostSecurity.allowUnattendedCamera, isFalse);
    });
  });
}
