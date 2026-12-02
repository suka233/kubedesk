import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';

import '_collab_harness.dart';

const _button = ValueKey('collab-button');
const _request = ValueKey('collab-request');
const _cancel = ValueKey('collab-cancel-request');

/// Two others in the session, Mia holding control locked.
(CollabSession, List<int>) _locked(CollabSession s) {
  final ids = [
    s.mockCollaboration.simulateJoin('Mia Chen', platform: CollaborationPlatform.windows),
    s.mockCollaboration.simulateJoin('Ben Okafor', platform: CollaborationPlatform.macos),
  ];
  s.mockCollaboration.simulateHolder(ids[0], locked: true);
  return (s, ids);
}

Future<void> _openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(_button));
  await tester.pumpAndSettle();
}

Future<void> _ask(WidgetTester tester) async {
  await tester.tap(find.byKey(_request));
  await tester.pumpAndSettle();
}

void main() {
  group('taking a request back', () {
    testWidgets('asks the computer to withdraw it, and the wait ends when it has', (tester) async {
      final (s, ids) = _locked(CollabSession());
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      await _ask(tester);
      expect(find.text('Waiting for Mia Chen to agree…'), findsOneWidget);
      expect(s.mockCollaboration.state.requestingIds, [s.selfId]);

      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['request', 'cancel']);
      // The request is gone from the holder's side, not only from this screen.
      expect(s.mockCollaboration.state.requestingIds, isEmpty);
      expect(find.text('Waiting for Mia Chen to agree…'), findsNothing);
      expect(find.byKey(_request), findsOneWidget);
      expect(ids, hasLength(2));
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('can ask again after taking it back, of the same holder', (tester) async {
      final (s, _) = _locked(CollabSession());
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      await _ask(tester);
      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      await _ask(tester);
      // Nothing is left over from the first time.
      expect(find.text('Waiting for Mia Chen to agree…'), findsOneWidget);
      expect(s.mockCollaboration.state.requestingIds, [s.selfId]);
      expect(s.spy.log, ['request', 'cancel', 'request']);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('waiting is what the computer says, nothing this screen decides', (tester) async {
      final (s, _) = _locked(CollabSession());
      await pumpCollabPage(tester, session: s);
      final live = CollaborationLive.of(s)!;
      expect(live.waiting, isFalse);
      // The request is made from somewhere else, and withdrawn there.
      s.mockCollaboration.simulateControlRequest(s.selfId);
      await settle(tester);
      expect(live.waiting, isTrue);
      await s.sessionCollaboration.cancelRequest();
      await settle(tester);
      expect(live.waiting, isFalse);
      // And a request that the holder answered is over.
      s.mockCollaboration.simulateControlRequest(s.selfId);
      await settle(tester);
      expect(live.waiting, isTrue);
      s.mockCollaboration.simulateRejection(s.mockCollaboration.state.holderId!);
      await settle(tester);
      expect(live.waiting, isFalse);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('taking back a request twice is no failure', (tester) async {
      final (s, _) = _locked(CollabSession());
      await pumpCollabPage(tester, session: s);
      final live = CollaborationLive.of(s)!;
      expect(await live.cancelRequest(), isTrue);
      expect(await live.cancelRequest(), isTrue);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a failure is told, and the viewer still waits', (tester) async {
      final s = CollabSession(room: _FlakyCancel());
      _locked(s);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      await _ask(tester);
      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      // The computer still has the request, so the panel still says so.
      expect(find.text('Waiting for Mia Chen to agree…'), findsOneWidget);
      expect(find.byKey(_cancel), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('says it in Chinese, and a failure too', (tester) async {
      final s = CollabSession(room: _FlakyCancel());
      _locked(s);
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      await _openPanel(tester);
      await _ask(tester);
      expect(find.text('等待 Mia Chen 同意…'), findsOneWidget);
      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      expect(find.text('操作没有成功，请重试。'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
    });
  });
}

/// A computer that does not take a request back.
class _FlakyCancel extends SpyCollaboration {
  _FlakyCancel() : super(viewerName: 'Sam Rivera', platform: CollaborationPlatform.macos);

  @override
  Future<void> cancelRequest() {
    log.add('cancel');
    throw const KdError('network');
  }
}
