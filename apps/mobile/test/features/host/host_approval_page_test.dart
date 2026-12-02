import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/host/host_approval_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

import '../../support/harness.dart';

/// The agreed warning. The page splits it into a title and a body, so these are the same words
/// with the colon moved; the desktop window uses the same.
const _warningEn =
    'Scam warning: this device has never connected to your phone before. If someone claiming '
    'to be support staff, police, a bank or a platform asked you to install remote access '
    'software and read out your ID and password, this is almost certainly a scam. If you do not '
    'know them, choose Reject.';
const _warningZh =
    '防诈骗提醒：这是一台从没连过你手机的设备。如果有人自称客服、警察、银行或平台工作人员，让你安装远程软件并报出 ID 和密码，这几乎一定是诈骗。不认识对方，请点"拒绝"。';

const _page = ValueKey('host-approval-page');
const _warning = ValueKey('host-scam-warning');
const _allow = ValueKey('host-allow');
const _reject = ValueKey('host-reject');
const _toggle = ValueKey('host-permissions-toggle');
const _summary = ValueKey('host-permissions-summary');
const _countdown = ValueKey('host-countdown');

class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

class _Scene {
  _Scene(this.client, this.request, this.clock, this.closed);

  final MockKubeDeskClient client;
  final MockIncomingRequest request;
  final _Clock clock;

  /// How often the page said it was done.
  final List<int> closed;
}

/// Shows the page on a mock client for a request that arrived [firstContact] or not. The page
/// runs on its own clock, 30 seconds before the request expires.
Future<_Scene> _pump(
  WidgetTester tester, {
  bool firstContact = true,
  Set<Permission>? requested,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  Size size = kPhone,
  double textScale = 1,
}) async {
  final client = await pumpMobileApp(
    tester,
    const SizedBox.shrink(),
    settings: settings,
    size: size,
    textScale: textScale,
  );
  final request = client.simulateIncomingRequest(
    requireApproval: true,
    firstContact: firstContact,
    requested: requested,
  );
  final clock = _Clock(request.expiresAt.subtract(const Duration(seconds: 30)));
  final closed = <int>[];
  await tester.pumpWidget(
    KdApp(
      home: HostApprovalPage(
        request: request,
        onClose: () => closed.add(closed.length + 1),
        now: clock.call,
      ),
    ),
  );
  await tester.pump();
  return _Scene(client, request, clock, closed);
}

String _allowLabel(WidgetTester tester) =>
    tester.widget<Text>(find.descendant(of: find.byKey(_allow), matching: find.byType(Text))).data!;

bool _allowEnabled(WidgetTester tester) => tester.widget<FilledButton>(find.byKey(_allow)).enabled;

bool _rejectEnabled(WidgetTester tester) =>
    tester.widget<OutlinedButton>(find.byKey(_reject)).enabled;

