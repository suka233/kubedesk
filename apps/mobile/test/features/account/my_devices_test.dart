import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/account/my_devices.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

final _now = DateTime(2026, 11, 17, 12);

/// This phone is `desk-482907` (the mock's own ID).
final _devices = [
  const AccountDevice(id: 'desk-482907', name: 'Studio phone', platform: 'android', online: true),
  const AccountDevice(id: 'office-pc', name: 'Office PC', platform: 'windows', online: true),
  AccountDevice(
    id: 'nas-1',
    name: 'Basement NAS',
    platform: 'linux',
    online: false,
    lastSeenAt: _now.subtract(const Duration(hours: 3)),
  ),
  const AccountDevice(
    id: 'mac-mini',
    name: 'Mac mini (living room)',
    alias: 'Living room Mac',
    platform: 'macos',
    online: true,
  ),
  const AccountDevice(id: 'old-pc', name: 'Old PC', platform: 'windows', online: false),
  const AccountDevice(id: 'pad-1', name: 'Tablet', platform: 'ios', online: true),
];

Widget _host(List<String> connected, {DateTime Function()? now}) => Scaffold(
  body: SingleChildScrollView(
    padding: const EdgeInsets.all(16),
    child: MyDevicesSection(onConnect: connected.add, now: now ?? () => _now),
  ),
);

Finder _row(String id) => find.byKey(ValueKey('device-$id'));

double _top(WidgetTester tester, String id) => tester.getTopLeft(_row(id)).dy;

