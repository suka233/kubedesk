import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '_settings_support.dart';

const _switch = 'settings-fraud-warnings';
const _acceptNote = 'settings-fraud-note-accept';
const _passwordNote = 'fixed-password-fraud-note';

Finder _key(String key) => find.byKey(ValueKey(key));

bool _on(WidgetTester tester) => tester.widget<Switch>(_key(_switch)).value;

Future<void> _pick(WidgetTester tester, ApprovalMode mode) async {
  await tapKey(tester, 'settings-accept-mode');
  await tester.tap(_key('accept-mode-${mode.name}'));
  await tester.pumpAndSettle();
}

void main() {
  group('the switch', () {
    testWidgets('is on by default and says what it does', (tester) async {
      await pumpSettings(tester);
      expect(find.text('Scam warnings'), findsOneWidget);
      expect(_on(tester), isTrue);
      expect(find.textContaining('has never connected to this phone'), findsOneWidget);
      expect(find.textContaining('Allow stays locked for 5 seconds'), findsOneWidget);
      expect(
        find.textContaining('fixed password set or changed in the last 24 hours'),
        findsOneWidget,
      );
    });

    testWidgets('shows what is stored', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(const HostSecuritySettings(fraudWarnings: false));
      await tester.pumpAndSettle();
      expect(_on(tester), isFalse);
    });

    testWidgets('writes the change, and writes it back on', (tester) async {
      final client = await pumpSettings(tester);
      expect(client.hostSecurity.fraudWarnings, isTrue);

      await tapKey(tester, _switch);
      expect(client.hostSecurity.fraudWarnings, isFalse);
      expect(_on(tester), isFalse);

      await tapKey(tester, _switch);
      expect(client.hostSecurity.fraudWarnings, isTrue);
      expect(_on(tester), isTrue);
    });

    testWidgets('leaves the other host settings alone', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 20, ipAllowlist: ['192.0.2.1']),
      );
      await tester.pumpAndSettle();
      await tapKey(tester, _switch);
      final s = client.hostSecurity;
      expect(
        [s.fraudWarnings, s.idleDisconnectMinutes, s.ipAllowlist],
        [
          false,
          20,
          ['192.0.2.1'],
        ],
      );
    });

    testWidgets('the whole row toggles it', (tester) async {
      final client = await pumpSettings(tester);
      await tapText(tester, 'Scam warnings');
      expect(client.hostSecurity.fraudWarnings, isFalse);
    });

    testWidgets('goes through the settings lock', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);

      await tapKey(tester, _switch);
      expect(unlockSheet, findsOneWidget);
      expect(client.hostSecurity.fraudWarnings, isTrue);

      await unlockWith(tester, '1234');
      expect(client.hostSecurity.fraudWarnings, isFalse);
    });

    testWidgets('a wrong PIN changes nothing', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, _switch);
      await unlockWith(tester, '0000');
      expect(client.hostSecurity.fraudWarnings, isTrue);
    });

    testWidgets('reads in Chinese', (tester) async {
      await pumpSettings(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      expect(find.text('防诈骗提醒'), findsOneWidget);
      expect(find.textContaining('“允许”要等 5 秒才能点'), findsOneWidget);
      expect(find.textContaining('24 小时内新设置或修改的固定密码'), findsOneWidget);
    });
  });

  group('when an administrator turned the warnings off', () {
    const managed = HostSecuritySettings(fraudWarnings: false, managed: {'fraudWarnings'});

    testWidgets('the switch shows off, out of reach, and says who did it', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(managed);
      await tester.pumpAndSettle();

      expect(_key('settings-fraud-managed'), findsOneWidget);
      expect(find.text('Scam warnings'), findsOneWidget);
      expect(find.text('Turned off by your administrator'), findsOneWidget);
      final toggle = tester.widget<Switch>(_key(_switch));
      expect(toggle.value, isFalse);
      expect(toggle.onChanged, isNull);
    });

    testWidgets('tapping it changes nothing and asks for nothing', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(managed);
      await tester.pumpAndSettle();
      await lockWithPin(client, tester);

      await tester.ensureVisible(_key('settings-fraud-managed'));
      await tester.tap(_key(_switch), warnIfMissed: false);
      await tester.tap(find.text('Scam warnings'));
      await tester.pumpAndSettle();
      expect(unlockSheet, findsNothing);
      expect(client.hostSecurity.fraudWarnings, isFalse);
      expect(client.hostSecurity.managed, {'fraudWarnings'});
    });

    testWidgets('the other host settings stay as they were', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(managed);
      await tester.pumpAndSettle();
      expect(_key('settings-idle'), findsOneWidget);
      expect(_key('settings-allowlist'), findsOneWidget);
    });

    testWidgets('is the plain switch again once the administrator lets go', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(managed);
      await tester.pumpAndSettle();
      client.simulateHostSecurity(const HostSecuritySettings());
      await tester.pumpAndSettle();
      expect(_key('settings-fraud-managed'), findsNothing);
      expect(find.text('Turned off by your administrator'), findsNothing);
      expect(_on(tester), isTrue);
      expect(tester.widget<Switch>(_key(_switch)).onChanged, isNotNull);
    });

    testWidgets('reads in Chinese, and fits a small phone with large text', (tester) async {
      final client = await pumpSettings(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
        size: const Size(320, 640),
        textScale: 1.3,
      );
      client.simulateHostSecurity(managed);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        _key('settings-fraud-managed'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('防诈骗提醒'), findsOneWidget);
      expect(find.text('管理员已关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('is announced as one thing, with who did it', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(managed);
      await tester.pumpAndSettle();
      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(
        tester.getSemantics(_key('settings-fraud-managed')).label,
        contains('Scam warnings, Turned off by your administrator'),
      );
      handle.dispose();
    });
  });

  group('the reminder when choosing "connect directly when the password is correct"', () {
    testWidgets('is not there when the page opens', (tester) async {
      await pumpSettings(
        tester,
        settings: const AppSettings(
          serverAddress: kTestServer,
          approvalMode: ApprovalMode.passwordDirect,
        ),
      );
      expect(_key(_acceptNote), findsNothing);
    });

    testWidgets('shows under the row once that mode is chosen, with no dialog', (tester) async {
      await pumpSettings(tester);
      expect(_key(_acceptNote), findsNothing);

      await _pick(tester, ApprovalMode.passwordDirect);
      expect(currentSettings.approvalMode, ApprovalMode.passwordDirect);
      expect(_key(_acceptNote), findsOneWidget);
      expect(
        find.descendant(of: _key(_acceptNote), matching: find.text('Scam warning')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key(_acceptNote),
          matching: find.textContaining('Never read the password out to someone you don\'t know'),
        ),
        findsOneWidget,
      );
      // The sheet that picked the mode is gone; nothing else popped up.
      expect(_key('accept-mode-passwordDirect'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
    });

    testWidgets('goes away when another mode is chosen', (tester) async {
      await pumpSettings(tester);
      await _pick(tester, ApprovalMode.passwordDirect);
      expect(_key(_acceptNote), findsOneWidget);

      await _pick(tester, ApprovalMode.alwaysConfirm);
      expect(_key(_acceptNote), findsNothing);
    });

    testWidgets('the other modes never bring it up', (tester) async {
      await pumpSettings(tester);
      await _pick(tester, ApprovalMode.alwaysConfirm);
      await _pick(tester, ApprovalMode.fixedPasswordDirect);
      expect(_key(_acceptNote), findsNothing);
    });

    testWidgets('waits for the PIN, and is not shown when the write does not happen', (
      tester,
    ) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);

      await _pick(tester, ApprovalMode.passwordDirect);
      expect(unlockSheet, findsOneWidget);
      await unlockWith(tester, '0000');
      expect(currentSettings.approvalMode, ApprovalMode.fixedPasswordDirect);
      expect(_key(_acceptNote), findsNothing);

      await unlockWith(tester, '1234');
      expect(currentSettings.approvalMode, ApprovalMode.passwordDirect);
      expect(_key(_acceptNote), findsOneWidget);
    });

    testWidgets('reads in Chinese', (tester) async {
      await pumpSettings(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      await _pick(tester, ApprovalMode.passwordDirect);
      expect(
        find.descendant(of: _key(_acceptNote), matching: find.text('防诈骗提醒')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _key(_acceptNote), matching: find.textContaining('不要把密码报给不认识的人')),
        findsOneWidget,
      );
    });
  });

  group('the reminder when setting a fixed password', () {
    testWidgets('sits at the top of the sheet, before any field', (tester) async {
      await pumpSettings(tester);
      await tapKey(tester, 'settings-fixed-password');

      final note = _key(_passwordNote);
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
        lessThan(tester.getTopLeft(_key('fixed-password')).dy),
      );
    });

    testWidgets('is there when changing an existing password as well', (tester) async {
      final client = await pumpSettings(tester);
      await client.setFixedPassword('example-password');
      await tester.pumpAndSettle();
      await tapKey(tester, 'settings-fixed-password');
      expect(_key(_passwordNote), findsOneWidget);
    });

    testWidgets('does not get in the way of saving', (tester) async {
      final client = await pumpSettings(tester);
      await tapKey(tester, 'settings-fixed-password');
      await tester.enterText(_key('fixed-password'), 'correct-horse');
      await tester.enterText(_key('fixed-password-confirm'), 'correct-horse');
      await tester.pump();
      await tester.tap(_key('fixed-password-save'));
      await tester.pumpAndSettle();
      expect(client.debugFixedPassword, 'correct-horse');
      expect(_key(_passwordNote), findsNothing);
    });

    testWidgets('reads in Chinese and fits a small phone with large text', (tester) async {
      await pumpSettings(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
        size: const Size(320, 640),
        textScale: 1.3,
      );
      await tapKey(tester, 'settings-fixed-password');
      expect(
        find.descendant(
          of: _key(_passwordNote),
          matching: find.textContaining('不要把 ID 和这个密码告诉不认识的人'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
