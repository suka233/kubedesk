import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/files/file_manager.dart';
import 'package:kubedesk_desktop/features/files/file_pane.dart';
import 'package:kubedesk_desktop/features/files/path_bar.dart';

import '_harness.dart';

Future<FakeFileTransfer> _pump(
  WidgetTester tester, {
  Size size = const Size(1100, 720),
  FakeFileTransfer? fake,
  Brightness brightness = Brightness.light,
}) async {
  setTestSize(tester, size);
  final files = fake ?? FakeFileTransfer();
  await tester.pumpWidget(
    harness(
      FileManagerPanel(session: FakeSession(files: files)),
      brightness: brightness,
    ),
  );
  await settle(tester);
  return files;
}

Finder get _localPane => find.byType(FilePane).first;
Finder get _remotePane => find.byType(FilePane).last;

Finder _in(Finder pane, Finder what) => find.descendant(of: pane, matching: what);
Finder _row(Finder pane, String name) => _in(pane, find.text(name));

Future<void> _tapWith(
  WidgetTester tester,
  Finder f,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(key);
  await tester.tap(f);
  await tester.sendKeyUpEvent(key);
  await tester.pump();
}

Future<void> _doubleTap(WidgetTester tester, Finder f) async {
  await tester.tap(f);
  await tester.pump(const Duration(milliseconds: 40));
  await tester.tap(f);
  await settle(tester);
}

