import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';

/// A mock client whose next address book additions can be made to fail.
class _BookClient extends MockKubeDeskClient {
  _BookClient(MockOptions options) : super(options: options);

  final List<KdError> addFailures = [];
  int bookLoadFailures = 0;

  @override
  Future<List<AddressBook>> addressBooks() {
    if (bookLoadFailures > 0) {
      bookLoadFailures--;
      return Future.error(const KdError(KdErrorCode.network, 'down'));
    }
    return super.addressBooks();
  }

  @override
  Future<AddressBookEntry> addEntry(
    String bookId, {
    required String deviceId,
    String? alias,
    List<String> tags = const [],
    String? note,
  }) {
    if (addFailures.isNotEmpty) return Future.error(addFailures.removeAt(0));
    return super.addEntry(bookId, deviceId: deviceId, alias: alias, tags: tags, note: note);
  }
}

Future<_BookClient> _pumpHome(
  WidgetTester tester, {
  String? account = MockAccounts.plain,
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
}) async =>
    await pumpMobileApp(
          tester,
          const HomePage(),
          settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
          size: size,
          textScale: textScale,
          account: account,
          createClient: _BookClient.new,
        )
        as _BookClient;

Finder _row(String id) => find.byKey(ValueKey('recent-$id'));

Future<void> _openMore(WidgetTester tester, String id) async {
  await tester.ensureVisible(_row(id));
  await tester.tap(
    find.descendant(of: _row(id), matching: find.byIcon(Icons.more_horiz_rounded)),
  );
  await settle(tester);
}

Future<void> _choose(WidgetTester tester, String id, String action) async {
  await _openMore(tester, id);
  await tester.tap(find.text(action));
  await settle(tester);
}

Finder get _addButton => find.byKey(const ValueKey('book-add'));

double _top(WidgetTester tester, String id) => tester.getTopLeft(_row(id)).dy;

