import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/scroll_stick.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/session_toolbar.dart';

import '../../support/harness.dart';
import '../../support/workspace_page.dart' show key, settle;
import '../remote_app/_support.dart';

/// Shows a session whose bar has every button there is.
Future<AppSession> _pump(
  WidgetTester tester,
  double width, {
  LanguageSetting language = LanguageSetting.en,
}) async {
  skipSessionCoach();
  addTearDown(resetSessionCoach);
  await pumpMobileApp(
    tester,
    const SizedBox(),
    size: Size(width, 780),
    settings: AppSettings(serverAddress: kTestServer, language: language),
  );
  final session = AppSession();
  addTearDown(session.close);
  OpenSessions.instance.add(session);
  unawaited(
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(MaterialPageRoute<void>(builder: (_) => const OpenSessionPage())),
  );
  await settle(tester);
  return session;
}

/// The buttons of the bar as they are on screen, from left to right.
List<Rect> _buttons(WidgetTester tester) {
  Finder on(Type type) =>
      find.descendant(of: find.byType(SessionToolbar), matching: find.byType(type));
  return [
    for (final type in [InkResponse, ScrollStickButton])
      for (final element in on(type).evaluate()) tester.getRect(find.byWidget(element.widget)),
  ]..sort((a, b) => a.left.compareTo(b.left));
}

void main() {
  const mode = 'Touch mode';
  const clipboard = 'Send clipboard';
  const switching = 'Switch session';
  const zoom = 'Fit to screen';

  for (final (width, folded, foldedZoomed) in [
    (320.0, [clipboard, mode, switching], [clipboard, mode, switching, zoom]),
    (360.0, [clipboard, mode], [clipboard, mode, switching]),
    (390.0, [clipboard], [clipboard, mode]),
    (440.0, <String>[], [clipboard]),
    (844.0, <String>[], <String>[]),
  ]) {
    testWidgets('$width points wide, every button is large enough for a finger', (tester) async {
      await _pump(tester, width);
      for (final (zoomed, gone) in [(false, folded), (true, foldedZoomed)]) {
        if (zoomed) OpenSessions.instance.current!.view.setZoom(2);
        await settle(tester);
        final buttons = _buttons(tester);
        expect(buttons, hasLength((zoomed ? 10 : 9) - gone.length));
        for (final (i, button) in buttons.indexed) {
          expect(button.width, greaterThanOrEqualTo(44));
          expect(button.height, greaterThanOrEqualTo(44));
          expect(button.left, greaterThanOrEqualTo(i == 0 ? 0 : buttons[i - 1].right - 0.01));
          expect(button.right, lessThanOrEqualTo(width));
        }
        for (final name in [mode, clipboard, switching, if (zoomed) zoom]) {
          expect(
            find.byTooltip(RegExp('^$name')),
            gone.contains(name) ? findsNothing : findsOneWidget,
            reason: '$name, zoomed: $zoomed',
          );
        }
      }
    });
  }

  testWidgets('what a narrow bar leaves out is in the options sheet', (tester) async {
    await _pump(tester, 320);
    OpenSessions.instance.current!.view.setZoom(2);
    await settle(tester);

    Future<void> choose(Finder row) async {
      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).last);
      await settle(tester);
      await tester.tap(row);
      await settle(tester);
    }

    await choose(find.text('Fit to screen'));
    expect(OpenSessions.instance.current!.view.isAdjusted, isFalse);
    await choose(key('session-switch-row'));
    expect(find.text('Connect to another device'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await choose(key('session-touch-mode'));
    expect(find.text('Direct tap'), findsOneWidget);
  });
}
