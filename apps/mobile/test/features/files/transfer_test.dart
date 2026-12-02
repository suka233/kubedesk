import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/files/transfers_ui.dart';

import '_harness.dart';

TransferJob onlyJob(MockRemoteSession s) => s.files.currentJobs.single;

/// Advances the held transfers and lets the page react.
Future<void> advance(WidgetTester tester, MockRemoteSession s, [int seconds = 1]) async {
  s.files.debugAdvance(Duration(seconds: seconds));
  await tester.pumpAndSettle();
}

Future<void> dismissSheet(WidgetTester tester) async {
  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle();
}

void main() {
  group('starting transfers', () {
    testWidgets('upload sends the selected phone files to the remote folder', (tester) async {
      final s = newSession()..files.local.addFile('/home/demo/photo.jpg', size: 2 * 1024 * 1024);
      await pumpFilesPage(tester, s);
      await showLocalSide(tester);
      await longPressRow(tester, 'photo.jpg');
      expect(find.text('Upload'), findsOneWidget);
      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();

      final job = onlyJob(s);
      expect(job.direction, TransferDirection.upload);
      expect(job.source, '/home/demo/photo.jpg');
      expect(job.target, r'C:\Users\demo\photo.jpg');
      // The selection ended and the strip shows the running transfer.
      expect(find.textContaining('selected'), findsNothing);
      expect(find.text('1 transfer running'), findsOneWidget);

      await advance(tester, s);
      expect(onlyJob(s).state, TransferState.done);
      expect(find.text('All transfers finished'), findsOneWidget);

      // The remote list was refreshed when the job finished.
      await showRemoteSide(tester);
      expect(find.text('photo.jpg'), findsOneWidget);
      await s.close();
    });

    testWidgets('download takes remote files to the phone folder that is open', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();
      await longPressRow(tester, 'readme.txt');
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();

      final job = onlyJob(s);
      expect(job.direction, TransferDirection.download);
      expect(job.source, r'C:\Users\demo\Downloads\readme.txt');
      expect(job.target, '/home/demo/readme.txt');

      await advance(tester, s);
      await showLocalSide(tester);
      expect(find.text('readme.txt'), findsOneWidget);
      await s.close();
    });

    testWidgets('several selected items become one job each', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();
      await longPressRow(tester, 'readme.txt');
      await tester.tap(find.text('archive.zip'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();

      expect(s.files.currentJobs, hasLength(2));
      expect(find.text('2 transfers running'), findsOneWidget);
      await s.close();
    });

    testWidgets('the app bar badge counts the active transfers', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();
      await longPressRow(tester, 'archive.zip');
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byTooltip('Transfers'), matching: find.text('1')),
        findsOneWidget,
      );
      await s.close();
    });
  });

  group('transfer list', () {
    Future<MockRemoteSession> startBigDownload(WidgetTester tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();
      await longPressRow(tester, 'archive.zip');
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 transfer running'));
      await tester.pumpAndSettle();
      return s;
    }

    testWidgets('shows name, direction, state, progress and speed', (tester) async {
      final s = await startBigDownload(tester);
      final sheet = find.byType(TransfersSheet);
      expect(find.descendant(of: sheet, matching: find.text('archive.zip')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text('Transferring')), findsOneWidget);
      expect(find.textContaining('to /home/demo'), findsOneWidget);
      expect(find.byTooltip('Download'), findsOneWidget);

      await advance(tester, s, 3);
      expect(find.textContaining('/s'), findsOneWidget);
      expect(find.textContaining(' of '), findsOneWidget);
      expect(find.textContaining('left'), findsOneWidget);
      expect(onlyJob(s).doneBytes, greaterThan(0));
      await s.close();
    });

    testWidgets('pause, resume and cancel reach the core', (tester) async {
      final s = await startBigDownload(tester);

      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expect(onlyJob(s).state, TransferState.paused);
      expect(find.text('Paused'), findsWidgets);

      await tester.tap(find.byTooltip('Resume'));
      await tester.pumpAndSettle();
      expect(onlyJob(s).state, TransferState.running);

      await tester.tap(find.byTooltip('Cancel transfer'));
      await tester.pumpAndSettle();
      expect(onlyJob(s).state, TransferState.failed);
      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('The transfer was cancelled.'), findsOneWidget);
      await s.close();
    });

    testWidgets('clear finished hides ended jobs only in the interface', (tester) async {
      final s = await startBigDownload(tester);
      await tester.tap(find.byTooltip('Cancel transfer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear finished'));
      await tester.pumpAndSettle();

      expect(find.text('No transfers yet'), findsOneWidget);
      expect(s.files.currentJobs, hasLength(1));
      await dismissSheet(tester);
      // The strip is gone with no visible jobs.
      expect(find.text('All transfers finished'), findsNothing);
      expect(find.textContaining('transfer'), findsNothing);
      await s.close();
    });

    testWidgets('a failing transfer is reported on the strip', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();
      // The mock breaks transfers of files with "broken" in their name.
      await longPressRow(tester, 'broken-sync.dat');
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      await advance(tester, s, 5);

      expect(onlyJob(s).state, TransferState.failed);
      expect(find.text('1 transfer failed'), findsOneWidget);
      await tester.tap(find.text('1 transfer failed'));
      await tester.pumpAndSettle();
      expect(find.text('The connection was lost.'), findsOneWidget);
      await s.close();
    });
  });

  group('conflicts', () {
    Future<MockRemoteSession> uploadWelcome(WidgetTester tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await showLocalSide(tester);
      await longPressRow(tester, 'welcome.txt');
      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();
      await advance(tester, s);
      return s;
    }

    testWidgets('a conflict opens the sheet with both versions', (tester) async {
      final s = await uploadWelcome(tester);
      expect(onlyJob(s).state, TransferState.conflict);
      expect(find.text('File already exists'), findsOneWidget);
      expect(find.textContaining('welcome.txt'), findsWidgets);
      expect(find.text('Existing file'), findsOneWidget);
      expect(find.text('Incoming file'), findsOneWidget);
      expect(find.text('1.80 KB'), findsNWidgets(2));
      expect(find.text('Keep both'), findsOneWidget);
      await s.close();
    });

    testWidgets('keep both saves under a new name', (tester) async {
      final s = await uploadWelcome(tester);
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();
      await advance(tester, s);

      expect(onlyJob(s).state, TransferState.done);
      expect(s.files.remote.exists(r'C:\Users\demo\welcome (1).txt'), isTrue);
      await s.close();
    });

    testWidgets('skip leaves the remote file alone', (tester) async {
      final s = await uploadWelcome(tester);
      final before = s.files.remote.stat(r'C:\Users\demo\welcome.txt')!.modified;
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
      await advance(tester, s);

      expect(onlyJob(s).state, TransferState.done);
      expect(s.files.remote.exists(r'C:\Users\demo\welcome (1).txt'), isFalse);
      expect(s.files.remote.stat(r'C:\Users\demo\welcome.txt')!.modified, before);
      await s.close();
    });

    testWidgets('replace overwrites the remote file', (tester) async {
      final s = await uploadWelcome(tester);
      final before = s.files.remote.stat(r'C:\Users\demo\welcome.txt')!.modified;
      await tester.tap(find.text('Replace'));
      await tester.pumpAndSettle();
      await advance(tester, s);

      expect(onlyJob(s).state, TransferState.done);
      expect(
        s.files.remote.stat(r'C:\Users\demo\welcome.txt')!.modified.isBefore(before),
        isFalse,
      );
      await s.close();
    });

    testWidgets('a dismissed sheet can be reopened with Resolve', (tester) async {
      final s = await uploadWelcome(tester);
      await dismissSheet(tester);
      expect(find.text('File already exists'), findsNothing);
      expect(find.text('A transfer needs a decision'), findsOneWidget);

      await tester.tap(find.text('A transfer needs a decision'));
      await tester.pumpAndSettle();
      expect(find.text('Needs a decision'), findsOneWidget);
      await tester.tap(find.text('Resolve'));
      await tester.pumpAndSettle();
      expect(find.text('File already exists'), findsOneWidget);

      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
      await advance(tester, s);
      expect(onlyJob(s).state, TransferState.done);
      await s.close();
    });

    testWidgets('conflicts of several jobs are asked one after another', (tester) async {
      final s = newSession();
      await pumpFilesPage(tester, s);
      await showLocalSide(tester);
      await longPressRow(tester, 'welcome.txt');
      await tester.tap(find.text('周报 草稿.md'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();
      expect(s.files.currentJobs, hasLength(2));

      await advance(tester, s);
      expect(find.text('File already exists'), findsOneWidget);
      // Apply-to-all is a switch; it only changes what is sent along.
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();

      await advance(tester, s);
      await advance(tester, s);
      expect(find.text('File already exists'), findsOneWidget);
      expect(find.textContaining('周报 草稿.md'), findsWidgets);
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();
      await advance(tester, s);
      expect(s.files.currentJobs.every((j) => j.state == TransferState.done), isTrue);
      expect(s.files.remote.exists(r'C:\Users\demo\周报 草稿 (1).md'), isTrue);
      await s.close();
    });
  });
}
