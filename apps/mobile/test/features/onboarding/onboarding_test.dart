import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/features/onboarding/server_setup.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../support/harness.dart';

const _noServer = AppSettings();

Future<void> _enterAddress(WidgetTester tester, String address) async {
  await tester.enterText(find.byType(TextField), address);
  await tester.pump();
  await tester.tap(find.text('Check server'));
  await tester.pumpAndSettle();
}

void main() {
  group('first run', () {
    testWidgets('asks for the server, shows the fingerprint, then opens the home page', (
      tester,
    ) async {
      final client = await pumpMobileApp(tester, const HomeGate(), settings: _noServer);
      expect(find.text('Welcome to KubeDesk Dev'), findsOneWidget);
      expect(find.text('Connect to a remote device'), findsNothing);

      // The button stays off until an address is typed.
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);

      await _enterAddress(tester, 'rd.example.com');
      expect(find.text('Fingerprint'), findsOneWidget);
      expect(find.text('https://rd.example.com'), findsWidgets);
      expect(find.text('Trust and continue'), findsOneWidget);
      // https needs no extra confirmation.
      expect(find.byKey(const ValueKey('http-confirm')), findsNothing);

      await tester.tap(find.text('Trust and continue'));
      await tester.pumpAndSettle();
      expect(find.text('Connect to a remote device'), findsOneWidget);
      expect(SettingsController.instance.value.serverAddress, 'https://rd.example.com');
      expect(client.currentServerStatus.kind, ServerStatusKind.online);
    });

    testWidgets('a plain http server needs an explicit confirmation', (tester) async {
      await pumpMobileApp(tester, const HomeGate(), settings: _noServer);
      await _enterAddress(tester, 'http://rd.example.com');
      expect(find.text('This address uses plain http'), findsOneWidget);

      FilledButton trust() => tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Trust and continue'),
      );
      expect(trust().onPressed, isNull);

      await tester.ensureVisible(find.byKey(const ValueKey('http-confirm')));
      await tester.tap(find.byKey(const ValueKey('http-confirm')));
      await tester.pump();
      expect(trust().onPressed, isNotNull);

      await tester.tap(find.text('Trust and continue'));
      await tester.pumpAndSettle();
      expect(SettingsController.instance.value.serverAddress, 'http://rd.example.com');
      expect(find.text('Connect to a remote device'), findsOneWidget);
    });

    testWidgets('a server key mismatch blocks the setup', (tester) async {
      await pumpMobileApp(tester, const HomeGate(), settings: _noServer);
      await _enterAddress(tester, 'badkey.example.com');
      expect(find.text('The server key does not match'), findsOneWidget);
      expect(find.text('Trust and continue'), findsNothing);
      expect(SettingsController.instance.value.serverAddress, isEmpty);
    });

    testWidgets('a network error offers a retry', (tester) async {
      await pumpMobileApp(tester, const HomeGate(), settings: _noServer);
      await _enterAddress(tester, 'unreachable.example.com');
      expect(find.text('Cannot reach the server'), findsOneWidget);

      // Fix the address and use the retry button of the banner.
      await tester.enterText(find.byType(TextField), 'rd.example.com');
      await tester.pump();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Fingerprint'), findsOneWidget);
    });

    testWidgets('"Set up later" goes to the home page without a server', (tester) async {
      await pumpMobileApp(tester, const HomeGate(), settings: _noServer);
      await tester.tap(find.text('Set up later'));
      await tester.pumpAndSettle();
      expect(find.text('Connect to a remote device'), findsOneWidget);
      expect(find.text('No server set'), findsOneWidget);
    });

    testWidgets('going back from the fingerprint returns to the address', (tester) async {
      await pumpMobileApp(tester, const HomeGate(), settings: _noServer);
      await _enterAddress(tester, 'rd.example.com');
      await tester.tap(find.text('Use another address'));
      await tester.pumpAndSettle();
      expect(find.text('Check server'), findsOneWidget);
      expect(find.text('Set up later'), findsOneWidget);
    });

    testWidgets('the address step says what the default server sees and where to read more', (
      tester,
    ) async {
      await pumpMobileApp(tester, const HomeGate(), settings: _noServer);
      expect(find.byKey(const ValueKey('server-privacy-note')), findsOneWidget);
      expect(
        find.textContaining('passes through the public server run by the project'),
        findsOneWidget,
      );
      // The address is text that can be selected and copied.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('server-privacy-note')),
          matching: find.byType(SelectableText),
        ),
        findsOneWidget,
      );
      expect(find.text('Privacy notice: https://desk.usekube.com/en/privacy/'), findsOneWidget);
      // The note belongs to the address step.
      await _enterAddress(tester, 'rd.example.com');
      expect(find.byKey(const ValueKey('server-privacy-note')), findsNothing);
    });

    testWidgets('Chinese texts are used with the Chinese language setting', (tester) async {
      await pumpMobileApp(
        tester,
        const HomeGate(),
        settings: const AppSettings(language: LanguageSetting.zh),
      );
      expect(find.text('欢迎使用 KubeDesk Dev'), findsOneWidget);
      expect(find.text('检查服务器'), findsOneWidget);
      expect(find.text('稍后设置'), findsOneWidget);
      expect(find.text('隐私说明：https://desk.usekube.com/privacy/'), findsOneWidget);
    });
  });

  group('server setup panel', () {
    testWidgets('an already trusted server says so and continues without trusting again', (
      tester,
    ) async {
      String? trusted;
      final client = await pumpMobileApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: ServerSetupPanel(onTrusted: (a) => trusted = a),
          ),
        ),
      );
      final probe = await client.probeServer('rd.example.com');
      await client.trustServer(probe.address, probe.fingerprint);

      await tester.enterText(find.byType(TextField), 'rd.example.com');
      await tester.pump();
      await tester.tap(find.text('Check server'));
      await tester.pumpAndSettle();
      expect(find.textContaining('already trusted'), findsOneWidget);
      expect(find.text('Continue'), findsOneWidget);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(trusted, 'https://rd.example.com');
    });

    testWidgets('reports the phase it is in', (tester) async {
      final phases = <ServerSetupPhase>[];
      await pumpMobileApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: ServerSetupPanel(onTrusted: (_) {}, onPhaseChanged: phases.add),
          ),
        ),
      );
      await _enterAddress(tester, 'rd.example.com');
      await tester.tap(find.text('Use another address'));
      await tester.pumpAndSettle();
      expect(phases, [ServerSetupPhase.verify, ServerSetupPhase.address]);
    });
  });

  group('layout', () {
    for (final (name, size, scale) in [
      ('small phone', kSmallPhone, 1.0),
      ('small phone with large text', kSmallPhone, 1.3),
      ('landscape', kPhoneLandscape, 1.0),
      ('phone with large text', kPhone, 1.3),
    ]) {
      testWidgets('first run does not overflow: $name', (tester) async {
        await pumpMobileApp(
          tester,
          const HomeGate(),
          settings: _noServer,
          size: size,
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
        await _enterAddress(tester, 'http://rd.example.com');
        expect(tester.takeException(), isNull);
        expect(find.text('Fingerprint'), findsOneWidget);
      });
    }

    testWidgets('dark theme builds', (tester) async {
      await pumpMobileApp(
        tester,
        const HomeGate(),
        settings: const AppSettings(theme: ThemeSetting.dark),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Welcome to KubeDesk Dev'), findsOneWidget);
    });
  });
}
