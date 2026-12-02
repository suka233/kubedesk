import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';

import '../home/_harness.dart';

/// The agreed warning. Each window names its own refusal button; the page splits it into a
/// title and a body, so these are the same words with the colon moved.
const _warningEn =
    'Scam warning: this device has never connected to your computer before. If someone claiming '
    'to be support staff, police, a bank or a platform asked you to install remote access '
    'software and read out your ID and password, this is almost certainly a scam. If you do not '
    'know them, choose Reject.';
const _warningZh =
    '防诈骗提醒：这是一台从没连过你电脑的设备。如果有人自称客服、警察、银行或平台工作人员，让你安装远程软件并报出 ID 和密码，这几乎一定是诈骗。不认识对方，请点"拒绝"。';

const _warning = ValueKey('host-scam-warning');
const _allow = ValueKey('host-allow');
const _reject = ValueKey('host-reject');

class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

Future<MockIncomingRequest> _pump(
  WidgetTester tester,
  TestEnv env, {
  required bool firstContact,
  VoidCallback? onClose,
  _Clock? clock,
  Size size = const Size(440, 810),
}) async {
  final request = env.client.simulateIncomingRequest(
    requireApproval: true,
    firstContact: firstContact,
  );
  if (clock != null) clock.value = request.expiresAt.subtract(const Duration(seconds: 30));
  await tester.pumpWidget(const SizedBox());
  await pumpApp(
    tester,
    IncomingRequestPage(
      request: request,
      onClose: onClose ?? () {},
      now: clock?.call ?? DateTime.now,
    ),
    size: size,
  );
  return request;
}

String _allowLabel(WidgetTester tester) =>
    tester.widget<Text>(find.descendant(of: find.byKey(_allow), matching: find.byType(Text))).data!;

bool _allowEnabled(WidgetTester tester) => tester.widget<FilledButton>(find.byKey(_allow)).enabled;

bool _rejectEnabled(WidgetTester tester) =>
    tester.widget<OutlinedButton>(find.byKey(_reject)).enabled;

