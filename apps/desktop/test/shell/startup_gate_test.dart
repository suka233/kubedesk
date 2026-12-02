import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/shell/startup_gate.dart';

const _retry = ValueKey('startup-retry');

/// A failure nobody listens to yet, like the start-up of `main`.
Future<void> failed(Object error) => Future<void>.error(error)..ignore();

/// The gate stands where `runWidget` puts its root, so no view wraps it.
Future<void> _pumpGate(
  WidgetTester tester, {
  required Future<void> initial,
  required Future<void> Function() retry,
  LanguageSetting language = LanguageSetting.en,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(900, 600);
  addTearDown(tester.view.reset);
  final client = MockKubeDeskClient(options: const MockOptions.test());
  KubeDeskClient.instance = client;
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.update((s) => s.copyWith(language: language));
  await tester.pumpWidget(
    StartupGate(
      initial: initial,
      retry: retry,
      ready: (_) => ViewCollection(
        views: [
          View(
            view: tester.view,
            child: const Directionality(textDirection: TextDirection.ltr, child: Text('Home page')),
          ),
        ],
      ),
    ),
    wrapWithView: false,
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('shows nothing while the start-up runs, then the app', (tester) async {
    final done = Completer<void>();
    await _pumpGate(tester, initial: done.future, retry: () async {});
    expect(find.text('Home page'), findsNothing);
    expect(find.byKey(_retry), findsNothing);

    done.complete();
    await _settle(tester);
    expect(find.text('Home page'), findsOneWidget);
  });

  testWidgets('a failed start-up shows a plain error page with a retry button', (tester) async {
    await _pumpGate(tester, initial: failed(StateError('first')), retry: () async {});
    expect(find.text("Couldn't start"), findsOneWidget);
    expect(find.textContaining('keeps failing'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
    expect(find.text('Home page'), findsNothing);
  });

  testWidgets('reads in Chinese', (tester) async {
    await _pumpGate(
      tester,
      initial: failed(StateError('first')),
      retry: () async {},
      language: LanguageSetting.zh,
    );
    expect(find.text('无法启动'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重试'), findsOneWidget);
  });

  testWidgets('retry waits on the page, then opens the app when it works', (tester) async {
    final attempt = Completer<void>();
    await _pumpGate(tester, initial: failed(StateError('first')), retry: () => attempt.future);
    await tester.tap(find.byKey(_retry));
    await _settle(tester);
    expect(find.text("Couldn't start"), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(_retry)).onPressed, isNull);

    attempt.complete();
    await _settle(tester);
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
    await _settle(tester);
    expect(tester.widget<FilledButton>(find.byKey(_retry)).onPressed, isNotNull);
    await tester.tap(find.byKey(_retry));
    await _settle(tester);
    expect(retries, 2);
    expect(find.text('Home page'), findsNothing);
  });
}
