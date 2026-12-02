import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/home/device_card.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_settings_support.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  group('display preferences', () {
    testWidgets('start from the defaults and are saved at once', (tester) async {
      final client = await pumpSettings(tester);
      expect(currentSettings.defaultScale, DisplayScale.fit);
      expect(currentSettings.showRemoteCursor, isTrue);
      expect(currentSettings.swapMouseButtons, isFalse);
      expect(find.text('Default view of a session'), findsOneWidget);

      await tester.tap(
        find.descendant(of: _key('settings-scale'), matching: find.text('Original')),
      );
      await tester.pumpAndSettle();
      expect(currentSettings.defaultScale, DisplayScale.original);
      await tester.tap(find.descendant(of: _key('settings-scale'), matching: find.text('Stretch')));
      await tester.pumpAndSettle();
      expect((await client.loadSettings()).defaultScale, DisplayScale.stretch);

      await tapKey(tester, 'settings-show-cursor');
      expect(currentSettings.showRemoteCursor, isFalse);
      // The whole row is the target, not only the switch.
      await tester.tap(find.text('Swap left and right mouse buttons'));
      await tester.pumpAndSettle();
      expect(currentSettings.swapMouseButtons, isTrue);
      final saved = await client.loadSettings();
      expect(saved.showRemoteCursor, isFalse);
      expect(saved.swapMouseButtons, isTrue);
    });

    testWidgets('show what was saved before', (tester) async {
      await pumpSettings(
        tester,
        settings: const AppSettings(
          serverAddress: kTestServer,
          defaultScale: DisplayScale.stretch,
          showRemoteCursor: false,
          swapMouseButtons: true,
        ),
      );
      expect(tester.widget<Switch>(_key('settings-show-cursor')).value, isFalse);
      expect(tester.widget<Switch>(_key('settings-swap-buttons')).value, isTrue);
      expect(find.text('Stretch'), findsOneWidget);
    });

    testWidgets('are not behind the settings lock', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-swap-buttons');
      expect(unlockSheet, findsNothing);
      expect(currentSettings.swapMouseButtons, isTrue);
    });
  });

  group('device name', () {
    testWidgets('is edited from the About group and shown at once', (tester) async {
      final client = await pumpSettings(tester);
      expect(find.text('Pixel phone'), findsOneWidget);
      await tapKey(tester, 'settings-device-name');
      expect(tester.widget<TextField>(_key('device-name')).controller!.text, 'Pixel phone');
      expect(find.textContaining('does not change the device ID'), findsOneWidget);

      await tester.enterText(_key('device-name'), '  Living room tablet ');
      await tester.pump();
      await tester.tap(_key('device-name-save'));
      await tester.pumpAndSettle();
      expect(client.localDevice.name, 'Living room tablet');
      expect(find.text('Living room tablet'), findsOneWidget);
      expect(find.text('Device name changed'), findsOneWidget);
    });

    testWidgets('has no way to change the device ID', (tester) async {
      await pumpSettings(tester);
      await tapKey(tester, 'settings-device-name');
      // One field, and it holds the name; nothing else in the sheet is editable.
      final sheet = find.byType(BottomSheet);
      expect(find.descendant(of: sheet, matching: find.byType(TextField)), findsOneWidget);
      expect(
        find.descendant(of: sheet, matching: find.textContaining('desk-482907')),
        findsNothing,
      );
    });

    testWidgets('refuses an empty or too long name', (tester) async {
      final client = await pumpSettings(tester);
      await tapKey(tester, 'settings-device-name');
      FilledButton save() => tester.widget<FilledButton>(_key('device-name-save'));
      await tester.enterText(_key('device-name'), '   ');
      await tester.pump();
      expect(save().onPressed, isNull);
      await tester.enterText(_key('device-name'), 'x' * 129);
      await tester.pump();
      expect(find.textContaining('at most 128 bytes'), findsOneWidget);
      expect(save().onPressed, isNull);
      // 43 Chinese characters are 129 bytes; 42 fit.
      await tester.enterText(_key('device-name'), '名' * 43);
      await tester.pump();
      expect(save().onPressed, isNull);
      await tester.enterText(_key('device-name'), '名' * 42);
      await tester.pump();
      expect(save().onPressed, isNotNull);
      expect(client.localDevice.name, 'Pixel phone');
    });

    testWidgets('an unlock that runs out meanwhile asks for the PIN again', (tester) async {
      final client = await pumpSettings(tester);
      await tapKey(tester, 'settings-device-name');
      await tester.enterText(_key('device-name'), 'Fine name');
      await tester.pump();
      // The core can still say no, for example when it was locked in between.
      await lockWithPin(client, tester);
      client.advanceSettingsClock(const Duration(minutes: 6));
      await tester.tap(_key('device-name-save'));
      await tester.pumpAndSettle();
      expect(unlockSheet, findsOneWidget);
      await unlockWith(tester, '1234');
      expect(client.localDevice.name, 'Fine name');
    });

    testWidgets('behind the settings lock the PIN comes first', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      // The row shows a lock instead of a pencil.
      expect(
        find.descendant(
          of: _key('settings-device-name'),
          matching: find.byIcon(Icons.lock_outline_rounded),
        ),
        findsOneWidget,
      );
      await tapKey(tester, 'settings-device-name');
      expect(unlockSheet, findsOneWidget);
      expect(_key('device-name'), findsNothing);
      await unlockWith(tester, '1234');
      expect(_key('device-name'), findsOneWidget);
    });
  });

  group('the home device card', () {
    testWidgets('renames the phone through the same sheet', (tester) async {
      final client = await pumpMobileApp(
        tester,
        const Scaffold(body: SingleChildScrollView(child: DeviceCard())),
      );
      expect(find.text('Pixel phone'), findsOneWidget);
      await tester.tap(find.byTooltip('Rename device'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('device-name'), 'Kitchen phone');
      await tester.pump();
      await tester.tap(_key('device-name-save'));
      await tester.pumpAndSettle();
      expect(client.localDevice.name, 'Kitchen phone');
      expect(find.text('Kitchen phone'), findsOneWidget);
    });

    testWidgets('shows the ID of a registration that finishes after the card was built', (
      tester,
    ) async {
      final client = await pumpMobileApp(
        tester,
        const Scaffold(body: SingleChildScrollView(child: DeviceCard())),
        settings: const AppSettings(),
      );
      expect(find.text('Not registered'), findsOneWidget);

      client.updateMockDeviceId('123456789');
      await settle(tester);
      expect(find.text('Not registered'), findsNothing);
      expect(find.text('123 456 789'), findsOneWidget);
    });

    testWidgets('replaces an ID that was known from before with the one the server returns', (
      tester,
    ) async {
      final client = await pumpMobileApp(
        tester,
        const Scaffold(body: SingleChildScrollView(child: DeviceCard())),
      );
      expect(find.text('desk-482907'), findsOneWidget);

      client.updateMockDeviceId('987654321');
      await settle(tester);
      expect(find.text('desk-482907'), findsNothing);
      expect(find.text('987 654 321'), findsOneWidget);
    });

    testWidgets('asks for the PIN when the settings are locked', (tester) async {
      final client = await pumpMobileApp(
        tester,
        const Scaffold(body: SingleChildScrollView(child: DeviceCard())),
      );
      await client.setSettingsPin('1234');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rename device'));
      await tester.pumpAndSettle();
      expect(unlockSheet, findsOneWidget);
      await unlockWith(tester, '1234');
      expect(_key('device-name'), findsOneWidget);
    });
  });
}
