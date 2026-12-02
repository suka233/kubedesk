import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/address_book_page.dart';
import 'package:kubedesk_mobile/features/account/my_devices.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/features/connect/saved_password.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import '../account/_account_harness.dart';
import 'settle.dart';

/// A mock whose "other side" can be made to wait for its user, and that
/// remembers what it was asked.
class _Client extends AccountSpyClient {
  _Client({super.options});

  /// Every request that reached the core, in order.
  final List<ConnectRequest> requests = [];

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
    requests.add(request);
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

/// A page with one button that starts a connection.
class _Host extends StatelessWidget {
  const _Host(this.peerId, {this.password});

  final String peerId;
  final String? password;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FilledButton(
        onPressed: () =>
            unawaited(ConnectFlow.run(context, ConnectRequest(peerId: peerId, password: password))),
        child: const Text('go'),
      ),
    ),
  );
}

Future<_Client> _pump(
  WidgetTester tester,
  String peerId, {
  LanguageSetting language = LanguageSetting.en,
  Size size = kPhone,
  double textScale = 1,
  bool waitForApproval = false,
  String? password,
}) async {
  final client =
      await pumpMobileApp(
            tester,
            _Host(peerId, password: password),
            settings: AppSettings(serverAddress: kTestServer, language: language),
            size: size,
            textScale: textScale,
            createClient: (options) => _Client(options: options),
          )
          as _Client;
  if (waitForApproval) client.approval = Completer<void>();
  if (password != null) client.holdPasswordToo = true;
  return client;
}

Future<void> _go(WidgetTester tester) async {
  await tester.tap(find.text('go'));
  await settle(tester);
}

Future<void> _type(WidgetTester tester, String password, {bool remember = false}) async {
  await tester.enterText(find.byType(TextField), password);
  await tester.pump();
  if (remember) {
    await tester.tap(find.byKey(const ValueKey('remember-password')));
    await tester.pump();
  }
  await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
  await settle(tester);
}

Future<void> _open(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await settle(tester);
}

