import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';

import '_harness.dart';

/// A client whose one-time password changes when the registration finishes.
class _RegisteringClient extends SpyClient {
  _RegisteringClient({super.options});

  String password = 'before-registration';

  @override
  String get oneTimePassword => password;

  /// What the background registration publishes: a new ID and a new password.
  void finishRegistration(String id, String newPassword) {
    password = newPassword;
    setServerStatus(ServerStatus.online(id));
  }
}

Future<void> _pump(WidgetTester tester, {Size size = const Size(460, 1100)}) async {
  await pumpApp(tester, const SingleChildScrollView(child: DeviceCard()), size: size);
  await tester.pump();
  await tester.pump();
}

void main() {
  group('unattended row', () {
    testWidgets('says what is missing, quietly, and opens the wizard', (tester) async {
      await createEnv(tester);
      await _pump(tester);
      expect(find.byKey(const ValueKey('home-unattended-row')), findsOneWidget);
      expect(find.text('Unattended access'), findsOneWidget);
      expect(find.text('2 to go: fixed password, run in the background'), findsOneWidget);
      // It is a row with a button, not a banner.
      expect(find.byType(MaterialBanner), findsNothing);

      await tester.tap(find.byKey(const ValueKey('home-unattended-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('wizard-summary')), findsOneWidget);
      expect(find.text('Set password…'), findsOneWidget);
    });

    testWidgets('follows the fixed password and the settings without a reload', (tester) async {
      final env = await createEnv(tester);
      await _pump(tester);
      await env.client.setFixedPassword('example-password');
      await tester.pump();
      await tester.pump();
      expect(find.text('1 to go: run in the background'), findsOneWidget);

      await env.settings.update((s) => s.copyWith(launchAtLogin: true));
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Ready: the fixed password connects directly, with nobody at the computer.'),
        findsOneWidget,
      );
      expect(find.text('Check'), findsOneWidget);
    });

    testWidgets('reads in Chinese and dark on a narrow card', (tester) async {
      final env = await createEnv(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      await _pump(tester, size: const Size(380, 1100));
      expect(find.text('无人值守访问'), findsOneWidget);
      expect(find.text('还差 2 项：固定密码、后台运行'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('one-time password', () {
    testWidgets('follows the registration that finishes after the card was built', (tester) async {
      final env = await createEnv(tester, createClient: (o) => _RegisteringClient(options: o));
      final client = env.client as _RegisteringClient;
      await _pump(tester);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(find.text('before-registration'), findsOneWidget);

      client.finishRegistration('registered-id', 'after-registration');
      await tester.pump();
      await tester.pump();
      expect(find.text('before-registration'), findsNothing);
      expect(find.text('after-registration'), findsOneWidget);
      expect(find.text('registered-id'), findsOneWidget);
    });
  });

  group('device name', () {
    testWidgets('the pencil next to the name renames the device', (tester) async {
      final env = await createEnv(tester);
      await _pump(tester);
      expect(find.text('Studio Mac'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-rename-device')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('device-name-field')), 'Desk Mac');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('device-name-save')));
      await tester.pumpAndSettle();
      expect(env.client.localDevice.name, 'Desk Mac');
      expect(find.text('Desk Mac'), findsOneWidget);
      expect(find.text('Studio Mac'), findsNothing);
    });

    testWidgets('with the lock on it asks for the PIN first and there is no ID editor', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await env.client.setSettingsPin('1234');
      await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('home-rename-device')));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.client.localDevice.name, 'Studio Mac');
      // The one-time ID is shown, never edited.
      expect(find.byKey(const ValueKey('home-rename-device')), findsOneWidget);
      expect(find.byTooltip('Change ID'), findsNothing);
    });
  });
}
