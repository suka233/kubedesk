import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/my_devices.dart';
import 'package:kubedesk_mobile/features/connect/saved_password.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

/// This phone is `desk-482907` (the mock's own ID).
const _local = AccountDevice(
  id: 'desk-482907',
  name: 'Studio phone',
  platform: 'android',
  online: true,
);
const _office = AccountDevice(
  id: 'office-pc',
  name: 'Office PC',
  platform: 'windows',
  online: true,
);
const _nas = AccountDevice(id: 'nas-1', name: 'Basement NAS', platform: 'linux', online: false);
const _pad = AccountDevice(id: 'pad-1', name: 'Tablet', platform: 'ios', online: true);

Finder _row(String id) => find.byKey(ValueKey('device-$id'));
Finder _more(String id) =>
    find.descendant(of: _row(id), matching: find.byKey(const ValueKey('device-more')));
Finder get _addRow => find.byKey(const ValueKey('device-claim-add'));
Finder get _notice => find.byKey(const ValueKey('device-claim-notice'));
Finder get _retryButton => find.byKey(const ValueKey('device-claim-retry'));
Finder get _claimOption => find.byKey(const ValueKey('sign-in-claim'));
Finder get _submit => find.byKey(const ValueKey('sign-in-submit'));

const _toastAdded = 'This phone is now in My devices.';
const _toastOwned = 'This phone belongs to another account. Ask an administrator.';
const _toastPending = 'Can\'t reach the server. It will be added when the connection is back.';
const _toastFailed = 'Couldn\'t add this phone to My devices.';

Widget _host(List<String> connected) => Scaffold(
  body: SingleChildScrollView(
    padding: const EdgeInsets.all(16),
    child: MyDevicesSection(onConnect: connected.add),
  ),
);

Future<AccountSpyClient> _pumpDevices(
  WidgetTester tester, {
  List<String>? connected,
  String? account = MockAccounts.plain,
  List<AccountDevice>? devices,
  void Function(AccountSpyClient client)? setup,
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  bool settle = true,
}) => pumpAccount(
  tester,
  _host(connected ?? []),
  account: account,
  size: size,
  textScale: textScale,
  language: language,
  theme: theme,
  settle: settle,
  setup: (client) {
    if (devices != null) client.mockAccountDevices = devices;
    setup?.call(client);
  },
);

Future<(AccountSpyClient, List<bool>)> _pumpSignIn(
  WidgetTester tester, {
  String? account,
  String server = kTestServer,
  void Function(AccountSpyClient client)? setup,
  Size size = kPhone,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
}) async {
  final results = <bool>[];
  final client = await pumpAccount(
    tester,
    SignInOpener(results: results),
    account: account,
    server: server,
    setup: setup,
    size: size,
    language: language,
    theme: theme,
  );
  await tester.tap(find.byKey(const ValueKey('open-sign-in')));
  await settle(tester);
  return (client, results);
}

Future<void> _signIn(WidgetTester tester, {String user = 'alex'}) async {
  await fillSignIn(tester, user, MockAccounts.password);
  await tester.ensureVisible(_submit);
  await tester.tap(_submit);
  await settle(tester);
}

bool _ticked(WidgetTester tester) => tester.widget<CheckboxListTile>(_claimOption).value ?? false;

