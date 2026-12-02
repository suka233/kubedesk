import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/files/file_manager.dart';
import 'package:kubedesk_desktop/features/files/file_pane.dart';

import '_harness.dart';

/// The same panel against the complete mock implementation.
void main() {
  testWidgets('browses the mock file systems and runs a transfer', (
    tester,
  ) async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    await client.start(dataDir: 'unused');
    final session = await client.connect(const ConnectRequest(peerId: 'demo'));
    addTearDown(session.close);

    setTestSize(tester, const Size(1100, 720));
    await tester.pumpWidget(harness(FileManagerPanel(session: session)));
    await settle(tester);

    final local = find.byType(FilePane).first;
    final remote = find.byType(FilePane).last;
    expect(
      find.descendant(of: local, matching: find.text('Documents')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: remote, matching: find.text('Documents')),
      findsOneWidget,
    );

    // The remote machine already has this file, so the transfer stops at a
    // conflict and asks.
    await tester.tap(
      find.descendant(of: local, matching: find.text('周报 草稿.md')),
    );
    await tester.pump();
    await tester.tap(find.text('Upload'));
    await settle(tester);
    expect(find.text('File already exists'), findsOneWidget);
    expect(find.text('Needs a decision'), findsOneWidget);

    await tester.tap(find.text('Keep both'));
    await settle(tester);
    expect(find.text('File already exists'), findsNothing);
    expect(find.text('Done'), findsOneWidget);
    expect(
      find.descendant(of: remote, matching: find.text('周报 草稿 (1).md')),
      findsOneWidget,
    );
  });
}
