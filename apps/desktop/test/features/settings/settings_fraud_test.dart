import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/fixed_password_dialog.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _switch = ValueKey('settings-fraud-warnings');
const _acceptNote = ValueKey('settings-fraud-note-accept');
const _passwordNote = ValueKey('fixed-password-fraud-note');

Finder _option(ApprovalMode m) => find.byKey(ValueKey('settings-accept-${m.name}'));

bool _on(WidgetTester tester) => tester.widget<Switch>(find.byKey(_switch)).value;

void main() {
  group('the switch', () {
    testWidgets('is on by default and says what it does', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.text('Scam warnings'), findsOneWidget);
      expect(_on(tester), isTrue);
      // The words say both halves of the protection.
      expect(find.textContaining('has never connected to this computer'), findsOneWidget);
      expect(find.textContaining('Allow stays locked for 5 seconds'), findsOneWidget);
      expect(
        find.textContaining('fixed password set or changed in the last 24 hours'),
        findsOneWidget,
      );
    });

    testWidgets('shows what is stored', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(const HostSecuritySettings(fraudWarnings: false));
      await pumpSettingsPage(tester);
      expect(_on(tester), isFalse);
    });

    testWidgets('writes the change, and writes it back on', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(env.client.hostSecurity.fraudWarnings, isTrue);

      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.fraudWarnings, isFalse);
      expect(_on(tester), isFalse);

      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.fraudWarnings, isTrue);
      expect(_on(tester), isTrue);
    });

    testWidgets('leaves the other host settings alone', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 20, keepAwake: true),
      );
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      final s = env.client.hostSecurity;
      expect([s.fraudWarnings, s.idleDisconnectMinutes, s.keepAwake], [false, 20, true]);
    });

    testWidgets('follows a change made elsewhere', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      env.client.simulateHostSecurity(const HostSecuritySettings(fraudWarnings: false));
      await tester.pumpAndSettle();
      expect(_on(tester), isFalse);
    });

    testWidgets('goes through the settings lock like the other protections', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);

      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.client.hostSecurity.fraudWarnings, isTrue);

      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.fraudWarnings, isFalse);
    });

    testWidgets('a wrong PIN changes nothing', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '0000');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.fraudWarnings, isTrue);
    });

    testWidgets('reads in Chinese', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      expect(find.text('防诈骗提醒'), findsOneWidget);
      expect(find.textContaining('“允许”要等 5 秒才能点'), findsOneWidget);
      expect(find.textContaining('24 小时内新设置或修改的固定密码'), findsOneWidget);
    });
  });

  group('when an administrator turned the warnings off', () {
    const managed = HostSecuritySettings(fraudWarnings: false, managed: {'fraudWarnings'});
    const pill = ValueKey('settings-fraud-managed');

    testWidgets('the switch shows off, out of reach, and says who did it', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(managed);
      await pumpSettingsPage(tester);

      expect(find.byKey(pill), findsOneWidget);
      expect(find.text('Scam warnings'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(pill),
          matching: find.text('Turned off by your administrator'),
        ),
        findsOneWidget,
      );
      final toggle = tester.widget<Switch>(find.byKey(_switch));
      expect(toggle.value, isFalse);
      expect(toggle.onChanged, isNull);
    });

    testWidgets('clicking it changes nothing and asks for nothing', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(managed);
      await pumpSettingsPage(tester);
      await lockSettings(env);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(_switch), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('unlock-pin')), findsNothing);
      expect(env.client.hostSecurity.fraudWarnings, isFalse);
      expect(env.client.hostSecurity.managed, {'fraudWarnings'});
    });

    testWidgets('the other switches of the section are not touched by it', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(managed);
      await pumpSettingsPage(tester);
      expect(
        tester.widget<Switch>(find.byKey(const ValueKey('settings-keep-awake'))).onChanged,
        isNotNull,
      );
      expect(find.text('Set by your administrator'), findsNothing);
    });

    testWidgets('is the plain switch again once the administrator lets go', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(managed);
      await pumpSettingsPage(tester);
      env.client.simulateHostSecurity(const HostSecuritySettings());
      await tester.pumpAndSettle();
      expect(find.byKey(pill), findsNothing);
      expect(_on(tester), isTrue);
      expect(tester.widget<Switch>(find.byKey(_switch)).onChanged, isNotNull);
    });

    testWidgets('reads in Chinese', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(managed);
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      expect(find.text('防诈骗提醒'), findsOneWidget);
      expect(find.text('管理员已关闭'), findsOneWidget);
    });

    testWidgets('fits a narrow window in both languages', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(managed);
      await pumpSettingsPage(tester, size: const Size(560, 7000));
      expect(find.byKey(pill), findsOneWidget);
      expect(tester.takeException(), isNull);
      await pumpSettingsPage(tester, size: const Size(560, 7000), locale: const Locale('zh'));
      expect(find.text('管理员已关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the reminder when choosing "connect directly when the password is correct"', () {
    testWidgets('is not there when the page opens', (tester) async {
      await TestEnv.create(
        initial: settingsConfigured.copyWith(approvalMode: ApprovalMode.passwordDirect),
      );
      await pumpSettingsPage(tester);
      expect(find.byKey(_acceptNote), findsNothing);
    });

    testWidgets('shows when that mode is chosen, in the page, without a dialog', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(_acceptNote), findsNothing);

      await tester.tap(_option(ApprovalMode.passwordDirect));
      await tester.pumpAndSettle();
      expect(env.settings.value.approvalMode, ApprovalMode.passwordDirect);
      expect(find.byKey(_acceptNote), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(_acceptNote), matching: find.text('Scam warning')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(_acceptNote),
          matching: find.textContaining('Never read the password out to someone you don\'t know'),
        ),
        findsOneWidget,
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('goes away when another mode is chosen', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(_option(ApprovalMode.passwordDirect));
      await tester.pumpAndSettle();
      expect(find.byKey(_acceptNote), findsOneWidget);

      await tester.tap(_option(ApprovalMode.alwaysConfirm));
      await tester.pumpAndSettle();
      expect(find.byKey(_acceptNote), findsNothing);
    });

    testWidgets('the other modes never bring it up', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(_option(ApprovalMode.alwaysConfirm));
      await tester.pumpAndSettle();
      await tester.tap(_option(ApprovalMode.fixedPasswordDirect));
      await tester.pumpAndSettle();
      expect(find.byKey(_acceptNote), findsNothing);
    });

    testWidgets('stays away when the change is refused', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(const HostSecuritySettings(managed: {'approvalMode'}));
      await pumpSettingsPage(tester);
      await tester.tap(_option(ApprovalMode.passwordDirect));
      await tester.pumpAndSettle();
      expect(env.settings.value.approvalMode, ApprovalMode.fixedPasswordDirect);
      expect(find.byKey(_acceptNote), findsNothing);
    });

    testWidgets('waits for the PIN, and is not shown when it is cancelled', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);

      await tester.tap(_option(ApprovalMode.passwordDirect));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.settings.value.approvalMode, ApprovalMode.fixedPasswordDirect);
      expect(find.byKey(_acceptNote), findsNothing);

      await tester.tap(_option(ApprovalMode.passwordDirect));
      await tester.pumpAndSettle();
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(env.settings.value.approvalMode, ApprovalMode.passwordDirect);
      expect(find.byKey(_acceptNote), findsOneWidget);
    });

    testWidgets('reads in Chinese', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      await tester.tap(_option(ApprovalMode.passwordDirect));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byKey(_acceptNote), matching: find.text('防诈骗提醒')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(_acceptNote), matching: find.textContaining('不要把密码报给不认识的人')),
        findsOneWidget,
      );
    });
  });

  group('the reminder when setting a fixed password', () {
    testWidgets('sits at the top of the dialog, before any field', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(find.text('Set password…'));
      await tester.pumpAndSettle();

      final note = find.byKey(_passwordNote);
      expect(note, findsOneWidget);
      expect(
        find.descendant(
          of: note,
          matching: find.textContaining('Never give your ID and this password'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(note).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('fixed-password'))).dy),
      );
    });

    testWidgets('is there when changing an existing password as well', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await env.client.setFixedPassword('example-password');
      await pumpSettingsPage(tester);
      await tester.tap(find.text('Change password…'));
      await tester.pumpAndSettle();
      expect(find.byKey(_passwordNote), findsOneWidget);
    });

    testWidgets('does not get in the way of saving', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(find.text('Set password…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'correct-horse');
      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'correct-horse');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(env.client.debugFixedPassword, 'correct-horse');
      expect(find.byKey(_passwordNote), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      await tester.tap(find.text('设置密码…'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(_passwordNote),
          matching: find.textContaining('不要把 ID 和这个密码告诉不认识的人'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the dialog helper opens with the note too', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      setTestSize(tester, const Size(800, 900));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showFixedPasswordDialog(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(_passwordNote), findsOneWidget);
    });
  });
}
