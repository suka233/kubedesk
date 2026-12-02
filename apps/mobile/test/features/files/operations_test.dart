import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/files/file_pane_controller.dart';
import 'package:kubedesk_mobile/features/files/file_side_pane.dart';
import 'package:kubedesk_mobile/features/files/path_ops.dart';

import '../../support/harness.dart';
import '_harness.dart';

Future<void> enterName(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.pump();
}

void main() {
  group('delete', () {
    testWidgets('asks first and only deletes on confirmation', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await longPressRow(tester, 'welcome.txt');
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete 1 item?'), findsOneWidget);
      expect(find.textContaining('permanently deleted'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(s.files.remote.exists(r'C:\Users\demo\welcome.txt'), isTrue);

      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(s.files.remote.exists(r'C:\Users\demo\welcome.txt'), isFalse);
      expect(find.text('welcome.txt'), findsNothing);
      // The selection ended with the deletion.
      expect(find.textContaining('selected'), findsNothing);
      await s.close();
    });

    testWidgets('deletes several items at once', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await longPressRow(tester, 'welcome.txt');
      await tester.tap(find.text('Music'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete 2 items?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Music'), findsNothing);
      expect(find.text('welcome.txt'), findsNothing);
      expect(find.text('Videos'), findsOneWidget);
      await s.close();
    });

    testWidgets('the phone side has no delete, rename or new folder', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await showLocalSide(tester);
      expect(find.byTooltip('New folder'), findsNothing);
      await longPressRow(tester, 'welcome.txt');
      expect(find.byTooltip('Delete'), findsNothing);
      expect(find.byTooltip('Rename'), findsNothing);
      await s.close();
    });
  });

  group('new folder', () {
    testWidgets('validates the name and creates the folder', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.byTooltip('New folder'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Create'), findsOneWidget);

      Future<void> tryName(String name, String error) async {
        await enterName(tester, name);
        await tester.tap(find.widgetWithText(FilledButton, 'Create'));
        await tester.pumpAndSettle();
        expect(find.text(error), findsOneWidget, reason: name);
      }

      await tryName('', 'Enter a name without slashes.');
      await tryName('a/b', 'Enter a name without slashes.');
      await tryName(r'a\b', 'Enter a name without slashes.');
      await tryName('..', 'Enter a name without slashes.');
      await tryName('Documents', 'An item with this name already exists.');
      // Typing clears the message.
      await enterName(tester, 'Receipts');
      expect(find.text('An item with this name already exists.'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      expect(find.text('New folder'), findsNothing);
      expect(s.files.remote.isDirectory(r'C:\Users\demo\Receipts'), isTrue);
      expect(find.text('Receipts'), findsOneWidget);
      await s.close();
    });

    testWidgets('a name that appeared meanwhile is reported as existing', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.byTooltip('New folder'));
      await tester.pumpAndSettle();
      // Someone else creates it after the list was loaded.
      s.files.remote.mkdir(r'C:\Users\demo\Racing');
      await enterName(tester, 'Racing');
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      expect(find.text('An item with this name already exists.'), findsOneWidget);
      await s.close();
    });

    testWidgets('cancel closes the sheet without creating anything', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.byTooltip('New folder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Create'), findsNothing);
      expect(s.files.remote.isDirectory(r'C:\Users\demo\New folder'), isFalse);
      await s.close();
    });
  });

  group('rename', () {
    testWidgets('renames one selected item', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await longPressRow(tester, 'welcome.txt');
      await tester.tap(find.byTooltip('Rename'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'welcome.txt'), findsOneWidget);

      await enterName(tester, 'hello.txt');
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();

      expect(s.files.remote.exists(r'C:\Users\demo\hello.txt'), isTrue);
      expect(s.files.remote.exists(r'C:\Users\demo\welcome.txt'), isFalse);
      expect(find.text('hello.txt'), findsOneWidget);
      expect(find.textContaining('selected'), findsNothing);
      await s.close();
    });

    testWidgets('refuses a name that is taken', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await longPressRow(tester, 'welcome.txt');
      await tester.tap(find.byTooltip('Rename'));
      await tester.pumpAndSettle();
      await enterName(tester, 'Documents');
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await tester.pumpAndSettle();
      expect(find.text('An item with this name already exists.'), findsOneWidget);
      expect(s.files.remote.exists(r'C:\Users\demo\welcome.txt'), isTrue);
      await s.close();
    });

    testWidgets('is offered for exactly one selected item', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await longPressRow(tester, 'welcome.txt');
      expect(find.byTooltip('Rename'), findsOneWidget);
      await tester.tap(find.text('Music'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Rename'), findsNothing);
      expect(find.byTooltip('Delete'), findsOneWidget);
      await s.close();
    });
  });

  group('FileSidePane states', () {
    FilePaneController controller(Future<List<FileEntry>> Function(String) list) =>
        FilePaneController(
          listDir: list,
          homeDir: () async => '/home/demo',
          ops: const PathOps('/'),
        );

    testWidgets('a connection error offers retry and recovers', (tester) async {
      var calls = 0;
      final c = controller((path) async {
        if (calls++ == 0) throw const KdError(KdErrorCode.network);
        return [FileEntry(name: 'ok.txt', isDir: false, size: 3, modified: DateTime(2026, 11, 16))];
      });
      await pumpMobileApp(
        tester,
        Scaffold(
          body: FileSidePane(controller: c, sideKey: 't', onOpenFile: (_) {}),
        ),
        settle: false,
      );
      await c.start();
      await tester.pumpAndSettle();

      expect(find.text('Connection problem'), findsOneWidget);
      expect(find.textContaining('Check the connection'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('ok.txt'), findsOneWidget);
      expect(find.text('Connection problem'), findsNothing);
      c.dispose();
    });

    testWidgets('an unknown error gets the generic message', (tester) async {
      final c = controller((path) async => throw const KdError('weird'));
      await pumpMobileApp(
        tester,
        Scaffold(
          body: FileSidePane(controller: c, sideKey: 't', onOpenFile: (_) {}),
        ),
        settle: false,
      );
      await c.start();
      await tester.pumpAndSettle();
      expect(find.text("Can't open this folder"), findsOneWidget);
      c.dispose();
    });

    testWidgets('shows placeholder rows until the first listing arrives', (tester) async {
      final c = controller((path) async => const []);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: FileSidePane(controller: c, sideKey: 't', onOpenFile: (_) {}),
        ),
        settle: false,
      );
      // Nothing was requested yet: the skeleton is shown, not an empty state.
      expect(find.text('This folder is empty'), findsNothing);
      expect(find.bySemanticsLabel('Loading…'), findsOneWidget);
      await c.start();
      await tester.pumpAndSettle();
      expect(find.text('This folder is empty'), findsOneWidget);
      c.dispose();
    });
  });
}