void main() {
  group('layout', () {
    testWidgets(
      'wide: both panes, transfer buttons and the queue are visible',
      (tester) async {
        await _pump(tester);
        expect(find.byType(FilePane), findsNWidgets(2));
        expect(find.text('This computer'), findsOneWidget);
        expect(find.text('Remote · Office PC'), findsOneWidget);
        expect(_row(_localPane, 'notes.txt'), findsOneWidget);
        expect(_row(_remotePane, 'build.zip'), findsOneWidget);
        expect(find.text('Upload'), findsOneWidget);
        expect(find.text('Download'), findsOneWidget);
        expect(find.text('Transfers'), findsOneWidget);
        expect(find.byType(KdSegmented<FilePaneSide>), findsNothing);
        // Folders come first, then files by name.
        expect(
          tester.getTopLeft(_row(_localPane, 'Documents')).dy,
          lessThan(tester.getTopLeft(_row(_localPane, 'notes.txt')).dy),
        );
      },
    );

    testWidgets('narrow: one pane at a time with a switch', (tester) async {
      await _pump(tester, size: const Size(480, 640));
      expect(find.byType(FilePane), findsOneWidget);
      expect(find.text('This computer'), findsOneWidget);
      expect(find.text('build.zip'), findsNothing);
      expect(find.byType(KdSegmented<FilePaneSide>), findsOneWidget);

      await tester.tap(find.text('Remote'));
      await settle(tester);
      expect(find.text('Remote · Office PC'), findsOneWidget);
      expect(find.text('build.zip'), findsOneWidget);
      expect(find.text('notes.txt'), findsNothing);
    });

    testWidgets('renders in dark mode and in Chinese without overflow', (
      tester,
    ) async {
      setTestSize(tester, const Size(1100, 720));
      await tester.pumpWidget(
        harness(
          FileManagerPanel(session: FakeSession()),
          brightness: Brightness.dark,
          locale: const Locale('zh'),
        ),
      );
      await settle(tester);
      expect(find.text('本机'), findsOneWidget);
      expect(find.text('远端 · Office PC'), findsOneWidget);
      expect(find.text('名称'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the smallest supported size does not overflow', (
      tester,
    ) async {
      await _pump(tester, size: const Size(420, 300));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Transfers'));
      await settle(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('navigation', () {
    testWidgets('double-clicking a folder opens it and Up goes back', (
      tester,
    ) async {
      await _pump(tester);
      await _doubleTap(tester, _row(_localPane, 'Documents'));
      expect(_row(_localPane, 'contract.docx'), findsOneWidget);
      expect(_row(_localPane, 'notes.txt'), findsNothing);

      await tester.tap(_in(_localPane, find.byTooltip('Up one level')));
      await settle(tester);
      expect(_row(_localPane, 'notes.txt'), findsOneWidget);
    });

    testWidgets('breadcrumbs navigate and windows paths use backslashes', (
      tester,
    ) async {
      await _pump(tester);
      await _doubleTap(tester, _row(_remotePane, 'Desktop'));
      expect(_row(_remotePane, 'todo.txt'), findsOneWidget);
      // Crumbs: C: > Users > demo > Desktop. Click "Users".
      await tester.tap(_in(_remotePane, find.text('Users')));
      await settle(tester);
      expect(_row(_remotePane, 'demo'), findsOneWidget);
      expect(_row(_remotePane, 'todo.txt'), findsNothing);
    });

    testWidgets('the path can be typed', (tester) async {
      await _pump(tester);
      await tester.tap(_in(_localPane, find.byTooltip('Edit path')));
      await tester.pump();
      final field = _in(_localPane, find.byType(TextField));
      expect(field, findsOneWidget);
      await tester.enterText(field, '/home/demo/Documents');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(_row(_localPane, 'budget.xlsx'), findsOneWidget);
      expect(_in(_localPane, find.byType(PathBar)), findsOneWidget);
      expect(_in(_localPane, find.byType(TextField)), findsNothing);
    });

    testWidgets('a missing folder shows an error with Up and Retry', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(_in(_remotePane, find.byTooltip('Edit path')));
      await tester.pump();
      await tester.enterText(
        _in(_remotePane, find.byType(TextField)),
        r'C:\Users\demo\Gone',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(find.text('Folder not found'), findsOneWidget);
      expect(find.text('It may have been moved or deleted.'), findsOneWidget);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Up one level'));
      await settle(tester);
      expect(find.text('Folder not found'), findsNothing);
      expect(_row(_remotePane, 'demo'), findsOneWidget);
    });

    testWidgets('keyboard: arrows, Enter opens a folder, Backspace goes up', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(_row(_localPane, 'Downloads'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(find.text('1 selected'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(_row(_localPane, 'contract.docx'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await settle(tester);
      expect(_row(_localPane, 'photo.jpg'), findsOneWidget);
    });
  });

  group('selection', () {
    testWidgets('click, ctrl-click, shift-click and select all', (
      tester,
    ) async {
      await _pump(tester);
      await tester.tap(_row(_localPane, 'notes.txt'));
      await tester.pump();
      expect(find.text('1 selected'), findsOneWidget);

      await _tapWith(
        tester,
        _row(_localPane, 'report.pdf'),
        LogicalKeyboardKey.controlLeft,
      );
      expect(find.text('2 selected'), findsOneWidget);

      await _tapWith(
        tester,
        _row(_localPane, 'report.pdf'),
        LogicalKeyboardKey.controlLeft,
      );
      expect(find.text('1 selected'), findsOneWidget);

      // A plain click starts over; shift-click then extends from it.
      // Rows: Documents, Downloads, notes.txt, photo.jpg, report.pdf.
      await tester.tap(_row(_localPane, 'notes.txt'));
      await tester.pump();
      await _tapWith(
        tester,
        _row(_localPane, 'report.pdf'),
        LogicalKeyboardKey.shiftLeft,
      );
      expect(find.text('3 selected'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('5 selected'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('5 items'), findsNWidgets(2));
    });

    testWidgets('sorting by size and reversing', (tester) async {
      await _pump(tester);
      double y(String n) => tester.getTopLeft(_row(_remotePane, n)).dy;
      await tester.tap(_in(_remotePane, find.text('Size')));
      await tester.pump();
      expect(y('readme.md'), lessThan(y('server.log')));
      expect(y('server.log'), lessThan(y('build.zip')));
      await tester.tap(_in(_remotePane, find.text('Size')));
      await tester.pump();
      expect(y('build.zip'), lessThan(y('server.log')));
      // Folders stay on top either way.
      expect(y('Desktop'), lessThan(y('build.zip')));
    });
  });

  group('transfers', () {
    testWidgets(
      'the Upload button sends the local selection to the remote folder',
      (tester) async {
        final files = await _pump(tester);
        await tester.tap(find.text('Upload'));
        await tester.pump();
        expect(files.calls, isEmpty, reason: 'nothing selected yet');

        await tester.tap(_row(_localPane, 'notes.txt'));
        await _tapWith(
          tester,
          _row(_localPane, 'photo.jpg'),
          LogicalKeyboardKey.controlLeft,
        );
        await tester.tap(find.text('Upload'));
        await settle(tester);
        expect(files.calls, hasLength(1));
        expect(files.calls.single.op, 'upload');
        expect(files.calls.single.paths, [
          '/home/demo/notes.txt',
          '/home/demo/photo.jpg',
        ]);
        expect(files.calls.single.dir, r'C:\Users\demo');
      },
    );

    testWidgets(
      'the Download button sends the remote selection to the local folder',
      (tester) async {
        final files = await _pump(tester);
        await tester.tap(_row(_remotePane, 'build.zip'));
        await tester.pump();
        await tester.tap(find.text('Download'));
        await settle(tester);
        expect(files.calls.single.op, 'download');
        expect(files.calls.single.paths, [r'C:\Users\demo\build.zip']);
        expect(files.calls.single.dir, '/home/demo');
      },
    );

    testWidgets('dragging local items onto the remote pane uploads them', (
      tester,
    ) async {
      final files = await _pump(tester);
      await tester.tap(_row(_localPane, 'notes.txt'));
      await tester.pump();

      final gesture = await tester.startGesture(
        tester.getCenter(_row(_localPane, 'notes.txt')),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await gesture.moveBy(const Offset(40, 10));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(_remotePane));
      await tester.pump();
      expect(find.text('Drop to upload to this folder'), findsOneWidget);
      await gesture.up();
      await settle(tester);

      expect(files.calls.single.op, 'upload');
      expect(files.calls.single.paths, ['/home/demo/notes.txt']);
      expect(files.calls.single.dir, r'C:\Users\demo');
      expect(find.text('Drop to upload to this folder'), findsNothing);
    });

    testWidgets('dragging remote items onto the local pane downloads them', (
      tester,
    ) async {
      final files = await _pump(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(_row(_remotePane, 'readme.md')),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await gesture.moveBy(const Offset(-40, 10));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(_localPane));
      await tester.pump();
      expect(find.text('Drop to download to this folder'), findsOneWidget);
      await gesture.up();
      await settle(tester);
      expect(files.calls.single.op, 'download');
      expect(files.calls.single.paths, [r'C:\Users\demo\readme.md']);
    });

    testWidgets('a finished upload refreshes the remote listing', (
      tester,
    ) async {
      final files = await _pump(tester);
      files.emitJobs([job('u1')]);
      await settle(tester);
      expect(_row(_remotePane, 'photo.jpg'), findsNothing);

      files.remote[r'C:\Users\demo']!.add(file('photo.jpg', 2400000));
      files.emitJobs([job('u1', state: TransferState.done, done: 10000000)]);
      await settle(tester);
      expect(_row(_remotePane, 'photo.jpg'), findsOneWidget);
    });

    testWidgets('queue actions reach the transfer API', (tester) async {
      final files = await _pump(tester);
      files.emitJobs([job('u1')]);
      await settle(tester);
      await tester.tap(find.byTooltip('Pause'));
      await tester.tap(find.byTooltip('Cancel transfer'));
      await tester.pump();
      expect(files.jobCalls, ['pause:u1', 'cancel:u1']);
    });
  });

  group('conflicts', () {
    testWidgets('a conflict opens the dialog once and the answer is sent', (
      tester,
    ) async {
      final files = await _pump(tester);
      final conflicted = job(
        'c1',
        state: TransferState.conflict,
        conflict: conflictFor('report.pdf'),
      );
      files.emitJobs([conflicted]);
      await settle(tester);
      expect(find.text('File already exists'), findsOneWidget);

      // The same conflict reported again does not open a second dialog.
      files.emitJobs([conflicted]);
      await settle(tester);
      expect(find.text('File already exists'), findsOneWidget);

      await tester.tap(find.text('Apply to all remaining conflicts'));
      await tester.tap(find.text('Skip').last);
      await settle(tester);
      expect(files.resolutions, [('c1', ConflictPolicy.skip, true)]);
      expect(find.text('File already exists'), findsNothing);
    });

    testWidgets(
      'Escape leaves the job unresolved; Resolve reopens the dialog',
      (tester) async {
        final files = await _pump(tester);
        files.emitJobs([
          job(
            'c2',
            state: TransferState.conflict,
            conflict: conflictFor('a.bin'),
          ),
        ]);
        await settle(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(tester);
        expect(find.text('File already exists'), findsNothing);
        expect(files.resolutions, isEmpty);

        await tester.tap(find.text('Resolve'));
        await settle(tester);
        expect(find.text('File already exists'), findsOneWidget);
        await tester.tap(find.text('Replace'));
        await settle(tester);
        expect(files.resolutions, [('c2', ConflictPolicy.overwrite, false)]);
      },
    );

    testWidgets('a later conflict of the same job asks again', (tester) async {
      final files = await _pump(tester);
      files.emitJobs([
        job(
          'c3',
          state: TransferState.conflict,
          conflict: conflictFor('one.bin'),
        ),
      ]);
      await settle(tester);
      await tester.tap(find.text('Keep both'));
      await settle(tester);
      files.emitJobs([
        job(
          'c3',
          state: TransferState.conflict,
          conflict: conflictFor('two.bin'),
        ),
      ]);
      await settle(tester);
      expect(find.textContaining('two.bin'), findsOneWidget);
      expect(files.resolutions, [('c3', ConflictPolicy.rename, false)]);
    });
  });

  group('remote operations', () {
    testWidgets('new folder', (tester) async {
      final files = await _pump(tester);
      await tester.tap(find.byTooltip('New folder'));
      await settle(tester);
      expect(find.text('New folder'), findsWidgets);
      await tester.enterText(find.byType(TextField), 'Archive');
      await tester.tap(find.text('Create'));
      await settle(tester);
      expect(files.calls.single.op, 'mkdir');
      expect(files.calls.single.paths.single, r'C:\Users\demo\Archive');
      expect(_row(_remotePane, 'Archive'), findsOneWidget);
    });

    testWidgets('a name that already exists is refused', (tester) async {
      final files = await _pump(tester);
      await tester.tap(find.byTooltip('New folder'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Desktop');
      await tester.tap(find.text('Create'));
      await settle(tester);
      expect(
        find.text('An item with this name already exists.'),
        findsOneWidget,
      );
      expect(files.calls, isEmpty);
    });

    testWidgets('rename', (tester) async {
      final files = await _pump(tester);
      await tester.tap(_row(_remotePane, 'readme.md'));
      await tester.pump();
      await tester.tap(find.byTooltip('Rename'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'README.txt');
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await settle(tester);
      expect(files.calls.single.op, 'rename');
      expect(files.calls.single.paths, [
        r'C:\Users\demo\readme.md',
        r'C:\Users\demo\README.txt',
      ]);
      expect(_row(_remotePane, 'README.txt'), findsOneWidget);
    });

    testWidgets('delete asks first', (tester) async {
      final files = await _pump(tester);
      await tester.tap(_row(_remotePane, 'server.log'));
      await _tapWith(
        tester,
        _row(_remotePane, 'readme.md'),
        LogicalKeyboardKey.controlLeft,
      );
      await tester.tap(find.byTooltip('Delete'));
      await settle(tester);
      expect(find.text('Delete 2 items?'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(files.calls, isEmpty);

      await tester.tap(find.byTooltip('Delete'));
      await settle(tester);
      await tester.tap(
        find.descendant(of: find.byType(Dialog), matching: find.text('Delete')),
      );
      await settle(tester);
      expect(files.calls.map((c) => c.op), ['remove', 'remove']);
      expect(_row(_remotePane, 'server.log'), findsNothing);
      expect(_row(_remotePane, 'readme.md'), findsNothing);
    });

    testWidgets(
      'a failed operation shows an inline error that can be dismissed',
      (tester) async {
        final files = await _pump(tester);
        files.failRemoteOps = true;
        await tester.tap(_row(_remotePane, 'server.log'));
        await tester.pump();
        await tester.tap(find.byTooltip('Delete'));
        await settle(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text('Delete'),
          ),
        );
        await settle(tester);
        expect(
          find.text("That didn't work. Check the connection and try again."),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Dismiss'));
        await tester.pump();
        expect(
          find.text("That didn't work. Check the connection and try again."),
          findsNothing,
        );
      },
    );

    testWidgets('the local pane has no folder operations', (tester) async {
      await _pump(tester);
      expect(_in(_localPane, find.byTooltip('New folder')), findsNothing);
      expect(_in(_localPane, find.byTooltip('Delete')), findsNothing);
      expect(_in(_remotePane, find.byTooltip('New folder')), findsOneWidget);
    });
  });
}
