import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/account_card.dart';
import 'package:kubedesk_desktop/features/account/add_to_address_book.dart';
import 'package:kubedesk_desktop/features/home/recent_list.dart';

import '../home/_harness.dart' show pumpApp;
import '../home/_recent_helpers.dart';
import '_account_harness.dart';

const _add = 'Add to address book…';

Future<AccountEnv> _open(
  WidgetTester tester, {
  bool signedIn = true,
  Size size = const Size(760, 800),
}) async {
  final env = await AccountEnv.create(tester, signedIn: signedIn);
  await pumpRecents(tester, size: size);
  return env;
}

Future<void> _choose(
  WidgetTester tester,
  String title, {
  String more = 'More actions',
  String item = _add,
}) async {
  await openRecentMenu(tester, title, more: more);
  await tester.tap(find.text(item));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _book(String id) => find.byKey(ValueKey('book-choice-$id'));

Future<List<AddressBookEntry>> _entries(AccountEnv env, String bookId) =>
    env.client.account.entries(bookId);

void main() {
  setUp(resetAddToAddressBookMemory);

  group('signed in', () {
    testWidgets('lists the books, offers the first one that lacks the device, and adds it', (
      tester,
    ) async {
      final env = await _open(tester);
      await _choose(tester, 'Front desk PC');

      expect(find.text('Add to address book'), findsOneWidget);
      expect(_book('book-1'), findsOneWidget);
      expect(_book('book-2'), findsOneWidget);
      expect(_book('new'), findsOneWidget);
      // The alias starts as the device's name.
      expect(
        tester
            .widget<TextField>(find.widgetWithText(TextField, 'Alias (optional)'))
            .controller!
            .text,
        'Front desk PC',
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _settle(tester);

      final entries = await tester.runAsync(() => _entries(env, 'book-1'));
      final added = entries!.singleWhere((e) => e.deviceId == 'front-desk');
      expect(added.alias, 'Front desk PC');
      expect(find.textContaining('Added to “Work”'), findsOneWidget);
      expect(find.text('Add to address book'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a book that has the device is marked and cannot be chosen', (tester) async {
      final env = await _open(tester);
      // `office-pc` is in Work, so Home is the book on offer.
      await _choose(tester, 'Office PC');
      expect(
        find.descendant(of: _book('book-1'), matching: find.text('Already in this book')),
        findsOneWidget,
      );
      await tester.tap(_book('book-1'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _settle(tester);
      // It went to Home, not to Work.
      expect(
        (await tester.runAsync(
          () => _entries(env, 'book-1'),
        ))!.where((e) => e.deviceId == 'office-pc'),
        hasLength(1),
      );
      expect(
        (await tester.runAsync(
          () => _entries(env, 'book-2'),
        ))!.any((e) => e.deviceId == 'office-pc'),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a device that is in every book offers only a new one', (tester) async {
      await _open(tester);
      await tester.runAsync(() async {
        final c = KubeDeskClient.instance as MockKubeDeskClient;
        await c.addEntry('book-2', deviceId: 'office-pc');
      });
      await _choose(tester, 'Office PC');
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Add')).onPressed,
        isNull,
      );
      await tester.tap(_book('new'));
      await tester.pump();
      expect(find.widgetWithText(FilledButton, 'Create and add'), findsOneWidget);
    });

    testWidgets('a duplicate reported by the server is explained and the book is marked', (
      tester,
    ) async {
      final env = await _open(tester);
      await _choose(tester, 'Front desk PC');
      env.client.failNext('addEntry', const KdError(KdErrorCode.exists));
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _settle(tester);
      expect(find.text('This device is already in the address book.'), findsOneWidget);
      expect(
        find.descendant(of: _book('book-1'), matching: find.text('Already in this book')),
        findsOneWidget,
      );
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Add')).onPressed,
        isNull,
      );
    });

    testWidgets('a new book is created together with the entry', (tester) async {
      final env = await _open(tester);
      await _choose(tester, 'Front desk PC');
      await tester.tap(_book('new'));
      await tester.pump();
      expect(find.widgetWithText(FilledButton, 'Create and add'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Create and add')).onPressed,
        isNull,
      );
      await tester.enterText(find.widgetWithText(TextField, 'Name of the new address book'), 'Lab');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create and add'));
      await _settle(tester);

      final books = await tester.runAsync(() => env.client.account.addressBooks());
      final lab = books!.singleWhere((b) => b.name == 'Lab');
      final entries = await tester.runAsync(() => _entries(env, lab.id));
      expect(entries!.single.deviceId, 'front-desk');
      expect(find.textContaining('Added to “Lab”'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('with no book yet the name of the first one is asked for', (tester) async {
      final env = await _open(tester);
      await tester.runAsync(() async {
        await env.client.deleteAddressBook('book-1');
        await env.client.deleteAddressBook('book-2');
      });
      await _choose(tester, 'Front desk PC');
      expect(_book('new'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Name of the new address book'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Name of the new address book'),
        'Office',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create and add'));
      await _settle(tester);
      final books = await tester.runAsync(() => env.client.account.addressBooks());
      expect(books!.single.name, 'Office');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a failed add keeps the dialog and a retry does not create a second book', (
      tester,
    ) async {
      final env = await _open(tester);
      await _choose(tester, 'Front desk PC');
      await tester.tap(_book('new'));
      await tester.pump();
      await tester.enterText(find.widgetWithText(TextField, 'Name of the new address book'), 'Lab');
      await tester.pump();
      env.client.failNext('addEntry', const KdError(KdErrorCode.network));
      await tester.tap(find.widgetWithText(FilledButton, 'Create and add'));
      await _settle(tester);
      expect(find.text("Couldn't update the address book. Try again."), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _settle(tester);
      final books = await tester.runAsync(() => env.client.account.addressBooks());
      expect(books!.where((b) => b.name == 'Lab'), hasLength(1));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the last book chosen is offered first next time', (tester) async {
      final env = await _open(tester);
      await _choose(tester, 'Front desk PC');
      await tester.tap(_book('book-2'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _settle(tester);
      await tester.pump(const Duration(seconds: 5));

      await tester.runAsync(() => env.client.connect(const ConnectRequest(peerId: 'lab-pc')));
      await tester.pump();
      await tester.pump();
      await _choose(tester, 'lab-pc');
      expect(
        tester
            .widgetList<Semantics>(
              find.descendant(of: _book('book-2'), matching: find.byType(Semantics)),
            )
            .any((s) => s.properties.checked == true),
        isTrue,
      );
    });

    testWidgets('a lost sign-in closes the dialog and says so', (tester) async {
      final env = await _open(tester);
      await _choose(tester, 'Front desk PC');
      env.client.failNext('addEntry', const KdError(KdErrorCode.notSignedIn));
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _settle(tester);
      expect(find.text('Add to address book'), findsNothing);
      expect(find.text('You were signed out. Sign in again to use address books.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('books that cannot be loaded can be loaded again', (tester) async {
      final env = await _open(tester);
      env.client.failNext('addressBooks', const KdError(KdErrorCode.network));
      await _choose(tester, 'Front desk PC');
      expect(find.text("Couldn't load your address books."), findsOneWidget);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Retry'));
      await _settle(tester);
      expect(_book('book-1'), findsOneWidget);
    });

    testWidgets('Chinese, dark, narrow: no overflow', (tester) async {
      final env = await _open(tester, size: const Size(420, 800));
      await env.settings.update(
        (s) => s.copyWith(language: LanguageSetting.zh, theme: ThemeSetting.dark),
      );
      await tester.pump();
      await _choose(tester, 'Front desk PC', more: '更多操作', item: '加入地址簿…');
      expect(find.text('加入地址簿'), findsOneWidget);
      expect(find.text('加入哪个地址簿？'), findsOneWidget);
      await tester.tap(_book('new'));
      await tester.pump();
      expect(find.text('创建并加入'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('signed out', () {
    testWidgets('explains why a sign-in is needed and carries on after it', (tester) async {
      final env = await _open(tester, signedIn: false);
      await openRecentMenu(tester, 'Front desk PC');
      await tester.tap(find.text(_add));
      await _settle(tester);

      expect(find.text('Sign in to use address books'), findsOneWidget);
      expect(find.textContaining('kept in your account'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in…'));
      await _settle(tester);

      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), MockAccounts.plain);
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await _settle(tester);
      await tester.pumpAndSettle();

      expect(env.client.currentUser?.username, MockAccounts.plain);
      expect(find.text('Add to address book'), findsOneWidget);
      expect(_book('book-1'), findsOneWidget);
    });

    testWidgets('Cancel leaves everything as it was', (tester) async {
      final env = await _open(tester, signedIn: false);
      await openRecentMenu(tester, 'Front desk PC');
      await tester.tap(find.text(_add));
      await _settle(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to use address books'), findsNothing);
      expect(find.text('Sign in'), findsNothing);
      expect(env.client.currentUser, isNull);
    });
  });

  group('the address book view', () {
    testWidgets('shows an entry added from the recent list without reopening', (tester) async {
      await AccountEnv.create(tester);
      await pumpApp(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              AccountCard(gap: 0, onConnect: (_) {}),
              RecentCard(onFill: (_) {}, onConnect: (_, {viewOnly = false}) {}),
            ],
          ),
        ),
        size: const Size(900, 1500),
      );
      await _settle(tester);
      await tester.tap(find.text('Address books'));
      await _settle(tester);
      expect(
        find.descendant(of: find.byType(AccountCard), matching: find.text('Front desk PC')),
        findsNothing,
      );

      await openRecentMenu(tester, 'Front desk PC');
      await tester.tap(find.text(_add));
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _settle(tester);
      await tester.pump(const Duration(seconds: 5));

      expect(
        find.descendant(of: find.byType(AccountCard), matching: find.text('Front desk PC')),
        findsOneWidget,
      );
    });
  });
}
