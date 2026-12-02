import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '_settings_support.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  group('accepting connections', () {
    testWidgets('shows the current mode and offers the three choices', (tester) async {
      await pumpSettings(tester);
      expect(find.text('Accepting connections'), findsOneWidget);
      expect(
        find.text('Fixed password connects directly; one-time passwords need confirmation'),
        findsOneWidget,
      );
      // The old on/off switch is gone.
      expect(_key('settings-require-confirm'), findsNothing);

      await tapKey(tester, 'settings-accept-mode');
      expect(_key('accept-mode-fixedPasswordDirect'), findsOneWidget);
      expect(_key('accept-mode-passwordDirect'), findsOneWidget);
      expect(_key('accept-mode-alwaysConfirm'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('accept-mode-fixedPasswordDirect'),
          matching: find.text('Recommended'),
        ),
        findsOneWidget,
      );
      expect(find.text('Connect directly when the password is correct'), findsOneWidget);
      expect(find.text('Always ask me to confirm'), findsOneWidget);
      // Each choice explains itself.
      expect(find.textContaining('Every connection needs a tap on this phone'), findsOneWidget);
      expect(find.textContaining('suits unattended access'), findsOneWidget);
    });

    testWidgets('saves the chosen mode', (tester) async {
      final client = await pumpSettings(tester);
      for (final (mode, title) in [
        (ApprovalMode.passwordDirect, 'Connect directly when the password is correct'),
        (ApprovalMode.alwaysConfirm, 'Always ask me to confirm'),
        (
          ApprovalMode.fixedPasswordDirect,
          'Fixed password connects directly; one-time passwords need confirmation',
        ),
      ]) {
        await tapKey(tester, 'settings-accept-mode');
        await tester.tap(_key('accept-mode-${mode.name}'));
        await tester.pumpAndSettle();
        expect(currentSettings.approvalMode, mode);
        expect((await client.loadSettings()).approvalMode, mode);
        expect(
          find.descendant(of: _key('settings-accept-mode'), matching: find.text(title)),
          findsOneWidget,
        );
      }
    });

    testWidgets('picking the current mode changes nothing', (tester) async {
      final client = await pumpSettings(tester);
      await tapKey(tester, 'settings-accept-mode');
      await tester.tap(_key('accept-mode-fixedPasswordDirect'));
      await tester.pumpAndSettle();
      expect(client.settingsLocked, isFalse);
      expect(currentSettings.approvalMode, ApprovalMode.fixedPasswordDirect);
    });

    testWidgets('an administrator-fixed mode is shown, not editable', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(const HostSecuritySettings(managed: {'approvalMode'}));
      await tester.pumpAndSettle();
      expect(_key('accept-mode-managed'), findsOneWidget);
      expect(find.text('Required by your administrator'), findsOneWidget);
      await tester.tap(find.text('Accepting connections'));
      await tester.pumpAndSettle();
      expect(_key('accept-mode-alwaysConfirm'), findsNothing);
    });

    testWidgets('a refused save is reported in words and the page shows the saved value', (
      tester,
    ) async {
      final client = await pumpSettings(tester);
      // The administrator fixes the mode behind the page's back.
      client.simulateHostSecurity(const HostSecuritySettings(managed: {'approvalMode'}));
      final before = currentSettings.approvalMode;
      await tester.pumpAndSettle();
      await expectLater(
        client.saveSettings(currentSettings.copyWith(approvalMode: ApprovalMode.alwaysConfirm)),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.managed)),
      );
      expect(currentSettings.approvalMode, before);
    });
  });

  group('idle disconnect', () {
    testWidgets('shows the value, validates and saves', (tester) async {
      final client = await pumpSettings(tester);
      expect(
        find.descendant(of: _key('settings-idle'), matching: find.text('Off')),
        findsOneWidget,
      );
      await tapKey(tester, 'settings-idle');
      FilledButton save() => tester.widget<FilledButton>(_key('idle-save'));
      expect(save().onPressed, isNotNull);

      await tester.enterText(_key('idle-minutes'), '2000');
      await tester.pump();
      expect(find.text('Enter a whole number from 0 to 1440.'), findsOneWidget);
      expect(save().onPressed, isNull);

      await tester.enterText(_key('idle-minutes'), '');
      await tester.pump();
      expect(save().onPressed, isNull);

      await tester.tap(_key('idle-preset-30'));
      await tester.pump();
      expect(tester.widget<TextField>(_key('idle-minutes')).controller!.text, '30');
      await tester.tap(_key('idle-save'));
      await tester.pumpAndSettle();
      expect(client.hostSecurity.idleDisconnectMinutes, 30);
      expect(
        find.descendant(of: _key('settings-idle'), matching: find.text('30 min')),
        findsOneWidget,
      );
    });

    testWidgets('shows the server policy and which value is in effect', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 60, serverIdleDisconnectMinutes: 30),
      );
      await tester.pumpAndSettle();
      expect(find.text('Server policy: 30 min\nIn effect: 30 min'), findsOneWidget);

      await tapKey(tester, 'settings-idle');
      expect(_key('idle-policy'), findsOneWidget);
      expect(find.text('In effect: 30 min'), findsWidgets);
      // A shorter local value wins.
      await tester.enterText(_key('idle-minutes'), '10');
      await tester.pump();
      expect(find.text('In effect: 10 min'), findsOneWidget);
      expect(find.text('When both are set, the shorter time applies.'), findsOneWidget);
      // Local off leaves the server value in effect.
      await tester.enterText(_key('idle-minutes'), '0');
      await tester.pump();
      expect(find.text('In effect: 30 min'), findsWidgets);
    });

    testWidgets('an administrator-fixed value cannot be edited', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 15, managed: {'idleDisconnectMinutes'}),
      );
      await tester.pumpAndSettle();
      expect(_key('settings-idle'), findsNothing);
      expect(find.text('15 min'), findsOneWidget);
      expect(find.text('Set by your administrator'), findsOneWidget);
      await tester.tap(find.text('Disconnect when idle'));
      await tester.pumpAndSettle();
      expect(_key('idle-minutes'), findsNothing);
    });

    testWidgets('saving while locked asks for the PIN and then saves', (tester) async {
      final client = await pumpSettings(tester);
      await tapKey(tester, 'settings-idle');
      await tester.enterText(_key('idle-minutes'), '45');
      await tester.pump();
      await lockWithPin(client, tester);
      await tester.tap(_key('idle-save'));
      await tester.pumpAndSettle();
      expect(unlockSheet, findsOneWidget);
      expect(client.hostSecurity.idleDisconnectMinutes, 0);
      await unlockWith(tester, '1234');
      expect(client.hostSecurity.idleDisconnectMinutes, 45);
      expect(_key('idle-save'), findsNothing);
    });
  });

  group('IP allowlist', () {
    testWidgets('warns about reverse proxies up front', (tester) async {
      await pumpSettings(tester);
      expect(
        find.descendant(of: _key('settings-allowlist'), matching: find.text('No limit')),
        findsOneWidget,
      );
      await tapKey(tester, 'settings-allowlist');
      expect(_key('allowlist-warning'), findsOneWidget);
      expect(
        find.text(
          'Through a server behind a reverse proxy the real source address may be unavailable, '
          'and then every connection is refused.',
        ),
        findsOneWidget,
      );
      expect(_key('allowlist-empty'), findsOneWidget);
      // Nothing to save yet.
      expect(tester.widget<FilledButton>(_key('allowlist-save')).onPressed, isNull);
    });

    testWidgets('checks the format of each entry', (tester) async {
      await pumpSettings(tester);
      await tapKey(tester, 'settings-allowlist');
      for (final bad in ['banana', '192.0.2.256', '192.0.2.0/33', '2001:db8::/129', '1.2.3.4/x']) {
        await tester.enterText(_key('allowlist-field'), bad);
        await tester.pump();
        await tester.tap(_key('allowlist-add'));
        await tester.pump();
        expect(find.textContaining('Not a valid IP address or range'), findsOneWidget, reason: bad);
        expect(_key('allowlist-entries'), findsNothing);
      }
    });

    testWidgets('adds, rejects duplicates, removes and saves', (tester) async {
      final client = await pumpSettings(tester);
      await tapKey(tester, 'settings-allowlist');
      await tester.enterText(_key('allowlist-field'), '192.0.2.0/24');
      await tester.pump();
      await tester.tap(_key('allowlist-add'));
      await tester.pump();
      await tester.enterText(_key('allowlist-field'), '2001:db8::1');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      Finder entry(String text) =>
          find.descendant(of: _key('allowlist-entries'), matching: find.text(text));
      expect(entry('192.0.2.0/24'), findsOneWidget);
      expect(entry('2001:db8::1'), findsOneWidget);

      await tester.enterText(_key('allowlist-field'), '192.0.2.0/24');
      await tester.pump();
      await tester.tap(_key('allowlist-add'));
      await tester.pump();
      expect(find.text('Already on the list.'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove 2001:db8::1'));
      await tester.pump();
      expect(entry('2001:db8::1'), findsNothing);
      await tester.enterText(_key('allowlist-field'), '198.51.100.7');
      await tester.pump();
      await tester.tap(_key('allowlist-add'));
      await tester.pump();

      await tester.tap(_key('allowlist-save'));
      await tester.pumpAndSettle();
      expect(client.hostSecurity.ipAllowlist, ['192.0.2.0/24', '198.51.100.7']);
      expect(
        find.descendant(of: _key('settings-allowlist'), matching: find.text('2 entries')),
        findsOneWidget,
      );
    });

    testWidgets('a typed entry that was not added is kept on save', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(const HostSecuritySettings(ipAllowlist: ['192.0.2.1']));
      await tester.pumpAndSettle();
      await tapKey(tester, 'settings-allowlist');
      await tester.enterText(_key('allowlist-field'), '192.0.2.2');
      await tester.pump();
      await tester.tap(_key('allowlist-add'));
      await tester.pump();
      await tester.enterText(_key('allowlist-field'), '192.0.2.3');
      await tester.pump();
      await tester.tap(_key('allowlist-save'));
      await tester.pumpAndSettle();
      expect(client.hostSecurity.ipAllowlist, ['192.0.2.1', '192.0.2.2', '192.0.2.3']);
    });

    testWidgets('an administrator-fixed list cannot be edited', (tester) async {
      final client = await pumpSettings(tester);
      client.simulateHostSecurity(
        const HostSecuritySettings(ipAllowlist: ['192.0.2.0/24'], managed: {'ipAllowlist'}),
      );
      await tester.pumpAndSettle();
      expect(_key('settings-allowlist'), findsNothing);
      expect(find.text('1 entry'), findsOneWidget);
      expect(find.text('Set by your administrator'), findsOneWidget);
    });
  });

  group('what a phone does not offer', () {
    testWidgets('lock, keep awake and recording are left out', (tester) async {
      await pumpSettings(tester);
      expect(find.text('Host security'), findsOneWidget);
      expect(find.textContaining('Lock the screen'), findsNothing);
      expect(find.textContaining('awake'), findsNothing);
      expect(find.textContaining('Record'), findsNothing);
    });

    testWidgets('an iPhone has no host security group', (tester) async {
      await pumpSettings(tester, platform: DevicePlatform.ios);
      expect(find.text('Host security'), findsNothing);
      expect(_key('settings-accept-mode'), findsNothing);
    });
  });
}
