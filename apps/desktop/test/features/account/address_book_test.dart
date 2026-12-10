import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/account/address_book_dialogs.dart';
import 'package:kubedesk_desktop/features/account/devices_widgets.dart' show DeviceAvatar;

import '_account_harness.dart';
import '_card_harness.dart';

Future<(AccountEnv, ConnectLog)> _openBooks(
  WidgetTester tester, {
  double? width,
  void Function(AccountEnv env)? prepare,
}) async {
  final result = await pumpAccountCard(tester, width: width, prepare: prepare);
  await tester.tap(find.text('Address books'));
  await settleCard(tester);
  return result;
}

Finder _field(String label) => find.widgetWithText(TextField, label);

Future<void> _menuItem(WidgetTester tester, String tooltip, String item, {int index = 0}) async {
  await tester.tap(find.byTooltip(tooltip).at(index));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  await tester.tap(find.text(item).last);
  await settleCard(tester);
}

/// The platform the avatar of an entry row was drawn with.
DevicePlatform _platformOf(WidgetTester tester, String entryId) => tester
    .widget<DeviceAvatar>(
      find.descendant(
        of: find.byKey(ValueKey('book-1/$entryId')),
        matching: find.byType(DeviceAvatar),
      ),
    )
    .platform;

Future<List<AddressBookEntry>> _entries(AccountEnv env, String bookId) =>
    env.client.account.entries(bookId);

/// First line of the note the card shows while signed out.
const _signedOutLead = 'You can connect by ID without signing in.';

