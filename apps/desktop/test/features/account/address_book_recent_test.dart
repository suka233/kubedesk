import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/account/account_card.dart' show kDevicesRefreshInterval;

import '_account_harness.dart';
import '_card_harness.dart';

Future<(AccountEnv, ConnectLog)> _openBooks(
  WidgetTester tester, {
  double? width,
  Size size = const Size(1100, 1400),
  void Function(AccountEnv env)? prepare,
}) async {
  final result = await pumpAccountCard(tester, width: width, size: size, prepare: prepare);
  await tester.tap(find.text('Address books'));
  await settleCard(tester);
  return result;
}

Future<void> _openPicker(
  WidgetTester tester, {
  String label = 'Add from recent connections…',
}) async {
  await tester.tap(find.widgetWithText(OutlinedButton, label));
  await settleCard(tester);
}

Finder _row(String id) => find.byKey(ValueKey('picker-$id'));

Finder _checkbox(String id) => find.descendant(of: _row(id), matching: find.byType(Checkbox));

bool _checked(WidgetTester tester, String id) =>
    tester.widget<Checkbox>(_checkbox(id)).value == true;

Future<List<AddressBookEntry>> _entries(AccountEnv env, String bookId) =>
    env.client.account.entries(bookId);

void main() {
  group('add from recent connections', () {
    testWidgets('lists the recent devices and marks the ones the book already has', (tester) async {
      await _openBooks(tester);
      await _openPicker(tester);

      expect(find.text('Adding to “Work”'), findsOneWidget);
      for (final id in ['office-pc', 'design-imac', 'build-box']) {
        expect(
          find.descendant(of: _row(id), matching: find.text('Already in the book')),
          findsOneWidget,
          reason: id,
        );
        expect(tester.widget<Checkbox>(_checkbox(id)).onChanged, isNull, reason: id);
      }
      for (final id in ['mac-mini', 'front-desk']) {
        expect(tester.widget<Checkbox>(_checkbox(id)).onChanged, isNotNull, reason: id);
        expect(find.descendant(of: _row(id), matching: find.text(id)), findsOneWidget);
      }
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Add')).onPressed,
        isNull,
      );
    });

    testWidgets('the chosen devices are added with their local alias', (tester) async {
      final (env, _) = await _openBooks(
        tester,
        prepare: (env) => unawaited(env.client.setRecentAlias('front-desk', 'Lobby')),
      );
      await _openPicker(tester);

      // The alias shows in the list, with the ID underneath.
      expect(find.descendant(of: _row('front-desk'), matching: find.text('Lobby')), findsOneWidget);
      await tester.tap(_row('mac-mini'));
      await tester.tap(_row('front-desk'));
      await tester.pump();
      expect(find.text('2 selected'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Add 2'));
      await settleCard(tester);
      await tester.pump(const Duration(milliseconds: 400));

      final entries = (await tester.runAsync(() => _entries(env, 'book-1')))!;
      expect(entries.map((e) => e.deviceId), containsAll(['mac-mini', 'front-desk']));
      expect(entries.firstWhere((e) => e.deviceId == 'front-desk').alias, 'Lobby');
      expect(entries.firstWhere((e) => e.deviceId == 'mac-mini').alias, isNull);
      // The dialog closed, the toast says how many, and the list shows them.
      expect(find.text('Added 2 devices'), findsOneWidget);
      expect(find.text('Add from recent connections'), findsNothing);
      expect(find.text('Lobby'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('select all takes every device that can be added', (tester) async {
      await _openBooks(tester);
      await _openPicker(tester);
      await tester.tap(find.byKey(const ValueKey('picker-select-all')));
      await tester.pump();
      expect(_checked(tester, 'mac-mini'), isTrue);
      expect(_checked(tester, 'front-desk'), isTrue);
      expect(_checked(tester, 'office-pc'), isFalse);
      expect(find.widgetWithText(FilledButton, 'Add 2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('picker-select-all')));
      await tester.pump();
      expect(find.widgetWithText(FilledButton, 'Add'), findsOneWidget);
    });

    testWidgets('a failed device stays selected and a retry adds it', (tester) async {
      final (env, _) = await _openBooks(tester);
      await _openPicker(tester);
      await tester.tap(find.byKey(const ValueKey('picker-select-all')));
      await tester.pump();
      // The first device in the list fails, the second goes through.
      env.client.failNext('addEntry', const KdError(KdErrorCode.network));
      await tester.tap(find.widgetWithText(FilledButton, 'Add 2'));
      await settleCard(tester);
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Added 1, 1 failed. Select the failed ones to try again.'), findsOneWidget);
      expect(find.descendant(of: _row('mac-mini'), matching: find.text('Failed')), findsOneWidget);
      expect(find.descendant(of: _row('front-desk'), matching: find.text('Added')), findsOneWidget);
      expect(_checked(tester, 'mac-mini'), isTrue);
      expect(_checked(tester, 'front-desk'), isFalse);

      await tester.tap(find.widgetWithText(FilledButton, 'Add 1'));
      await settleCard(tester);
      await tester.pump(const Duration(milliseconds: 400));
      final entries = (await tester.runAsync(() => _entries(env, 'book-1')))!;
      expect(entries.map((e) => e.deviceId), containsAll(['mac-mini', 'front-desk']));
      expect(find.text('Added 2 devices'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('nothing left to add says so', (tester) async {
      final (env, _) = await _openBooks(tester);
      await tester.runAsync(() async {
        await env.client.addEntry('book-1', deviceId: 'mac-mini');
        await env.client.addEntry('book-1', deviceId: 'front-desk');
      });
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      await _openPicker(tester);
      expect(find.text('Nothing to add'), findsOneWidget);
      expect(
        find.text('Every device you connected to recently is already in this address book.'),
        findsOneWidget,
      );
    });

    testWidgets('without recent connections it explains where they come from', (tester) async {
      final (env, _) = await _openBooks(tester);
      await tester.runAsync(() async {
        for (final r in List.of(env.client.currentRecentConnections)) {
          await env.client.removeRecentConnection(r.peerId);
        }
      });
      await _openPicker(tester);
      expect(find.text('Devices you connect to show up here, ready to add.'), findsOneWidget);
    });

    testWidgets('an empty book offers the same action', (tester) async {
      final (env, _) = await _openBooks(tester);
      await tester.runAsync(() async {
        final book = await env.client.createAddressBook('Lab');
        expect(book.name, 'Lab');
      });
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      await tester.tap(find.byTooltip('Choose address book'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Lab').last);
      await settleCard(tester);
      expect(find.text('This address book has no devices yet'), findsOneWidget);
      await _openPicker(tester);
      expect(find.text('Adding to “Lab”'), findsOneWidget);
      expect(tester.widget<Checkbox>(_checkbox('office-pc')).onChanged, isNotNull);
    });

    testWidgets('a lost sign-in closes the picker', (tester) async {
      final (env, _) = await _openBooks(tester);
      await _openPicker(tester);
      await tester.tap(_row('mac-mini'));
      await tester.pump();
      env.client.failNext('addEntry', const KdError(KdErrorCode.notSignedIn));
      await tester.tap(find.widgetWithText(FilledButton, 'Add 1'));
      await settleCard(tester);
      await tester.pumpAndSettle();
      expect(find.text('Add from recent connections'), findsNothing);
    });

    testWidgets('Chinese, dark and narrow: no overflow', (tester) async {
      final (env, _) = await _openBooks(tester, size: const Size(420, 900), width: 380);
      await env.useChineseAndDark(tester);
      await tester.runAsync(
        () => env.client.setRecentAlias('front-desk', '前台那台电脑，放在大门口左边的柜子上'),
      );
      await _openPicker(tester, label: '从最近连接添加…');
      expect(find.text('从最近连接添加'), findsOneWidget);
      expect(find.text('加入「Work」'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('picker-select-all')));
      await tester.pump();
      expect(find.text('添加 2 台'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('entries show the online state the server reports', () {
    Finder row(String text) => find.ancestor(of: find.text(text), matching: find.byType(Row)).first;
    Finder state(String text, String label) =>
        find.descendant(of: row(text), matching: find.text(label));

    testWidgets('true is online, false is offline, null shows no state at all', (tester) async {
      final (env, _) = await _openBooks(tester);
      env.client.entryPresence.addAll({'office-pc': true, 'design-imac': false});
      await tester.runAsync(() => env.client.addEntry('book-1', deviceId: 'unlisted-box'));
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);

      expect(state('office-pc', 'Online'), findsOneWidget);
      expect(state('office-pc', 'Offline'), findsNothing);
      expect(state('design-imac', 'Offline'), findsOneWidget);
      expect(state('design-imac', 'Online'), findsNothing);
      // `build-box` and `unlisted-box` are answered null by the pretend server.
      env.client.entryPresence.addAll({'build-box': null, 'unlisted-box': null});
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      for (final id in ['build-box', 'unlisted-box']) {
        expect(state(id, 'Online'), findsNothing, reason: id);
        expect(state(id, 'Offline'), findsNothing, reason: id);
      }
    });

    testWidgets('the account devices and recent connections no longer decide', (tester) async {
      await _openBooks(
        tester,
        prepare: (env) {
          // The account says `office-pc` is offline and `build-box` online, and the
          // recent list says `design-imac` is online. None of that is consulted.
          env.client.mockAccountDevices = const [
            AccountDevice(id: 'office-pc', name: 'Office PC', platform: 'windows', online: false),
            AccountDevice(id: 'build-box', name: 'Build box', platform: 'linux', online: true),
          ];
          env.client.entryPresence.addAll({
            'office-pc': true,
            'build-box': null,
            'design-imac': null,
          });
        },
      );
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      expect(state('office-pc', 'Online'), findsOneWidget);
      expect(state('build-box', 'Online'), findsNothing);
      expect(state('build-box', 'Offline'), findsNothing);
      expect(find.text('Offline'), findsNothing);
      expect(find.text('Online'), findsOneWidget);
    });

    testWidgets('the open book is read again in the background, so states stay current', (
      tester,
    ) async {
      final (env, _) = await _openBooks(tester);
      env.client.entryPresence['office-pc'] = true;
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      expect(state('office-pc', 'Online'), findsOneWidget);

      env.client.entryPresence['office-pc'] = false;
      await tester.pump(kDevicesRefreshInterval + const Duration(seconds: 1));
      await settleCard(tester);
      expect(state('office-pc', 'Offline'), findsOneWidget);
      expect(state('office-pc', 'Online'), findsNothing);
    });

    testWidgets('a failed background read keeps what is shown', (tester) async {
      final (env, _) = await _openBooks(tester);
      env.client.entryPresence['office-pc'] = true;
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      env.client.failNext('entries', const KdError(KdErrorCode.network));
      await tester.pump(kDevicesRefreshInterval + const Duration(seconds: 1));
      await settleCard(tester);
      expect(state('office-pc', 'Online'), findsOneWidget);
      expect(find.text("Couldn't load the address books"), findsNothing);
    });
  });
}