void main() {
  group('a controller seen before', () {
    testWidgets('looks and works as it always did', (tester) async {
      final env = await createEnv(tester);
      var closed = 0;
      final request = await _pump(
        tester,
        env,
        firstContact: false,
        onClose: () => closed++,
        size: const Size(440, 660),
      );
      expect(request.firstContact, isFalse);
      expect(find.byKey(_warning), findsNothing);
      expect(find.text('Scam warning'), findsNothing);
      expect(_allowLabel(tester), 'Allow');
      expect(_allowEnabled(tester), isTrue);

      await tester.tap(find.byKey(_allow));
      await tester.pump();
      expect(request.approved, isTrue);
      expect(closed, 1);
    });

    testWidgets('does not lock Allow however long the page stays', (tester) async {
      final env = await createEnv(tester);
      await _pump(tester, env, firstContact: false, size: const Size(440, 660));
      await tester.pump(const Duration(seconds: 3));
      expect(_allowLabel(tester), 'Allow');
      expect(_allowEnabled(tester), isTrue);
    });
  });

  group('a controller never seen before', () {
    testWidgets('shows the warning above everything else, in the agreed words', (tester) async {
      final env = await createEnv(tester);
      final request = await _pump(tester, env, firstContact: true);
      expect(request.firstContact, isTrue);

      final warning = find.byKey(_warning);
      expect(warning, findsOneWidget);
      expect(find.text('Scam warning'), findsOneWidget);
      // Title and body are the native window's text, split at the colon.
      final body = tester.widget<Text>(
        find.descendant(of: warning, matching: find.textContaining('has never connected')),
      );
      expect('Scam warning: ${body.data!.replaceFirst('This', 'this')}', _warningEn);

      final headline = find.text('Remote Laptop wants to control this computer');
      expect(
        tester.getTopLeft(warning).dy,
        lessThan(tester.getTopLeft(headline).dy),
        reason: 'the warning is the first thing in the window',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('says the same in Chinese', (tester) async {
      final env = await createEnv(tester);
      await env.settings.update((s) => s.copyWith(language: LanguageSetting.zh));
      await _pump(tester, env, firstContact: true);
      await tester.pump();

      final body = tester.widget<Text>(
        find.descendant(of: find.byKey(_warning), matching: find.textContaining('从没连过')),
      );
      expect('防诈骗提醒：${body.data!}', _warningZh);
      expect(_allowLabel(tester), '允许（5）');
      expect(tester.takeException(), isNull);
    });

    testWidgets('at 0 seconds Allow is locked and counts down, Reject works', (tester) async {
      final env = await createEnv(tester);
      await _pump(tester, env, firstContact: true);
      expect(_allowLabel(tester), 'Allow (5)');
      expect(_allowEnabled(tester), isFalse);
      expect(_rejectEnabled(tester), isTrue);
    });

    testWidgets('each second takes one off, and Allow stays dead until the fifth', (tester) async {
      final env = await createEnv(tester);
      var closed = 0;
      final request = await _pump(tester, env, firstContact: true, onClose: () => closed++);

      for (final (seconds, label) in [(1, 'Allow (4)'), (2, 'Allow (3)'), (3, 'Allow (2)')]) {
        await tester.pump(const Duration(seconds: 1));
        expect(_allowLabel(tester), label, reason: '$seconds s in');
        expect(_allowEnabled(tester), isFalse);
      }
      await tester.pump(const Duration(seconds: 1));
      expect(_allowLabel(tester), 'Allow (1)');
      expect(_allowEnabled(tester), isFalse);

      // A press during the lock does nothing.
      await tester.tap(find.byKey(_allow), warnIfMissed: false);
      await tester.pump();
      expect(request.approved, isNull);
      expect(closed, 0);
      expect(_rejectEnabled(tester), isTrue);
    });

    testWidgets('at 5 seconds Allow opens up and approves with the chosen permissions', (
      tester,
    ) async {
      final env = await createEnv(tester);
      var closed = 0;
      final request = await _pump(tester, env, firstContact: true, onClose: () => closed++);

      await tester.pump(const Duration(seconds: 5));
      expect(_allowLabel(tester), 'Allow');
      expect(_allowEnabled(tester), isTrue);
      // The warning stays on screen after the lock is gone.
      expect(find.byKey(_warning), findsOneWidget);

      await tester.tap(find.byKey(_allow));
      await tester.pump();
      expect(request.approved, isTrue);
      expect(request.granted, contains(Permission.view));
      expect(closed, 1);
      expect(env.client.currentHostSessions, hasLength(1));
    });

    testWidgets('Reject during the lock refuses at once', (tester) async {
      final env = await createEnv(tester);
      var closed = 0;
      final request = await _pump(tester, env, firstContact: true, onClose: () => closed++);
      await tester.pump(const Duration(seconds: 2));

      await tester.tap(find.byKey(_reject));
      await tester.pump();
      expect(request.approved, isFalse);
      expect(closed, 1);
      expect(env.client.currentHostSessions, isEmpty);
      // Nothing is left running.
      await tester.pump(const Duration(seconds: 10));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Escape refuses during the lock as well', (tester) async {
      final env = await createEnv(tester);
      final request = await _pump(tester, env, firstContact: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(request.approved, isFalse);
    });

    testWidgets('closing the page half way leaves no timer and no answer', (tester) async {
      final env = await createEnv(tester);
      final request = await _pump(tester, env, firstContact: true);
      await tester.pump(const Duration(seconds: 2));
      expect(_allowLabel(tester), 'Allow (3)');

      // The window goes away; the coordinator answers for it, the page does not.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
      expect(tester.takeException(), isNull);
      expect(request.approved, isNull);
    });

    testWidgets('a request that runs out while Allow is locked is refused', (tester) async {
      final env = await createEnv(tester);
      final clock = _Clock(DateTime.now());
      var closed = 0;
      final request = await _pump(
        tester,
        env,
        firstContact: true,
        clock: clock,
        onClose: () => closed++,
      );
      clock.value = request.expiresAt.add(const Duration(milliseconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(request.approved, isFalse);
      expect(closed, 1);
    });

    testWidgets('fits the window in dark and Chinese', (tester) async {
      final env = await createEnv(tester);
      await env.settings.update(
        (s) => s.copyWith(language: LanguageSetting.zh, theme: ThemeSetting.dark),
      );
      await _pump(tester, env, firstContact: true, size: const Size(440, 810));
      await tester.pump();
      expect(find.byKey(_warning), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('only the local switch matters: warnings off means no first contact', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await env.client.setHostSecurity(
        env.client.hostSecurity.copyWith(fraudWarnings: false),
      );
      final request = await _pump(tester, env, firstContact: true, size: const Size(440, 660));
      expect(request.firstContact, isFalse);
      expect(find.byKey(_warning), findsNothing);
      expect(_allowEnabled(tester), isTrue);
    });
  });

  group('the window that carries it', () {
    testWidgets('is taller for a first contact, so nothing is squeezed', (tester) async {
      final env = await createEnv(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await pumpApp(tester, const SizedBox());

      env.client.simulateIncomingRequest(requireApproval: true);
      await tester.pump();
      await tester.pump();
      final plain = env.host.windows.first.content.height;
      expect(plain, 660);

      env.client.simulateIncomingRequest(requireApproval: true, firstContact: true);
      await tester.pump();
      await tester.pump();
      final warned = env.host.windows.first.content.height;
      expect(warned, plain + HostCoordinator.scamWarningExtraHeight);
    });
  });
}