void main() {
  setUp(() => ConnectFlow.running.value = false);

  group('switching to a password while waiting', () {
    testWidgets('withdraws the request, asks for the password, then connects with it', (
      tester,
    ) async {
      final client = await _pump(tester, 'office-pc', waitForApproval: true);
      await _go(tester);
      expect(find.text('Waiting for the other side to accept…'), findsOneWidget);
      expect(find.text('Use a password instead'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('use-password')));
      await settle(tester);
      // The progress sheet is gone, the old request was withdrawn and nothing
      // new was sent yet.
      expect(find.text('Connecting to office-pc'), findsNothing);
      expect(find.text('Password required'), findsOneWidget);
      expect(client.cancelled, hasLength(1));
      expect(client.requests, hasLength(1));
      expect(ConnectFlow.running.value, isTrue);

      await _type(tester, MockKubeDeskClient.peerPassword);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.requests, hasLength(2));
      expect(client.requests.last.password, MockKubeDeskClient.peerPassword);
      expect(ConnectFlow.running.value, isFalse);

      // The other side answers the withdrawn request late: its session is
      // closed and the page keeps showing the new one.
      client.approval!.complete();
      await settle(tester);
      expect(client.delivered, isNotNull);
      expect(client.delivered!.currentState.isClosed, isTrue);
      expect(find.byType(SessionPage), findsOneWidget);
    });

    testWidgets('cancelling the password box returns to the page and asks nothing more', (
      tester,
    ) async {
      final client = await _pump(tester, 'office-pc', waitForApproval: true);
      await _go(tester);
      await tester.tap(find.byKey(const ValueKey('use-password')));
      await settle(tester);
      expect(find.text('Password required'), findsOneWidget);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await settle(tester);
      expect(find.text('Password required'), findsNothing);
      expect(find.text('Connecting to office-pc'), findsNothing);
      expect(find.text('go'), findsOneWidget);
      expect(find.byType(SessionPage), findsNothing);
      expect(client.requests, hasLength(1));
      expect(client.cancelled, hasLength(1));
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
      expect(find.text('Waiting for the other side to accept…'), findsOneWidget);
      expect(find.byKey(const ValueKey('use-password')), findsNothing);
    });

    testWidgets('texts in Chinese', (tester) async {
      await _pump(tester, 'office-pc', language: LanguageSetting.zh, waitForApproval: true);
      await _go(tester);
      expect(find.text('改用密码'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('use-password')));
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
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);

      await tester.tap(find.byKey(const ValueKey('remember-password')));
      await tester.pump();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    });

    testWidgets('an address target gets no box, a device ID does', (tester) async {
      await _pump(tester, 'pw.example.com:21118');
      await _go(tester);
      expect(find.text('Password required'), findsOneWidget);
      expect(find.byKey(const ValueKey('remember-password')), findsNothing);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await settle(tester);
      unawaited(
        ConnectFlow.run(tester.element(find.text('go')), const ConnectRequest(peerId: 'pw-1')),
      );
      await settle(tester);
      expect(find.text('Password required'), findsOneWidget);
      expect(find.byKey(const ValueKey('remember-password')), findsOneWidget);
    });

    testWidgets('a ticked box goes into the request, and success says so', (tester) async {
      final client = await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, MockKubeDeskClient.peerPassword, remember: true);

      expect(client.requests.last.rememberPassword, isTrue);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(find.text('Remembered the password of Remote pw-1'), findsOneWidget);
      expect(await client.hasSavedPassword('pw-1'), isTrue);
    });

    testWidgets('an unticked box saves nothing and stays quiet', (tester) async {
      final client = await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, MockKubeDeskClient.peerPassword);

      expect(client.requests.last.rememberPassword, isFalse);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(find.textContaining('Remembered'), findsNothing);
      expect(await client.hasSavedPassword('pw-1'), isFalse);
    });

    testWidgets('a one-time password is not remembered, so nothing is announced', (tester) async {
      final client = await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, MockKubeDeskClient.peerOneTimePassword, remember: true);

      expect(client.requests.last.rememberPassword, isTrue);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(find.textContaining('Remembered'), findsNothing);
      expect(await client.hasSavedPassword('pw-1'), isFalse);
    });

    testWidgets('the same box is there when the first password was wrong', (tester) async {
      await _pump(tester, 'pw-1');
      await _go(tester);
      await _type(tester, 'nope');
      expect(find.text('Wrong password'), findsOneWidget);
      expect(find.byKey(const ValueKey('remember-password')), findsOneWidget);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    });

    testWidgets('a saved password connects without asking', (tester) async {
      final client = await _pump(tester, 'pw-1');
      client.simulateSavedPassword('pw-1');
      await _go(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.requests, hasLength(1));
      expect(client.requests.single.password, isNull);
    });
  });

  group('a saved password that stopped working', () {
    testWidgets('asks the other side to confirm instead and says so', (tester) async {
      final client = await _pump(tester, 'office-pc', waitForApproval: true);
      client.simulateSavedPassword('office-pc', valid: false);
      await _go(tester);

      expect(client.requests, hasLength(2));
      expect(client.requests.map((r) => r.password), [null, null]);
      expect(
        find.text('The saved password no longer works. Asking the other side to confirm instead.'),
        findsOneWidget,
      );
      expect(find.text('Waiting for the other side to accept…'), findsOneWidget);
      expect(await client.hasSavedPassword('office-pc'), isFalse);

      client.approval!.complete();
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(find.text('Could not connect'), findsNothing);
    });

    testWidgets('falls back to the password box with an explanation', (tester) async {
      final client = await _pump(tester, 'pw-1');
      client.simulateSavedPassword('pw-1', valid: false);
      await _go(tester);

      expect(client.requests, hasLength(2));
      expect(find.text('Password required'), findsOneWidget);
      expect(
        find.text('The saved password no longer works. Enter the password again to continue.'),
        findsOneWidget,
      );
      await _type(tester, MockKubeDeskClient.peerPassword);
      expect(find.byType(SessionPage), findsOneWidget);
    });

    testWidgets('texts in Chinese', (tester) async {
      final client = await _pump(
        tester,
        'office-pc',
        language: LanguageSetting.zh,
        waitForApproval: true,
      );
      client.simulateSavedPassword('office-pc', valid: false);
      await _go(tester);
      expect(find.text('保存的密码已失效，已改为请对方确认'), findsOneWidget);
    });
  });

  group('forgetting a password', () {
    Finder recent(String id) => find.byKey(ValueKey('recent-$id'));

    Future<void> openRecentMenu(WidgetTester tester, String id) async {
      await tester.ensureVisible(recent(id));
      await tester.tap(
        find.descendant(of: recent(id), matching: find.byIcon(Icons.more_horiz_rounded)),
      );
      await settle(tester);
    }

    Future<_Client> pumpHome(WidgetTester tester) async =>
        await pumpMobileApp(
              tester,
              const HomePage(),
              createClient: (options) => _Client(options: options),
            )
            as _Client;

    testWidgets('the recent menu offers it only for a device with a saved password', (
      tester,
    ) async {
      final client = await pumpHome(tester);
      client.simulateSavedPassword('office-pc');

      await openRecentMenu(tester, 'mac-mini');
      expect(find.text('Connect (view only)'), findsOneWidget);
      expect(find.text('Forget password'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);

      await openRecentMenu(tester, 'office-pc');
      expect(find.text('Forget password'), findsOneWidget);
    });

    testWidgets('asks once, forgets, and says so', (tester) async {
      final client = await pumpHome(tester);
      client.simulateSavedPassword('office-pc');

      await openRecentMenu(tester, 'office-pc');
      await tester.tap(find.text('Forget password'));
      await settle(tester);
      expect(find.text('Forget the saved password of Office PC?'), findsOneWidget);
      expect(await client.hasSavedPassword('office-pc'), isTrue);

      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(await client.hasSavedPassword('office-pc'), isFalse);
      expect(find.text('Password forgotten'), findsOneWidget);
    });

    testWidgets('backing out of the question keeps the password', (tester) async {
      final client = await pumpHome(tester);
      client.simulateSavedPassword('office-pc');

      await openRecentMenu(tester, 'office-pc');
      await tester.tap(find.text('Forget password'));
      await settle(tester);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await settle(tester);
      expect(await client.hasSavedPassword('office-pc'), isTrue);
      expect(find.text('Password forgotten'), findsNothing);
    });

    testWidgets('a failure to forget is reported', (tester) async {
      final client = await pumpHome(tester);
      client.simulateSavedPassword('office-pc');
      client.forgetFailure = const KdError('saved_password_storage');

      await openRecentMenu(tester, 'office-pc');
      await tester.tap(find.text('Forget password'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(find.text('Could not forget the password. Try again.'), findsOneWidget);
      expect(await client.hasSavedPassword('office-pc'), isTrue);
    });

    testWidgets(
      'my devices: the "..." menu offers it only with a saved password, and it goes after forgetting',
      (tester) async {
        final client = await pumpAccount(
          tester,
          Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: MyDevicesSection(onConnect: (_) {}),
            ),
          ),
          account: MockAccounts.plain,
          setup: (c) => c.mockAccountDevices = const [
            AccountDevice(
              id: 'office-pc',
              name: 'Office PC',
              platform: 'windows',
              online: true,
            ),
            AccountDevice(id: 'nas-1', name: 'NAS', platform: 'linux', online: true),
          ],
        );
        final office = find.descendant(
          of: find.byKey(const ValueKey('device-office-pc')),
          matching: find.byKey(const ValueKey('device-more')),
        );
        // The user owns both, so both have the menu; only the menu of a saved password has the
        // entry that forgets it.
        expect(office, findsOneWidget);
        await _open(tester, office);
        expect(find.byKey(const ValueKey('action-forget-password')), findsNothing);
        expect(find.byKey(const ValueKey('action-remove-device')), findsOneWidget);
        Navigator.of(tester.element(find.byKey(const ValueKey('action-remove-device')))).pop();
        await settle(tester);

        client.simulateSavedPassword('office-pc');
        // Whatever saves or drops a password tells the lists to look again.
        SavedPasswords.changed();
        await settle(tester);
        await _open(tester, office);
        expect(find.byKey(const ValueKey('action-forget-password')), findsOneWidget);
        await tester.tap(find.text('Forget password'));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('book-confirm')));
        await settle(tester);
        expect(await client.hasSavedPassword('office-pc'), isFalse);
        expect(find.text('Password forgotten'), findsOneWidget);
        await _open(tester, office);
        expect(find.byKey(const ValueKey('action-forget-password')), findsNothing);
      },
    );

    testWidgets('address book: the entry menu offers it only with a saved password', (
      tester,
    ) async {
      final client = await pumpAccount(
        tester,
        AddressBookPage(onConnect: (context, id, {viewOnly = false}) {}),
        account: MockAccounts.plain,
      );
      client.simulateSavedPassword('office-pc');
      final entry = find.byKey(const ValueKey('entry-entry-1'));
      await _open(
        tester,
        find.descendant(of: entry, matching: find.byIcon(Icons.more_horiz_rounded)),
      );
      expect(find.byKey(const ValueKey('entry-forget-password')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('entry-forget-password')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(await client.hasSavedPassword('office-pc'), isFalse);
      expect(find.text('Password forgotten'), findsOneWidget);

      await _open(
        tester,
        find.descendant(of: entry, matching: find.byIcon(Icons.more_horiz_rounded)),
      );
      expect(find.byKey(const ValueKey('entry-forget-password')), findsNothing);
    });

    testWidgets('texts in Chinese', (tester) async {
      final client =
          await pumpMobileApp(
                tester,
                const HomePage(),
                settings: const AppSettings(
                  serverAddress: kTestServer,
                  language: LanguageSetting.zh,
                ),
                createClient: (options) => _Client(options: options),
              )
              as _Client;
      client.simulateSavedPassword('office-pc');
      await openRecentMenu(tester, 'office-pc');
      await tester.tap(find.text('忘记密码'));
      await settle(tester);
      expect(find.text('忘记 Office PC 的已保存密码？'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(find.text('已忘记'), findsOneWidget);
    });
  });
}