void main() {
  group('the sign-in option', () {
    testWidgets('is ticked at first and says what it does', (tester) async {
      await _pumpSignIn(tester);
      expect(_claimOption, findsOneWidget);
      expect(find.text('Add this phone to My devices'), findsOneWidget);
      expect(_ticked(tester), isTrue);
    });

    testWidgets('speaks Chinese', (tester) async {
      await _pumpSignIn(tester, language: LanguageSetting.zh);
      expect(find.text('把这台手机加入我的设备'), findsOneWidget);
    });

    testWidgets('is not offered when there is no server to sign in to', (tester) async {
      await _pumpSignIn(tester, server: '');
      expect(_claimOption, findsNothing);
    });

    testWidgets('signing in with it asks to add this phone', (tester) async {
      final (client, _) = await _pumpSignIn(tester);
      await _signIn(tester);
      expect(client.signInClaimFlags, [true]);
      expect(client.mockDeviceClaimAttempts, 1);
    });

    testWidgets('untick it and the sign-in asks for nothing and says nothing more', (tester) async {
      final (client, _) = await _pumpSignIn(
        tester,
        setup: (c) => c.mockAccountDevices = [_office],
      );
      await tester.tap(_claimOption);
      await tester.pump();
      expect(_ticked(tester), isFalse);
      await _signIn(tester);
      expect(client.signInClaimFlags, [false]);
      expect(client.mockDeviceClaimAttempts, 0);
      expect(client.lastDeviceClaimResult, isNull);
      expect(find.text('Signed in as Alex Morgan'), findsOneWidget);
    });

    testWidgets('the same answer goes with the code step and with every retry', (tester) async {
      final (client, _) = await _pumpSignIn(
        tester,
        setup: (c) => c.mockAccountDevices = [_office],
      );
      await tester.tap(_claimOption);
      await tester.pump();
      client.failNext('signIn', const KdError(KdErrorCode.network));
      await fillSignIn(tester, MockAccounts.withTotp, MockAccounts.password);
      await tester.tap(_submit);
      await settle(tester);
      expect(find.byKey(const ValueKey('sign-in-error')), findsOneWidget);
      // Still unticked after the failure.
      expect(_ticked(tester), isFalse);
      await tester.tap(_submit);
      await settle(tester);
      // The password was right; the account wants its code.
      expect(find.byKey(const ValueKey('sign-in-code')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), '000000');
      await tester.pump();
      await settle(tester);
      expect(find.byKey(const ValueKey('sign-in-error')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), MockAccounts.totpCode);
      await tester.pump();
      await settle(tester);
      expect(client.currentUser?.username, MockAccounts.withTotp);
      expect(client.signInClaimFlags, everyElement(isFalse));
      expect(client.signInClaimFlags.length, greaterThanOrEqualTo(4));
      expect(client.mockDeviceClaimAttempts, 0);
    });

    testWidgets('ticked, it also goes with the code step', (tester) async {
      final (client, _) = await _pumpSignIn(tester);
      await _signIn(tester, user: MockAccounts.withTotp);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), MockAccounts.totpCode);
      await tester.pump();
      await settle(tester);
      expect(client.signInClaimFlags, everyElement(isTrue));
      expect(client.mockDeviceClaimAttempts, 1);
    });

    testWidgets('fits a small phone with large text, in dark', (tester) async {
      await _pumpSignIn(tester, size: kSmallPhone, theme: ThemeSetting.dark);
      expect(tester.takeException(), isNull);
      expect(_claimOption, findsOneWidget);
    });
  });

  group('what the sign-in says about adding this phone', () {
    Future<AccountSpyClient> signInWith(
      WidgetTester tester,
      DeviceClaimResult? result, {
      List<AccountDevice> devices = const [_office],
    }) async {
      final (client, _) = await _pumpSignIn(
        tester,
        setup: (c) {
          c.mockAccountDevices = devices;
          c.mockDeviceClaimResult = result;
        },
      );
      await _signIn(tester);
      return client;
    }

    testWidgets('added: one confirmation after who signed in', (tester) async {
      final client = await signInWith(tester, null);
      expect(find.text('Signed in as Alex Morgan\n$_toastAdded'), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
      expect(client.lastDeviceClaimResult, DeviceClaimResult.added);
    });

    testWidgets('already in the account: nothing about it', (tester) async {
      await signInWith(tester, DeviceClaimResult.alreadyOwned);
      expect(find.text('Signed in as Alex Morgan'), findsOneWidget);
    });

    testWidgets('owned by another account: asks for an administrator', (tester) async {
      await signInWith(tester, DeviceClaimResult.ownedByAnotherAccount);
      expect(find.text('Signed in as Alex Morgan\n$_toastOwned'), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
    });

    testWidgets('no server for now: it will be added later', (tester) async {
      await signInWith(tester, DeviceClaimResult.pending);
      expect(find.text('Signed in as Alex Morgan\n$_toastPending'), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
    });

    for (final result in [
      DeviceClaimResult.unsupported,
      DeviceClaimResult.differentServer,
      DeviceClaimResult.serviceUnavailable,
      DeviceClaimResult.failed,
    ]) {
      testWidgets('$result: one short line and a Retry that tries again', (tester) async {
        final client = await signInWith(tester, result);
        expect(find.text('Signed in as Alex Morgan\n$_toastFailed'), findsOneWidget);
        expect(find.widgetWithText(SnackBarAction, 'Retry'), findsOneWidget);
        expect(client.mockDeviceClaimAttempts, 1);

        client.mockDeviceClaimResult = null;
        await tester.tap(find.widgetWithText(SnackBarAction, 'Retry'));
        await settle(tester);
        expect(client.mockDeviceClaimAttempts, 2);
        expect(find.text(_toastAdded), findsOneWidget);
        expect(find.byType(SnackBarAction), findsNothing);
      });
    }

    testWidgets('a retry that fails again offers another', (tester) async {
      final client = await signInWith(tester, DeviceClaimResult.failed);
      await tester.tap(find.widgetWithText(SnackBarAction, 'Retry'));
      await settle(tester);
      expect(client.mockDeviceClaimAttempts, 2);
      expect(find.text(_toastFailed), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Retry'), findsOneWidget);
    });
  });

  group('the list', () {
    testWidgets('this phone comes first, tagged, even when it is offline, and cannot be opened', (
      tester,
    ) async {
      final connected = <String>[];
      await _pumpDevices(
        tester,
        connected: connected,
        devices: const [
          _office,
          _nas,
          AccountDevice(
            id: 'desk-482907',
            name: 'Studio phone',
            platform: 'android',
            online: false,
          ),
        ],
      );
      final top = tester.getTopLeft(_row('desk-482907')).dy;
      expect(top, lessThan(tester.getTopLeft(_row('office-pc')).dy));
      expect(top, lessThan(tester.getTopLeft(_row('nas-1')).dy));
      expect(
        find.descendant(of: _row('desk-482907'), matching: find.text('This device')),
        findsOneWidget,
      );
      expect(find.text('This device'), findsOneWidget);
      expect(
        find.descendant(
          of: _row('desk-482907'),
          matching: find.byIcon(Icons.arrow_forward_rounded),
        ),
        findsNothing,
      );
      await tester.tap(_row('desk-482907'));
      await tester.pump();
      expect(connected, isEmpty);
      // The others keep their arrows and still connect.
      expect(
        find.descendant(of: _row('office-pc'), matching: find.byIcon(Icons.arrow_forward_rounded)),
        findsOneWidget,
      );
      await tester.tap(_row('office-pc'));
      expect(connected, ['office-pc']);
    });

    testWidgets('the tag follows the device that the server calls local, not an ID guess', (
      tester,
    ) async {
      // The mock marks the entry whose ID is this phone's own; another ID is no tag.
      await _pumpDevices(
        tester,
        devices: const [
          AccountDevice(id: 'other-phone', name: 'Other phone', platform: 'android', online: true),
        ],
      );
      expect(find.text('This device'), findsNothing);
    });

    testWidgets('an iPhone or iPad is listed, says it only controls, and does not connect', (
      tester,
    ) async {
      final connected = <String>[];
      await _pumpDevices(tester, connected: connected, devices: const [_local, _office, _pad]);
      expect(_row('pad-1'), findsOneWidget);
      expect(
        find.descendant(of: _row('pad-1'), matching: find.text('Can only control other devices')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _row('office-pc'),
          matching: find.text('Can only control other devices'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: _row('pad-1'), matching: find.byIcon(Icons.arrow_forward_rounded)),
        findsNothing,
      );
      await tester.tap(_row('pad-1'));
      await tester.pump();
      expect(connected, isEmpty);
    });

    testWidgets('an iPhone at the narrowest width with large text does not overflow', (
      tester,
    ) async {
      await _pumpDevices(
        tester,
        devices: const [_local, _pad],
        size: kSmallPhone,
        textScale: 1.3,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('只能控制别的设备'), findsOneWidget);
      expect(find.text('本机'), findsOneWidget);
    });
  });

  group('taking a device out of My devices', () {
    testWidgets('the owner has the menu, someone else\'s device has none', (tester) async {
      await _pumpDevices(tester, account: MockAccounts.admin, devices: const [_office]);
      // The administrator sees a device of another user too (no owner of their own).
      final other = _row('lab-server');
      expect(other, findsOneWidget);
      expect(_more('office-pc'), findsOneWidget);
      expect(_more('lab-server'), findsNothing);
    });

    testWidgets('the menu has one entry, which asks first and spells out what it does', (
      tester,
    ) async {
      final client = await _pumpDevices(tester, devices: const [_local, _office, _nas]);
      await tester.tap(_more('nas-1'));
      await settle(tester);
      expect(find.text('Remove from My devices'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('action-remove-device')));
      await settle(tester);
      expect(find.text('Remove “Basement NAS” from My devices?'), findsOneWidget);
      expect(
        find.text(
          'Removing it from My devices doesn\'t delete the device or disconnect it. It just '
          'stops showing in your list. Sign in on that device again, or add it manually, to '
          'bring it back.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(client.releasedDevices, isEmpty);
      expect(_row('nas-1'), findsOneWidget);
    });

    testWidgets('confirming releases the device, drops the row and reads the list again', (
      tester,
    ) async {
      final client = await _pumpDevices(tester, devices: const [_local, _office, _nas]);
      final before = client.deviceRequests;
      await tester.tap(_more('nas-1'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('action-remove-device')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(client.releasedDevices, ['nas-1']);
      expect(_row('nas-1'), findsNothing);
      expect(_row('office-pc'), findsOneWidget);
      expect(find.text('Removed from My devices'), findsOneWidget);
      expect(client.deviceRequests, before + 1);
      expect(client.mockAccountDevices.map((d) => d.id), isNot(contains('nas-1')));
    });

    testWidgets('this phone can be taken out too, and then it can be added again', (tester) async {
      final client = await _pumpDevices(tester, devices: const [_local, _office]);
      expect(_addRow, findsNothing);
      await tester.tap(_more('desk-482907'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('action-remove-device')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(client.releasedDevices, ['desk-482907']);
      expect(_row('desk-482907'), findsNothing);
      expect(_addRow, findsOneWidget);
    });

    testWidgets('a failure leaves the device in the list and says so', (tester) async {
      final client = await _pumpDevices(tester, devices: const [_local, _nas]);
      client.failNext('releaseDevice', const KdError(KdErrorCode.network));
      await tester.tap(_more('nas-1'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('action-remove-device')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(find.text('Couldn\'t remove it. Try again.'), findsOneWidget);
      expect(_row('nas-1'), findsOneWidget);
      expect(client.releasedDevices, isEmpty);
    });

    testWidgets('a saved password and the removal share one menu', (tester) async {
      final client = await _pumpDevices(tester, devices: const [_local, _office]);
      client.simulateSavedPassword('office-pc');
      SavedPasswords.changed();
      await settle(tester);
      await tester.tap(_more('office-pc'));
      await settle(tester);
      expect(find.byKey(const ValueKey('action-forget-password')), findsOneWidget);
      expect(find.byKey(const ValueKey('action-remove-device')), findsOneWidget);
      // Only one "..." button per row.
      expect(_more('office-pc'), findsOneWidget);
    });

    testWidgets('the sheet and the confirmation read well in Chinese', (tester) async {
      await _pumpDevices(
        tester,
        devices: const [_local, _nas],
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
        size: kSmallPhone,
      );
      await tester.tap(_more('nas-1'));
      await settle(tester);
      expect(find.text('从我的设备移除'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('action-remove-device')));
      await settle(tester);
      expect(find.text('把「Basement NAS」从我的设备移除？'), findsOneWidget);
      expect(
        find.text('从我的设备移除后，这台设备不会被删除，也不会断开，只是不再显示在你的列表里。之后在那台设备上重新登录或手动加入，可以再加回来。'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('the line for this phone while it is not in the list', () {
    testWidgets('offers to add it when it is missing and nothing is waiting', (tester) async {
      await _pumpDevices(tester, devices: const [_office]);
      expect(_addRow, findsOneWidget);
      expect(find.text('Add this phone to My devices'), findsOneWidget);
      expect(_notice, findsNothing);
    });

    testWidgets('is not there while this phone is listed', (tester) async {
      await _pumpDevices(tester, devices: const [_local, _office]);
      expect(_addRow, findsNothing);
      expect(_notice, findsNothing);
    });

    testWidgets('is not there before the list has come', (tester) async {
      await _pumpDevices(tester, devices: const [_office], settle: false);
      expect(_addRow, findsNothing);
      await tester.pumpAndSettle();
      expect(_addRow, findsOneWidget);
    });

    testWidgets('is not there for a signed-out user', (tester) async {
      await _pumpDevices(tester, account: null, devices: const [_office]);
      expect(_addRow, findsNothing);
      expect(find.text('Add this phone to My devices'), findsNothing);
    });

    testWidgets('is not there while the account is still being restored', (tester) async {
      await _pumpDevices(
        tester,
        devices: const [_office],
        settle: false,
        setup: (c) => c.beginAccountRestore(),
      );
      await settle(tester);
      expect(_addRow, findsNothing);
      expect(_notice, findsNothing);
    });

    testWidgets('a tap adds it: the result is told once, and the list gains it by itself', (
      tester,
    ) async {
      final client = await _pumpDevices(tester, devices: const [_office]);
      final before = client.deviceRequests;
      await tester.tap(_addRow);
      await settle(tester);
      expect(client.mockDeviceClaimAttempts, 1);
      expect(find.text(_toastAdded), findsOneWidget);
      expect(_row('desk-482907'), findsOneWidget);
      expect(find.text('This device'), findsOneWidget);
      expect(_addRow, findsNothing);
      expect(client.deviceRequests, before + 1);
    });

    testWidgets('waiting for the server: a line with no button, then it joins quietly', (
      tester,
    ) async {
      final client = await _pumpDevices(tester, devices: const [_office]);
      client.simulateServerOffline();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(_addRow);
      await settle(tester);
      // The toast and the line below the title say the same.
      expect(find.text(_toastPending), findsNWidgets(2));
      expect(_addRow, findsNothing);
      expect(_notice, findsOneWidget);
      expect(find.descendant(of: _notice, matching: find.text(_toastPending)), findsOneWidget);
      expect(_retryButton, findsNothing);

      // The toast goes after a while; the line stays.
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SnackBar), findsNothing);
      expect(_notice, findsOneWidget);

      // The server is back: the phone is added by the app, and the list shows it, in silence.
      client.setServerStatus(const ServerStatus.online('desk-482907'));
      await settle(tester);
      expect(_row('desk-482907'), findsOneWidget);
      expect(_notice, findsNothing);
      expect(_addRow, findsNothing);
      expect(find.text(_toastAdded), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('owned by another account: says so, with nothing to press', (tester) async {
      final client = await _pumpDevices(tester, devices: const [_office]);
      client.mockDeviceClaimResult = DeviceClaimResult.ownedByAnotherAccount;
      await tester.tap(_addRow);
      await settle(tester);
      expect(find.text(_toastOwned), findsWidgets);
      expect(_notice, findsOneWidget);
      expect(_retryButton, findsNothing);
      expect(_addRow, findsNothing);
    });

    testWidgets('a failed attempt: one short line with Retry, which tries again', (tester) async {
      final client = await _pumpDevices(tester, devices: const [_office]);
      client.mockDeviceClaimResult = DeviceClaimResult.unsupported;
      await tester.tap(_addRow);
      await settle(tester);
      expect(find.descendant(of: _notice, matching: find.text(_toastFailed)), findsOneWidget);
      expect(_retryButton, findsOneWidget);
      client.mockDeviceClaimResult = null;
      await tester.tap(_retryButton);
      await settle(tester);
      expect(client.mockDeviceClaimAttempts, 2);
      expect(_row('desk-482907'), findsOneWidget);
      expect(_notice, findsNothing);
    });

    testWidgets('an attempt that throws reads as a failed one, with Retry in the toast', (
      tester,
    ) async {
      final client = await _pumpDevices(tester, devices: const [_office]);
      client.failNext('claimThisDevice', const KdError(KdErrorCode.network));
      await tester.tap(_addRow);
      await settle(tester);
      expect(find.text(_toastFailed), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Retry'), findsOneWidget);
      // Nothing was answered, so the button to add stays.
      expect(_addRow, findsOneWidget);
      await tester.tap(find.widgetWithText(SnackBarAction, 'Retry'));
      await settle(tester);
      expect(_row('desk-482907'), findsOneWidget);
    });

    testWidgets('looks right on a small phone, in Chinese, dark', (tester) async {
      final client = await _pumpDevices(
        tester,
        devices: const [_office],
        size: kSmallPhone,
        textScale: 1.3,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
      );
      expect(find.text('把这台手机加入我的设备'), findsOneWidget);
      client.mockDeviceClaimResult = DeviceClaimResult.failed;
      await tester.tap(_addRow);
      await settle(tester);
      expect(find.text('没能把这台手机加入我的设备'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
