import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/account_header.dart';
import 'package:kubedesk_mobile/features/account/address_book_page.dart';
import 'package:kubedesk_mobile/features/account/my_devices.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

const _stale = 'Can\'t reach the server. Showing the last list.';

Finder get _staleLine => find.text(_stale);
Finder _device(String id) => find.byKey(ValueKey('device-$id'));
Finder _entry(String id) => find.byKey(ValueKey('entry-$id'));

Widget _devicesHost() => Scaffold(
  body: SingleChildScrollView(
    padding: const EdgeInsets.all(16),
    child: MyDevicesSection(onConnect: (_) {}),
  ),
);

Future<AccountSpyClient> _pumpDevices(
  WidgetTester tester, {
  String? account = MockAccounts.plain,
  void Function(AccountSpyClient client)? setup,
  bool settle = true,
}) => pumpAccount(tester, _devicesHost(), account: account, setup: setup, settle: settle);

Future<AccountSpyClient> _pumpBooks(
  WidgetTester tester, {
  void Function(AccountSpyClient client)? setup,
  Size size = kPhone,
  LanguageSetting language = LanguageSetting.en,
}) => pumpAccount(
  tester,
  AddressBookPage(onConnect: (context, id, {viewOnly = false}) {}),
  account: MockAccounts.plain,
  setup: setup,
  size: size,
  language: language,
);

