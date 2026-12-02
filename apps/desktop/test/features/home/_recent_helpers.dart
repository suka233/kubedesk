import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/home/recent_list.dart';

import '_harness.dart' show hover, pumpApp, settleMenu;

/// Shows the recent card alone in a scrolling page.
Future<void> pumpRecents(WidgetTester tester, {Size size = const Size(760, 700)}) => pumpApp(
  tester,
  SingleChildScrollView(
    padding: const EdgeInsets.all(16),
    child: RecentCard(onFill: (_) {}, onConnect: (_, {viewOnly = false}) {}),
  ),
  size: size,
);

/// Opens the "more actions" menu of the row that shows [title].
Future<void> openRecentMenu(
  WidgetTester tester,
  String title, {
  String more = 'More actions',
}) async {
  await hover(tester, find.text(title));
  final row = find.ancestor(of: find.text(title), matching: find.byType(MouseRegion)).first;
  await tester.tap(find.descendant(of: row, matching: find.byTooltip(more)), warnIfMissed: false);
  await settleMenu(tester);
}

/// The [titles] ordered by where they are on screen, top first.
List<String> rowOrder(WidgetTester tester, List<String> titles) {
  final found = [for (final t in titles) (t, tester.getTopLeft(find.text(t).first).dy)];
  found.sort((a, b) => a.$2.compareTo(b.$2));
  return [for (final f in found) f.$1];
}