void main() {
  group('listing', () {
    testWidgets('shows the first book with alias, ID, tags and note', (tester) async {
      final (env, _) = await _openBooks(tester);

      expect(find.text('Work'), findsOneWidget);
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('office-pc'), findsOneWidget);
      expect(find.text('work'), findsWidgets);
      expect(find.text('Second floor, near the printer'), findsOneWidget);
      // An entry without an alias is shown by its ID.
      expect(find.text('build-box'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Add device'), findsOneWidget);
      expect(env.client.mockAccountCalls, contains('devices'));
    });

    testWidgets('an entry whose device the account knows shows that device', (tester) async {
      await _openBooks(tester);
      // `mac-mini` is in the Home book; the account lists it with its name.
      await tester.tap(find.byTooltip('Choose address book'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Home').last);
      await settleCard(tester);
      expect(find.text('Living room Mac'), findsOneWidget);
      expect(find.text('Mac mini (living room)'), findsWidgets);
      expect(find.text('Runs the media library'), findsOneWidget);
    });

    testWidgets('the icon of a row is the platform the server reports for the entry', (
      tester,
    ) async {
      await _openBooks(
        tester,
        prepare: (env) => env.client.entryDevice.addAll({
          'office-pc': (platform: DevicePlatform.windows, deviceName: 'Office PC'),
          'design-imac': (platform: DevicePlatform.macos, deviceName: 'Design iMac'),
          'build-box': (platform: DevicePlatform.linux, deviceName: 'Build box'),
        }),
      );
      expect(_platformOf(tester, 'entry-1'), DevicePlatform.windows);
      expect(_platformOf(tester, 'entry-2'), DevicePlatform.macos);
      expect(_platformOf(tester, 'entry-3'), DevicePlatform.linux);
    });

    testWidgets('a platform the server does not tell is the plain device icon', (tester) async {
      // The account lists office-pc as a Windows PC and the recent list knows
      // it, but the entry says nothing: no other source is consulted.
      await _openBooks(
        tester,
        prepare: (env) => env.client.entryDevice['office-pc'] = (platform: null, deviceName: null),
      );
      expect(_platformOf(tester, 'entry-1'), DevicePlatform.unknown);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('book-1/entry-1')),
          matching: find.byIcon(Icons.devices_other_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the device name the server reports is shown next to the alias', (tester) async {
      await _openBooks(
        tester,
        prepare: (env) => env.client.entryDevice['office-pc'] = (
          platform: DevicePlatform.windows,
          deviceName: 'Reception PC',
        ),
      );
      final row = find.byKey(const ValueKey('book-1/entry-1'));
      expect(find.descendant(of: row, matching: find.text('Office PC')), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('Reception PC')), findsOneWidget);
      // An entry without an alias has its ID as the title and the reported name beside it.
      final bare = find.byKey(const ValueKey('book-1/entry-3'));
      expect(find.descendant(of: bare, matching: find.text('Build box')), findsOneWidget);
    });

    testWidgets('keeps the chosen book when the tabs are switched', (tester) async {
      await _openBooks(tester);
      await tester.tap(find.byTooltip('Choose address book'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Home').last);
      await settleCard(tester);
      expect(find.text('Runs the media library'), findsOneWidget);

      await tester.tap(find.text('My devices'));
      await settleCard(tester);
      expect(find.text('Runs the media library'), findsNothing);
      await tester.tap(find.text('Address books'));
      await settleCard(tester);
      expect(find.text('Runs the media library'), findsOneWidget);
      expect(find.text('Second floor, near the printer'), findsNothing);
    });

    testWidgets('the refresh button loads the books again', (tester) async {
      final (env, _) = await _openBooks(tester);
      await env.client.account.createAddressBook('Lab');
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      await tester.tap(find.byTooltip('Choose address book'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Lab'), findsOneWidget);
    });

    testWidgets('a failed load offers a retry', (tester) async {
      final env = await AccountEnv.create(tester);
      env.client.failNext('addressBooks', const KdError(KdErrorCode.network));
      final log = ConnectLog();
      await pumpAccountCardFor(tester, log);
      await tester.tap(find.text('Address books'));
      await settleCard(tester);
      expect(find.text("Couldn't load the address books"), findsOneWidget);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Retry'));
      await settleCard(tester);
      expect(find.text('Work'), findsOneWidget);
    });

    testWidgets('an empty book and no books at all are explained', (tester) async {
      final (env, _) = await _openBooks(tester);
      await env.client.account.createAddressBook('Empty');
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      await tester.tap(find.byTooltip('Choose address book'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Empty').last);
      await settleCard(tester);
      expect(find.text('This address book has no devices yet'), findsOneWidget);
      expect(find.text('Add device'), findsOneWidget);

      for (final b in await env.client.account.addressBooks()) {
        await env.client.account.deleteAddressBook(b.id);
      }
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      expect(find.text('No address books yet'), findsOneWidget);
      expect(find.byTooltip('Delete this address book'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Create address book'), findsOneWidget);
    });

    testWidgets('shows six entries and a toggle for the rest', (tester) async {
      final (env, _) = await _openBooks(tester);
      final book = (await env.client.account.addressBooks()).first;
      for (var i = 1; i <= 6; i++) {
        await env.client.account.addEntry(book.id, deviceId: 'extra-$i');
      }
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      // Three entries were there already, nine in total.
      expect(find.text('Show all 9'), findsOneWidget);
      expect(find.text('extra-6'), findsNothing);
      await tester.tap(find.text('Show all 9'));
      await tester.pump();
      expect(find.text('extra-6'), findsOneWidget);
    });
  });

  group('books', () {
    testWidgets('a new book is created and chosen', (tester) async {
      final (env, _) = await _openBooks(tester);
      await tester.tap(find.byTooltip('New address book'));
      await settleCard(tester);
      expect(find.text('New address book'), findsWidgets);

      await tester.enterText(_field('Name'), '  Lab  ');
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await settleCard(tester);

      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Lab'), findsOneWidget);
      expect(find.text('This address book has no devices yet'), findsOneWidget);
      expect((await env.client.account.addressBooks()).map((b) => b.name), contains('Lab'));
    });

    testWidgets('Enter submits the name and an empty name is refused', (tester) async {
      await _openBooks(tester);
      await tester.tap(find.byTooltip('New address book'));
      await settleCard(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pump();
      expect(find.text('Enter a name.'), findsOneWidget);

      await tester.enterText(_field('Name'), 'Lab');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settleCard(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Lab'), findsOneWidget);
    });

    testWidgets('Escape closes the dialog without creating anything', (tester) async {
      final (env, _) = await _openBooks(tester);
      await tester.tap(find.byTooltip('New address book'));
      await settleCard(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleCard(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(await env.client.account.addressBooks(), hasLength(2));
    });

    testWidgets('deleting a book asks first, names it and picks another', (tester) async {
      final (env, _) = await _openBooks(tester);
      await tester.tap(find.byTooltip('Delete this address book'));
      await settleCard(tester);
      expect(find.text('Delete “Work”?'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await settleCard(tester);
      expect(await env.client.account.addressBooks(), hasLength(2));

      await tester.tap(find.byTooltip('Delete this address book'));
      await settleCard(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settleCard(tester);
      expect((await env.client.account.addressBooks()).map((b) => b.name), ['Home']);
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Runs the media library'), findsOneWidget);
    });

    testWidgets('a failed delete is explained and the dialog stays', (tester) async {
      final (env, _) = await _openBooks(tester);
      env.client.failNext('deleteAddressBook', const KdError(KdErrorCode.network));
      await tester.tap(find.byTooltip('Delete this address book'));
      await settleCard(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settleCard(tester);
      expect(find.text("Couldn't update the address book. Try again."), findsOneWidget);
      expect(find.text('Delete “Work”?'), findsOneWidget);
    });
  });

  group('entries', () {
    testWidgets('adds a device with alias, tags and note', (tester) async {
      final (env, _) = await _openBooks(tester);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add device'));
      await settleCard(tester);
      expect(find.text('Passwords are never saved in address books.'), findsOneWidget);

      await tester.enterText(_field('Device ID'), ' lab-server ');
      await tester.enterText(_field('Alias (optional)'), 'Lab server');
      await tester.enterText(_field('Tags (optional)'), 'lab, rack4  Lab ,');
      await tester.enterText(_field('Note (optional)'), 'Top shelf');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await settleCard(tester);

      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Lab server'), findsOneWidget);
      expect(find.text('lab-server'), findsOneWidget);
      expect(find.text('rack4'), findsOneWidget);
      expect(find.text('Top shelf'), findsOneWidget);
      final saved = (await _entries(env, 'book-1')).last;
      expect(saved.deviceId, 'lab-server');
      expect(saved.tags, ['lab', 'rack4']);
    });

    testWidgets('needs an ID and explains a duplicate inline', (tester) async {
      await _openBooks(tester);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add device'));
      await settleCard(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pump();
      expect(find.text('Enter the device ID.'), findsOneWidget);

      await tester.enterText(_field('Device ID'), 'OFFICE-PC');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await settleCard(tester);
      expect(find.text('This device is already in the address book.'), findsOneWidget);
      expect(find.byType(Dialog), findsOneWidget);

      // Typing again clears the message.
      await tester.enterText(_field('Device ID'), 'office-pc-2');
      await tester.pump();
      expect(find.text('This device is already in the address book.'), findsNothing);
    });

    testWidgets('another failure is shown in the dialog and can be retried', (tester) async {
      final (env, _) = await _openBooks(tester);
      env.client.failNext('addEntry', const KdError(KdErrorCode.network));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add device'));
      await settleCard(tester);
      await tester.enterText(_field('Device ID'), 'lab-server');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await settleCard(tester);
      expect(find.text("Couldn't update the address book. Try again."), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await settleCard(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('lab-server'), findsOneWidget);
    });

    testWidgets('edits alias, tags and note but never the ID, and can clear them', (tester) async {
      final (env, _) = await _openBooks(tester);
      await _menuItem(tester, 'More actions', 'Edit');
      expect(find.text('Edit device'), findsOneWidget);
      expect(tester.widget<TextField>(_field('Device ID')).readOnly, isTrue);

      await tester.enterText(_field('Alias (optional)'), 'Front office');
      await tester.enterText(_field('Tags (optional)'), '');
      await tester.enterText(_field('Note (optional)'), '');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await settleCard(tester);

      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Front office'), findsOneWidget);
      expect(find.text('Second floor, near the printer'), findsNothing);
      final saved = (await _entries(env, 'book-1')).first;
      expect(saved.deviceId, 'office-pc');
      expect(saved.alias, 'Front office');
      expect(saved.tags, isEmpty);
      expect(saved.note, isNull);
    });

    testWidgets('removing asks first and only removes the entry', (tester) async {
      final (env, _) = await _openBooks(tester);
      await _menuItem(tester, 'More actions', 'Remove');
      expect(find.text('Remove “Office PC”?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await settleCard(tester);
      expect(await _entries(env, 'book-1'), hasLength(3));

      await _menuItem(tester, 'More actions', 'Remove');
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await settleCard(tester);
      expect(find.text('Office PC'), findsNothing);
      expect((await _entries(env, 'book-1')).map((e) => e.deviceId), ['design-imac', 'build-box']);
    });

    testWidgets('connects from an entry, by its button and by tapping the row', (tester) async {
      final (_, log) = await _openBooks(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Connect').first);
      await settleCard(tester);
      expect(log.ids, ['office-pc']);

      await tester.tap(find.text('build-box'));
      await settleCard(tester);
      // An offline device is still tried; the normal flow explains the outcome.
      expect(log.ids, ['office-pc', 'build-box']);
    });

    testWidgets('not_signed_in while saving closes the dialog and shows the invitation', (
      tester,
    ) async {
      final (env, _) = await _openBooks(tester);
      env.client.failNext('addEntry', const KdError(KdErrorCode.notSignedIn));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add device'));
      await settleCard(tester);
      await tester.enterText(_field('Device ID'), 'lab-server');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await settleCard(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text(_signedOutLead), findsOneWidget);
    });
  });

  group('looks', () {
    testWidgets('Chinese and dark', (tester) async {
      final (env, _) = await _openBooks(tester);
      await env.useChineseAndDark(tester);
      await settleCard(tester);
      expect(find.text('新建地址簿'), findsNothing);
      expect(find.byTooltip('新建地址簿'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, '添加设备'), findsOneWidget);

      await tester.tap(find.widgetWithText(OutlinedButton, '添加设备'));
      await settleCard(tester);
      expect(find.text('地址簿不会保存任何密码。'), findsOneWidget);
      expect(find.widgetWithText(TextField, '设备 ID'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a narrow column does not overflow, with dialogs open', (tester) async {
      final (env, _) = await _openBooks(tester, width: 380);
      expect(tester.takeException(), isNull);
      await env.useChineseAndDark(tester);
      await settleCard(tester);
      expect(tester.takeException(), isNull);

      await tester.tap(find.widgetWithText(OutlinedButton, '添加设备'));
      await settleCard(tester);
      expect(tester.takeException(), isNull);
    });
  });

  test('tags are split on commas and spaces, trimmed and de-duplicated', () {
    expect(parseTags('work, windows'), ['work', 'windows']);
    expect(parseTags('  a,,b ;  A，c、d '), ['a', 'b', 'c', 'd']);
    expect(parseTags(''), isEmpty);
    expect(parseTags(' , ; '), isEmpty);
  });
}
