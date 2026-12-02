import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/files/files_page.dart';

import '../../support/harness.dart';

/// A session whose transfers wait for [MockFileTransfer.debugAdvance]. The
/// peer is a Windows machine, the phone a Linux-style file system, so paths
/// of the two sides differ.
MockRemoteSession newSession({bool hold = true, DevicePlatform peer = DevicePlatform.windows}) =>
    MockRemoteSession(
      options: MockOptions.test(platform: DevicePlatform.android, holdTransfers: hold),
      sessionId: 'files-1',
      peerId: 'office-pc',
      peerName: 'Office PC',
      peerPlatform: peer,
    );

/// Remote home of the Windows-style fake file system.
const remoteHome = r'C:\Users\demo';

/// Local home of the phone's fake file system.
const localHome = '/home/demo';

/// Opens [FilesPage] on top of a plain page so that "leaving" it can be seen.
Future<MockKubeDeskClient> pumpFilesPage(
  WidgetTester tester,
  RemoteSession session, {
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
}) async {
  final client = await pumpMobileApp(
    tester,
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => FilesPage(session: session)),
            ),
            child: const Text('open files'),
          ),
        ),
      ),
    ),
    size: size,
    textScale: textScale,
    settings: settings,
  );
  await tester.tap(find.text('open files'));
  await tester.pumpAndSettle();
  return client;
}

/// Switches the page to the "This phone" list.
Future<void> showLocalSide(WidgetTester tester) async {
  await tester.tap(find.text('This phone'));
  await tester.pumpAndSettle();
}

/// Switches the page to the "Remote" list.
Future<void> showRemoteSide(WidgetTester tester) async {
  await tester.tap(find.text('Remote'));
  await tester.pumpAndSettle();
}

/// Sends the system back event and waits for the transition.
Future<void> systemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

/// Scrolls the visible list until the row named [name] can be touched.
Future<void> revealRow(WidgetTester tester, String name) async {
  final row = find.text(name);
  if (row.hitTestable().evaluate().isNotEmpty) return;
  final list = find
      .byWidgetPredicate((w) => w is ListView && w.scrollDirection == Axis.vertical)
      .hitTestable()
      .first;
  // Back to the top first, then down until the row shows.
  await tester.drag(list, const Offset(0, 3000));
  await tester.pumpAndSettle();
  if (row.hitTestable().evaluate().isNotEmpty) return;
  await tester.scrollUntilVisible(
    row,
    60,
    scrollable: find.descendant(of: list, matching: find.byType(Scrollable)).first,
  );
  await tester.pumpAndSettle();
}

/// Taps the row named [name], scrolling to it first.
Future<void> tapRow(WidgetTester tester, String name) async {
  await revealRow(tester, name);
  await tester.tap(find.text(name).hitTestable());
  await tester.pumpAndSettle();
}

/// Enters selection mode by long-pressing the row named [name].
Future<void> longPressRow(WidgetTester tester, String name) async {
  await revealRow(tester, name);
  await tester.longPress(find.text(name).hitTestable());
  await tester.pumpAndSettle();
}
