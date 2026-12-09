import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/util/reveal_in_folder.dart';

import '_harness.dart';

/// A session whose core records into MP4, as it does for an H.264 stream,
/// whatever extension was asked for.
class _Mp4Session extends MockRemoteSession {
  _Mp4Session()
    : super(
        options: const MockOptions.test(),
        sessionId: 'record-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.windows,
      );

  @override
  Future<void> startRecording(String path) =>
      super.startRecording(path.replaceFirst(RegExp(r'\.webm$'), '.mp4'));
}

Future<_Mp4Session> _pump(WidgetTester tester) async {
  final session = _Mp4Session();
  addTearDown(session.close);
  await pumpSession(
    tester,
    SessionPage(session: session),
    controls: FakeWindowControls(),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  return session;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  final revealed = <String>[];
  var result = true;

  setUp(() {
    revealed.clear();
    result = true;
    folderRevealer = (path) async {
      revealed.add(path);
      return result;
    };
  });

  Future<String> startRecording(WidgetTester tester, _Mp4Session s) async {
    await chooseFromToolbarMore(tester, 'Record session');
    await tester.enterText(find.byType(TextField), '/tmp/clips');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Start recording'));
    await _settle(tester);
    return s.assistanceState.recordingPath!;
  }

  testWidgets('the dialog and the badge show the file the core made, not the one asked for', (
    tester,
  ) async {
    final s = await _pump(tester);
    final path = await startRecording(tester, s);
    expect(path, startsWith('/tmp/clips/Office-PC-'));
    expect(path, endsWith('.mp4'));

    expect(
      find.byWidgetPredicate((w) => w is Tooltip && w.message == path),
      findsOneWidget,
      reason: 'the badge tells the real file name',
    );
    await chooseFromToolbarMore(tester, 'Recording');
    expect(find.text(path), findsOneWidget);
    expect(find.textContaining('.webm'), findsNothing);
  });

  group('show in folder', () {
    testWidgets(
      'opens the file the core made',
      (tester) async {
        final s = await _pump(tester);
        final path = await startRecording(tester, s);
        await chooseFromToolbarMore(tester, 'Recording');
        await tester.tap(find.byKey(const ValueKey('record-reveal')));
        await tester.pump();
        expect(revealed, [path]);
        expect(find.text('Could not open the folder.'), findsNothing);
      },
      variant: const TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.linux}),
    );

    testWidgets(
      'says so when the file manager cannot be started',
      (tester) async {
        final s = await _pump(tester);
        await startRecording(tester, s);
        await chooseFromToolbarMore(tester, 'Recording');
        result = false;
        await tester.tap(find.byKey(const ValueKey('record-reveal')));
        await tester.pump();
        await tester.pump();
        expect(find.text('Could not open the folder.'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'is there only where there is a file manager to open',
      (tester) async {
        final s = await _pump(tester);
        await startRecording(tester, s);
        await chooseFromToolbarMore(tester, 'Recording');
        expect(find.byKey(const ValueKey('record-reveal')), findsNothing);
        expect(find.byTooltip('Copy path'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'is not offered before a recording runs',
      (tester) async {
        await _pump(tester);
        await chooseFromToolbarMore(tester, 'Record session');
        expect(find.byKey(const ValueKey('record-reveal')), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('speaks Chinese', (tester) async {
      final session = _Mp4Session();
      addTearDown(session.close);
      await pumpSession(
        tester,
        SessionPage(session: session),
        controls: FakeWindowControls(),
        locale: const Locale('zh'),
      );
      SessionViewState.of(session).toolbarPinned = true;
      await tester.pump();
      await chooseFromToolbarMore(tester, '录像');
      await tester.enterText(find.byType(TextField), '/tmp/clips');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '开始录像'));
      await _settle(tester);
      await chooseFromToolbarMore(tester, '录像中');
      expect(find.byTooltip('打开所在文件夹'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });
}
