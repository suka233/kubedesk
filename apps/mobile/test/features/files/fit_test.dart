import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../support/harness.dart';
import '_harness.dart';

/// Walks through the screens of the page and fails on any layout overflow.
Future<void> tour(WidgetTester tester, MockRemoteSession s) async {
  void noOverflow(String where) =>
      expect(tester.takeException(), isNull, reason: 'overflow at $where');

  noOverflow('remote list');
  // File details.
  await tapRow(tester, 'welcome.txt');
  noOverflow('details sheet');
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();

  // Selection bar with rename and delete.
  await longPressRow(tester, 'welcome.txt');
  noOverflow('selection bar');

  // A running transfer and its strip together with the selection bar.
  await tester.tap(find.byTooltip('Cancel selection'));
  await tester.pumpAndSettle();
  await tapRow(tester, 'Downloads');
  await longPressRow(tester, 'archive.zip');
  await tapRow(tester, 'screen recording.mov');
  await tester.tap(find.text('Download'));
  await tester.pumpAndSettle();
  s.files.debugAdvance(const Duration(seconds: 2));
  await tester.pumpAndSettle();
  noOverflow('strip');
  await longPressRow(tester, 'readme.txt');
  noOverflow('strip with selection');
  await tester.tap(find.byTooltip('Cancel selection'));
  await tester.pumpAndSettle();

  // Transfer list with two running jobs.
  await tester.tap(find.byTooltip('Transfers'));
  await tester.pumpAndSettle();
  noOverflow('transfers sheet');
  await tester.tap(find.byTooltip('Pause').first);
  await tester.pumpAndSettle();
  noOverflow('paused job');
  await tester.tap(find.byTooltip('Cancel transfer').last);
  await tester.pumpAndSettle();
  noOverflow('failed job');
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();

  // Name sheet.
  await tester.tap(find.byTooltip('New folder'));
  await tester.pumpAndSettle();
  noOverflow('name sheet');
  await tester.tap(find.text('Cancel'));
  await tester.pumpAndSettle();
}

void main() {
  for (final c in <(String, Size, double, ThemeSetting)>[
    ('320 px at 1.3 text scale', kSmallPhone, 1.3, ThemeSetting.light),
    ('landscape', kPhoneLandscape, 1, ThemeSetting.light),
    ('landscape at 1.3 text scale, dark', kPhoneLandscape, 1.3, ThemeSetting.dark),
    ('phone, dark', kPhone, 1, ThemeSetting.dark),
  ]) {
    testWidgets('no overflow on ${c.$1}', (tester) async {
      final s = newSession();
      await pumpFilesPage(
        tester,
        s,
        size: c.$2,
        textScale: c.$3,
        settings: AppSettings(serverAddress: kTestServer, theme: c.$4),
      );
      await tour(tester, s);
      await s.close();
    });
  }

  testWidgets('conflict sheet fits a 320 px phone at 1.3 text scale', (tester) async {
    final s = newSession();
    await pumpFilesPage(tester, s, size: kSmallPhone, textScale: 1.3);
    await showLocalSide(tester);
    await longPressRow(tester, 'welcome.txt');
    await tester.tap(find.text('Upload'));
    await tester.pumpAndSettle();
    s.files.debugAdvance(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('File already exists'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await s.close();
  });

  testWidgets('every control is at least 44 logical pixels', (tester) async {
    final s = newSession();
    await pumpFilesPage(tester, s);
    await longPressRow(tester, 'welcome.txt');
    for (final tooltip in ['Select all', 'Cancel selection', 'Rename', 'Delete']) {
      final size = tester.getSize(find.byTooltip(tooltip));
      expect(size.width, greaterThanOrEqualTo(44), reason: tooltip);
      expect(size.height, greaterThanOrEqualTo(44), reason: tooltip);
    }
    expect(tester.getSize(find.widgetWithText(FilledButton, 'Download')).height, 48);
    await tester.tap(find.byTooltip('Cancel selection'));
    await tester.pumpAndSettle();
    for (final tooltip in ['Refresh', 'New folder', 'Transfers']) {
      final size = tester.getSize(find.byTooltip(tooltip));
      expect(size.width, greaterThanOrEqualTo(44), reason: tooltip);
      expect(size.height, greaterThanOrEqualTo(44), reason: tooltip);
    }
    await s.close();
  });
}