Future<void> _pullBooks(WidgetTester tester) async {
  await tester.fling(find.byType(ListView).first, const Offset(0, 320), 1000);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  group('My devices keeps the last list', () {
    testWidgets('a refresh that fails leaves the list and adds one line with Retry', (
      tester,
    ) async {
      final client = await _pumpDevices(tester);
      expect(_device('office-pc'), findsOneWidget);
      expect(_staleLine, findsNothing);
      client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(const ValueKey('my-devices-refresh')));
      await tester.pumpAndSettle();
      expect(_staleLine, findsOneWidget);
      expect(_device('office-pc'), findsOneWidget);
      expect(find.byKey(const ValueKey('my-devices-error')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('stale-retry')));
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(_staleLine, findsNothing);
      expect(_device('office-pc'), findsOneWidget);
      expect(client.deviceRequests, 3);
    });

    testWidgets('a quiet read that fails says so too, and a good one takes the line away', (
      tester,
    ) async {
      final client = await _pumpDevices(tester);
      client.failNext('devices', const KdError(KdErrorCode.network));
      client.setServerStatus(const ServerStatus.offline());
      await tester.pump();
      client.setServerStatus(const ServerStatus.online('desk-1'));
      await tester.pumpAndSettle();
      expect(_staleLine, findsOneWidget);
      expect(_device('office-pc'), findsOneWidget);
      // The header shows no progress for a quiet read.
      expect(find.byKey(const ValueKey('my-devices-refresh')), findsOneWidget);

      client.setServerStatus(const ServerStatus.offline());
      await tester.pump();
      client.setServerStatus(const ServerStatus.online('desk-1'));
      await tester.pumpAndSettle();
      expect(_staleLine, findsNothing);
    });

    testWidgets('with nothing to keep, the failure is shown whole, with Retry', (tester) async {
      final client = await _pumpDevices(
        tester,
        setup: (c) => c.failNext('devices', const KdError(KdErrorCode.network)),
      );
      expect(find.byKey(const ValueKey('my-devices-error')), findsOneWidget);
      expect(find.text('Couldn\'t load your devices'), findsOneWidget);
      expect(_staleLine, findsNothing);
      expect(_device('office-pc'), findsNothing);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(_device('office-pc'), findsOneWidget);
      expect(client.deviceRequests, 2);
    });

    testWidgets('an expired sign-in is not the same as a lost connection', (tester) async {
      final client = await _pumpDevices(tester);
      client.failNext('devices', const KdError(KdErrorCode.notSignedIn));
      await tester.tap(find.byKey(const ValueKey('my-devices-refresh')));
      await tester.pump();
      await tester.pump();
      expect(_staleLine, findsNothing);
      expect(find.text('Your sign-in has expired. Sign in again.'), findsOneWidget);
      expect(_device('office-pc'), findsOneWidget);
    });

    testWidgets('the line fits a small phone, in Chinese and dark too', (tester) async {
      final client = await pumpAccount(
        tester,
        _devicesHost(),
        account: MockAccounts.plain,
        size: kSmallPhone,
        textScale: 1.3,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
      );
      client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(const ValueKey('my-devices-refresh')));
      await tester.pump();
      await tester.pump();
      expect(find.text('暂时连不上服务器，显示的是上次的列表'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the address book keeps the last list', () {
    testWidgets('a refresh that fails leaves the entries and adds one line with Retry', (
      tester,
    ) async {
      final client = await _pumpBooks(tester);
      expect(_entry('entry-1'), findsOneWidget);
      client.failNext('addressBooks', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(const ValueKey('book-refresh')));
      await settle(tester);
      expect(_staleLine, findsOneWidget);
      expect(_entry('entry-1'), findsOneWidget);
      expect(find.byKey(const ValueKey('book-load-error')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('stale-retry')));
      await settle(tester);
      expect(_staleLine, findsNothing);
      expect(_entry('entry-1'), findsOneWidget);
    });

    testWidgets('only a first load that never worked shows the whole failure', (tester) async {
      await _pumpBooks(
        tester,
        setup: (c) => c.failNext('addressBooks', const KdError(KdErrorCode.network)),
      );
      expect(find.byKey(const ValueKey('book-load-error')), findsOneWidget);
      expect(_staleLine, findsNothing);
      expect(_entry('entry-1'), findsNothing);
    });

    testWidgets('after a first load that failed, the half-minute refresh keeps trying', (
      tester,
    ) async {
      final client = await _pumpBooks(
        tester,
        setup: (c) => c.failAlways('addressBooks', const KdError(KdErrorCode.network)),
      );
      expect(find.byKey(const ValueKey('book-load-error')), findsOneWidget);

      // Still down at the next tick: nothing changes on the screen, and it tries again.
      await tester.pump(kAddressBookRefreshInterval + const Duration(seconds: 1));
      await tester.pump();
      expect(find.byKey(const ValueKey('book-load-error')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      client.clearFailures();
      await tester.pump(kAddressBookRefreshInterval + const Duration(seconds: 1));
      await settle(tester);
      expect(find.byKey(const ValueKey('book-load-error')), findsNothing);
      expect(_entry('entry-1'), findsOneWidget);
    });

    testWidgets('the half-minute refresh that fails marks the list as out of date', (
      tester,
    ) async {
      final client = await _pumpBooks(tester);
      client.failNext('entries', const KdError(KdErrorCode.network));
      await tester.pump(kAddressBookRefreshInterval + const Duration(seconds: 1));
      await tester.pump();
      expect(_staleLine, findsOneWidget);
      expect(_entry('entry-1'), findsOneWidget);
      await tester.pump(kAddressBookRefreshInterval + const Duration(seconds: 1));
      await tester.pump();
      expect(_staleLine, findsNothing);
    });

    testWidgets('pulling down reconnects the server and reads the books, then lets go', (
      tester,
    ) async {
      final client = await _pumpBooks(tester);
      final before = client.entryRequests;
      await _pullBooks(tester);
      await tester.pumpAndSettle();
      expect(client.reconnectCalls, 1);
      expect(client.entryRequests, before + 1);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    });

    testWidgets('pulling down while the server is down ends, and the list stays', (tester) async {
      final client = await _pumpBooks(tester);
      client.failNext('addressBooks', const KdError(KdErrorCode.network));
      await _pullBooks(tester);
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
      expect(_staleLine, findsOneWidget);
      expect(_entry('entry-1'), findsOneWidget);
    });

    testWidgets('the server coming back and the app coming back read it again', (tester) async {
      final client = await _pumpBooks(tester);
      final before = client.entryRequests;
      client.simulateServerOffline();
      await tester.pump(const Duration(milliseconds: 50));
      expect(client.entryRequests, before);
      client.setServerStatus(const ServerStatus.online('desk-1'));
      await tester.pumpAndSettle();
      expect(client.entryRequests, before + 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(client.entryRequests, before + 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(client.entryRequests, before + 2);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('an account that is still being restored', () {
    testWidgets('keeps the loading state for as long as it takes, on every page', (tester) async {
      final client = await pumpAccount(
        tester,
        const HomePage(),
        account: MockAccounts.plain,
        settle: false,
        setup: (c) => c.beginAccountRestore(),
      );
      await settle(tester);
      for (var i = 0; i < 6; i++) {
        // Minutes pass with the server out of reach; the account is still on its way.
        await tester.pump(const Duration(seconds: 30));
        expect(find.byKey(const ValueKey('header-restoring')), findsOneWidget);
        expect(find.text('Loading your devices…'), findsOneWidget);
        expect(find.byKey(const ValueKey('my-devices-sign-in')), findsNothing);
        expect(find.byKey(const ValueKey('header-sign-in')), findsNothing);
        expect(find.byType(AccountHeaderEntry), findsOneWidget);
      }
      expect(client.deviceRequests, 0);

      // The server is back and the account is confirmed: the list comes without a sign-in.
      client.signedInAccount = MockAccounts.plain;
      await settle(tester);
      expect(find.text('Loading your devices…'), findsNothing);
      expect(_device('office-pc'), findsOneWidget);
      expect(client.deviceRequests, 1);
    });

    testWidgets('the address book waits too, without asking to sign in', (tester) async {
      final client = await pumpAccount(
        tester,
        AddressBookPage(onConnect: (context, id, {viewOnly = false}) {}),
        account: MockAccounts.plain,
        settle: false,
        setup: (c) => c.beginAccountRestore(),
      );
      await settle(tester);
      await tester.pump(const Duration(minutes: 3));
      expect(find.byKey(const ValueKey('book-signed-out')), findsNothing);
      expect(find.byKey(const ValueKey('book-sign-in')), findsNothing);
      client.signedInAccount = MockAccounts.plain;
      await settle(tester);
      expect(_entry('entry-1'), findsOneWidget);
    });

    testWidgets('when the server says it is not valid, the invitation comes', (tester) async {
      final client = await pumpAccount(
        tester,
        const HomePage(),
        account: MockAccounts.plain,
        settle: false,
        setup: (c) => c.beginAccountRestore(),
      );
      await settle(tester);
      await tester.pump(const Duration(minutes: 2));
      client.signedInAccount = null;
      await settle(tester);
      expect(find.byKey(const ValueKey('my-devices-sign-in')), findsOneWidget);
      expect(find.byKey(const ValueKey('header-sign-in')), findsOneWidget);
    });
  });

  testWidgets('the server coming back while a read is on its way adds one read, no more', (
    tester,
  ) async {
    final client = await _pumpDevices(tester);
    final gate = Completer<void>();
    client.deviceGate = gate;
    final before = client.deviceRequests;
    client.setServerStatus(const ServerStatus.offline());
    await tester.pump();
    client.setServerStatus(const ServerStatus.online('desk-1'));
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    expect(client.deviceRequests, before + 1);
    expect(_device('office-pc'), findsOneWidget);
  });
}
