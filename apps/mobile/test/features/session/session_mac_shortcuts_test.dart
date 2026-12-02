import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

const _row = ValueKey('session-pref-mac-shortcuts');

MockRemoteSession _session({
  DevicePlatform peer = DevicePlatform.macos,
  String peerId = 'home-mac',
}) {
  final s = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 'mac-1',
    peerId: peerId,
    peerName: 'Home Mac',
    peerPlatform: peer,
  );
  addTearDown(s.close);
  return s;
}

Future<void> _pump(WidgetTester tester, MockRemoteSession session) async {
  resetSessionCoach();
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    prefs: MobilePrefs(),
  );
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, Finder item) async {
  await tester.dragUntilVisible(item, find.byType(ListView).first, const Offset(0, -80));
  await tester.pumpAndSettle();
}

Switch _switch(WidgetTester tester) => tester.widget<Switch>(
  find.descendant(of: find.byKey(_row), matching: find.byType(Switch)),
);

void main() {
  setUp(resetSessionCoach);

  testWidgets('the row is there while the phone controls a Mac, and starts on', (tester) async {
    final s = _session();
    await _pump(tester, s);
    await _openMore(tester);
    await _scrollTo(tester, find.byKey(_row));
    expect(find.text('Mac-style shortcuts'), findsOneWidget);
    expect(
      find.text('On a hardware keyboard, Ctrl acts as Command. This session only.'),
      findsOneWidget,
    );
    expect(_switch(tester).value, isTrue);
    expect(s.macShortcutMapping, isTrue);
  });

  testWidgets('the switch turns the mapping off and on for the session', (tester) async {
    final s = _session();
    await _pump(tester, s);
    await _openMore(tester);
    await _scrollTo(tester, find.byKey(_row));

    await tester.tap(find.text('Mac-style shortcuts'));
    await tester.pumpAndSettle();
    expect(s.macShortcutMapping, isFalse);
    expect(_switch(tester).value, isFalse);

    await tester.tap(find.byKey(_row));
    await tester.pumpAndSettle();
    expect(s.macShortcutMapping, isTrue);
    expect(_switch(tester).value, isTrue);
  });

  testWidgets('the row is not there for another kind of computer', (tester) async {
    await _pump(tester, _session(peer: DevicePlatform.windows));
    await _openMore(tester);
    await _scrollTo(tester, find.text('Swap mouse buttons'));
    expect(find.byKey(_row), findsNothing);
  });

  testWidgets('the row is off, with the reason, while the other side grants no input', (
    tester,
  ) async {
    final s = _session(peerId: 'unlisted-mac');
    s.simulatePermissions(SessionPermission.values.toSet()..remove(SessionPermission.input));
    await _pump(tester, s);
    expect(s.remoteInputSource, isNull);
    expect(
      KubeDeskClient.instance.currentRecentConnections.map((entry) => entry.peerId),
      isNot(contains(s.peerId)),
    );
    await _openMore(tester);
    await _scrollTo(tester, find.byKey(_row));
    expect(
      find.descendant(of: find.byKey(_row), matching: find.text('Not allowed by the other side')),
      findsOneWidget,
    );
    expect(_switch(tester).onChanged, isNull);
  });
}
