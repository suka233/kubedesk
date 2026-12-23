import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '_collab_harness.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _wait(WidgetTester tester, [int millis = 500]) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(Duration(milliseconds: millis));
}

/// Mia Chen and Ben Okafor in the session before the page opens; [allowed] tells whether
/// this viewer may disconnect them, null for a computer that knows nothing of it.
(CollabSession, int, int) _group({bool? allowed}) {
  final s = CollabSession();
  final mia = s.mockCollaboration.simulateJoin(
    'Mia Chen',
    platform: CollaborationPlatform.windows,
  );
  final ben = s.mockCollaboration.simulateJoin('Ben Okafor');
  s.mockCollaboration.simulateDisconnectPermission(allowed);
  return (s, mia, ben);
}

Iterable<int> _ids(CollabSession s) => s.mockCollaboration.state.participants.map((p) => p.id);

void main() {
  group('on connecting to a computer in use', () {
    testWidgets('says who uses it for what, and takes over with one click', (tester) async {
      final (s, mia, ben) = _group(allowed: true);
      s.mockCollaboration.simulateUse(mia, remoteApps: ['Notes', 'Mail'], matchingWindow: true);
      s.simulateMatchWindowOccupancy(mia);
      await s.selectDisplay(
        s.currentDisplays.firstWhere((d) => d.kind == RemoteDisplayKind.windowMatch).id,
      );
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      expect(find.text('Mia Chen 正在使用：远程应用 Notes、Mail、画面匹配窗口'), findsOneWidget);
      await tester.tap(_key('collab-in-use-take-over'));
      await _wait(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(_ids(s), isNot(contains(mia)));
      expect(_ids(s), contains(ben));
      expect(_key('collab-in-use'), findsNothing);
      expect(s.currentDisplays.map((d) => d.kind), isNot(contains(RemoteDisplayKind.windowMatch)));
      expect(s.activeDisplayId, s.currentDisplays.first.id);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('using it together leaves the other alone', (tester) async {
      final (s, mia, _) = _group(allowed: true);
      s.mockCollaboration.simulateUse(mia, remoteApps: ['Notes']);
      await pumpCollabPage(tester, session: s);
      expect(find.text('Mia Chen is using: remote app Notes'), findsOneWidget);
      await tester.tap(find.text('Use together'));
      await _wait(tester);
      expect(_key('collab-in-use'), findsNothing);
      expect(_ids(s), contains(mia));
    });

    testWidgets('without the right to disconnect it only explains', (tester) async {
      final (s, mia, ben) = _group(allowed: false);
      s.mockCollaboration.simulateLeave(ben);
      s.simulateMatchWindowOccupancy(mia);
      await pumpCollabPage(tester, session: s);
      expect(find.text('Mia Chen is using: window size matching'), findsOneWidget);
      expect(find.textContaining('connect with the fixed password'), findsOneWidget);
      expect(_key('collab-in-use-take-over'), findsNothing);
      await tester.tap(_key('collab-in-use-dismiss'));
      await _wait(tester);
      expect(_key('collab-in-use'), findsNothing);
      expect(_ids(s), contains(mia));
    });

    testWidgets('a computer that cannot do this shows nothing new', (tester) async {
      final (s, mia, _) = _group();
      s.simulateMatchWindowOccupancy(mia);
      s.mockCollaboration.simulateHolder(mia, locked: true);
      await pumpCollabPage(tester, session: s);
      expect(_key('collab-in-use'), findsNothing);
      s.mockCollaboration.simulateBlocked();
      await _wait(tester);
      expect(_key('collab-blocked-take-over'), findsNothing);
      await tester.tap(_key('collab-button'));
      await _wait(tester);
      expect(_key('collab-disconnect-$mia'), findsNothing);
      expect(_key('collab-take-over'), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  testWidgets('the roster disconnects somebody after asking', (tester) async {
    final (s, mia, ben) = _group(allowed: true);
    await pumpCollabPage(tester, session: s);
    await tester.tap(_key('collab-button'));
    await _wait(tester);
    // Not after this viewer, nor after the person at the computer.
    expect(find.text('Disconnect'), findsNWidgets(2));
    await tester.tap(_key('collab-disconnect-$ben'));
    await _wait(tester);
    expect(find.text('Disconnect Ben Okafor?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await _wait(tester);
    expect(_ids(s), contains(ben));
    if (_key('collab-disconnect-$ben').evaluate().isEmpty) {
      await tester.tap(_key('collab-button'));
      await _wait(tester);
    }
    await tester.tap(_key('collab-disconnect-$ben'));
    await _wait(tester);
    await tester.tap(_key('collab-disconnect-confirm'));
    await _wait(tester);
    expect(_ids(s), isNot(contains(ben)));
    expect(_ids(s), contains(mia));
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('locked control can be taken over from the roster', (tester) async {
    final (s, mia, _) = _group(allowed: true);
    s.mockCollaboration.simulateHolder(mia, locked: true);
    await pumpCollabPage(tester, session: s);
    await tester.tap(_key('collab-button'));
    await _wait(tester);
    expect(_key('collab-request'), findsOneWidget);
    await tester.tap(_key('collab-take-over'));
    await _wait(tester);
    expect(find.text('Take over from Mia Chen?'), findsOneWidget);
    await tester.tap(_key('collab-disconnect-confirm'));
    await _wait(tester);
    expect(_ids(s), isNot(contains(mia)));
    expect(s.mockCollaboration.state.mode, CollaborationMode.idle);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('input held back by a lock offers to take over', (tester) async {
    final (s, mia, _) = _group(allowed: true);
    s.mockCollaboration.simulateHolder(mia, locked: true);
    await pumpCollabPage(tester, session: s);
    s.mockCollaboration.simulateBlocked();
    await _wait(tester);
    await tester.tap(_key('collab-blocked-take-over'));
    await _wait(tester);
    await tester.tap(_key('collab-disconnect-confirm'));
    await _wait(tester);
    expect(_ids(s), isNot(contains(mia)));
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a session another controller ended names it, and waits to be reconnected', (
    tester,
  ) async {
    final (s, _, _) = _group();
    await pumpCollabPage(tester, session: s);
    s.simulateParticipantDisconnect('Mia Chen');
    await _wait(tester);
    expect(
      find.text('Mia Chen is also controlling this computer and disconnected you.'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('Session ended'), findsOneWidget);
  });
}
