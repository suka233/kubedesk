import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/account_support.dart' show AccountErrorCode;
import 'package:kubedesk_mobile/features/account/address_book_page.dart';
import 'package:kubedesk_mobile/features/home/device_tile.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

/// What the page asked to connect to: the device ID and whether view-only.
typedef _Connect = (String, bool);

Finder _entry(String id) => find.byKey(ValueKey('entry-$id'));

Finder _text(String id, String text) => find.descendant(of: _entry(id), matching: find.text(text));

/// The `online` the row's tile was drawn with.
bool? _dot(WidgetTester tester, String id) => tester
    .widget<DeviceTile>(find.descendant(of: _entry(id), matching: find.byType(DeviceTile)))
    .online;

Future<AccountSpyClient> _pump(
  WidgetTester tester, {
  List<_Connect>? connected,
  String? account = MockAccounts.plain,
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  void Function(AccountSpyClient client)? setup,
}) => pumpAccount(
  tester,
  AddressBookPage(
    onConnect: connected == null
        ? (context, id, {viewOnly = false}) {}
        : (context, id, {viewOnly = false}) => connected.add((id, viewOnly)),
  ),
  account: account,
  size: size,
  textScale: textScale,
  language: language,
  theme: theme,
  setup: setup,
);

Future<void> _open(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await settle(tester);
}

Future<void> _more(WidgetTester tester, String id) =>
    _open(tester, find.descendant(of: _entry(id), matching: find.byIcon(Icons.more_horiz_rounded)));

Future<void> _chooseBook(WidgetTester tester, String name) async {
  await _open(tester, find.byKey(const ValueKey('book-bar')));
  await tester.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text(name)));
  await settle(tester);
}

Future<void> _typeAndSave(WidgetTester tester, String text, {String key = 'book-text-save'}) async {
  await tester.enterText(find.byKey(const ValueKey('book-text')), text);
  await tester.pump();
  await tester.tap(find.byKey(ValueKey(key)));
  await settle(tester);
}

