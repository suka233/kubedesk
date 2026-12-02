import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../support/harness.dart';
import '_harness.dart';

void main() {
  group('browsing', () {
    testWidgets('opens on the remote list with the Windows home as breadcrumb', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);

      expect(find.text('Files · Office PC'), findsOneWidget);
      // Breadcrumb of C:\Users\demo.
      expect(find.text('C:'), findsOneWidget);
      expect(find.text('Users'), findsOneWidget);
      expect(find.text('demo'), findsOneWidget);
      // Folders come first, then files.
      final docs = tester.getTopLeft(find.text('Documents')).dy;
      final welcome = tester.getTopLeft(find.text('welcome.txt')).dy;
      expect(docs, lessThan(welcome));
      expect(find.text('8 items'), findsOneWidget);
      await session.close();
    });

    testWidgets('the phone side has its own folder and path', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await showLocalSide(tester);

      expect(find.text('home'), findsOneWidget);
      expect(find.text('demo'), findsOneWidget);
      expect(find.text('C:'), findsNothing);
      await session.close();
    });

    testWidgets('each side keeps its own place when switching', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await tester.tap(find.text('Documents'));
      await tester.pumpAndSettle();
      expect(find.text('Quarterly report.xlsx'), findsOneWidget);

      await showLocalSide(tester);
      expect(find.text('Quarterly report.xlsx'), findsNothing);
      await showRemoteSide(tester);
      expect(find.text('Quarterly report.xlsx'), findsOneWidget);
      await session.close();
    });

    testWidgets('tapping a folder opens it and a breadcrumb chip jumps back', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await tester.tap(find.text('Documents'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Contracts'));
      await tester.pumpAndSettle();
      expect(find.text('NDA signed.pdf'), findsOneWidget);

      // The path bar now ends with Contracts; jump to Documents.
      await tester.tap(
        find.descendant(of: find.byType(ListView).first, matching: find.text('Documents')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Quarterly report.xlsx'), findsOneWidget);
      expect(find.text('NDA signed.pdf'), findsNothing);

      // And to the drive root through the first chip.
      await tester.tap(find.text('C:'));
      await tester.pumpAndSettle();
      expect(find.text('Users'), findsWidgets);
      await session.close();
    });

    testWidgets('tapping a file shows its details', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await tester.tap(find.text('welcome.txt'));
      await tester.pumpAndSettle();

      expect(find.text('File'), findsOneWidget);
      expect(find.text('1.80 KB'), findsWidgets);
      expect(find.text(r'C:\Users\demo\welcome.txt'), findsOneWidget);
      await session.close();
    });

    testWidgets('an empty folder shows the empty state', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await tester.tap(find.text('Music'));
      await tester.pumpAndSettle();
      expect(find.text('This folder is empty'), findsOneWidget);
      await session.close();
    });

    testWidgets('a folder that disappeared shows the error with retry and up', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await tester.tap(find.text('Documents'));
      await tester.pumpAndSettle();
      session.files.remote.remove(r'C:\Users\demo\Documents');

      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();
      expect(find.text('Folder not found'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Up one level'));
      await tester.pumpAndSettle();
      expect(find.text('Folder not found'), findsNothing);
      expect(find.text('Pictures'), findsOneWidget);
      await session.close();
    });

    testWidgets('texts follow the language setting', (tester) async {
      final session = newSession();
      await pumpFilesPage(
        tester,
        session,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      expect(find.text('文件 · Office PC'), findsOneWidget);
      expect(find.text('本机'), findsOneWidget);
      expect(find.text('远端'), findsOneWidget);
      expect(find.text('8 项'), findsOneWidget);
      await session.close();
    });
  });

  group('selection and back', () {
    testWidgets('long press selects, taps toggle, the last toggle ends selection', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);

      await longPressRow(tester, 'welcome.txt');
      expect(find.text('1 selected'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      // In selection mode a tap toggles instead of opening.
      await tester.tap(find.text('Documents'));
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Quarterly report.xlsx'), findsNothing);

      await tester.tap(find.text('Documents'));
      await tester.tap(find.text('welcome.txt'));
      await tester.pumpAndSettle();
      expect(find.textContaining('selected'), findsNothing);
      expect(find.text('Download'), findsNothing);
      await session.close();
    });

    testWidgets('select all and cancel selection', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await longPressRow(tester, 'welcome.txt');
      await tester.tap(find.byTooltip('Select all'));
      await tester.pumpAndSettle();
      expect(find.text('8 selected'), findsOneWidget);

      await tester.tap(find.byTooltip('Cancel selection'));
      await tester.pumpAndSettle();
      expect(find.textContaining('selected'), findsNothing);
      await session.close();
    });

    testWidgets('back ends the selection, then goes up one folder, then leaves', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await tester.tap(find.text('Documents'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Contracts'));
      await tester.pumpAndSettle();
      await longPressRow(tester, 'NDA signed.pdf');
      expect(find.text('1 selected'), findsOneWidget);

      await systemBack(tester);
      expect(find.textContaining('selected'), findsNothing);
      expect(find.text('NDA signed.pdf'), findsOneWidget);

      await systemBack(tester);
      expect(find.text('NDA signed.pdf'), findsNothing);
      expect(find.text('Quarterly report.xlsx'), findsOneWidget);

      await systemBack(tester);
      // Back at the home folder.
      expect(find.text('Documents'), findsOneWidget);
      expect(find.text('Quarterly report.xlsx'), findsNothing);
      expect(find.text('open files'), findsNothing);

      await systemBack(tester);
      expect(find.text('open files'), findsOneWidget);
      await session.close();
    });

    testWidgets('selection mode is per side', (tester) async {
      final session = newSession();
      await pumpFilesPage(tester, session);
      await longPressRow(tester, 'welcome.txt');
      expect(find.text('Download'), findsOneWidget);

      await showLocalSide(tester);
      // The local side has nothing selected, so no upload bar.
      expect(find.text('Upload'), findsNothing);
      await longPressRow(tester, 'welcome.txt');
      expect(find.text('Upload'), findsOneWidget);
      expect(find.text('Download'), findsNothing);
      await session.close();
    });
  });
}
