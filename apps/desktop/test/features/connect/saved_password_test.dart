import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_cards.dart';
import 'package:kubedesk_desktop/features/connect/connect_dialogs.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/connect/saved_password.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '../account/_card_harness.dart';
import '../home/_connect_harness.dart' show createConnectEnv;
import '../home/_harness.dart';
import '../home/_recent_helpers.dart';

/// A mock whose "other side" can be made to wait for its user, and that
/// remembers what it was asked.
class _Client extends SpyClient {
  _Client({super.options});

  /// Every request that reached the core, in order.
  final List<ConnectRequest> asked = [];

  /// The requests the interface asked to cancel.
  final List<ConnectRequest> cancelled = [];

  /// While set, a request that has no password (and no saved one) waits here
  /// as if the person at the other device had not answered yet.
  Completer<void>? approval;

  /// Makes requests that carry a password wait as well.
  bool holdPasswordToo = false;

  /// The session the waiting request ended up with once [approval] was done.
  RemoteSession? delivered;

  /// Makes the next [forgetPassword] fail.
  KdError? forgetFailure;

  @override
  Future<void> forgetPassword(String peerId) async {
    final failure = forgetFailure;
    if (failure != null) throw failure;
    return super.forgetPassword(peerId);
  }

  @override
  Future<RemoteSession> connect(ConnectRequest request, {String viewerName = 'You'}) async {
    asked.add(request);
    final gate = approval;
    if (gate != null &&
        (request.password == null || holdPasswordToo) &&
        !await hasSavedPassword(request.peerId)) {
      request.onStage?.call(SessionStateKind.waitingApproval);
      await gate.future;
      return delivered = await super.connect(request, viewerName: viewerName);
    }
    return super.connect(request, viewerName: viewerName);
  }

  @override
  ClientAttempt<RemoteSession> beginConnect(ConnectRequest request) {
    final attempt = super.beginConnect(request);
    return ClientAttempt(attempt.result, () {
      cancelled.add(request);
      return attempt.cancel();
    });
  }
}

/// The client of a test and the connection it starts with [_go].
class _Run extends _Client {
  _Run({super.options});

  ConnectRequest request = const ConnectRequest(peerId: 'office-pc');
}

Future<_Run> _pump(
  WidgetTester tester,
  String peerId, {
  String? password,
  bool waitForApproval = false,
  bool zh = false,
}) async {
  final env = await createEnv(tester, createClient: (options) => _Run(options: options));
  final client = env.client as _Run;
  client.request = ConnectRequest(peerId: peerId, password: password);
  if (zh) await setLanguage(tester, env, LanguageSetting.zh);
  if (waitForApproval) client.approval = Completer<void>();
  if (password != null) client.holdPasswordToo = true;
  await pumpApp(tester, const HomePage());
  return client;
}

Future<void> _go(WidgetTester tester) async {
  final client = KubeDeskClient.instance as _Run;
  unawaited(ConnectFlow.run(tester.element(find.byType(HomePage)), client.request));
  await settle(tester);
}

Future<void> _type(WidgetTester tester, String password, {bool remember = false}) async {
  await tester.enterText(_inDialog(find.byType(TextField)), password);
  await tester.pump();
  if (remember) {
    await tester.tap(find.byKey(const ValueKey('remember-password')));
    await tester.pump();
  }
  await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
  await settle(tester);
}

/// [finder] inside the password box.
Finder _inDialog(Finder finder) =>
    find.descendant(of: find.byType(ConnectPasswordCard), matching: finder);

Finder get _usePassword => find.byKey(const ValueKey('use-password'));

