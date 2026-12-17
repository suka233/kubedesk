import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/settings_host_security.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_en.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _idle = ValueKey('settings-idle-minutes');
const _allowInput = ValueKey('settings-allowlist-input');
const _allowAdd = ValueKey('settings-allowlist-add');
const _effective = ValueKey('settings-idle-effective');

Finder _idleField() => find.descendant(of: find.byKey(_idle), matching: find.byType(TextField));

String _effectiveText(WidgetTester tester) => tester.widget<Text>(find.byKey(_effective)).data!;

Switch _switch(WidgetTester tester, String key) => tester.widget<Switch>(find.byKey(ValueKey(key)));

void main() {
  group('rules', () {
    test('the shorter non-zero idle limit wins', () {
      expect(effectiveIdleMinutes(0, 0), 0);
      expect(effectiveIdleMinutes(20, 0), 20);
      expect(effectiveIdleMinutes(0, 30), 30);
      expect(effectiveIdleMinutes(20, 30), 20);
      expect(effectiveIdleMinutes(45, 30), 30);
    });

    test('allowlist entries are IPv4 or IPv6 with an optional prefix', () {
      for (final ok in [
        '192.0.2.10',
        '192.0.2.0/24',
        '0.0.0.0/0',
        '2001:db8::1',
        '2001:db8::/32',
        '::1/128',
        '::ffff:192.0.2.1',
      ]) {
        expect(isValidAllowlistEntry(ok), isTrue, reason: ok);
      }
      for (final bad in [
        '',
        'example.com',
        '192.0.2',
        '192.0.2.256',
        '192.0.2.0/33',
        '192.0.2.0/',
        '192.0.2.0/-1',
        '2001:db8::/129',
        '192.0.2.0/24/8',
        '2001:::1',
        '192.0.2.1 ',
      ]) {
        expect(isValidAllowlistEntry(bad), isFalse, reason: bad);
      }
    });

    test('a rejected write is explained per field and never shows the log text', () {
      final l = AppLocalizationsEn();
      expect(
        hostSecurityErrorText(
          l,
          const KdError(
            KdErrorCode.invalidArgument,
            'idleDisconnectMinutes must be 0 through 1440',
          ),
        ),
        l.settingsHostSecErrIdle,
      );
      expect(
        hostSecurityErrorText(
          l,
          const KdError(KdErrorCode.invalidArgument, 'ipAllowlist must be…'),
        ),
        l.settingsHostSecErrAllowlist,
      );
      expect(
        hostSecurityErrorText(
          l,
          const KdError(KdErrorCode.invalidArgument, 'recordingDirectory x'),
        ),
        l.settingsHostSecErrDirectory,
      );
      expect(
        hostSecurityErrorText(l, const KdError(KdErrorCode.managed, 'keepAwake')),
        l.settingsErrManaged,
      );
      expect(
        hostSecurityErrorText(l, const KdError(KdErrorCode.settingsLocked)),
        l.settingsErrLocked,
      );
    });
  });

  group('idle disconnect', () {
    testWidgets('saves minutes on Enter and tells which limit is in effect', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(_effectiveText(tester), 'Idle disconnect is off.');

      await tester.enterText(_idleField(), '15');
      await submitField(tester);
      expect(env.client.hostSecurity.idleDisconnectMinutes, 15);
      expect(_effectiveText(tester), 'In effect: 15 min, set on this computer.');
    });

    testWidgets('a value out of range is refused and nothing is saved', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.enterText(_idleField(), '2000');
      await submitField(tester);
      expect(env.client.hostSecurity.idleDisconnectMinutes, 0);
      expect(find.text('Enter a number of minutes from 0 to 1440.'), findsOneWidget);
    });

    testWidgets('saves when the field loses focus, and 0 turns it off', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 10));
      await pumpSettingsPage(tester);
      await tester.enterText(_idleField(), '0');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.idleDisconnectMinutes, 0);
    });

    testWidgets('shows the server policy value and which one applies', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(serverIdleDisconnectMinutes: 30),
      );
      await pumpSettingsPage(tester);
      expect(
        _effectiveText(tester),
        'In effect: 30 min from the server policy (nothing set here).',
      );

      env.client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 20, serverIdleDisconnectMinutes: 30),
      );
      await tester.pumpAndSettle();
      expect(
        _effectiveText(tester),
        'Server policy 30 min, this computer 20 min. The shorter one, 20 min, applies.',
      );

      env.client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 45, serverIdleDisconnectMinutes: 30),
      );
      await tester.pumpAndSettle();
      expect(
        _effectiveText(tester),
        'Server policy 30 min, this computer 45 min. The shorter one, 30 min, applies.',
      );
    });

    testWidgets('a field fixed by the administrator cannot be edited', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 25, managed: {'idleDisconnectMinutes'}),
      );
      await pumpSettingsPage(tester);
      expect(tester.widget<TextField>(_idleField()).enabled, isFalse);
      expect(find.text('Set by your administrator'), findsOneWidget);
    });
  });

  group('IP allowlist', () {
    testWidgets('an empty list says the proxy caveat quietly, no banner', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(const ValueKey('settings-allowlist-note')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-allowlist-warning')), findsNothing);
      expect(find.byKey(const ValueKey('settings-allowlist-entries')), findsNothing);
    });

    testWidgets('adds valid entries, rejects bad and repeated ones, and shows the warning', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);

      await typeInto(tester, _allowInput, 'not-an-ip');
      await tester.tap(find.byKey(_allowAdd));
      await tester.pump();
      expect(
        find.text('Not a valid IP or network, for example 192.0.2.10 or 192.0.2.0/24'),
        findsOneWidget,
      );
      expect(env.client.hostSecurity.ipAllowlist, isEmpty);

      await typeInto(tester, _allowInput, ' 192.0.2.0/24 ');
      await tester.tap(find.byKey(_allowAdd));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.ipAllowlist, ['192.0.2.0/24']);
      expect(find.text('192.0.2.0/24'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-allowlist-warning')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-allowlist-note')), findsNothing);
      expect(
        find.text(
          'Servers behind a reverse proxy may not see the real source address; '
          'once the list is on, those connections are refused.',
        ),
        findsOneWidget,
      );
      // The field is cleared after a successful add.
      expect(tester.widget<TextField>(find.byKey(_allowInput)).controller!.text, isEmpty);

      await typeInto(tester, _allowInput, '192.0.2.0/24');
      await tester.tap(find.byKey(_allowAdd));
      await tester.pump();
      expect(find.text('Already in the list'), findsOneWidget);
      expect(env.client.hostSecurity.ipAllowlist, hasLength(1));

      await typeInto(tester, _allowInput, '2001:db8::/32');
      await submitField(tester);
      expect(env.client.hostSecurity.ipAllowlist, ['192.0.2.0/24', '2001:db8::/32']);
    });

    testWidgets('removes an entry', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(ipAllowlist: ['192.0.2.0/24', '198.51.100.7']),
      );
      await pumpSettingsPage(tester);
      await tester.tap(find.byTooltip('Remove 192.0.2.0/24'));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.ipAllowlist, ['198.51.100.7']);
      await tester.tap(find.byTooltip('Remove 198.51.100.7'));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.ipAllowlist, isEmpty);
      expect(find.byKey(const ValueKey('settings-allowlist-warning')), findsNothing);
    });

    testWidgets('stops at 256 entries', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        HostSecuritySettings(
          ipAllowlist: [for (var i = 0; i < 256; i++) '198.51.${i ~/ 250}.${i % 250}'],
        ),
      );
      await pumpSettingsPage(tester);
      await typeInto(tester, _allowInput, '192.0.2.1');
      await tester.tap(find.byKey(_allowAdd));
      await tester.pump();
      expect(find.text('At most 256 entries'), findsOneWidget);
      expect(env.client.hostSecurity.ipAllowlist, hasLength(256));
    });

    testWidgets('a list fixed by the administrator is read only', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(ipAllowlist: ['192.0.2.0/24'], managed: {'ipAllowlist'}),
      );
      await pumpSettingsPage(tester);
      expect(find.text('Set by your administrator'), findsOneWidget);
      expect(find.byKey(_allowInput), findsNothing);
      expect(find.byKey(_allowAdd), findsNothing);
      expect(find.byTooltip('Remove 192.0.2.0/24'), findsNothing);
      expect(find.text('192.0.2.0/24'), findsOneWidget);
    });
  });

  group('switches and recording folder', () {
    testWidgets('lock, stay awake and recording are saved', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(const ValueKey('settings-host-lock-on-end')));
      await tester.tap(find.byKey(const ValueKey('settings-keep-awake')));
      await tester.tap(find.byKey(const ValueKey('settings-auto-record')));
      await tester.pumpAndSettle();
      final s = env.client.hostSecurity;
      expect([s.lockOnSessionEnd, s.keepAwake, s.autoRecord], [true, true, true]);
      expect(_switch(tester, 'settings-keep-awake').value, isTrue);
    });

    testWidgets('the folder field appears with recording; empty means the default', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(const ValueKey('settings-record-dir')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('settings-auto-record')));
      await tester.pumpAndSettle();
      final dir = find.descendant(
        of: find.byKey(const ValueKey('settings-record-dir')),
        matching: find.byType(TextField),
      );
      expect(dir, findsOneWidget);
      expect(find.text('Default folder'), findsOneWidget);

      await tester.enterText(dir, 'recordings/support');
      await submitField(tester);
      expect(env.client.hostSecurity.recordingDirectory, 'recordings/support');
      await tester.tap(find.byKey(const ValueKey('settings-record-dir-reset')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.recordingDirectory, isEmpty);
    });

    testWidgets('fixed switches are disabled and carry the administrator label', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(
          keepAwake: true,
          autoRecord: true,
          recordingDirectory: 'recordings',
          managed: {'keepAwake', 'autoRecord', 'recordingDirectory'},
        ),
      );
      await pumpSettingsPage(tester);
      expect(
        tester.widget<Switch>(find.byKey(const ValueKey('settings-keep-awake'))).onChanged,
        isNull,
      );
      expect(
        tester.widget<Switch>(find.byKey(const ValueKey('settings-auto-record'))).onChanged,
        isNull,
      );
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: find.byKey(const ValueKey('settings-record-dir')),
                matching: find.byType(TextField),
              ),
            )
            .enabled,
        isFalse,
      );
      expect(find.text('Set by your administrator'), findsNWidgets(3));
      // The unfixed one still works.
      await tester.tap(find.byKey(const ValueKey('settings-host-lock-on-end')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.lockOnSessionEnd, isTrue);
      expect(env.client.hostSecurity.managed, hasLength(3));
    });

    testWidgets('with the lock on, a change asks for the PIN and then goes through', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(const ValueKey('settings-keep-awake')));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.client.hostSecurity.keepAwake, isFalse);
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.keepAwake, isTrue);
    });
  });

  group('the virtual display switch', () {
    const key = ValueKey('settings-workspace-virtual-display');
    const title = 'Experimental: host the phone workspace on a virtual display';
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    testWidgets('is on macOS, off at first, and says what it does and what it risks', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(key), findsOneWidget);
      expect(find.text(title), findsOneWidget);
      expect(_switch(tester, 'settings-workspace-virtual-display').value, isFalse);
      expect(env.client.hostSecurity.workspaceVirtualDisplay, isFalse);
      // The two things the person has to know before turning it on.
      expect(
        find.textContaining('the window layout on your real screens stays as it is'),
        findsOneWidget,
      );
      expect(find.textContaining('undocumented system feature'), findsOneWidget);
      expect(find.textContaining('may stop working after a system update'), findsOneWidget);
      expect(find.textContaining('resizing the windows directly'), findsOneWidget);
    }, variant: mac);

    testWidgets('sits with the other host switches, after them', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      final awake = tester.getTopLeft(find.byKey(const ValueKey('settings-keep-awake'))).dy;
      final record = tester.getTopLeft(find.byKey(const ValueKey('settings-auto-record'))).dy;
      final virtual = tester.getTopLeft(find.byKey(key)).dy;
      expect(virtual, greaterThan(record));
      expect(record, greaterThan(awake));
    }, variant: mac);

    testWidgets('turns on and off through the core', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.workspaceVirtualDisplay, isTrue);
      expect(_switch(tester, 'settings-workspace-virtual-display').value, isTrue);
      // Nothing else moved with it.
      expect(env.client.hostSecurity.keepAwake, isFalse);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.workspaceVirtualDisplay, isFalse);
      expect(_switch(tester, 'settings-workspace-virtual-display').value, isFalse);
    }, variant: mac);

    testWidgets('shows what the core has saved', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(const HostSecuritySettings(workspaceVirtualDisplay: true));
      await pumpSettingsPage(tester);
      expect(_switch(tester, 'settings-workspace-virtual-display').value, isTrue);
    }, variant: mac);

    testWidgets('with the settings lock on, a change asks for the PIN and then goes through', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.client.hostSecurity.workspaceVirtualDisplay, isFalse);

      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.workspaceVirtualDisplay, isTrue);
    }, variant: mac);

    testWidgets('a wrong PIN leaves it off', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '0000');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(find.text('That PIN is not correct'), findsOneWidget);
      expect(env.client.hostSecurity.workspaceVirtualDisplay, isFalse);
    }, variant: mac);

    testWidgets('an administrator can fix it', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(
          workspaceVirtualDisplay: true,
          managed: {'workspaceVirtualDisplay'},
        ),
      );
      await pumpSettingsPage(tester);
      expect(tester.widget<Switch>(find.byKey(key)).onChanged, isNull);
      expect(find.text('Set by your administrator'), findsOneWidget);
      expect(_switch(tester, 'settings-workspace-virtual-display').value, isTrue);
    }, variant: mac);

    for (final platform in [TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android]) {
      testWidgets(
        'is not there on ${platform.name}: the phone workspace is a Mac feature',
        (
          tester,
        ) async {
          await TestEnv.create(initial: settingsConfigured);
          await pumpSettingsPage(tester);
          expect(find.byKey(key), findsNothing);
          expect(find.text(title), findsNothing);
          // The rest of the section is untouched.
          expect(find.byKey(const ValueKey('settings-auto-record')), findsOneWidget);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }

    testWidgets('reads in Chinese and dark in a narrow window', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(
        tester,
        size: const Size(480, 7000),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      expect(find.text('实验性：用虚拟屏承载手机工作区'), findsOneWidget);
      expect(find.textContaining('真实屏幕上的窗口布局不变'), findsOneWidget);
      expect(find.textContaining('系统的非公开功能，系统升级后可能失效'), findsOneWidget);
      expect(find.textContaining('自动退回直接调整窗口大小的方式'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: mac);

    testWidgets('fits a 480 wide window in English too, with its long hint', (
      tester,
    ) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, size: const Size(480, 7000));
      expect(find.byKey(key), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: mac);
  });

  group('the remote virtual displays switch', () {
    const key = ValueKey('settings-remote-virtual-displays');
    const title = 'Allow controllers and second screens to use virtual displays (experimental)';
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    testWidgets('is off at first and says what it risks: nobody here sees the virtual screen', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(key), findsOneWidget);
      expect(find.text(title), findsOneWidget);
      expect(_switch(tester, 'settings-remote-virtual-displays').value, isFalse);
      expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isFalse);
      expect(
        find.textContaining('cannot be seen on this computer\'s screens'),
        findsOneWidget,
      );
      expect(find.textContaining('lets you end it at any time'), findsOneWidget);
    }, variant: mac);

    testWidgets('covers matching the window as well, and says what happens to the windows here', (
      tester,
    ) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.textContaining('have the screen match its window'), findsOneWidget);
      expect(
        find.textContaining('are moved onto it, and they are put back when it ends'),
        findsOneWidget,
      );
      expect(find.textContaining('also needs the Accessibility permission'), findsOneWidget);
    }, variant: mac);

    testWidgets('covers second screens as well', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(
        find.textContaining('lets another device be a second screen of this computer'),
        findsOneWidget,
      );
    }, variant: mac);

    testWidgets('covers remote apps as well, and says what stays on this computer', (
      tester,
    ) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.textContaining('use it in a window of its own, as a remote app'), findsOneWidget);
      expect(
        find.textContaining('the menu bar and the Dock stay on this computer\'s screen'),
        findsOneWidget,
      );
      expect(
        find.textContaining('A remote app needs it as well, and Screen Recording too'),
        findsOneWidget,
      );
    }, variant: mac);

    testWidgets('says the same in Chinese', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      expect(find.textContaining('（远程应用）'), findsOneWidget);
      expect(find.textContaining('菜单栏和 Dock 仍留在这台电脑的屏幕上'), findsOneWidget);
      expect(find.textContaining('画面匹配它的窗口'), findsOneWidget);
      expect(find.textContaining('本机屏幕上的窗口会先搬到这块虚拟屏上，结束后还原'), findsOneWidget);
      expect(find.textContaining('还需要「辅助功能」权限'), findsOneWidget);
    }, variant: mac);

    testWidgets('sits right after the switch for the phone workspace', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      final workspace = tester
          .getTopLeft(find.byKey(const ValueKey('settings-workspace-virtual-display')))
          .dy;
      final remote = tester.getTopLeft(find.byKey(key)).dy;
      final camera = tester.getTopLeft(find.byKey(const ValueKey('settings-unattended-camera'))).dy;
      expect(remote, greaterThan(workspace));
      expect(workspace, greaterThan(camera));
    }, variant: mac);

    testWidgets('turns on and off through the core, and leaves the other one alone', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isTrue);
      expect(env.client.hostSecurity.workspaceVirtualDisplay, isFalse);
      expect(_switch(tester, 'settings-remote-virtual-displays').value, isTrue);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isFalse);
    }, variant: mac);

    testWidgets('with the settings lock on, a change asks for the PIN first', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isFalse);
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isTrue);
    }, variant: mac);

    testWidgets('an administrator can fix it', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(
          allowRemoteVirtualDisplays: true,
          managed: {'allowRemoteVirtualDisplays'},
        ),
      );
      await pumpSettingsPage(tester);
      expect(tester.widget<Switch>(find.byKey(key)).onChanged, isNull);
      expect(_switch(tester, 'settings-remote-virtual-displays').value, isTrue);
      expect(find.text('Set by your administrator'), findsOneWidget);
    }, variant: mac);

    for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
      testWidgets('is not there on ${platform.name}', (tester) async {
        await TestEnv.create(initial: settingsConfigured);
        await pumpSettingsPage(tester);
        expect(find.byKey(key), findsNothing);
        expect(find.text(title), findsNothing);
      }, variant: TargetPlatformVariant.only(platform));
    }

    group('on Windows', () {
      final windows = TargetPlatformVariant.only(TargetPlatform.windows);
      const windowsTitle = 'Allow controllers and second screens to use virtual displays';

      testWidgets('is there, off at first, and covers second screens as well as matching', (
        tester,
      ) async {
        await TestEnv.create(initial: settingsConfigured);
        await pumpSettingsPage(tester);
        expect(find.byKey(key), findsOneWidget);
        expect(find.text(windowsTitle), findsOneWidget);
        expect(find.textContaining('another device can be a second screen'), findsOneWidget);
        expect(find.textContaining('have the screen match its window'), findsOneWidget);
        expect(find.textContaining('virtual display driver'), findsOneWidget);
        // Windows has no private interface to warn about.
        expect(find.textContaining('experimental'), findsNothing);
        expect(_switch(tester, 'settings-remote-virtual-displays').value, isFalse);
      }, variant: windows);

      testWidgets('turns on and off through the core', (tester) async {
        final env = await TestEnv.create(initial: settingsConfigured);
        await pumpSettingsPage(tester);
        await tester.tap(find.byKey(key));
        await tester.pumpAndSettle();
        expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isTrue);
        await tester.tap(find.byKey(key));
        await tester.pumpAndSettle();
        expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isFalse);
      }, variant: windows);

      testWidgets('reads in Chinese in a narrow window', (tester) async {
        await TestEnv.create(initial: settingsConfigured);
        await pumpSettingsPage(tester, size: const Size(480, 7000), locale: const Locale('zh'));
        expect(find.text('允许控制端和副屏使用虚拟显示器'), findsOneWidget);
        expect(find.textContaining('其他设备也可以当这台电脑的副屏'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, variant: windows);

      testWidgets('an administrator can fix it', (tester) async {
        final env = await TestEnv.create(initial: settingsConfigured);
        env.client.simulateHostSecurity(
          const HostSecuritySettings(
            allowRemoteVirtualDisplays: true,
            managed: {'allowRemoteVirtualDisplays'},
          ),
        );
        await pumpSettingsPage(tester);
        expect(tester.widget<Switch>(find.byKey(key)).onChanged, isNull);
        expect(find.text('Set by your administrator'), findsOneWidget);
      }, variant: windows);
    });

    testWidgets('reads in Chinese and dark in a narrow window', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(
        tester,
        size: const Size(480, 7000),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      expect(find.text('允许控制端和副屏使用虚拟显示器（实验性）'), findsOneWidget);
      expect(find.textContaining('坐在这台电脑前的人看不到'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: mac);
  });

  group('the quick restore row', () {
    const key = ValueKey('settings-match-restore-shortcut');
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    testWidgets('tells the shortcut and the button on the real screen, in English', (
      tester,
    ) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(key), findsOneWidget);
      expect(find.text('Quick restore during window matching'), findsOneWidget);
      expect(
        find.textContaining(
          'press $macosMatchWindowRestoreShortcut, or click “Restore Now” '
          "on this computer's real screen",
        ),
        findsOneWidget,
      );
      // The key cap shows the same shortcut as the sentence.
      expect(
        find.descendant(of: find.byKey(key), matching: find.text(macosMatchWindowRestoreShortcut)),
        findsOneWidget,
      );
    }, variant: mac);

    testWidgets('says the same in Chinese', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      expect(find.text('画面匹配期间一键恢复'), findsOneWidget);
      expect(
        find.textContaining('按 $macosMatchWindowRestoreShortcut，或点本机实体屏上的「立即恢复」'),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(key), matching: find.text(macosMatchWindowRestoreShortcut)),
        findsOneWidget,
      );
    }, variant: mac);

    testWidgets('is only told: nothing in it can be changed', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(
        find.descendant(of: find.byKey(key), matching: find.byType(Switch)),
        findsNothing,
      );
      expect(
        find.descendant(of: find.byKey(key), matching: find.byType(TextField)),
        findsNothing,
      );
      final before = env.client.hostSecurity;
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity, before);
    }, variant: mac);

    testWidgets('comes after the switch for virtual displays', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      final remote = tester.getTopLeft(
        find.byKey(const ValueKey('settings-remote-virtual-displays')),
      );
      expect(tester.getTopLeft(find.byKey(key)).dy, greaterThan(remote.dy));
    }, variant: mac);

    testWidgets('fits a narrow window, in Chinese and dark', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(
        tester,
        size: const Size(480, 7000),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      expect(find.byKey(key), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: mac);

    for (final platform in [TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.android]) {
      testWidgets('is not there on ${platform.name}', (tester) async {
        await TestEnv.create(initial: settingsConfigured);
        await pumpSettingsPage(tester);
        expect(find.byKey(key), findsNothing);
        expect(find.text('Quick restore during window matching'), findsNothing);
      }, variant: TargetPlatformVariant.only(platform));
    }
  });

  testWidgets('the section reads in Chinese and dark in a narrow window', (tester) async {
    final env = await TestEnv.create(initial: settingsConfigured);
    env.client.simulateHostSecurity(
      const HostSecuritySettings(
        idleDisconnectMinutes: 20,
        serverIdleDisconnectMinutes: 30,
        ipAllowlist: ['192.0.2.0/24', '2001:db8:85a3::8a2e:370:7334/64'],
        autoRecord: true,
        recordingDirectory: 'recordings/a-rather-long-folder-name/support-sessions',
        managed: {'ipAllowlist'},
      ),
    );
    await pumpSettingsPage(
      tester,
      size: const Size(480, 7000),
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    expect(find.text('被控端安全'), findsOneWidget);
    expect(find.text('IP 白名单'), findsOneWidget);
    expect(find.text('经反向代理的服务器可能拿不到真实来源地址，开启后连接会被拒绝。'), findsOneWidget);
    expect(find.text('由管理员设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
