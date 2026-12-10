import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/account/account_card.dart';

import '_account_harness.dart';
import '_card_harness.dart';

const _stale = ValueKey('account-list-stale');
const _staleText = "Can't reach the server. Showing the last list.";

/// First line of the note the card shows while signed out.
const _signedOutLead = 'You can connect by ID without signing in.';

int _deviceCalls(AccountEnv env) => env.client.mockAccountCalls.where((c) => c == 'devices').length;

Future<void> _openBooks(WidgetTester tester) async {
  await tester.tap(find.text('Address books'));
  await settleCard(tester);
}

void main() {
  group('devices that cannot be refreshed', () {
    testWidgets('keep the last list, with one line and a retry', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      expect(find.byKey(_stale), findsNothing);

      env.client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);

      expect(find.byKey(_stale), findsOneWidget);
      expect(find.text(_staleText), findsOneWidget);
      // What was loaded stays, and no block of error takes its place.
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text("Couldn't load your devices"), findsNothing);
      expect(find.byType(MaterialBanner), findsNothing);

      await tester.tap(find.descendant(of: find.byKey(_stale), matching: find.text('Retry')));
      await settleCard(tester);
      expect(find.byKey(_stale), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
      expect(_deviceCalls(env), 2);
    });

    testWidgets('the refresh that runs by itself notes a failure too, and clears it later', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(tester);

      env.client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.pump(kDevicesRefreshInterval + const Duration(seconds: 1));
      await settleCard(tester);
      expect(find.text(_staleText), findsOneWidget);
      expect(find.text('Office PC'), findsOneWidget);

      await tester.pump(kDevicesRefreshInterval);
      await settleCard(tester);
      expect(find.byKey(_stale), findsNothing);
      expect(_deviceCalls(env), 2);
    });

    testWidgets('a list that never loaded shows the whole error and a retry', (tester) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.failNext('devices', const KdError(KdErrorCode.network)),
      );
      expect(find.text("Couldn't load your devices"), findsOneWidget);
      expect(find.byKey(_stale), findsNothing);
      expect(find.text('Office PC'), findsNothing);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Retry'));
      await settleCard(tester);
      expect(find.text('Office PC'), findsOneWidget);
      expect(_deviceCalls(env), 1);
    });

    testWidgets('a session that ended is not a connection problem', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      env.client.failNext('devices', const KdError(KdErrorCode.notSignedIn));
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      expect(find.text(_signedOutLead), findsOneWidget);
      expect(find.byKey(_stale), findsNothing);
    });

    testWidgets('the line does not push the list about: it makes room smoothly', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      final before = tester.getTopLeft(find.text('Office PC')).dy;
      env.client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pump();
      await tester.pump();
      // Mid-way the line is still growing.
      await tester.pump(const Duration(milliseconds: 20));
      final during = tester.getTopLeft(find.text('Office PC')).dy;
      await tester.pump(const Duration(milliseconds: 400));
      final after = tester.getTopLeft(find.text('Office PC')).dy;
      expect(after, greaterThan(before));
      expect(during, lessThan(after));
    });

    testWidgets('read in Chinese and dark', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      await env.useChineseAndDark(tester);
      env.client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byTooltip('刷新'));
      await settleCard(tester);
      expect(find.text('暂时连不上服务器，显示的是上次的列表'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the lists read themselves again', () {
    testWidgets('when the server comes back', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      expect(_deviceCalls(env), 1);

      env.client.simulateServerOffline();
      await settleCard(tester);
      // Going away is no reason to read anything.
      expect(_deviceCalls(env), 1);

      env.client.mockAccountDevices = [
        ...env.client.mockAccountDevices,
        const AccountDevice(id: 'new-one', name: 'Brand new PC', platform: 'windows', online: true),
      ];
      env.client.setServerStatus(const ServerStatus.online('desk-482907'));
      await settleCard(tester);
      expect(_deviceCalls(env), 2);
      expect(find.text('Brand new PC'), findsOneWidget);
    });

    testWidgets('and clears the line that said the server was out of reach', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      env.client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      expect(find.text(_staleText), findsOneWidget);

      env.client.simulateServerDisconnect(retryDelay: const Duration(seconds: 2));
      await settleCard(tester);
      await tester.pump(const Duration(seconds: 3));
      await settleCard(tester);
      expect(find.byKey(_stale), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
    });

    testWidgets('and so does the open address book', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      await _openBooks(tester);
      final before = env.client.entryRequests;

      env.client.simulateServerOffline();
      await settleCard(tester);
      env.client.setServerStatus(const ServerStatus.online('desk-482907'));
      await settleCard(tester);
      expect(env.client.entryRequests, greaterThan(before));
    });

    testWidgets('a server that was never away changes nothing', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      env.client.setServerStatus(const ServerStatus.online('desk-482907'));
      await settleCard(tester);
      expect(_deviceCalls(env), 1);
    });
  });

  group('address books', () {
    testWidgets('a first load that failed is tried again by the periodic refresh', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(tester);
      env.client.failNext('addressBooks', const KdError(KdErrorCode.network));
      await _openBooks(tester);
      expect(find.text("Couldn't load the address books"), findsOneWidget);

      await tester.pump(kDevicesRefreshInterval + const Duration(seconds: 1));
      await settleCard(tester);
      // No block of error any more, and it never flashed a loading bar to get here.
      expect(find.text("Couldn't load the address books"), findsNothing);
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('Office PC'), findsWidgets);
    });

    testWidgets('and keeps trying when that fails too', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      env.client.failNext('addressBooks', const KdError(KdErrorCode.network));
      await _openBooks(tester);
      expect(find.text("Couldn't load the address books"), findsOneWidget);

      env.client.failNext('addressBooks', const KdError(KdErrorCode.network));
      await tester.pump(kDevicesRefreshInterval + const Duration(seconds: 1));
      await settleCard(tester);
      expect(find.text("Couldn't load the address books"), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tester.pump(kDevicesRefreshInterval);
      await settleCard(tester);
      expect(find.text("Couldn't load the address books"), findsNothing);
      expect(find.text('Work'), findsOneWidget);
    });

    testWidgets('keep the last entries, with the same line, when a refresh fails', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(tester);
      await _openBooks(tester);
      expect(find.text('Office PC'), findsWidgets);

      env.client.failNext('entries', const KdError(KdErrorCode.network));
      await tester.pump(kDevicesRefreshInterval + const Duration(seconds: 1));
      await settleCard(tester);
      expect(find.text(_staleText), findsOneWidget);
      expect(find.text('Office PC'), findsWidgets);

      await tester.tap(find.descendant(of: find.byKey(_stale), matching: find.text('Retry')));
      await settleCard(tester);
      expect(find.byKey(_stale), findsNothing);
      expect(find.text('Office PC'), findsWidgets);
    });
  });
}