Future<AccountSpyClient> _pumpDevices(
  WidgetTester tester,
  List<String> connected, {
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
  _host(connected),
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

void main() {
  group('signed out', () {
    testWidgets('a quiet note that signing in is optional, and asks for nothing', (tester) async {
      final client = await _pumpDevices(tester, [], account: null);
      expect(find.text('My devices'), findsOneWidget);
      expect(find.text('You can connect by ID without signing in.'), findsOneWidget);
      expect(
        find.text(
          'Accounts are created by the server administrator. Sign in to sync your device list.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('my-devices-refresh')), findsNothing);
      expect(client.deviceRequests, 0);
    });

    testWidgets('the way in is a small text button, not a card with a filled button', (
      tester,
    ) async {
      await _pumpDevices(tester, [], account: null);
      final signIn = find.byKey(const ValueKey('my-devices-sign-in'));
      expect(tester.widget(signIn), isA<TextButton>());
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(KdCard), findsNothing);
      expect(tester.getSize(signIn).height, greaterThanOrEqualTo(44));
    });

    testWidgets('speaks Chinese', (tester) async {
      await _pumpDevices(tester, [], account: null, language: LanguageSetting.zh);
      expect(find.text('不登录也能用 ID 连接。'), findsOneWidget);
      expect(find.text('账号由服务器管理员创建，登录后同步设备列表。'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '登录'), findsOneWidget);
    });

    testWidgets('signing in from the card brings the list', (tester) async {
      final client = await _pumpDevices(tester, [], account: null, devices: _devices);
      await tester.tap(find.byKey(const ValueKey('my-devices-sign-in')));
      await settle(tester);
      await fillSignIn(tester, 'alex', MockAccounts.password);
      await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
      await settle(tester);
      expect(client.deviceRequests, 1);
      expect(find.text('Signed in as Alex Morgan'), findsOneWidget);
      expect(find.text('You can connect by ID without signing in.'), findsNothing);
      expect(_row('office-pc'), findsOneWidget);
    });
  });

  group('restoring the account at launch', () {
    Future<AccountSpyClient> pumpRestoring(WidgetTester tester) async {
      final client = await _pumpDevices(
        tester,
        [],
        devices: _devices,
        settle: false,
        setup: (client) => client.beginAccountRestore(),
      );
      await settle(tester);
      return client;
    }

    testWidgets('shows the loading state, not the invitation to sign in', (tester) async {
      final client = await pumpRestoring(tester);
      expect(find.text('My devices'), findsOneWidget);
      expect(find.text('Loading your devices…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('You can connect by ID without signing in.'), findsNothing);
      expect(find.byKey(const ValueKey('my-devices-sign-in')), findsNothing);
      expect(find.byKey(const ValueKey('my-devices-refresh')), findsNothing);
      expect(client.deviceRequests, 0);
    });

    testWidgets('brings the list when the saved account comes back', (tester) async {
      final client = await pumpRestoring(tester);
      client.signedInAccount = MockAccounts.plain;
      await settle(tester);
      expect(find.text('Loading your devices…'), findsNothing);
      expect(find.text('You can connect by ID without signing in.'), findsNothing);
      expect(_row('office-pc'), findsOneWidget);
      expect(client.deviceRequests, 1);
    });

    testWidgets('shows the invitation when nobody was signed in', (tester) async {
      final client = await pumpRestoring(tester);
      client.signedInAccount = null;
      await settle(tester);
      expect(find.text('Loading your devices…'), findsNothing);
      expect(find.text('You can connect by ID without signing in.'), findsOneWidget);
      expect(find.byKey(const ValueKey('my-devices-sign-in')), findsOneWidget);
      expect(client.deviceRequests, 0);
    });

    testWidgets('a restoration that starts later, such as a new server, shows it again', (
      tester,
    ) async {
      final client = await _pumpDevices(tester, [], devices: _devices);
      expect(_row('office-pc'), findsOneWidget);
      client.beginAccountRestore();
      await settle(tester);
      expect(find.text('Loading your devices…'), findsOneWidget);
      expect(_row('office-pc'), findsNothing);
      expect(find.text('You can connect by ID without signing in.'), findsNothing);
      client.signedInAccount = MockAccounts.plain;
      await settle(tester);
      expect(_row('office-pc'), findsOneWidget);
    });
  });

  group('list', () {
    testWidgets('this device first, then online devices, then offline ones', (tester) async {
      await _pumpDevices(tester, [], devices: _devices);
      final order = ['desk-482907', 'office-pc', 'mac-mini', 'pad-1', 'nas-1', 'old-pc'];
      for (final id in order) {
        expect(_row(id), findsOneWidget, reason: id);
      }
      for (var i = 1; i < order.length; i++) {
        expect(_top(tester, order[i]), greaterThan(_top(tester, order[i - 1])), reason: order[i]);
      }
    });

    testWidgets('shows the alias, the ID and the state of each device', (tester) async {
      await _pumpDevices(tester, [], devices: _devices);
      expect(find.text('Living room Mac'), findsOneWidget);
      expect(find.text('Mac mini (living room)'), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('office-pc · Online'), findsOneWidget);
      expect(find.text('nas-1 · Last seen 3 hours ago'), findsOneWidget);
      expect(find.text('old-pc · Offline'), findsOneWidget);
      // The platform shows as an icon, offline devices are told apart by it.
      expect(
        find.descendant(of: _row('office-pc'), matching: find.byIcon(Icons.window_rounded)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _row('mac-mini'), matching: find.byIcon(Icons.laptop_mac_rounded)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _row('pad-1'), matching: find.byIcon(Icons.phone_iphone_rounded)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _row('nas-1'), matching: find.byIcon(Icons.terminal_rounded)),
        findsOneWidget,
      );
    });

    testWidgets('tapping a device connects to its ID, offline ones too', (tester) async {
      final connected = <String>[];
      await _pumpDevices(tester, connected, devices: _devices);
      await tester.tap(_row('office-pc'));
      await tester.tap(_row('nas-1'));
      expect(connected, ['office-pc', 'nas-1']);
    });

    testWidgets('this device is tagged and cannot be connected to', (tester) async {
      final connected = <String>[];
      await _pumpDevices(tester, connected, devices: _devices);
      expect(
        find.descendant(of: _row('desk-482907'), matching: find.text('This device')),
        findsOneWidget,
      );
      expect(find.text('This device'), findsOneWidget);
      await tester.tap(_row('desk-482907'));
      expect(connected, isEmpty);
    });

    testWidgets('the rows are at least 64 high', (tester) async {
      await _pumpDevices(tester, [], devices: _devices);
      for (final id in ['office-pc', 'nas-1', 'desk-482907']) {
        expect(tester.getSize(_row(id)).height, greaterThanOrEqualTo(64));
      }
    });

    testWidgets('an empty account says so', (tester) async {
      await _pumpDevices(tester, [], devices: const []);
      expect(find.text('No devices yet'), findsOneWidget);
      expect(find.text('Devices that use this account show up here.'), findsOneWidget);
    });

    testWidgets('only six show at first; Show all reveals the rest and Show fewer hides them', (
      tester,
    ) async {
      await _pumpDevices(
        tester,
        [],
        devices: [
          for (var i = 1; i <= 9; i++)
            AccountDevice(id: 'pc-$i', name: 'PC $i', platform: 'windows', online: true),
        ],
      );
      for (var i = 1; i <= 6; i++) {
        expect(_row('pc-$i'), findsOneWidget);
      }
      expect(_row('pc-7'), findsNothing);
      expect(find.text('Show all 9 devices'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('my-devices-toggle')));
      await tester.pump();
      expect(_row('pc-9'), findsOneWidget);
      expect(find.text('Show fewer'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('my-devices-toggle')));
      await tester.pump();
      expect(_row('pc-7'), findsNothing);
      expect(find.text('Show all 9 devices'), findsOneWidget);
    });

    testWidgets('six or fewer have no toggle', (tester) async {
      await _pumpDevices(tester, [], devices: _devices);
      expect(find.byKey(const ValueKey('my-devices-toggle')), findsNothing);
    });
  });

  group('loading', () {
    testWidgets('shows a loading line until the list arrives', (tester) async {
      final gate = Completer<void>();
      final client = await _pumpDevices(
        tester,
        [],
        devices: _devices,
        settle: false,
        setup: (client) => client.deviceGate = gate,
      );
      await tester.pump();
      expect(find.text('Loading your devices…'), findsOneWidget);
      expect(_row('office-pc'), findsNothing);
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Loading your devices…'), findsNothing);
      expect(_row('office-pc'), findsOneWidget);
      expect(client.deviceRequests, 1);
    });

    testWidgets('refresh asks again, keeps the list while waiting and shows the new one', (
      tester,
    ) async {
      final client = await _pumpDevices(tester, [], devices: _devices);
      client.mockAccountDevices = [
        const AccountDevice(id: 'new-pc', name: 'New PC', platform: 'windows', online: true),
      ];
      final gate = Completer<void>();
      client.deviceGate = gate;
      await tester.tap(find.byKey(const ValueKey('my-devices-refresh')));
      await tester.pump();
      // The old list stays; the refresh button gives way to a spinner.
      expect(_row('office-pc'), findsOneWidget);
      expect(find.byKey(const ValueKey('my-devices-refresh')), findsNothing);
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(_row('office-pc'), findsNothing);
      expect(_row('new-pc'), findsOneWidget);
      expect(find.byKey(const ValueKey('my-devices-refresh')), findsOneWidget);
      expect(client.deviceRequests, 2);
    });
  });

  group('errors', () {
    testWidgets('a network failure says so and Retry loads the list', (tester) async {
      final client = await _pumpDevices(
        tester,
        [],
        devices: _devices,
        setup: (c) => c.failNext('devices', const KdError(KdErrorCode.network)),
      );
      expect(find.text('Couldn\'t load your devices'), findsOneWidget);
      expect(find.text('Can\'t reach the server.'), findsOneWidget);
      expect(_row('office-pc'), findsNothing);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Couldn\'t load your devices'), findsNothing);
      expect(_row('office-pc'), findsOneWidget);
      expect(client.deviceRequests, 2);
    });

    testWidgets('another failure gets the general message', (tester) async {
      await _pumpDevices(
        tester,
        [],
        setup: (c) => c.failNext('devices', const KdError('forbidden')),
      );
      expect(find.text('Something went wrong. Try again.'), findsOneWidget);
    });

    testWidgets('an expired sign-in offers to sign in again instead of retrying', (tester) async {
      await _pumpDevices(
        tester,
        [],
        setup: (c) => c.failNext('devices', const KdError(KdErrorCode.notSignedIn)),
      );
      expect(find.text('Your sign-in has expired. Sign in again.'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await settle(tester);
      expect(find.byKey(const ValueKey('sign-in-username')), findsOneWidget);
    });

    testWidgets('a failed refresh keeps the list and says so in one line above it', (tester) async {
      final client = await _pumpDevices(tester, [], devices: _devices);
      client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(const ValueKey('my-devices-refresh')));
      await tester.pump();
      await tester.pump();
      // No banner with a title: the list stays and one quiet line explains it.
      expect(find.text('Couldn\'t load your devices'), findsNothing);
      expect(find.text('Can\'t reach the server. Showing the last list.'), findsOneWidget);
      expect(_row('office-pc'), findsOneWidget);
    });
  });

  group('account changes', () {
    testWidgets('signing out empties the section and signing in loads it again', (tester) async {
      final client = await _pumpDevices(tester, [], devices: _devices);
      expect(_row('office-pc'), findsOneWidget);
      client.signedInAccount = null;
      await tester.pump();
      await tester.pump();
      expect(_row('office-pc'), findsNothing);
      expect(find.text('You can connect by ID without signing in.'), findsOneWidget);
      client.signedInAccount = MockAccounts.admin;
      await tester.pump();
      await tester.pump();
      expect(_row('office-pc'), findsOneWidget);
      // The administrator sees the devices of other users too.
      expect(client.deviceRequests, 2);
    });

    testWidgets('a result that arrives after signing out is dropped', (tester) async {
      final gate = Completer<void>();
      final client = await _pumpDevices(
        tester,
        [],
        devices: _devices,
        settle: false,
        setup: (c) => c.deviceGate = gate,
      );
      await tester.pump();
      client.signedInAccount = null;
      await tester.pump();
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(_row('office-pc'), findsNothing);
      expect(find.text('You can connect by ID without signing in.'), findsOneWidget);
    });
  });

  group('home page', () {
    testWidgets('sits between the connect card and the recent connections', (tester) async {
      await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
      final connect = tester.getTopLeft(find.text('Connect to a remote device')).dy;
      final devices = tester.getTopLeft(find.text('My devices')).dy;
      final recent = tester.getTopLeft(find.text('Recent connections')).dy;
      expect(devices, greaterThan(connect));
      expect(recent, greaterThan(devices));
    });

    testWidgets('tapping a device connects and opens the session page', (tester) async {
      final client = await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
      await tester.ensureVisible(_row('office-pc'));
      await tester.tap(_row('office-pc'));
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions.single.peerId, 'office-pc');
    });

    testWidgets('the default mock list: six first, this device among them', (tester) async {
      await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
      await tester.ensureVisible(find.byKey(const ValueKey('my-devices-toggle')));
      expect(_row('desk-482907'), findsOneWidget);
      expect(find.text('This device'), findsWidgets);
      expect(find.byKey(const ValueKey('my-devices-toggle')), findsOneWidget);
    });

    testWidgets('signed out, the note shows between the cards', (tester) async {
      await pumpAccount(tester, const HomePage());
      expect(find.text('You can connect by ID without signing in.'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('my-devices-sign-in')));
      await tester.tap(find.byKey(const ValueKey('my-devices-sign-in')));
      await settle(tester);
      expect(find.byKey(const ValueKey('sign-in-username')), findsOneWidget);
    });
  });

  group('look', () {
    for (final (name, size, scale, language, theme) in [
      ('360 wide, large text', const Size(360, 740), 1.3, LanguageSetting.en, ThemeSetting.light),
      ('small phone, Chinese, dark', kSmallPhone, 1.0, LanguageSetting.zh, ThemeSetting.dark),
      ('landscape', kPhoneLandscape, 1.0, LanguageSetting.en, ThemeSetting.light),
    ]) {
      testWidgets('$name: list, banner and invitation do not overflow', (tester) async {
        final client = await _pumpDevices(
          tester,
          [],
          devices: _devices,
          size: size,
          textScale: scale,
          language: language,
          theme: theme,
        );
        expect(tester.takeException(), isNull);
        client.failNext('devices', const KdError(KdErrorCode.network));
        await tester.tap(find.byKey(const ValueKey('my-devices-refresh')));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        client.signedInAccount = null;
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        if (language == LanguageSetting.zh) {
          expect(find.text('我的设备'), findsOneWidget);
          expect(find.text('不登录也能用 ID 连接。'), findsOneWidget);
        }
      });
    }

    testWidgets('Chinese rows', (tester) async {
      await _pumpDevices(tester, [], devices: _devices, language: LanguageSetting.zh);
      expect(find.text('nas-1 · 最后在线 3 小时前'), findsOneWidget);
      expect(find.text('old-pc · 离线'), findsOneWidget);
      expect(find.text('本机'), findsOneWidget);
    });
  });
}
