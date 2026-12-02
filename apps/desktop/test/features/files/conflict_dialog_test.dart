import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/files/conflict_dialog.dart';
import 'package:kubedesk_desktop/features/files/format_utils.dart';

import '_harness.dart';

/// Opens the dialog from a button and records what it returned.
Future<void> _open(
  WidgetTester tester, {
  required List<ConflictResolution> reported,
  required List<ConflictResolution?> results,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, const Size(900, 700));
  await tester.pumpWidget(
    harness(
      Builder(
        builder: (context) => Center(
          child: FilledButton(
            onPressed: () async {
              final r = await showDialog<ConflictResolution>(
                context: context,
                builder: (_) => TransferConflictDialog(
                  job: job(
                    'j1',
                    state: TransferState.conflict,
                    conflict: conflictFor('report.pdf'),
                  ),
                  onResolve: reported.add,
                ),
              );
              results.add(r);
            },
            child: const Text('open'),
          ),
        ),
      ),
      locale: locale,
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the file name, both versions and marks the newer one', (
    tester,
  ) async {
    await _open(tester, reported: [], results: []);
    expect(find.text('File already exists'), findsOneWidget);
    expect(find.textContaining('report.pdf'), findsOneWidget);
    expect(find.text('Existing file'), findsOneWidget);
    expect(find.text('Incoming file'), findsOneWidget);
    expect(find.text('1.14 MB'), findsOneWidget);
    expect(find.text('1.43 MB'), findsOneWidget);
    expect(
      find.text(formatModified(DateTime(2026, 11, 1, 8, 0))),
      findsOneWidget,
    );
    expect(
      find.text(formatModified(DateTime(2026, 11, 12, 16, 45))),
      findsOneWidget,
    );
    expect(find.text('Newer'), findsOneWidget);
  });

  testWidgets('Replace answers overwrite', (tester) async {
    final reported = <ConflictResolution>[];
    final results = <ConflictResolution?>[];
    await _open(tester, reported: reported, results: results);
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    expect(reported, [const ConflictResolution(ConflictPolicy.overwrite)]);
    expect(results, [const ConflictResolution(ConflictPolicy.overwrite)]);
    expect(find.text('File already exists'), findsNothing);
  });

  testWidgets('Skip answers skip', (tester) async {
    final reported = <ConflictResolution>[];
    await _open(tester, reported: reported, results: []);
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(reported, [const ConflictResolution(ConflictPolicy.skip)]);
  });

  testWidgets('Keep both answers rename', (tester) async {
    final reported = <ConflictResolution>[];
    await _open(tester, reported: reported, results: []);
    await tester.tap(find.text('Keep both'));
    await tester.pumpAndSettle();
    expect(reported, [const ConflictResolution(ConflictPolicy.rename)]);
  });

  testWidgets('apply to all is passed along', (tester) async {
    final reported = <ConflictResolution>[];
    await _open(tester, reported: reported, results: []);
    await tester.tap(find.text('Apply to all remaining conflicts'));
    await tester.pump();
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    expect(reported, [
      const ConflictResolution(ConflictPolicy.overwrite, applyToAll: true),
    ]);
  });

  testWidgets('Enter picks the safe default, Keep both', (tester) async {
    final reported = <ConflictResolution>[];
    await _open(tester, reported: reported, results: []);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(reported, [const ConflictResolution(ConflictPolicy.rename)]);
  });

  testWidgets('Escape closes without an answer', (tester) async {
    final reported = <ConflictResolution>[];
    final results = <ConflictResolution?>[];
    await _open(tester, reported: reported, results: results);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(reported, isEmpty);
    expect(results, [null]);
    expect(find.text('File already exists'), findsNothing);
  });

  testWidgets('is available in Chinese', (tester) async {
    await _open(tester, reported: [], results: [], locale: const Locale('zh'));
    expect(find.text('文件已存在'), findsOneWidget);
    expect(find.text('保留两者'), findsOneWidget);
    expect(find.text('覆盖'), findsOneWidget);
    expect(find.text('跳过'), findsOneWidget);
  });
}
