import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/device_name_editor.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _edit = ValueKey('settings-device-name-edit');
const _field = ValueKey('device-name-field');
const _save = ValueKey('device-name-save');

Future<void> _rename(WidgetTester tester, String name) async {
  await tester.tap(find.byKey(_edit));
  await tester.pumpAndSettle();
  await typeInto(tester, _field, name);
}

void main() {
  group('display preferences', () {
    testWidgets('show the saved values and save each change at once', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(env.settings.value.defaultScale, DisplayScale.fit);
      expect(find.text('Fit window'), findsOneWidget);
      expect(find.text('Original size'), findsOneWidget);
      expect(find.text('Stretch to fill'), findsOneWidget);
      expect(
        find.text(
          'New sessions start with this. You can still change it inside a session without touching this setting.',
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('settings-display-scale')),
          matching: find.text('Stretch to fill'),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('settings-display-cursor')));
      await tester.tap(find.byKey(const ValueKey('settings-display-swap-buttons')));
      expect(env.settings.value.openDisplayTabs, isTrue);
      await tester.tap(find.byKey(const ValueKey('settings-open-display-tabs')));
      await tester.pump();
      final saved = await env.client.loadSettings();
      expect(saved.defaultScale, DisplayScale.stretch);
      expect(saved.showRemoteCursor, isFalse);
      expect(saved.swapMouseButtons, isTrue);
      expect(saved.openDisplayTabs, isFalse);

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('settings-display-scale')),
          matching: find.text('Original size'),
        ),
      );
      await tester.pump();
      expect((await env.client.loadSettings()).defaultScale, DisplayScale.original);
    });

    testWidgets('start from the stored values and read in Chinese', (tester) async {
      await TestEnv.create(
        initial: settingsConfigured.copyWith(
          defaultScale: DisplayScale.original,
          showRemoteCursor: false,
          swapMouseButtons: true,
          openDisplayTabs: false,
        ),
      );
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      expect(find.text('默认缩放方式'), findsOneWidget);
      expect(find.text('适应窗口'), findsOneWidget);
      expect(find.text('原始大小'), findsOneWidget);
      expect(find.text('拉伸填满'), findsOneWidget);
      expect(find.text('连接时为每块屏幕打开一个标签页'), findsOneWidget);
      expect(
        tester.widget<Switch>(find.byKey(const ValueKey('settings-display-cursor'))).value,
        isFalse,
      );
      expect(
        tester.widget<Switch>(find.byKey(const ValueKey('settings-display-swap-buttons'))).value,
        isTrue,
      );
    });
  });

  group('device name', () {
    test('1 to 128 printable bytes', () {
      expect(isValidDeviceName('Studio Mac'), isTrue);
      expect(isValidDeviceName('  书房的电脑  '), isTrue);
      expect(isValidDeviceName(''), isFalse);
      expect(isValidDeviceName('   '), isFalse);
      expect(isValidDeviceName('a' * 128), isTrue);
      expect(isValidDeviceName('a' * 129), isFalse);
      // 43 Chinese characters are 129 bytes.
      expect(isValidDeviceName('电' * 42), isTrue);
      expect(isValidDeviceName('电' * 43), isFalse);
      expect(isValidDeviceName('bad\u0007name'), isFalse);
    });

    testWidgets('can be renamed from the settings and the page shows the new name', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(const ValueKey('settings-device-name')), findsOneWidget);
      await _rename(tester, '  Living room Mac  ');
      await tester.tap(find.byKey(_save));
      await tester.pumpAndSettle();
      expect(env.client.localDevice.name, 'Living room Mac');
      expect(find.text('Device name updated'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('settings-device-name'))).data,
        'Living room Mac',
      );
    });

    testWidgets('Enter saves; an empty or too long name cannot be saved', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_edit));
      await tester.pumpAndSettle();
      // Starts from the current name, selected for replacing.
      expect(tester.widget<TextField>(find.byKey(_field)).controller!.text, 'Studio Mac');

      await typeInto(tester, _field, '   ');
      expect(tester.widget<FilledButton>(find.byKey(_save)).onPressed, isNull);
      await typeInto(tester, _field, 'x' * 129);
      expect(tester.widget<FilledButton>(find.byKey(_save)).onPressed, isNull);
      expect(find.textContaining('longer than 128 bytes'), findsOneWidget);

      await typeInto(tester, _field, 'Office Mac');
      await submitField(tester);
      expect(env.client.localDevice.name, 'Office Mac');
    });

    testWidgets('with the lock on, the PIN comes first and Cancel keeps the old name', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_edit));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(find.byKey(_field), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.client.localDevice.name, 'Studio Mac');

      await tester.tap(find.byKey(_edit));
      await tester.pumpAndSettle();
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsOneWidget);
      await typeInto(tester, _field, 'Office Mac');
      await tester.tap(find.byKey(_save));
      await tester.pumpAndSettle();
      expect(env.client.localDevice.name, 'Office Mac');
    });

    testWidgets('the lock can expire while typing: the PIN is asked for at saving', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await env.client.unlockSettings('1234');
      await pumpSettingsPage(tester);
      await _rename(tester, 'Office Mac');
      env.client.advanceSettingsClock(const Duration(minutes: 6));
      await tester.tap(find.byKey(_save));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.client.localDevice.name, 'Studio Mac');
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(env.client.localDevice.name, 'Office Mac');
    });

    testWidgets('there is no way to edit the device ID on the page', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      // The ID is only shown, copyable, in the About block.
      expect(find.text('desk-482907'), findsOneWidget);
      expect(find.textContaining('Change ID', findRichText: true), findsNothing);
      expect(find.textContaining('Custom ID', findRichText: true), findsNothing);
      expect(find.widgetWithText(OutlinedButton, 'Rename…'), findsOneWidget);
    });

    testWidgets('the dialog reads in Chinese and dark on a narrow window', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(
        tester,
        size: const Size(480, 7000),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      await tester.tap(find.byKey(_edit));
      await tester.pumpAndSettle();
      expect(find.text('设备名称'), findsWidgets);
      expect(find.textContaining('设备 ID 不会变'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
