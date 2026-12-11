// Renders reference images of the "Unattended access" dialog on a Mac while the background item
// is turned on: before, while it works, when macOS wants the person to allow it (with the steps),
// when it is on, and when it failed (with the technical details closed and open). Each in both
// languages and both brightnesses. Only runs when KD_SHOT_DIR names a folder to write them to
// (see _shot_support.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/settings/unattended_wizard.dart';

import '../features/onboarding/_harness.dart' show TestEnv;
import '../features/settings/_background_harness.dart';
import '_shot_support.dart';

const _looks = [
  ('zh-light', Brightness.light, Locale('zh')),
  ('zh-dark', Brightness.dark, Locale('zh')),
  ('en-light', Brightness.light, Locale('en')),
  ('en-dark', Brightness.dark, Locale('en')),
];

const _granted = SystemPermissionStatus(
  applicable: true,
  screenRecording: true,
  accessibility: true,
);

final _systemError = PlatformException(
  code: 'agent',
  message: 'Operation could not be completed. (BTMErrorDomain error -95 - record not found)',
  details: {'domain': 'BTMErrorDomain', 'code': -95},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadShotFonts);

  late String savedName;
  setUp(() {
    savedName = Brand.productName;
    Brand.productName = 'KubeDesk';
  });
  tearDown(() => Brand.productName = savedName);

  late LoginItem item;
  late TestEnv env;

  BackgroundClient client() => env.client as BackgroundClient;

  /// The dialog as the person sees it with only the background item missing, like the report
  /// that led to this guide. [permissions] says whether the two permissions are on already.
  Future<void> openWizard(
    WidgetTester tester,
    (String, Brightness, Locale) look, {
    bool permissions = true,
  }) async {
    item = LoginItem();
    env = await TestEnv.create(
      initial: const AppSettings(serverAddress: 'https://example.com'),
      createClient: (options) => BackgroundClient(options, item),
    );
    await env.client.setFixedPassword('example-password');
    if (permissions) env.client.setSystemPermissions(_granted);
    shotSize(tester, const Size(700, 1000));
    await tester.pumpWidget(
      shotApp(const SizedBox.expand(), brightness: look.$2, locale: look.$3),
    );
    unawaited(showUnattendedWizard(tester.element(find.byType(Scaffold))));
    await _settle(tester);
  }

  Future<void> turnOn(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('wizard-action-background')));
    await _settle(tester);
  }

  Future<void> leave(WidgetTester tester) => tester.pumpWidget(const SizedBox.shrink());

  for (final look in _looks) {
    final name = look.$1;

    testWidgets('before $name', (tester) async {
      await openWizard(tester, look);
      await saveShot(tester, '$name-1-before');
      await leave(tester);
    }, skip: !canShoot);

    testWidgets('working $name', (tester) async {
      await openWizard(tester, look);
      client().hold = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('wizard-action-background')));
      // The spinners start when they first appear; give them time to draw a good part of their arc.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await saveShot(tester, '$name-2-working');
      client().hold!.complete();
      await _settle(tester);
      await leave(tester);
    }, skip: !canShoot);

    testWidgets('needs approval $name', (tester) async {
      await openWizard(tester, look);
      client().failWith = needsApproval(item);
      await turnOn(tester);
      await saveShot(tester, '$name-3-approval');
      await tester.tap(find.byKey(const ValueKey('background-approval-recheck')));
      await _settle(tester);
      await saveShot(tester, '$name-4-approval-still-waiting');
      await leave(tester);
    }, skip: !canShoot);

    testWidgets('done with a next step $name', (tester) async {
      await openWizard(tester, look, permissions: false);
      await turnOn(tester);
      await saveShot(tester, '$name-5-done-next-step');
      await leave(tester);
    }, skip: !canShoot);

    testWidgets('done and ready $name', (tester) async {
      await openWizard(tester, look);
      await turnOn(tester);
      await saveShot(tester, '$name-6-done-ready');
      await leave(tester);
    }, skip: !canShoot);

    testWidgets('failed $name', (tester) async {
      await openWizard(tester, look);
      client().failWith = HostServiceChangeException(HostServiceChangeResult.failed(_systemError));
      await turnOn(tester);
      await saveShot(tester, '$name-7-failed');
      await tester.tap(find.byKey(const ValueKey('background-details-toggle')));
      await _settle(tester);
      await saveShot(tester, '$name-8-failed-details');
      await leave(tester);
    }, skip: !canShoot);

    testWidgets('needs a server $name', (tester) async {
      await openWizard(tester, look);
      client().failWith = const HostServiceChangeException(
        HostServiceChangeResult.requiresTrustedServer(),
      );
      await turnOn(tester);
      await saveShot(tester, '$name-9-server');
      await leave(tester);
    }, skip: !canShoot);
  }
}

/// The dialog has spinners and blinking carets, so it never settles: let a moment pass instead.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}
