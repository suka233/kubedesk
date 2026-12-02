import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/files/transfer_queue.dart';

import '_harness.dart';

class _Calls {
  final List<String> log = [];
}

Widget _queue(List<TransferJob> jobs, _Calls calls) => harness(
  Align(
    alignment: Alignment.bottomCenter,
    child: TransferQueue(
      jobs: jobs,
      maxListHeight: 2000,
      onPause: (j) => calls.log.add('pause:${j.id}'),
      onResume: (j) => calls.log.add('resume:${j.id}'),
      onCancel: (j) => calls.log.add('cancel:${j.id}'),
      onResolve: (j) => calls.log.add('resolve:${j.id}'),
    ),
  ),
);

void main() {
  final allStates = [
    job('run', state: TransferState.running),
    job('pause', state: TransferState.paused, source: '/home/demo/notes.txt'),
    job(
      'queue',
      state: TransferState.queued,
      done: 0,
      rate: 0,
      source: '/home/demo/report.pdf',
    ),
    job(
      'done',
      state: TransferState.done,
      done: 10000000,
      rate: 0,
      source: '/home/demo/a.zip',
    ),
    job(
      'fail',
      state: TransferState.failed,
      error: 'not_found',
      source: '/home/demo/b.zip',
    ),
    job(
      'conf',
      state: TransferState.conflict,
      source: '/home/demo/c.zip',
      conflict: conflictFor('c.zip'),
    ),
  ];

  testWidgets('starts collapsed and opens when the first job arrives', (
    tester,
  ) async {
    setTestSize(tester, const Size(700, 700));
    final calls = _Calls();
    await tester.pumpWidget(_queue(const [], calls));
    expect(find.text('Transfers'), findsOneWidget);
    expect(find.text('No transfers yet'), findsNothing);

    await tester.pumpWidget(_queue([job('run')], calls));
    await settle(tester);
    expect(find.text('photo.jpg'), findsOneWidget);
  });

  testWidgets('empty queue shows a hint when opened', (tester) async {
    setTestSize(tester, const Size(700, 700));
    await tester.pumpWidget(_queue(const [], _Calls()));
    await tester.tap(find.text('Transfers'));
    await settle(tester);
    expect(find.text('No transfers yet'), findsOneWidget);
  });

  testWidgets('renders every state with its label, progress and actions', (
    tester,
  ) async {
    setTestSize(tester, const Size(700, 900));
    final calls = _Calls();
    await tester.pumpWidget(_queue(const [], calls));
    await tester.pumpWidget(_queue(allStates, calls));
    await settle(tester);

    expect(find.text('Transferring'), findsOneWidget);
    expect(find.text('Paused'), findsOneWidget);
    expect(find.text('Queued'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('Needs a decision'), findsOneWidget);

    // 4.0 MB of 9.54 MB at 1.91 MB/s: three seconds left.
    expect(find.textContaining('3.81 MB of 9.54 MB'), findsWidgets);
    expect(find.textContaining('1.91 MB/s'), findsOneWidget);
    expect(find.textContaining('left'), findsOneWidget);
    expect(find.text('The file or folder was not found.'), findsOneWidget);
    expect(find.text('to C:\\Users\\demo'), findsWidgets);

    // Four jobs are still active (running, paused, queued, conflict).
    expect(find.text('4'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(find.byTooltip('Resume'), findsOneWidget);
    expect(find.text('Resolve'), findsOneWidget);
    expect(find.byTooltip('Cancel transfer'), findsNWidgets(4));
  });

  testWidgets('buttons call back with the job', (tester) async {
    setTestSize(tester, const Size(700, 900));
    final calls = _Calls();
    await tester.pumpWidget(_queue(const [], calls));
    await tester.pumpWidget(_queue(allStates, calls));
    await settle(tester);

    await tester.tap(find.byTooltip('Pause'));
    await tester.tap(find.byTooltip('Resume'));
    await tester.tap(find.text('Resolve'));
    await tester.tap(find.byTooltip('Cancel transfer').first);
    expect(calls.log, [
      'pause:run',
      'resume:pause',
      'resolve:conf',
      'cancel:run',
    ]);
  });

  testWidgets('clear finished hides done and failed jobs only', (tester) async {
    setTestSize(tester, const Size(700, 900));
    final calls = _Calls();
    await tester.pumpWidget(_queue(const [], calls));
    await tester.pumpWidget(_queue(allStates, calls));
    await settle(tester);

    await tester.tap(find.text('Clear finished'));
    await settle(tester);
    expect(find.text('Done'), findsNothing);
    expect(find.text('Failed'), findsNothing);
    expect(find.text('Transferring'), findsOneWidget);
    expect(find.text('Clear finished'), findsNothing);
  });

  testWidgets('shows the chinese labels', (tester) async {
    setTestSize(tester, const Size(700, 900));
    final calls = _Calls();
    Widget zh(List<TransferJob> jobs) => harness(
      TransferQueue(
        jobs: jobs,
        maxListHeight: 2000,
        onPause: (_) {},
        onResume: (_) {},
        onCancel: (_) {},
        onResolve: (_) {},
      ),
      locale: const Locale('zh'),
    );
    await tester.pumpWidget(zh(const []));
    await tester.pumpWidget(zh(allStates));
    await settle(tester);
    expect(find.text('传输队列'), findsOneWidget);
    expect(find.text('传输中'), findsOneWidget);
    expect(find.text('待处理冲突'), findsOneWidget);
    expect(find.textContaining('剩余'), findsOneWidget);
    expect(calls.log, isEmpty);
  });
}
