import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';

import '../../support/collab_room.dart';
import '../../support/harness.dart';
import 'collab_ui_test.dart' show idOf, later, leave, openSession, pill;

Finder _key(String key) => find.byKey(ValueKey(key));

const _zh = AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh);

/// Mira's workstation keeps an application open on the computer and matches it to her window;
/// this phone is trusted to end that.
void _inUse(CollabTestSession s, Map<String, int> ids) {
  s.room.simulateDisconnectPermission(true);
  s.room.simulateUse(ids['Mira']!, remoteApps: ['Chat', 'Mail'], matchingWindow: true);
}

void main() {
  group('on connecting to a computer in use', () {
    testWidgets('tells who uses it for what, without covering the picture', (tester) async {
      await openSession(tester, prepare: _inUse);
      expect(find.text('Mira is using: remote apps Chat, Mail, window size matching'), findsOne);
      final card = tester.getRect(_key('collab-in-use'));
      final picture = tester.getRect(find.byType(RemoteSurface));
      expect(card.height, lessThan(picture.height / 3));
      await leave(tester);
    });

    testWidgets('one tap takes over, and the picture goes back to the main display', (
      tester,
    ) async {
      final s = await openSession(
        tester,
        settings: _zh,
        prepare: (s, ids) {
          _inUse(s, ids);
          s.simulateMatchWindowOccupancy(ids['Mira']);
          s.selectDisplay(
            s.currentDisplays.firstWhere((d) => d.kind == RemoteDisplayKind.windowMatch).id,
          );
        },
      );
      RemoteSurface surface() => tester.widget<RemoteSurface>(find.byType(RemoteSurface));
      expect(surface().view.remote, const Size(1280, 720));
      expect(find.text('Mira 正在使用：远程应用 Chat、Mail、画面匹配窗口'), findsOneWidget);
      await tester.tap(find.text('接管'));
      await later(tester, 500);
      expect(find.byType(Dialog), findsNothing);
      expect(s.room.state.participants.map((p) => p.displayName), isNot(contains('Mira')));
      expect(s.room.state.participants.map((p) => p.displayName), contains('Jun'));
      expect(_key('collab-in-use'), findsNothing);
      final primary = s.currentDisplays.firstWhere((d) => !d.isVirtual);
      expect(s.activeDisplayId, primary.id);
      final view = surface().view;
      expect(view.remote, Size(primary.width.toDouble(), primary.height.toDouble()));
      expect(view.picture.width, moreOrLessEquals(view.viewport.width));
      await leave(tester);
    });

    testWidgets('using it together leaves the other alone', (tester) async {
      final s = await openSession(tester, prepare: _inUse);
      await tester.tap(find.text('Use together'));
      await later(tester, 500);
      expect(_key('collab-in-use'), findsNothing);
      expect(idOf(s, 'Mira'), isNonZero);
      await leave(tester);
    });

    testWidgets('without the right to disconnect it only explains', (tester) async {
      final s = await openSession(
        tester,
        others: 1,
        prepare: (s, ids) {
          s.room.simulateDisconnectPermission(false);
          s.simulateMatchWindowOccupancy(ids['Mira']);
        },
      );
      expect(find.text('Mira is using: window size matching'), findsOneWidget);
      expect(find.textContaining('connect with the fixed password'), findsOneWidget);
      expect(find.text('Take over'), findsNothing);
      await tester.tap(find.text('OK'));
      await later(tester, 500);
      expect(_key('collab-in-use'), findsNothing);
      expect(idOf(s, 'Mira'), isNonZero);
      await leave(tester);
    });

    testWidgets('a computer that cannot do this shows nothing new', (tester) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) {
          s.room.simulateHolder(ids['Mira'], locked: true);
          s.simulateMatchWindowOccupancy(ids['Mira']);
        },
      );
      expect(_key('collab-in-use'), findsNothing);
      s.room.simulateBlocked();
      await later(tester);
      expect(_key('collab-toast-take-over'), findsNothing);
      await tester.tap(pill);
      await later(tester, 500);
      expect(find.text('Disconnect'), findsNothing);
      expect(_key('collab-take-over'), findsNothing);
      await leave(tester);
    });
  });

  group('the list', () {
    testWidgets('disconnects somebody after asking', (tester) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) => s.room.simulateDisconnectPermission(true),
      );
      final jun = idOf(s, 'Jun');
      await tester.tap(pill);
      await later(tester, 500);
      // Not after this phone, nor after the person at the computer.
      expect(find.text('Disconnect'), findsNWidgets(2));
      await tester.tap(_key('collab-disconnect-$jun'));
      await later(tester, 500);
      expect(find.text('Disconnect Jun?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await later(tester, 500);
      expect(idOf(s, 'Jun'), jun);
      await tester.tap(_key('collab-disconnect-$jun'));
      await later(tester, 500);
      await tester.tap(_key('collab-disconnect-confirm'));
      await later(tester, 500);
      expect(s.room.state.participants.map((p) => p.id), isNot(contains(jun)));
      expect(_key('collab-disconnect-$jun'), findsNothing);
      await leave(tester);
    });

    testWidgets('offers to take over from who locked control', (tester) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) {
          s.room.simulateDisconnectPermission(true);
          s.room.simulateHolder(ids['Mira'], locked: true);
        },
      );
      await tester.tap(pill);
      await later(tester, 500);
      expect(_key('collab-request'), findsOneWidget);
      await tester.tap(_key('collab-take-over'));
      await later(tester, 500);
      expect(find.text('Take over from Mira?'), findsOneWidget);
      await tester.tap(_key('collab-disconnect-confirm'));
      await later(tester, 500);
      expect(s.room.state.mode, CollaborationMode.idle);
      expect(s.room.state.participants.map((p) => p.displayName), isNot(contains('Mira')));
      await leave(tester);
    });
  });

  testWidgets('a click held back by a lock offers to take over', (tester) async {
    final s = await openSession(
      tester,
      prepare: (s, ids) {
        s.room.simulateDisconnectPermission(true);
        s.room.simulateHolder(ids['Mira'], locked: true);
      },
    );
    s.room.simulateBlocked();
    await later(tester);
    expect(_key('collab-toast-request'), findsOneWidget);
    await tester.tap(_key('collab-toast-take-over'));
    await later(tester, 500);
    await tester.tap(_key('collab-disconnect-confirm'));
    await later(tester, 500);
    expect(s.room.state.participants.map((p) => p.displayName), isNot(contains('Mira')));
    await leave(tester);
  });

  testWidgets('the card fits a small phone with large text', (tester) async {
    await openSession(tester, size: kSmallPhone, textScale: 1.6, prepare: _inUse);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(_key('collab-in-use')).right, lessThanOrEqualTo(kSmallPhone.width));
    await leave(tester);
  });

  testWidgets('a session another controller ended names it and does not reconnect', (tester) async {
    final s = await openSession(tester);
    s.simulateParticipantDisconnect('Mira');
    await later(tester, 500);
    expect(find.textContaining('Mira is also controlling this computer'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    expect(s.currentState.closeReason, KdErrorCode.disconnectedByParticipant);
    expect(find.text('Session ended'), findsOneWidget);
    await leave(tester);
  });
}