void main() {
  testWidgets('restoring: loads instead of inviting to sign in, then shows the books', (
    tester,
  ) async {
    final client = await pumpAccount(
      tester,
      AddressBookPage(onConnect: (context, id, {viewOnly = false}) {}),
      account: MockAccounts.plain,
      settle: false,
      setup: (client) => client.beginAccountRestore(),
    );
    await settle(tester);
    expect(find.text('Loading your address books…'), findsOneWidget);
    expect(find.byKey(const ValueKey('book-signed-out')), findsNothing);
    expect(find.byKey(const ValueKey('book-sign-in')), findsNothing);
    expect(client.entryRequests, 0);

    client.signedInAccount = MockAccounts.plain;
    await settle(tester);
    expect(find.text('Loading your address books…'), findsNothing);
    expect(find.text('Work'), findsOneWidget);
  });

  group('signed out', () {
    testWidgets('invites to sign in and asks the server for nothing', (tester) async {
      final client = await _pump(tester, account: null);
      expect(find.text('Address books'), findsOneWidget);
      expect(find.byKey(const ValueKey('book-signed-out')), findsOneWidget);
      expect(find.text('Sign in to open your address books'), findsOneWidget);
      expect(find.byKey(const ValueKey('book-sign-in')), findsOneWidget);
      expect(client.entryRequests, 0);
      expect(find.byKey(const ValueKey('book-bar')), findsNothing);
    });

    testWidgets('signing in from the page shows the books at once', (tester) async {
      final client = await _pump(tester, account: null);
      await tester.tap(find.byKey(const ValueKey('book-sign-in')));
      await settle(tester);
      await fillSignIn(tester, 'alex', MockAccounts.password);
      await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
      await settle(tester);
      expect(client.currentUser, isNotNull);
      expect(find.byKey(const ValueKey('book-signed-out')), findsNothing);
      expect(find.text('Work'), findsOneWidget);
      expect(_entry('entry-1'), findsOneWidget);
    });

    testWidgets('signing out while the page is open falls back to the invitation', (tester) async {
      final client = await _pump(tester);
      expect(_entry('entry-1'), findsOneWidget);
      await client.signOut();
      await settle(tester);
      expect(find.byKey(const ValueKey('book-signed-out')), findsOneWidget);
      expect(_entry('entry-1'), findsNothing);
    });

    testWidgets('a sign-in that ran out while the page was open asks again', (tester) async {
      final client = await _pump(tester);
      client.failNext('entries', const KdError(KdErrorCode.notSignedIn));
      await tester.tap(find.byKey(const ValueKey('book-refresh')));
      await settle(tester);
      expect(find.byKey(const ValueKey('book-signed-out')), findsOneWidget);
    });
  });

  group('the list', () {
    testWidgets('shows the name or alias, the ID and the online state of each device', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('3 devices'), findsOneWidget);
      // An alias is the name; the ID follows with the state.
      expect(_text('entry-1', 'Office PC'), findsOneWidget);
      expect(
        find.descendant(of: _entry('entry-1'), matching: find.textContaining('office-pc')),
        findsOneWidget,
      );
      expect(_text('entry-1', 'Online'), findsNothing, reason: 'state is part of one line');
      expect(
        find.descendant(of: _entry('entry-1'), matching: find.textContaining('Online')),
        findsOneWidget,
      );
      // Without an alias the account's name for the device is used.
      expect(_text('entry-3', 'Build box'), findsOneWidget);
      expect(
        find.descendant(of: _entry('entry-3'), matching: find.textContaining('Offline')),
        findsOneWidget,
      );
    });

    testWidgets('true is online, false is offline, null shows no dot and no word', (tester) async {
      await _pump(
        tester,
        setup: (client) => client.entryPresence.addAll({
          'office-pc': true,
          'design-imac': false,
          'build-box': null,
        }),
      );
      expect(_dot(tester, 'entry-1'), isTrue);
      expect(_dot(tester, 'entry-2'), isFalse);
      expect(_dot(tester, 'entry-3'), isNull);
      String line(String id) => find
          .descendant(of: _entry(id), matching: find.byType(Text))
          .evaluate()
          .map((e) => ((e.widget as Text).data ?? (e.widget as Text).textSpan?.toPlainText() ?? ''))
          .join('|');
      expect(line('entry-1'), contains('Online'));
      expect(line('entry-2'), contains('Offline'));
      expect(line('entry-3'), isNot(contains('Online')));
      expect(line('entry-3'), isNot(contains('Offline')));
      // The ID is still there, so the row says which device it is.
      expect(line('entry-3'), contains('build-box'));
    });

    testWidgets('what the account and recent connections know does not decide the state', (
      tester,
    ) async {
      // The account lists `office-pc` as online and the recent list says `build-box`
      // is offline; the server's answer for the entries is what is shown.
      await _pump(
        tester,
        setup: (client) => client.entryPresence.addAll({'office-pc': false, 'build-box': true}),
      );
      expect(_dot(tester, 'entry-1'), isFalse);
      expect(_dot(tester, 'entry-3'), isTrue);
    });

    testWidgets('the icon of each row is the platform the server reports for the entry', (
      tester,
    ) async {
      await _pump(
        tester,
        setup: (client) => client.entryDevice.addAll({
          'office-pc': (platform: DevicePlatform.windows, deviceName: 'Office PC'),
          'design-imac': (platform: DevicePlatform.macos, deviceName: 'Design iMac'),
          'build-box': (platform: DevicePlatform.linux, deviceName: 'Build box'),
        }),
      );
      IconData icon(String id) => tester
          .widget<DeviceTile>(find.descendant(of: _entry(id), matching: find.byType(DeviceTile)))
          .icon;
      expect(icon('entry-1'), Icons.window_rounded);
      expect(icon('entry-2'), Icons.laptop_mac_rounded);
      expect(icon('entry-3'), Icons.terminal_rounded);
    });

    testWidgets(
      'a platform the server does not tell is the plain device icon, whatever else knows',
      (
        tester,
      ) async {
        // The account lists office-pc as a Windows PC and it is in the recent list,
        // but the entry says nothing: no other source is consulted.
        final client = await _pump(
          tester,
          setup: (client) => client.entryDevice['office-pc'] = (platform: null, deviceName: null),
        );
        final tile = tester.widget<DeviceTile>(
          find.descendant(of: _entry('entry-1'), matching: find.byType(DeviceTile)),
        );
        expect(tile.icon, Icons.devices_other_rounded);
        expect(client.deviceRequests, 0, reason: 'the page no longer reads the account devices');
      },
    );

    testWidgets('the name the server reports is the title without an alias, or the second line', (
      tester,
    ) async {
      await _pump(
        tester,
        setup: (client) => client.entryDevice.addAll({
          'office-pc': (platform: DevicePlatform.windows, deviceName: 'Reception PC'),
          'build-box': (platform: DevicePlatform.linux, deviceName: 'Rack 4'),
        }),
      );
      // entry-1 has the alias "Office PC": the reported name goes under it.
      expect(_text('entry-1', 'Office PC'), findsOneWidget);
      expect(_text('entry-1', 'Reception PC'), findsOneWidget);
      // entry-3 has none: the reported name is the title.
      expect(_text('entry-3', 'Rack 4'), findsOneWidget);
      expect(_text('entry-3', 'Build box'), findsNothing);
    });

    testWidgets('a name that only repeats the ID is not a name', (tester) async {
      await _pump(
        tester,
        setup: (client) => client.entryDevice['build-box'] = (
          platform: DevicePlatform.linux,
          deviceName: ' Build-Box ',
        ),
      );
      expect(_text('entry-3', 'build-box'), findsOneWidget);
    });

    testWidgets('an ID the account and recents do not know is shown as the title', (tester) async {
      final client = await _pump(tester);
      await client.addEntry('book-1', deviceId: 'lab-node-77');
      await tester.tap(find.byKey(const ValueKey('book-refresh')));
      await settle(tester);
      expect(find.text('4 devices'), findsOneWidget);
      expect(_text('entry-101', 'lab-node-77'), findsOneWidget);
      // The mock has no presence for it: null, so no state is shown.
      expect(_dot(tester, 'entry-101'), isNull);
    });

    testWidgets('the online states are read again in the background', (tester) async {
      final client = await _pump(
        tester,
        setup: (client) => client.entryPresence['office-pc'] = true,
      );
      expect(_dot(tester, 'entry-1'), isTrue);
      final before = client.entryRequests;
      client.entryPresence['office-pc'] = false;
      await tester.pump(kAddressBookRefreshInterval + const Duration(seconds: 1));
      await settle(tester);
      expect(client.entryRequests, greaterThan(before));
      expect(_dot(tester, 'entry-1'), isFalse);
    });

    testWidgets('a failed background read keeps the list as it was', (tester) async {
      final client = await _pump(
        tester,
        setup: (client) => client.entryPresence['office-pc'] = true,
      );
      client.failNext('entries', const KdError(KdErrorCode.network));
      await tester.pump(kAddressBookRefreshInterval + const Duration(seconds: 1));
      await settle(tester);
      expect(_dot(tester, 'entry-1'), isTrue);
      expect(find.byKey(const ValueKey('book-load-error')), findsNothing);
    });

    testWidgets('a failed load explains itself and can be retried', (tester) async {
      final client = await _pump(
        tester,
        setup: (client) => client.failNext('addressBooks', const KdError(KdErrorCode.network)),
      );
      expect(find.byKey(const ValueKey('book-load-error')), findsOneWidget);
      expect(find.text("Couldn't load the address books"), findsOneWidget);
      expect(find.text("Can't reach the server."), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(find.byKey(const ValueKey('book-load-error')), findsNothing);
      expect(_entry('entry-1'), findsOneWidget);
      expect(client.currentUser, isNotNull);
    });

    testWidgets('an empty book is explained', (tester) async {
      final client = await _pump(tester);
      final book = await client.createAddressBook('Lab');
      await tester.tap(find.byKey(const ValueKey('book-refresh')));
      await settle(tester);
      await _chooseBook(tester, book.name);
      expect(find.text('This address book is empty'), findsOneWidget);
      expect(find.text('No devices'), findsOneWidget);
      expect(find.byKey(const ValueKey('book-add-recent')), findsOneWidget);
    });
  });

  group('connecting', () {
    testWidgets('a tap connects to that device', (tester) async {
      final connected = <_Connect>[];
      await _pump(tester, connected: connected);
      await _open(tester, _entry('entry-1'));
      expect(connected, [('office-pc', false)]);
    });

    testWidgets('the actions offer a view-only connection too', (tester) async {
      final connected = <_Connect>[];
      await _pump(tester, connected: connected);
      await _more(tester, 'entry-2');
      await tester.tap(find.text('Connect (view only)'));
      await settle(tester);
      expect(connected, [('design-imac', true)]);
    });

    testWidgets('a long press opens the same actions', (tester) async {
      await _pump(tester);
      await tester.longPress(_entry('entry-1'));
      await settle(tester);
      expect(find.text('Remove from address book'), findsOneWidget);
    });

    testWidgets('by default it runs the usual connection flow and opens the session', (
      tester,
    ) async {
      final client = await pumpAccount(
        tester,
        const AddressBookPage(),
        account: MockAccounts.plain,
      );
      await _open(tester, _entry('entry-1'));
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions.single.peerId, 'office-pc');
    });
  });

  group('books', () {
    testWidgets('the sheet lists the books, with a check on the chosen one', (tester) async {
      await _pump(tester);
      await _open(tester, find.byKey(const ValueKey('book-bar')));
      expect(find.byKey(const ValueKey('book-book-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('book-book-2')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('book-book-1')),
          matching: find.byIcon(Icons.check_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('choosing another book shows its devices', (tester) async {
      await _pump(tester);
      await _chooseBook(tester, 'Home');
      expect(find.text('1 device'), findsOneWidget);
      expect(_text('entry-4', 'Living room Mac'), findsOneWidget);
      expect(_entry('entry-1'), findsNothing);
    });

    testWidgets('a new book is made from the sheet and chosen', (tester) async {
      final client = await _pump(tester);
      await _open(tester, find.byKey(const ValueKey('book-bar')));
      await tester.tap(find.byKey(const ValueKey('book-new')));
      await settle(tester);
      // Nothing to save while the name is empty.
      await tester.enterText(find.byKey(const ValueKey('book-text')), '   ');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('book-text-save'))).onPressed,
        isNull,
      );
      await _typeAndSave(tester, ' Lab ');
      expect((await client.addressBooks()).map((b) => b.name), contains('Lab'));
      expect(find.text('Lab'), findsOneWidget);
      expect(find.text('This address book is empty'), findsOneWidget);
    });

    testWidgets('a failed creation is explained in the sheet', (tester) async {
      final client = await _pump(tester);
      client.failNext('createAddressBook', const KdError(KdErrorCode.network));
      await _open(tester, find.byKey(const ValueKey('book-bar')));
      await tester.tap(find.byKey(const ValueKey('book-new')));
      await settle(tester);
      await _typeAndSave(tester, 'Lab');
      expect(find.byKey(const ValueKey('book-error')), findsOneWidget);
      expect(
        find.text("Couldn't reach the server. Check the connection and try again."),
        findsOneWidget,
      );
      // Still open, and a retry works.
      await tester.tap(find.byKey(const ValueKey('book-text-save')));
      await settle(tester);
      expect(find.byKey(const ValueKey('book-text')), findsNothing);
      expect(find.text('Lab'), findsOneWidget);
    });

    testWidgets('deleting asks first, names the book and picks another', (tester) async {
      final client = await _pump(tester);
      await _open(tester, find.byKey(const ValueKey('book-bar')));
      await tester.tap(find.byKey(const ValueKey('book-delete')));
      await settle(tester);
      expect(find.text('Delete “Work”?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect((await client.addressBooks()).length, 2);

      await _open(tester, find.byKey(const ValueKey('book-bar')));
      await tester.tap(find.byKey(const ValueKey('book-delete')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect((await client.addressBooks()).map((b) => b.name), ['Home']);
      expect(find.text('Home'), findsOneWidget);
      expect(_text('entry-4', 'Living room Mac'), findsOneWidget);
    });

    testWidgets('with no book at all the page offers to make the first', (tester) async {
      final client = await _pump(tester);
      for (final b in await client.addressBooks()) {
        await client.deleteAddressBook(b.id);
      }
      await tester.tap(find.byKey(const ValueKey('book-refresh')));
      await settle(tester);
      expect(find.text('No address books yet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book-create-first')));
      await settle(tester);
      // The name starts as "Favorites".
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('book-text'))).controller!.text,
        'Favorites',
      );
      await tester.tap(find.byKey(const ValueKey('book-text-save')));
      await settle(tester);
      expect(find.text('Favorites'), findsOneWidget);
      expect(find.text('This address book is empty'), findsOneWidget);
    });
  });

  group('adding from the recent connections', () {
    Future<void> openPicker(WidgetTester tester) =>
        _open(tester, find.byKey(const ValueKey('book-add-recent')));

    Finder pick(String id) => find.byKey(ValueKey('pick-$id'));

    testWidgets('devices already in the book are marked and cannot be picked', (tester) async {
      await _pump(tester);
      await openPicker(tester);
      expect(find.text('Adding to “Work”'), findsOneWidget);
      // The book holds office-pc, design-imac and build-box.
      for (final id in ['office-pc', 'design-imac', 'build-box']) {
        expect(
          find.descendant(of: pick(id), matching: find.textContaining('Already added')),
          findsOneWidget,
          reason: id,
        );
      }
      expect(
        find.descendant(of: pick('mac-mini'), matching: find.textContaining('Already added')),
        findsNothing,
      );
      await tester.tap(pick('office-pc'));
      await tester.pump();
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('pick-add'))).onPressed, isNull);
    });

    testWidgets('picked devices are added, named after the device, and shown at once', (
      tester,
    ) async {
      final client = await _pump(tester);
      await openPicker(tester);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('pick-add'))).onPressed, isNull);
      await tester.tap(pick('mac-mini'));
      await tester.tap(pick('front-desk'));
      await tester.pump();
      expect(find.text('Add 2 devices'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pick-add')));
      await settle(tester);

      expect(find.byKey(const ValueKey('pick-add')), findsNothing);
      expect(find.text('Added 2 devices'), findsOneWidget);
      expect(find.text('5 devices'), findsOneWidget);
      final entries = await client.entries('book-1');
      expect(entries.map((e) => e.deviceId), containsAll(['mac-mini', 'front-desk']));
      expect(entries.firstWhere((e) => e.deviceId == 'mac-mini').alias, 'Mac mini (living room)');
      expect(find.text('Mac mini (living room)'), findsOneWidget);
    });

    testWidgets('a local alias goes with the device', (tester) async {
      final client = await _pump(tester);
      await client.setRecentAlias('front-desk', 'Reception');
      await openPicker(tester);
      await tester.tap(pick('front-desk'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('pick-add')));
      await settle(tester);
      expect(
        (await client.entries('book-1')).firstWhere((e) => e.deviceId == 'front-desk').alias,
        'Reception',
      );
    });

    testWidgets('a failure is marked on its row and the rest can be retried', (tester) async {
      final client = await _pump(tester);
      await openPicker(tester);
      await tester.tap(pick('mac-mini'));
      await tester.tap(pick('front-desk'));
      await tester.pump();
      client.failNext('addEntry', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(const ValueKey('pick-add')));
      await settle(tester);

      expect(find.byKey(const ValueKey('pick-add')), findsOneWidget);
      expect(find.text('Added 1, but 1 could not be added. Try again?'), findsOneWidget);
      expect(
        find.descendant(of: pick('mac-mini'), matching: find.textContaining("Couldn't add")),
        findsOneWidget,
      );
      expect(
        find.descendant(of: pick('front-desk'), matching: find.textContaining('Added')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('pick-add')));
      await settle(tester);
      expect(find.byKey(const ValueKey('pick-add')), findsNothing);
      expect(
        (await client.entries('book-1')).map((e) => e.deviceId),
        containsAll(['mac-mini', 'front-desk']),
      );
    });

    testWidgets('cancelling adds nothing', (tester) async {
      final client = await _pump(tester);
      await openPicker(tester);
      await tester.tap(pick('mac-mini'));
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect((await client.entries('book-1')).length, 3);
      expect(find.text('Added 1 device'), findsNothing);
    });

    testWidgets('no recent connections, and all of them already in the book, are explained', (
      tester,
    ) async {
      final client = await _pump(tester);
      await _chooseBook(tester, 'Home');
      await openPicker(tester);
      // The Home book holds only mac-mini; the others can still be added.
      expect(pick('office-pc'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      for (final r in [...client.currentRecentConnections]) {
        await client.removeRecentConnection(r.peerId);
      }
      await tester.pump();
      await openPicker(tester);
      expect(
        find.text('No recent connections yet. Connect to a device first, then add it here.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await settle(tester);

      await _chooseBook(tester, 'Work');
      await client.setRecentAlias('office-pc', '');
      await client.addEntry('book-1', deviceId: 'extra-1');
      await client.connect(const ConnectRequest(peerId: 'office-pc'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('book-refresh')));
      await settle(tester);
      await openPicker(tester);
      expect(find.text('Every recent device is already in this address book.'), findsOneWidget);
    });
  });

  group('one entry', () {
    testWidgets('the alias can be changed and shows at once', (tester) async {
      final client = await _pump(tester);
      await _more(tester, 'entry-3');
      await tester.tap(find.byKey(const ValueKey('entry-alias')));
      await settle(tester);
      expect(find.text('Alias in “Work”'), findsOneWidget);
      expect(
        find.text('The alias is saved in the address book, so it follows your account.'),
        findsOneWidget,
      );
      await _typeAndSave(tester, ' CI box ');
      expect(find.text('Alias saved'), findsOneWidget);
      expect((await client.entries('book-1')).firstWhere((e) => e.id == 'entry-3').alias, 'CI box');
      expect(_text('entry-3', 'CI box'), findsOneWidget);
      // The device's own name follows on the second line.
      expect(_text('entry-3', 'Build box'), findsOneWidget);
    });

    testWidgets('clearing the alias falls back to the device name', (tester) async {
      final client = await _pump(tester);
      await _more(tester, 'entry-1');
      await tester.tap(find.byKey(const ValueKey('entry-alias')));
      await settle(tester);
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('book-text'))).controller!.text,
        'Office PC',
      );
      await _typeAndSave(tester, '');
      expect(find.text('Alias removed'), findsOneWidget);
      expect((await client.entries('book-1')).firstWhere((e) => e.id == 'entry-1').alias, isNull);
      expect(_text('entry-1', 'Office PC'), findsOneWidget);
    });

    testWidgets('a failed alias save stays in the sheet with the reason', (tester) async {
      final client = await _pump(tester);
      client.failNext('updateEntry', const KdError(AccountErrorCode.forbidden));
      await _more(tester, 'entry-1');
      await tester.tap(find.byKey(const ValueKey('entry-alias')));
      await settle(tester);
      await _typeAndSave(tester, 'Boss PC');
      expect(find.text("You can't change that address book."), findsOneWidget);
      expect(find.byKey(const ValueKey('book-text')), findsOneWidget);
    });

    testWidgets('removing asks first and removes only that entry', (tester) async {
      final client = await _pump(tester);
      await _more(tester, 'entry-2');
      await tester.tap(find.byKey(const ValueKey('entry-remove')));
      await settle(tester);
      expect(find.text('Remove “Design iMac”?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(_entry('entry-2'), findsOneWidget);

      await _more(tester, 'entry-2');
      await tester.tap(find.byKey(const ValueKey('entry-remove')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('book-confirm')));
      await settle(tester);
      expect(_entry('entry-2'), findsNothing);
      expect(_entry('entry-1'), findsOneWidget);
      expect(find.text('Removed from the address book'), findsOneWidget);
      expect((await client.entries('book-1')).map((e) => e.id), ['entry-1', 'entry-3']);
      expect(find.text('2 devices'), findsOneWidget);
    });
  });

  group('the way in', () {
    testWidgets('the home page has a button in the header of My devices', (tester) async {
      await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
      final link = find.byKey(const ValueKey('address-book-link'));
      expect(link, findsOneWidget);
      expect(find.descendant(of: link, matching: find.text('Address books')), findsOneWidget);
      // It sits on the line of the "My devices" title, above the list.
      final title = tester.getCenter(find.text('My devices')).dy;
      expect((tester.getCenter(link).dy - title).abs(), lessThan(8));
      expect(tester.getSize(link).height, greaterThanOrEqualTo(44));
      await tester.tap(link);
      await settle(tester);
      expect(find.byType(AddressBookPage), findsOneWidget);
      expect(_entry('entry-1'), findsOneWidget);
    });

    testWidgets('signed out, the same button leads to an invitation to sign in', (tester) async {
      await pumpAccount(tester, const HomePage(), account: null);
      final link = find.byKey(const ValueKey('address-book-link'));
      expect(link, findsOneWidget);
      await tester.tap(link);
      await settle(tester);
      expect(find.byKey(const ValueKey('book-signed-out')), findsOneWidget);
    });

    testWidgets('the account menu opens it too', (tester) async {
      await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
      await tester.tap(find.byKey(const ValueKey('header-account')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('account-menu-books')));
      await settle(tester);
      expect(find.byType(AddressBookPage), findsOneWidget);
    });
  });

  group('looks', () {
    for (final (name, size, scale) in [
      ('a small phone', kSmallPhone, 1.0),
      ('a small phone with large text', const Size(320, 568), 1.3),
      ('a typical phone', kPhone, 1.0),
    ]) {
      testWidgets('Chinese and dark on $name: list and every sheet fit', (tester) async {
        final client = await _pump(
          tester,
          size: size,
          textScale: scale,
          language: LanguageSetting.zh,
          theme: ThemeSetting.dark,
          setup: (client) => client.entryPresence.addAll({
            'office-pc': true,
            'design-imac': false,
            'build-box': null,
          }),
        );
        await client.addEntry(
          'book-1',
          deviceId: 'a-device-with-a-quite-long-identifier-0123456789',
          alias: '一个名字特别特别长的设备别名，用来检查一行放不下时的样子',
        );
        await tester.tap(find.byKey(const ValueKey('book-refresh')));
        await settle(tester);
        expect(find.text('地址簿'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // The actions of an entry.
        await _more(tester, 'entry-1');
        expect(find.text('从地址簿移除'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('entry-alias')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('取消'));
        await settle(tester);

        // The book sheet and the picker.
        await _open(tester, find.byKey(const ValueKey('book-bar')));
        expect(find.text('新建地址簿'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(10, 10));
        await settle(tester);
        await _open(tester, find.byKey(const ValueKey('book-add-recent')));
        expect(find.text('添加到“Work”'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('English light on a small phone, signed out', (tester) async {
      await _pump(tester, account: null, size: kSmallPhone, textScale: 1.3);
      expect(find.byKey(const ValueKey('book-signed-out')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a landscape phone keeps the list readable', (tester) async {
      await _pump(tester, size: kPhoneLandscape);
      expect(_entry('entry-1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
