import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/elevation_request_page.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

final _start = DateTime(2026, 11, 17, 10);

ElevationRequest _request({
  String id = 'r1',
  String peerName = 'Alex Chen',
  String peerId = '123456789',
  String fingerprint = 'AB12 CD34 EF56 7890 AB12 CD34 EF56 7890',
  DateTime? expiresAt,
}) => ElevationRequest(
  id: id,
  peerId: peerId,
  peerName: peerName,
  fingerprint: fingerprint,
  expiresAt: expiresAt ?? _start.add(const Duration(seconds: 60)),
);

/// A clock the test moves by hand.
class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

/// Records what the page reports.
class _Answers {
  final List<bool> given = [];
  int closed = 0;

  Future<void> answer(bool allow) async => given.add(allow);
  void close() => closed++;
}

Future<_Answers> _pumpPage(
  WidgetTester tester,
  ElevationRequest request, {
  Size size = const Size(440, 640),
  DateTime Function()? now,
}) async {
  final answers = _Answers();
  await pumpApp(
    tester,
    ElevationRequestPage(
      request: request,
      onAnswer: answers.answer,
      onClose: answers.close,
      now: now ?? _Clock(_start).call,
    ),
    size: size,
  );
  return answers;
}

Future<void> _advance(WidgetTester tester, _Clock clock, Duration by) async {
  clock.value = clock.value.add(by);
  await tester.pump(const Duration(seconds: 1));
}

/// Delivers stream events, then draws what they changed.
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

Future<void> _becomeAdministrator(WidgetTester tester, HostEnv env) async {
  final request = env.client.simulateElevationRequest();
  await env.client.answerElevation(request.id, allow: true);
  await _flush(tester);
  expect(env.client.hostElevationState.administrator, isTrue);
}

