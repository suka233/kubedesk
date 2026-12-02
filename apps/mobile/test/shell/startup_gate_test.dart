import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';
import 'package:kubedesk_mobile/shell/startup_gate.dart';

import '../features/connect/settle.dart';
import '../support/harness.dart';

const _retry = ValueKey('startup-retry');

/// A failure nobody listens to yet, like the start-up of `main`.
Future<void> failed(Object error) => Future<void>.error(error)..ignore();

Future<void> _pumpGate(
  WidgetTester tester, {
  required Future<void> initial,
  required Future<void> Function() retry,
  LanguageSetting language = LanguageSetting.en,
}) async {
  tester.view
    ..physicalSize = kPhone * 3
    ..devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final client = MockKubeDeskClient(options: const MockOptions.test());
  KubeDeskClient.instance = client;
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.update((s) => s.copyWith(language: language));
  await tester.pumpWidget(
    StartupGate(
      initial: initial,
      retry: retry,
      ready: (_) =>
          const Directionality(textDirection: TextDirection.ltr, child: Text('Home page')),
    ),
  );
  await settle(tester);
}

void main() {
  testWidgets('shows nothing while the start-up runs, then the app', (tester) async {
    final done = Completer<void>();
    await _pumpGate(tester, initial: done.future, retry: () async {});
    expect(find.text('Home page'), findsNothing);
    expect(find.byKey(_retry), findsNothing);

    done.complete();
    await settle(tester);
    expect(find.text('Home page'), findsOneWidget);
    expect(find.byKey(_retry), findsNothing);
  });

  testWidgets('a failed start-up shows a plain error page with a retry button', (tester) async {
    await _pumpGate(
      tester,
      initial: failed(const KdError('unknown', 'Could not open the data directory')),
      retry: () async {},
    );
    expect(find.text("Couldn't start"), findsOneWidget);
    expect(find.textContaining('keeps failing'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
    expect(find.text('Home page'), findsNothing);
    // Nothing of the failure itself is shown, and Flutter's red error box is not.
    expect(find.textContaining('data directory'), findsNothing);
    expect(find.byType(ErrorWidget), findsNothing);
  });

  testWidgets('reads in Chinese', (tester) async {
    await _pumpGate(
      tester,
      initial: failed(StateError('x')),
      retry: () async {},
      language: LanguageSetting.zh,
    );
    expect(find.text('无法启动'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重试'), findsOneWidget);
  });

  testWidgets('retry waits on the page, then opens the app when it works', (tester) async {
    final attempt = Completer<void>();
    var retries = 0;
    await _pumpGate(
      tester,
      initial: failed(StateError('first')),
      retry: () {
        retries++;
        return attempt.future;
      },
    );
    await tester.tap(find.byKey(_retry));
    await settle(tester);
    expect(retries, 1);
    // The page stays, with the button busy, so the screen does not flash.
    expect(find.text("Couldn't start"), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(_retry)).onPressed, isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    attempt.complete();
    await settle(tester);
    expect(find.text('Home page'), findsOneWidget);
    expect(find.text("Couldn't start"), findsNothing);
  });

  testWidgets('a retry that fails again leaves the button ready for another try', (tester) async {
    var retries = 0;
    await _pumpGate(
      tester,
      initial: failed(StateError('first')),
      retry: () {
        retries++;
        return failed(StateError('again'));
      },
    );
    await tester.tap(find.byKey(_retry));
    await settle(tester);
    expect(find.text("Couldn't start"), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(_retry)).onPressed, isNotNull);

    await tester.tap(find.byKey(_retry));
    await settle(tester);
    expect(retries, 2);
    expect(find.text('Home page'), findsNothing);
  });
}