void main() {
  group('alias', () {
    testWidgets('the sheet sets an alias, which becomes the main name', (tester) async {
      final client = await _pumpHome(tester);
      await _choose(tester, 'office-pc', 'Set alias…');
      expect(find.byKey(const ValueKey('alias-field')), findsOneWidget);
      // Nothing to save before something is typed.
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('alias-save'))).onPressed,
        isNull,
      );
      await tester.enterText(find.byKey(const ValueKey('alias-field')), '  Boss PC ');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('alias-save')));
      await settle(tester);

      expect(find.text('Alias saved'), findsOneWidget);
      expect(
        client.currentRecentConnections.firstWhere((r) => r.peerId == 'office-pc').alias,
        'Boss PC',
      );
      expect(
        find.descendant(of: _row('office-pc'), matching: find.text('Boss PC')),
        findsOneWidget,
      );
      // The device's own name moves to the second line.
      expect(
        find.descendant(of: _row('office-pc'), matching: find.text('Office PC')),
        findsOneWidget,
      );
    });

    testWidgets('an empty field removes the alias', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentAlias('office-pc', 'Boss PC');
      await tester.pump();
      await _choose(tester, 'office-pc', 'Edit alias…');
      final field = find.byKey(const ValueKey('alias-field'));
      expect(tester.widget<TextField>(field).controller!.text, 'Boss PC');
      await tester.enterText(field, '');
      await tester.pump();
      expect(find.widgetWithText(FilledButton, 'Remove alias'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('alias-save')));
      await settle(tester);
      expect(find.text('Alias removed'), findsOneWidget);
      expect(client.currentRecentConnections.firstWhere((r) => r.peerId == 'office-pc').alias, '');
      expect(
        find.descendant(of: _row('office-pc'), matching: find.text('Office PC')),
        findsOneWidget,
      );
      expect(find.text('Boss PC'), findsNothing);
    });

    testWidgets('an alias is limited to 64 characters', (tester) async {
      await _pumpHome(tester);
      await _choose(tester, 'office-pc', 'Set alias…');
      final field = find.byKey(const ValueKey('alias-field'));
      await tester.enterText(field, 'x' * 80);
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text.length, 64);
    });

    testWidgets('the keyboard action saves too', (tester) async {
      final client = await _pumpHome(tester);
      await _choose(tester, 'mac-mini', 'Set alias…');
      await tester.enterText(find.byKey(const ValueKey('alias-field')), 'Den');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(
        client.currentRecentConnections.firstWhere((r) => r.peerId == 'mac-mini').alias,
        'Den',
      );
    });
  });

  group('pin', () {
    testWidgets('pinning moves the entry to the top and the action flips', (tester) async {
      await _pumpHome(tester);
      expect(_top(tester, 'build-box'), greaterThan(_top(tester, 'office-pc')));
      expect(find.byKey(const ValueKey('recent-pin-mark')), findsNothing);

      await _choose(tester, 'build-box', 'Pin to top');
      expect(find.text('“Build box” pinned to the top'), findsOneWidget);
      expect(_top(tester, 'build-box'), lessThan(_top(tester, 'office-pc')));
      expect(
        find.descendant(
          of: _row('build-box'),
          matching: find.byKey(const ValueKey('recent-pin-mark')),
        ),
        findsOneWidget,
      );

      await _openMore(tester, 'build-box');
      expect(find.text('Pin to top'), findsNothing);
      await tester.tap(find.text('Unpin'));
      await settle(tester);
      expect(find.byKey(const ValueKey('recent-pin-mark')), findsNothing);
      expect(_top(tester, 'build-box'), greaterThan(_top(tester, 'office-pc')));
    });

    testWidgets('a pinned entry stays first even when the client lists it later', (tester) async {
      final client = await _pumpHome(tester);
      await client.setRecentPinned('front-desk', true);
      await tester.pump();
      expect(_top(tester, 'front-desk'), lessThan(_top(tester, 'office-pc')));
    });
  });

  group('actions sheet', () {
    testWidgets('long press and the more button open the same sheet', (tester) async {
      await _pumpHome(tester);
      await tester.ensureVisible(_row('mac-mini'));
      await tester.longPress(_row('mac-mini'));
      await settle(tester);
      for (final label in [
        'Connect (view only)',
        'Set alias…',
        'Pin to top',
        'Add to address book…',
        'Use this ID',
        'Remove from list',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
    });
  });

  group('add to address book', () {
    testWidgets('chooses a book, prefills the alias and adds the device', (tester) async {
      final client = await _pumpHome(tester);
      await _choose(tester, 'build-box', 'Add to address book…');
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('Home'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('book-alias'))).controller!.text,
        'Build box',
      );
      // build-box is already in Work; Home is the one to add to.
      expect(find.text('Already in this book'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book-book-1')));
      await tester.pump();
      expect(tester.widget<FilledButton>(_addButton).onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('book-book-2')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('book-alias')), 'CI box');
      await tester.tap(_addButton);
      await settle(tester);

      expect(find.text('Added to “Home”'), findsOneWidget);
      final home = await client.entries('book-2');
      final added = home.firstWhere((e) => e.deviceId == 'build-box');
      expect(added.alias, 'CI box');
    });

    testWidgets('a device already in every book cannot be added again', (tester) async {
      final client = await _pumpHome(tester);
      await client.addEntry('book-2', deviceId: 'office-pc');
      await _choose(tester, 'office-pc', 'Add to address book…');
      expect(find.text('Already in this book'), findsNWidgets(2));
      expect(tester.widget<FilledButton>(_addButton).onPressed, isNull);
    });

    testWidgets('a first address book can be created on the spot', (tester) async {
      final client = await _pumpHome(tester);
      await client.deleteAddressBook('book-1');
      await client.deleteAddressBook('book-2');
      await _choose(tester, 'mac-mini', 'Add to address book…');
      expect(
        find.text("You don't have an address book yet. Create one to save this device."),
        findsOneWidget,
      );
      final name = find.byKey(const ValueKey('book-new-name'));
      expect(tester.widget<TextField>(name).controller!.text, 'Favorites');
      await tester.enterText(name, 'Family');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Create and add'));
      await settle(tester);

      expect(find.text('Added to “Family”'), findsOneWidget);
      final books = await client.addressBooks();
      expect(books.single.name, 'Family');
      expect((await client.entries(books.single.id)).single.deviceId, 'mac-mini');
    });

    testWidgets('signed out: asks to sign in, then continues with the books', (tester) async {
      final client = await _pumpHome(tester, account: null);
      await _choose(tester, 'mac-mini', 'Add to address book…');
      expect(find.text('Sign in to use address books'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book-sign-in')));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), MockAccounts.plain);
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
      await settle(tester);

      expect(client.currentUser, isNotNull);
      expect(find.text('Add to address book'), findsOneWidget);
      expect(find.text('Work'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('book-book-1')));
      await tester.pump();
      await tester.tap(_addButton);
      await settle(tester);
      expect(find.text('Added to “Work”'), findsOneWidget);
    });

    testWidgets('signed out: "Not now" leaves everything as it was', (tester) async {
      final client = await _pumpHome(tester, account: null);
      await _choose(tester, 'mac-mini', 'Add to address book…');
      await tester.tap(find.text('Not now'));
      await settle(tester);
      expect(find.text('Sign in to use address books'), findsNothing);
      expect(find.text('Add to address book'), findsNothing);
      expect(client.currentUser, isNull);
    });

    testWidgets('a failed request is explained and can be retried', (tester) async {
      final client = await _pumpHome(tester);
      client.addFailures.add(const KdError(KdErrorCode.network, 'down'));
      await _choose(tester, 'mac-mini', 'Add to address book…');
      await tester.tap(find.byKey(const ValueKey('book-book-1')));
      await tester.pump();
      await tester.tap(_addButton);
      await settle(tester);
      expect(
        find.text('Couldn\'t reach the server. Check the connection and try again.'),
        findsOneWidget,
      );
      expect(find.text('down'), findsNothing);
      await tester.tap(_addButton);
      await settle(tester);
      expect(find.text('Added to “Work”'), findsOneWidget);
    });

    testWidgets('a clash reported by the server marks the book as taken', (tester) async {
      final client = await _pumpHome(tester);
      client.addFailures.add(const KdError(KdErrorCode.exists, 'duplicate'));
      await _choose(tester, 'mac-mini', 'Add to address book…');
      await tester.tap(find.byKey(const ValueKey('book-book-1')));
      await tester.pump();
      await tester.tap(_addButton);
      await settle(tester);
      expect(find.text('This device is already in that address book.'), findsOneWidget);
      expect(find.text('Already in this book'), findsNWidgets(2));
      expect(tester.widget<FilledButton>(_addButton).onPressed, isNull);
    });

    testWidgets('books that fail to load can be reloaded', (tester) async {
      final client = await _pumpHome(tester);
      client.bookLoadFailures = 1;
      await _choose(tester, 'mac-mini', 'Add to address book…');
      expect(find.byKey(const ValueKey('book-load-failed')), findsOneWidget);
      expect(tester.widget<FilledButton>(_addButton).onPressed, isNull);
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(find.byKey(const ValueKey('book-load-failed')), findsNothing);
      expect(find.text('Work'), findsOneWidget);
    });
  });

  testWidgets('only a Mac offers to open an application, which connects for it', (tester) async {
    await _pumpHome(tester);
    await _openMore(tester, 'office-pc');
    expect(find.byKey(const ValueKey('action-open-app')), findsNothing);
    await tester.tapAt(const Offset(20, 20));
    await settle(tester);

    await _choose(tester, 'mac-mini', 'Open app');
    final page = tester.widget<SessionPage>(find.byType(SessionPage));
    expect(page.session.viewOnly, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(find.textContaining('Single apps cannot be opened'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  group('layout', () {
    for (final (name, language, theme) in [
      ('Chinese, dark', LanguageSetting.zh, ThemeSetting.dark),
      ('English, light', LanguageSetting.en, ThemeSetting.light),
    ]) {
      testWidgets('sheets do not overflow on a small phone with large text: $name', (tester) async {
        final client = await _pumpHome(
          tester,
          size: kSmallPhone,
          textScale: 1.3,
          language: language,
          theme: theme,
        );
        await client.setRecentAlias('mac-mini', 'A long alias for the machine in the living room');
        await tester.pump();
        await _openMore(tester, 'mac-mini');
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('action-alias')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        Navigator.of(tester.element(find.byKey(const ValueKey('alias-field')))).pop();
        await settle(tester);

        await _openMore(tester, 'mac-mini');
        await tester.ensureVisible(find.byKey(const ValueKey('action-add-book')));
        await tester.tap(find.byKey(const ValueKey('action-add-book')));
        await settle(tester);
        final overflow = tester.takeException();
        expect(overflow, isNull, reason: '$overflow');
        expect(find.byKey(const ValueKey('book-add')), findsOneWidget);
      });
    }
  });
}