void main() {
  group('switching to a password while waiting', () {
    testWidgets('withdraws the request, asks for the password, then connects with it', (
      tester,
    ) async {
      final client = await _pump(tester, 'office-pc', waitForApproval: true);
      await _go(tester);
      expect(
        find.text('Waiting for office-pc to accept. Ask them to click Allow.'),
        findsOneWidget,
      );
      expect(find.text('Use a password instead'), findsOneWidget);
      // Escape and "Cancel" stay the way out; the new button does not take the focus.
      expect(find.widgetWithText(OutlinedButton, 'Cancel'), findsOneWidget);

      await tester.tap(_usePassword);
      await settle(tester);
      // The sentence of the loading screen folds away as the card comes in.
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(ConnectingDialog), findsNothing);
      expect(find.text('Connecting to office-pc'), findsNothing);
      expect(find.text('Password required'), findsOneWidget);
      expect(client.cancelled, hasLength(1));
      expect(client.asked, hasLength(1));
      expect(ConnectFlow.running.value, isTrue);

      await _type(tester, MockKubeDeskClient.peerPassword);
      expect(client.asked, hasLength(2));
      expect(client.asked.last.password, MockKubeDeskClient.peerPassword);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
      expect(ConnectFlow.running.value, isFalse);

      // The other side answers the withdrawn request late: its session is
      // closed again.
      client.approval!.complete();
      await settle(tester);
      expect(client.delivered, isNotNull);
      expect(client.delivered!.currentState.isClosed, isTrue);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
    });

    testWidgets('cancelling the password box returns to the page and asks nothing more', (
      tester,
    ) async {
      final client = await _pump(tester, 'office-pc', waitForApproval: true);
      await _go(tester);
      await tester.tap(_usePassword);
      await settle(tester);
      expect(find.text('Password required'), findsOneWidget);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await settle(tester);
      expect(find.text('Password required'), findsNothing);
      expect(find.text('Connecting to office-pc'), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);
      expect(client.asked, hasLength(1));
      expect(client.cancelled, hasLength(1));
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), isEmpty);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('is not offered when a password was already supplied', (tester) async {
      await _pump(
        tester,
        'office-pc',
        password: MockKubeDeskClient.peerPassword,
        waitForApproval: true,
      );
      await _go(tester);
      expect(
        find.text('Waiting for office-pc to accept. Ask them to click Allow.'),
        findsOneWidget,
      );
      expect(_usePassword, findsNothing);
    });

    testWidgets('texts in Chinese', (tester) async {
      await _pump(tester, 'office-pc', waitForApproval: true, zh: true);
      await _go(tester);
      expect(find.text('改用密码'), findsOneWidget);
      await tester.tap(_usePassword);
      await settle(tester);
      expect(find.text('记住这台设备的密码'), findsOneWidget);
      expect(find.text('只会记住固定密码，保存在本机'), findsOneWidget);
    });
  });

  group('remembering the password', () {
    testWidgets('the box starts unchecked and says what is kept', (tester) async {
      await _pump(tester, 'pw-1');
      await _go(tester);
      expect(find.text('Password required'), findsOneWidget);
      expect(find.text("Remember this device's password"), findsOneWidget);
      expect(
        find.text('Only a fixed password is remembered, and it stays on this device.'),
        findsOneWidget,
      );
      expect(tester.widget<Checkbox>(_inDialog(find.byType(Checkbox))).value, isFalse);

      await tester.tap(find.byKey(const ValueKey('remember-password')));
      await tester.pump();
      expect(tester.widget<Checkbox>(_inDialog(find.byType(Checkbox))).value, isTrue);
    });

    testWidgets('an address target gets no box, a device ID does', (tester) async {
      final client = await _pump(tester, 'pw.example.com:21118');
      await _go(tester);
      expect(find.text('Password required'), findsOneWidget);
      expect(find.byKey(const ValueKey('remember-password')), findsNothing);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await settle(tester);
      client.request = const ConnectRequest(peerId: 'pw-1');
      await _go(tester);
      expect(find.text('Password required'), findsOneWidget);
      expect(find.byKey(const ValueKey('remember-password')), findsOneWidget);
    });

    testWidgets('a ticked box goes into the request, and success says so', (tester) async {
      final client = await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, MockKubeDeskClient.peerPassword, remember: true);

      expect(client.asked.last.rememberPassword, isTrue);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
      expect(find.text('Remembered the password of Remote pw-1'), findsOneWidget);
      expect(await client.hasSavedPassword('pw-1'), isTrue);
    });

    testWidgets('an unticked box saves nothing and stays quiet', (tester) async {
      final client = await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, MockKubeDeskClient.peerPassword);

      expect(client.asked.last.rememberPassword, isFalse);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
      expect(find.textContaining('Remembered'), findsNothing);
      expect(await client.hasSavedPassword('pw-1'), isFalse);
    });

    testWidgets('a one-time password is not remembered, so nothing is announced', (tester) async {
      final client = await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, MockKubeDeskClient.peerOneTimePassword, remember: true);

      expect(client.asked.last.rememberPassword, isTrue);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
      expect(find.textContaining('Remembered'), findsNothing);
      expect(await client.hasSavedPassword('pw-1'), isFalse);
    });

    testWidgets('the same box is there when the first password was wrong', (tester) async {
      await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, 'nope');
      expect(find.text('Wrong password'), findsOneWidget);
      expect(find.byKey(const ValueKey('remember-password')), findsOneWidget);
      expect(tester.widget<Checkbox>(_inDialog(find.byType(Checkbox))).value, isFalse);
    });

    testWidgets('a saved password connects without asking', (tester) async {
      final client = await _pump(tester, 'pw-1');
      client.simulateSavedPassword('pw-1');
      await _go(tester);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
      expect(client.asked, hasLength(1));
      expect(client.asked.single.password, isNull);
    });
  });

  group('a saved password that stopped working', () {
    testWidgets('asks the other side to confirm instead and says so', (tester) async {
      final client = await _pump(tester, 'office-pc', waitForApproval: true);
      client.simulateSavedPassword('office-pc', valid: false);
      await _go(tester);

      expect(client.asked, hasLength(2));
      expect(client.asked.map((r) => r.password), [null, null]);
      expect(
        find.text('The saved password no longer works. Asking the other side to confirm instead.'),
        findsOneWidget,
      );
      expect(
        find.text('Waiting for office-pc to accept. Ask them to click Allow.'),
        findsOneWidget,
      );
      expect(await client.hasSavedPassword('office-pc'), isFalse);

      client.approval!.complete();
      await settle(tester);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
      expect(find.text('Could not connect'), findsNothing);
    });

    testWidgets('falls back to the password box with an explanation', (tester) async {
      final client = await _pump(tester, 'pw-1');
      client.simulateSavedPassword('pw-1', valid: false);
      await _go(tester);

      expect(client.asked, hasLength(2));
      expect(find.text('Password required'), findsOneWidget);
      expect(
        find.text('The saved password no longer works. Enter the password again to continue.'),
        findsOneWidget,
      );
      await _type(tester, MockKubeDeskClient.peerPassword);
      expect(client.mockSessions.where((s) => !s.currentState.isClosed), hasLength(1));
    });

    testWidgets('texts in Chinese', (tester) async {
      final client = await _pump(tester, 'office-pc', waitForApproval: true, zh: true);
      client.simulateSavedPassword('office-pc', valid: false);
      await _go(tester);
      expect(find.text('保存的密码已失效，已改为请对方确认'), findsOneWidget);
    });
  });

  group('forgetting a password', () {
    Future<void> openMenu(WidgetTester tester, String title, {String more = 'More actions'}) async {
      await openRecentMenu(tester, title, more: more);
      // The entry appears once the client has answered whether a password is saved.
      await settleMenu(tester);
    }

    testWidgets('the recent menu offers it only for a device with a saved password', (
      tester,
    ) async {
      final env = await createConnectEnv(tester);
      env.client.simulateSavedPassword('office-pc');
      await pumpRecents(tester);

      await openMenu(tester, 'Mac mini (living room)');
      expect(find.text('View only'), findsNothing);
      expect(find.text('Forget password'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await settleMenu(tester);

      await openMenu(tester, 'Office PC');
      expect(find.text('Forget password'), findsOneWidget);
    });

    testWidgets('asks once, forgets, and says so', (tester) async {
      final env = await createConnectEnv(tester);
      env.client.simulateSavedPassword('office-pc');
      await pumpRecents(tester);

      await openMenu(tester, 'Office PC');
      await tester.tap(find.text('Forget password'));
      await settleMenu(tester);
      expect(find.text('Forget the saved password of Office PC?'), findsOneWidget);
      expect(await env.client.hasSavedPassword('office-pc'), isTrue);

      await tester.tap(find.widgetWithText(FilledButton, 'Forget password'));
      await settleMenu(tester);
      expect(await env.client.hasSavedPassword('office-pc'), isFalse);
      expect(find.text('Password forgotten'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('backing out of the question keeps the password', (tester) async {
      final env = await createConnectEnv(tester);
      env.client.simulateSavedPassword('office-pc');
      await pumpRecents(tester);

      await openMenu(tester, 'Office PC');
      await tester.tap(find.text('Forget password'));
      await settleMenu(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await settleMenu(tester);
      expect(await env.client.hasSavedPassword('office-pc'), isTrue);
      expect(find.text('Password forgotten'), findsNothing);
    });

    testWidgets('my devices: the row menu offers to forget a saved password until it is gone', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.simulateSavedPassword('office-pc'),
      );
      final more = find.descendant(
        of: find.byKey(const ValueKey('office-pc')),
        matching: find.byKey(const ValueKey('device-more-office-pc')),
      );
      expect(more, findsOneWidget);

      await tester.tap(more);
      await settleCard(tester);
      await tester.tap(find.byKey(const ValueKey('menu-forget-password')));
      await settleCard(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Forget password'));
      await settleCard(tester);
      expect(await env.client.hasSavedPassword('office-pc'), isFalse);
      expect(find.text('Password forgotten'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.tap(more);
      await settleCard(tester);
      expect(find.byKey(const ValueKey('menu-forget-password')), findsNothing);
      expect(find.text('Remove from My devices'), findsOneWidget);
    });

    testWidgets('my devices: a password saved while the list is open shows in the row menu', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(tester);
      final more = find.byKey(const ValueKey('device-more-office-pc'));
      await tester.tap(more);
      await settleCard(tester);
      expect(find.byKey(const ValueKey('menu-forget-password')), findsNothing);
      await tester.tap(more);
      await settleCard(tester);

      env.client.simulateSavedPassword('office-pc');
      SavedPasswords.changed();
      await settleCard(tester);
      await tester.tap(more);
      await settleCard(tester);
      expect(find.byKey(const ValueKey('menu-forget-password')), findsOneWidget);
    });

    testWidgets('my devices: a device the account does not own keeps the plain button', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) {
          env.client.mockAccountDevices = const [
            AccountDevice(
              id: 'shared-pc',
              name: 'Shared PC',
              platform: 'windows',
              online: true,
              ownerId: 'someone-else',
            ),
          ];
          env.client.simulateSavedPassword('shared-pc');
        },
      );
      expect(find.byKey(const ValueKey('device-more-shared-pc')), findsNothing);
      expect(find.byKey(const ValueKey('saved-password-more')), findsOneWidget);
      expect(await env.client.hasSavedPassword('shared-pc'), isTrue);
    });

    testWidgets('address book: the entry menu offers it only with a saved password', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.simulateSavedPassword('office-pc'),
      );
      await tester.tap(find.text('Address books'));
      await settleCard(tester);

      final entry = find.byKey(const ValueKey('book-1/entry-1'));
      Future<void> openEntryMenu() async {
        await tester.tap(
          find.descendant(of: entry, matching: find.byTooltip('More actions')),
        );
        await settleCard(tester);
      }

      await openEntryMenu();
      expect(find.byKey(const ValueKey('menu-forget-password')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('menu-forget-password')));
      await settleCard(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Forget password'));
      await settleCard(tester);
      expect(await env.client.hasSavedPassword('office-pc'), isFalse);
      expect(find.text('Password forgotten'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await openEntryMenu();
      expect(find.byKey(const ValueKey('menu-forget-password')), findsNothing);
      expect(find.text('Edit'), findsOneWidget);
    });

    testWidgets('texts in Chinese', (tester) async {
      final env = await createConnectEnv(
        tester,
        settings: const AppSettings(
          serverAddress: 'https://example.com',
          language: LanguageSetting.zh,
        ),
      );
      env.client.simulateSavedPassword('office-pc');
      await pumpRecents(tester);

      await openMenu(tester, 'Office PC', more: '更多操作');
      await tester.tap(find.text('忘记密码'));
      await settleMenu(tester);
      expect(find.text('忘记 Office PC 的已保存密码？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '忘记密码'));
      await settleMenu(tester);
      expect(find.text('已忘记'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