void main() {
  group('the confirmation page', () {
    testWidgets('says who asks, what allowing does and what it does not yet', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      await _pumpPage(tester, _request());

      expect(find.text('Alex Chen is asking for administrator access'), findsOneWidget);
      expect(find.text('123456789'), findsOneWidget);
      expect(find.text('AB12  CD34  EF56  7890'), findsNWidgets(2));
      // The three things to know: Windows asks too, what they can do, and the end.
      expect(
        find.textContaining('Windows asks you to confirm (UAC)'),
        findsOneWidget,
      );
      expect(
        find.text(
          'They will be able to operate administrator windows, UAC prompts and the lock screen.',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('goes back to normal automatically'),
        findsOneWidget,
      );
      expect(find.widgetWithText(OutlinedButton, 'Reject'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Allow'), findsOneWidget);
    });

    testWidgets('a controller without a name is described, not shown empty', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      await _pumpPage(tester, _request(peerName: ''));
      expect(find.textContaining('is asking for administrator access'), findsOneWidget);
      expect(find.text(' is asking for administrator access'), findsNothing);
    });

    testWidgets('Allow answers yes once and closes', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      final answers = await _pumpPage(tester, _request());
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Reject'), warnIfMissed: false);
      await _flush(tester);
      expect(answers.given, [true]);
      expect(answers.closed, 1);
    });

    testWidgets('Reject, and Escape, answer no; Reject has the focus', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      var answers = await _pumpPage(tester, _request());
      expect(
        tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Reject')).autofocus,
        isTrue,
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Reject'));
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);

      await tester.pumpWidget(const SizedBox());
      answers = await _pumpPage(tester, _request());
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);
    });

    testWidgets('Enter on the initial focus rejects, it never allows by accident', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      final answers = await _pumpPage(tester, _request());
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _flush(tester);
      expect(answers.given, [false]);
    });

    testWidgets('counts down once a second, with a bar that runs down', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      final clock = _Clock(_start);
      await _pumpPage(tester, _request(), now: clock.call);
      expect(find.text('Auto-rejects in 60 s'), findsOneWidget);
      expect(tester.widget<KdProgressBar>(find.byType(KdProgressBar)).value, 1.0);

      await _advance(tester, clock, const Duration(seconds: 15));
      expect(find.text('Auto-rejects in 45 s'), findsOneWidget);
      final bar = tester.widget<KdProgressBar>(find.byType(KdProgressBar));
      expect(bar.value, closeTo(0.75, 0.001));
      expect(bar.tone, KdTone.accent);

      await _advance(tester, clock, const Duration(seconds: 35));
      expect(find.text('Auto-rejects in 10 s'), findsOneWidget);
      expect(tester.widget<KdProgressBar>(find.byType(KdProgressBar)).tone, KdTone.warning);
    });

    testWidgets('at zero the request is rejected, once, and the page closes', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      final clock = _Clock(_start);
      final answers = await _pumpPage(
        tester,
        _request(expiresAt: _start.add(const Duration(seconds: 5))),
        now: clock.call,
      );
      await _advance(tester, clock, const Duration(seconds: 4));
      expect(answers.given, isEmpty);
      await _advance(tester, clock, const Duration(seconds: 1));
      await _flush(tester);
      expect(answers.given, [false]);
      expect(answers.closed, 1);
      // Nothing more happens, however long the page lingers.
      await _advance(tester, clock, const Duration(seconds: 30));
      expect(answers.given, [false]);
      expect(answers.closed, 1);
    });

    testWidgets('answering stops the clock and the buttons', (tester) async {
      await HostEnv.create(tester, options: HostEnv.portableWindows);
      final clock = _Clock(_start);
      final answers = await _pumpPage(
        tester,
        _request(expiresAt: _start.add(const Duration(seconds: 20))),
        now: clock.call,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await _flush(tester);
      await _advance(tester, clock, const Duration(seconds: 30));
      expect(answers.given, [true]);
      expect(answers.closed, 1);
    });

    for (final (name, size, dark, zh) in [
      ('480 wide, English, light', const Size(480, 640), false, false),
      ('440 by 560, Chinese, dark', const Size(440, 560), true, true),
      ('320 wide, English, dark', const Size(320, 600), true, false),
    ]) {
      testWidgets('does not overflow, $name', (tester) async {
        final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
        if (zh) {
          await env.settings.update((s) => s.copyWith(language: LanguageSetting.zh));
        }
        if (dark) await env.settings.update((s) => s.copyWith(theme: ThemeSetting.dark));
        await tester.pump();
        await _pumpPage(tester, _request(), size: size);
        expect(tester.takeException(), isNull);
        expect(find.byType(FilledButton), findsOneWidget);
      });
    }

    testWidgets('reads in Chinese', (tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      await env.useChineseAndDark(tester);
      await _pumpPage(tester, _request());
      expect(find.text('Alex Chen 请求管理员权限'), findsOneWidget);
      expect(find.textContaining('Windows 会弹出管理员确认（UAC）'), findsOneWidget);
      expect(find.text('对方将能操作管理员窗口、UAC 弹窗和锁屏界面。'), findsOneWidget);
      expect(find.textContaining('自动恢复为普通模式'), findsOneWidget);
      expect(find.text('60 秒后自动拒绝'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.text('允许'), findsOneWidget);
    });
  });

  group('the coordinator', () {
    Future<(HostEnv, HostCoordinator)> start(WidgetTester tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      return (env, coordinator);
    }

    testWidgets('opens a top-most window for a request, and Allow answers through it', (
      tester,
    ) async {
      final (env, coordinator) = await start(tester);
      final request = env.client.simulateElevationRequest(peerName: 'Alex Chen');
      await _flush(tester);

      expect(env.workspace.auxWindows, hasLength(1));
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Administrator access request');
      expect(coordinator.openWindows, [aux.viewId]);
      expect(env.host.calls, contains('focus:${aux.viewId}'));

      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 640));
      expect(find.text('Alex Chen is asking for administrator access'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await _flush(tester);

      // Allowing starts the switch; the window is gone.
      expect(env.client.hostElevationState.phase, ElevationPhase.administrator);
      expect(request.id, isNotEmpty);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.host.calls, contains('close:${aux.viewId}'));
      expect(coordinator.openWindows, isEmpty);
    });

    testWidgets('Reject answers no and the computer stays as it was', (tester) async {
      final (env, _) = await start(tester);
      env.client.simulateElevationRequest();
      await _flush(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 640));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Reject'));
      await _flush(tester);
      expect(env.client.hostElevationState.phase, ElevationPhase.available);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('closing the window without an answer rejects', (tester) async {
      final (env, _) = await start(tester);
      env.client.simulateElevationRequest();
      await _flush(tester);
      env.host.emit(WindowClosed(env.workspace.auxWindows.keys.single));
      await _flush(tester);
      expect(env.client.hostElevationState.phase, ElevationPhase.available);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('a request that lapsed closes its window without an answer', (tester) async {
      final (env, coordinator) = await start(tester);
      final request = env.client.simulateElevationRequest();
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      // The core gave up on it (the controller left, or time ran out).
      await env.client.answerElevation(request.id, allow: false);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
      expect(coordinator.openWindows, isEmpty);
    });

    testWidgets('an answer after the request lapsed is dropped without a word', (tester) async {
      final (env, _) = await start(tester);
      final request = env.client.simulateElevationRequest();
      await _flush(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpApp(tester, Builder(builder: aux.builder), size: const Size(440, 640));

      await env.client.answerElevation(request.id, allow: false);
      await tester.tap(find.widgetWithText(FilledButton, 'Allow'));
      await _flush(tester);

      expect(tester.takeException(), isNull);
      expect(env.workspace.auxWindows, isEmpty);
      expect(env.client.hostElevationState.phase, ElevationPhase.available);
    });

    testWidgets('a request that was waiting before the coordinator started gets a window', (
      tester,
    ) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      env.client.simulateElevationRequest();
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('a second request later gets a window of its own', (tester) async {
      final (env, _) = await start(tester);
      final first = env.client.simulateElevationRequest();
      await _flush(tester);
      await env.client.answerElevation(first.id, allow: false);
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);

      env.client.simulateElevationRequest(peerName: 'Sam');
      await _flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('a computer that cannot switch never opens one', (tester) async {
      final env = await HostEnv.create(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());
      await _flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });
  });

  group('administrator mode on the panel', () {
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

    testWidgets('the expanded panel says so and ends it with one press', (tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      final c = controller(env)..start();
      env.client.simulateHostSession(controllerName: 'Alex Chen');
      c.toggleCollapsed();
      await pumpApp(
        tester,
        HostPanelPage(controller: c),
        size: Size(420, c.size.height + HostPanelController.adminNoteHeight),
      );
      expect(find.byKey(const ValueKey('host-admin-note')), findsNothing);

      await _becomeAdministrator(tester, env);
      expect(find.byKey(const ValueKey('host-admin-note')), findsOneWidget);
      expect(find.text('Administrator mode'), findsOneWidget);
      expect(
        find.text('They can operate administrator windows, UAC prompts and the lock screen.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('host-admin-end')));
      await _flush(tester);
      expect(env.client.hostElevationState.administrator, isFalse);
      expect(find.byKey(const ValueKey('host-admin-note')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the slim bar has a line of its own with the button', (tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      final c = controller(env)..start();
      env.client.simulateHostSession(controllerName: 'Alex Chen');
      await pumpApp(
        tester,
        HostPanelPage(controller: c),
        size: const Size(
          420,
          HostPanelController.collapsedHeight + HostPanelController.adminBarExtra,
        ),
      );
      await _becomeAdministrator(tester, env);
      expect(find.byKey(const ValueKey('host-admin-note')), findsOneWidget);
      expect(find.text('Administrator mode'), findsOneWidget);
      expect(find.text('End administrator mode'), findsOneWidget);
      // The hint is in the tooltip, not on the slim line.
      expect(find.textContaining('lock screen'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('host-admin-end')));
      await _flush(tester);
      expect(find.byKey(const ValueKey('host-admin-note')), findsNothing);
    });

    testWidgets('the window grows by the note, and shrinks back', (tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      final c = controller(env)..start();
      env.client.simulateHostSession(controllerName: 'Alex Chen');
      await _flush(tester);
      final id = c.viewId!;
      expect(c.size.height, HostPanelController.collapsedHeight);

      await _becomeAdministrator(tester, env);
      expect(
        c.size.height,
        HostPanelController.collapsedHeight + HostPanelController.adminBarExtra,
      );
      expect(
        env.host.windows.firstWhere((w) => w.viewId == id).content.size,
        Size(HostPanelController.width, c.size.height),
      );

      c.toggleCollapsed();
      final expanded = c.size.height;
      await env.client.endElevation();
      await _flush(tester);
      expect(c.size.height, expanded - HostPanelController.adminNoteHeight);
    });

    testWidgets('a failure to end is told, and the button comes back', (tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      final c = controller(env)..start();
      env.client.simulateHostSession();
      await pumpApp(
        tester,
        HostPanelPage(controller: c),
        size: const Size(
          420,
          HostPanelController.collapsedHeight + HostPanelController.adminBarExtra,
        ),
      );
      await _becomeAdministrator(tester, env);
      env.client.failNextEndElevation = const KdError('failed', 'no');
      await tester.tap(find.byKey(const ValueKey('host-admin-end')));
      await _flush(tester);
      expect(find.text('Could not end administrator mode. Try again.'), findsOneWidget);
      expect(env.client.hostElevationState.administrator, isTrue);
      expect(
        tester.widget<TextButton>(find.byKey(const ValueKey('host-admin-end'))).onPressed,
        isNotNull,
      );
    });

    testWidgets('a computer in normal mode shows nothing', (tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      final c = controller(env)..start();
      env.client.simulateHostSession();
      await pumpApp(tester, HostPanelPage(controller: c), size: const Size(420, 60));
      expect(find.byKey(const ValueKey('host-admin-note')), findsNothing);
      // The mock host that cannot switch has no mode at all.
      final plain = await HostEnv.create(tester);
      expect(plain.client.hostElevationState.administrator, isFalse);
    });

    for (final (name, size, dark, zh, collapsed) in [
      ('expanded, 420 wide, English, light', 420.0, false, false, false),
      ('expanded, 420 wide, Chinese, dark', 420.0, true, true, false),
      ('slim, 420 wide, Chinese, light', 420.0, false, true, true),
      ('slim, 420 wide, English, dark', 420.0, true, false, true),
    ]) {
      testWidgets('does not overflow, $name', (tester) async {
        final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
        if (zh) await env.settings.update((s) => s.copyWith(language: LanguageSetting.zh));
        if (dark) await env.settings.update((s) => s.copyWith(theme: ThemeSetting.dark));
        final c = controller(env)..start();
        env.client.simulateHostSession(controllerName: 'Alex Chen');
        await _flush(tester);
        await _becomeAdministrator(tester, env);
        if (!collapsed) c.toggleCollapsed();
        await pumpApp(tester, HostPanelPage(controller: c), size: Size(size, c.size.height));
        await _flush(tester);
        expect(find.byKey(const ValueKey('host-admin-note')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('administrator mode on the sessions card', () {
    Future<HostEnv> pump(WidgetTester tester, {Size size = const Size(420, 900)}) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: size,
      );
      return env;
    }

    testWidgets('says so above the sessions and ends it', (tester) async {
      final env = await pump(tester);
      env.client.simulateHostSession(controllerName: 'Admin Console');
      await _flush(tester);
      expect(find.byKey(const ValueKey('host-admin-note')), findsNothing);

      await _becomeAdministrator(tester, env);
      expect(find.byKey(const ValueKey('host-admin-note')), findsOneWidget);
      expect(find.text('CONTROLLING THIS COMPUTER'), findsOneWidget);
      expect(find.text('Admin Console'), findsOneWidget);
      final noteTop = tester.getTopLeft(find.byKey(const ValueKey('host-admin-note'))).dy;
      expect(noteTop, lessThan(tester.getTopLeft(find.text('Admin Console')).dy));

      await tester.tap(find.byKey(const ValueKey('host-admin-end')));
      await _flush(tester);
      expect(find.byKey(const ValueKey('host-admin-note')), findsNothing);
      expect(find.text('Admin Console'), findsOneWidget);
    });

    testWidgets('stays, alone, while nobody is connected, so it can still be ended', (
      tester,
    ) async {
      final env = await pump(tester);
      expect(find.byType(KdCard), findsNothing);
      await _becomeAdministrator(tester, env);
      expect(find.byType(KdCard), findsOneWidget);
      expect(find.byKey(const ValueKey('host-admin-note')), findsOneWidget);
      expect(find.text('CONTROLLING THIS COMPUTER'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('host-admin-end')));
      await _flush(tester);
      expect(find.byType(KdCard), findsNothing);
      expect(tester.getSize(find.byType(HostSessionsCard)), Size.zero);
    });

    testWidgets('does not overflow in Chinese and dark at 320 wide', (tester) async {
      final env = await HostEnv.create(tester, options: HostEnv.portableWindows);
      await env.useChineseAndDark(tester);
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(320, 700),
      );
      env.client.simulateHostSession(controllerName: 'Admin Console');
      await _flush(tester);
      await _becomeAdministrator(tester, env);
      expect(find.text('管理员模式'), findsOneWidget);
      expect(find.text('结束管理员模式'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