/// Lets one second of the page's own timer go by.
Future<void> _second(WidgetTester tester, _Scene scene) async {
  scene.clock.value = scene.clock.value.add(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  group('a controller seen before', () {
    testWidgets('shows who is asking and what for, without the warning', (tester) async {
      final scene = await _pump(tester, firstContact: false);
      expect(scene.request.firstContact, isFalse);
      expect(find.byKey(_page), findsOneWidget);
      expect(find.byKey(_warning), findsNothing);
      expect(find.text('Scam warning'), findsNothing);
      expect(find.text('Remote Laptop wants to control this phone'), findsOneWidget);
      expect(find.text(scene.request.controllerId), findsOneWidget);
      expect(find.text('5be1  02a7  d94c  18f3'), findsOneWidget);
      expect(find.text('6a0e  c7b2  93d5  e841'), findsOneWidget);
      expect(find.text(scene.request.sas), findsOneWidget);
      expect(find.text('SECURITY CODE'), findsOneWidget);
      expect(find.textContaining('If it differs, reject the request'), findsOneWidget);
      expect(find.text('Auto-rejects in 30 s'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Allow is open at once and never locks', (tester) async {
      final scene = await _pump(tester, firstContact: false);
      expect(_allowLabel(tester), 'Allow');
      expect(_allowEnabled(tester), isTrue);
      await _second(tester, scene);
      await _second(tester, scene);
      expect(_allowLabel(tester), 'Allow');
      expect(_allowEnabled(tester), isTrue);
    });

    testWidgets('Allow lets the controller in with the default permissions', (tester) async {
      final scene = await _pump(tester, firstContact: false);
      await tester.tap(find.byKey(_allow));
      await tester.pump();
      expect(scene.request.approved, isTrue);
      expect(scene.request.granted, {
        Permission.view,
        Permission.input,
        Permission.clipboard,
        Permission.file,
      });
      expect(scene.closed, [1]);
    });

    testWidgets('Reject turns the controller away', (tester) async {
      final scene = await _pump(tester, firstContact: false);
      await tester.tap(find.byKey(_reject));
      await tester.pump();
      expect(scene.request.approved, isFalse);
      expect(scene.closed, [1]);
    });

    testWidgets('answering twice answers once', (tester) async {
      final scene = await _pump(tester, firstContact: false);
      await tester.tap(find.byKey(_reject));
      await tester.tap(find.byKey(_reject));
      await tester.pump();
      expect(scene.closed, [1]);
    });
  });

  group('a controller never seen before', () {
    testWidgets('shows the warning above everything else, in the agreed words', (tester) async {
      final scene = await _pump(tester);
      expect(scene.request.firstContact, isTrue);

      final warning = find.byKey(_warning);
      expect(warning, findsOneWidget);
      expect(find.text('Scam warning'), findsOneWidget);
      final body = tester.widget<Text>(
        find.descendant(of: warning, matching: find.textContaining('has never connected')),
      );
      expect('Scam warning: ${body.data!.replaceFirst('This', 'this')}', _warningEn);

      final headline = find.text('Remote Laptop wants to control this phone');
      expect(
        tester.getTopLeft(warning).dy,
        lessThan(tester.getTopLeft(headline).dy),
        reason: 'the warning is the first thing on the page',
      );
      expect(
        tester.getTopLeft(headline).dy,
        lessThan(tester.getTopLeft(find.text(scene.request.sas)).dy),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('says the same in Chinese', (tester) async {
      await _pump(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      final body = tester.widget<Text>(
        find.descendant(of: find.byKey(_warning), matching: find.textContaining('从没连过')),
      );
      expect('防诈骗提醒：${body.data!}', _warningZh);
      expect(find.text('Remote Laptop 请求控制这台手机'), findsOneWidget);
      expect(find.text('安全码'), findsOneWidget);
      expect(_allowLabel(tester), '允许（5）');
      expect(find.text('30 秒后自动拒绝'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('at 0 seconds Allow is locked and counts down, Reject works', (tester) async {
      await _pump(tester);
      expect(_allowLabel(tester), 'Allow (5)');
      expect(_allowEnabled(tester), isFalse);
      expect(_rejectEnabled(tester), isTrue);
    });

    testWidgets('counts 5, 4, 3, 2, 1 and a tap on the locked Allow does nothing', (tester) async {
      final scene = await _pump(tester);
      for (final left in [4, 3, 2, 1]) {
        await _second(tester, scene);
        expect(_allowLabel(tester), 'Allow ($left)');
        expect(_allowEnabled(tester), isFalse);
        await tester.tap(find.byKey(_allow), warnIfMissed: false);
        await tester.pump();
        expect(scene.request.approved, isNull);
        expect(scene.closed, isEmpty);
      }
    });

    testWidgets('after 5 seconds Allow opens, and lets the controller in', (tester) async {
      final scene = await _pump(tester);
      for (var i = 0; i < 5; i++) {
        await _second(tester, scene);
      }
      expect(_allowLabel(tester), 'Allow');
      expect(_allowEnabled(tester), isTrue);

      await tester.tap(find.byKey(_allow));
      await tester.pump();
      expect(scene.request.approved, isTrue);
      expect(scene.closed, [1]);
    });

    testWidgets('Reject works at every moment of the countdown', (tester) async {
      final scene = await _pump(tester);
      await _second(tester, scene);
      await _second(tester, scene);
      await tester.tap(find.byKey(_reject));
      await tester.pump();
      expect(scene.request.approved, isFalse);
      expect(scene.closed, [1]);
    });

    testWidgets('the wait starts again when the app comes back from the background', (
      tester,
    ) async {
      final scene = await _pump(tester);
      for (var i = 0; i < 5; i++) {
        await _second(tester, scene);
      }
      expect(_allowEnabled(tester), isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(_allowLabel(tester), 'Allow (5)');
      expect(_allowEnabled(tester), isFalse);
      expect(_rejectEnabled(tester), isTrue);

      for (var i = 0; i < 5; i++) {
        await _second(tester, scene);
      }
      expect(_allowEnabled(tester), isTrue);
    });

    testWidgets('a pop-up over the app (it only goes inactive) does not restart the wait', (
      tester,
    ) async {
      final scene = await _pump(tester);
      await _second(tester, scene);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(_allowLabel(tester), 'Allow (4)');
    });
  });

  group('the end of the request', () {
    testWidgets('running out answers "no" and closes the page', (tester) async {
      final scene = await _pump(tester);
      scene.clock.value = scene.request.expiresAt.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(scene.request.approved, isFalse);
      expect(scene.closed, [1]);
    });

    testWidgets('the countdown line and the bar follow the clock', (tester) async {
      final scene = await _pump(tester);
      expect(find.text('Auto-rejects in 30 s'), findsOneWidget);
      scene.clock.value = scene.request.expiresAt.subtract(const Duration(seconds: 9));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Auto-rejects in 9 s'), findsOneWidget);
      expect(
        tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
        0.3,
      );
    });

    testWidgets('a request the controller withdrew closes the page by itself', (tester) async {
      final scene = await _pump(tester);
      scene.request.simulateWithdrawal();
      await tester.pump();
      expect(scene.closed, [1]);
      // The page does not answer a request that is already over, and does not close twice.
      await _second(tester, scene);
      expect(scene.closed, [1]);
    });

    testWidgets('going back is a "no"', (tester) async {
      final client = await pumpMobileApp(tester, const SizedBox.shrink());
      final request = client.simulateIncomingRequest(requireApproval: true, firstContact: true);
      final closed = <int>[];
      await tester.pumpWidget(
        KdApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => HostApprovalPage(
                    request: request,
                    onClose: () {
                      closed.add(1);
                      Navigator.of(context).pop();
                    },
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(request.approved, isFalse);
      expect(closed, [1]);
      expect(find.byKey(_page), findsNothing);
    });
  });

  group('the permissions', () {
    testWidgets('are folded away, and the summary line says what is granted', (tester) async {
      await _pump(tester, firstContact: false);
      expect(find.byKey(const ValueKey('host-permissions-list')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(_summary)).data,
        'View screen · Keyboard and mouse · Clipboard · File transfer',
      );
    });

    testWidgets('open on a tap; viewing cannot be switched off, the others can', (tester) async {
      final scene = await _pump(tester, firstContact: false);
      await tester.ensureVisible(find.byKey(_toggle));
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('host-permissions-list')), findsOneWidget);
      expect(find.text('Required for every connection'), findsOneWidget);

      final view = find.descendant(
        of: find.byKey(const ValueKey('host-permission-view')),
        matching: find.byType(Switch),
      );
      expect(tester.widget<Switch>(view).onChanged, isNull);

      for (final permission in ['clipboard', 'file']) {
        final row = find.byKey(ValueKey('host-permission-$permission'));
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
      }
      await tester.pump();
      for (final (permission, on) in [
        ('view', true),
        ('input', true),
        ('clipboard', false),
        ('file', false),
      ]) {
        expect(
          tester
              .widget<Switch>(
                find.descendant(
                  of: find.byKey(ValueKey('host-permission-$permission')),
                  matching: find.byType(Switch),
                ),
              )
              .value,
          on,
          reason: permission,
        );
      }
      // Open, the switches say what the summary line says when it is folded.
      expect(find.byKey(_summary), findsNothing);
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('host-permissions-list')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(_summary)).data,
        'View screen · Keyboard and mouse',
      );

      await tester.tap(find.byKey(_allow));
      await tester.pump();
      expect(scene.request.granted, {Permission.view, Permission.input});
    });

    testWidgets('list only what the controller asked for, and viewing', (tester) async {
      await _pump(tester, firstContact: false, requested: const {Permission.terminal});
      expect(
        tester.widget<Text>(find.byKey(_summary)).data,
        'View screen',
        reason: 'the terminal is asked for but not among the defaults',
      );
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('host-permission-terminal')), findsOneWidget);
      expect(find.byKey(const ValueKey('host-permission-clipboard')), findsNothing);
    });
  });

  group('on a small phone', () {
    testWidgets('the warning and the security code are on screen before anything is scrolled', (
      tester,
    ) async {
      final scene = await _pump(tester, size: const Size(360, 700));
      final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(tester.getBottomLeft(find.byKey(_warning)).dy, lessThan(screen.height));
      expect(tester.getBottomLeft(find.text(scene.request.sas)).dy, lessThan(screen.height));
      expect(tester.getTopLeft(find.byKey(_allow)).dy, lessThan(screen.height));
      expect(tester.takeException(), isNull);
    });

    for (final language in [LanguageSetting.en, LanguageSetting.zh]) {
      testWidgets('320 x 640 at a large text size does not overflow (${language.name})', (
        tester,
      ) async {
        await _pump(
          tester,
          size: kSmallPhone,
          textScale: 1.5,
          settings: AppSettings(serverAddress: kTestServer, language: language),
        );
        expect(tester.takeException(), isNull);
        // The buttons stay on screen however long the page above them is.
        expect(tester.getBottomRight(find.byKey(_allow)).dy, lessThanOrEqualTo(640));
        expect(tester.getBottomRight(find.byKey(_reject)).dy, lessThanOrEqualTo(640));
        expect(find.byKey(_countdown), findsOneWidget);
      });
    }

    testWidgets('in landscape the buttons stay in reach and the page scrolls', (tester) async {
      final scene = await _pump(tester, size: kPhoneLandscape);
      expect(tester.takeException(), isNull);
      expect(tester.getBottomRight(find.byKey(_allow)).dy, lessThanOrEqualTo(390));
      expect(tester.getBottomRight(find.byKey(_reject)).dy, lessThanOrEqualTo(390));
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      // What the person has to read is reachable by scrolling.
      await tester.dragUntilVisible(
        find.text(scene.request.sas),
        find.byType(SingleChildScrollView),
        const Offset(0, -80),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a long name and a dark theme', (tester) async {
      final client = await pumpMobileApp(
        tester,
        const SizedBox.shrink(),
        settings: const AppSettings(serverAddress: kTestServer, theme: ThemeSetting.dark),
        size: kSmallPhone,
      );
      final request = client.simulateIncomingRequest(
        controllerName: 'A very long device name that goes on and on and on, far past three lines',
        requireApproval: true,
        firstContact: true,
      );
      await tester.pumpWidget(
        KdApp(
          home: HostApprovalPage(request: request, onClose: () {}),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('host-approval-headline')), findsOneWidget);
    });
  });
}
