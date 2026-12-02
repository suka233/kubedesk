import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/home/lan_card.dart';

import '_harness.dart';
import '_lan_harness.dart';

Finder _scanButton([String label = 'Scan']) => find.widgetWithText(OutlinedButton, label);

Future<void> _scan(WidgetTester tester, [String label = 'Scan']) async {
  await tester.ensureVisible(_scanButton(label));
  await tester.pump();
  await tester.tap(_scanButton(label));
  await tester.pump();
  await tester.pump();
}

void main() {
  group('helpers', () {
    test('shortFingerprint keeps the first groups or characters', () {
      expect(shortFingerprint('7d1c 94ab 03e6 5f28'), '7d1c 94ab…');
      expect(shortFingerprint('7d1c 94ab'), '7d1c 94ab');
      expect(shortFingerprint('mock-fingerprint'), 'mock-fin…');
      expect(shortFingerprint('abc'), 'abc');
      expect(shortFingerprint(''), '');
    });
  });

  group('LAN devices card', () {
    testWidgets('invites a scan before anything was found', (tester) async {
      await createLanEnv(tester);
      await pumpApp(tester, const HomePage());

      expect(find.text('DEVICES ON THIS NETWORK'), findsOneWidget);
      expect(
        find.text('Scan to find computers on this network that you can connect to.'),
        findsOneWidget,
      );
      expect(_scanButton(), findsOneWidget);
    });

    testWidgets('a scan lists the devices with address, extra addresses and fingerprint hint', (
      tester,
    ) async {
      await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      expect(find.text('Example desktop'), findsOneWidget);
      expect(find.text('Studio workstation'), findsOneWidget);
      expect(find.text('Guest room laptop'), findsOneWidget);
      expect(find.text('192.0.2.24:5000'), findsOneWidget);
      expect(find.text('+1 more'), findsOneWidget);
      expect(find.text('7d1c 94ab…'), findsOneWidget);
      // The fingerprint is a hint, not a verified identity.
      expect(find.byTooltip('Fingerprint hint. It is verified when you connect.'), findsWidgets);
      expect(_scanButton('Scan again'), findsOneWidget);
      expect(
        find.text('Scan to find computers on this network that you can connect to.'),
        findsNothing,
      );
    });

    testWidgets('the scan button is busy and disabled while a scan runs', (tester) async {
      final (_, client) = await createLanEnv(tester);
      client.scanGate = Completer<void>();
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      expect(find.text('Looking for computers on this network…'), findsOneWidget);
      final busy = _scanButton('Scanning…');
      expect(busy, findsOneWidget);
      expect(tester.widget<OutlinedButton>(busy).onPressed, isNull);

      client.scanGate!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Looking for computers on this network…'), findsNothing);
      expect(find.text('Example desktop'), findsOneWidget);
    });

    testWidgets('an empty result explains how to become visible', (tester) async {
      final (_, client) = await createLanEnv(tester);
      client.mockLanDevices = const [];
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      expect(find.text('No devices found'), findsOneWidget);
      expect(
        find.text('Other computers need “Visible on the local network” switched on in Settings.'),
        findsOneWidget,
      );
    });

    testWidgets('a failed scan shows a message and Retry scans again', (tester) async {
      final (_, client) = await createLanEnv(tester);
      client.scanError = const KdError(KdErrorCode.network);
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      expect(find.text("Couldn't scan the network"), findsOneWidget);
      client.scanError = null;
      await tester.tap(_scanButton('Retry'));
      await tester.pump();
      await tester.pump();
      expect(find.text("Couldn't scan the network"), findsNothing);
      expect(find.text('Example desktop'), findsOneWidget);
    });

    testWidgets('a computer that cannot scan at all has no Retry', (tester) async {
      final (_, client) = await createLanEnv(tester);
      client.scanError = const KdError('unsupported');
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      expect(
        find.text('This computer cannot scan for devices on the local network.'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('is hidden when the client cannot discover devices', (tester) async {
      await createEnv(tester);
      KubeDeskClient.instance = BareClient(const []);
      await pumpApp(tester, const LanDevicesCard(gap: 20));
      expect(find.text('DEVICES ON THIS NETWORK'), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(joinsAsGuest('kubedesk://guest?id=x'), isFalse);
    });
  });

  group('connecting to a LAN device', () {
    testWidgets('a click connects directly and opens a session tab', (tester) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      await tester.tap(find.text('Example desktop'));
      await settle(tester);
      expect(client.requests.single.peerId, 'lan-example');
      expect(client.requests.single.path, ConnectPath.direct);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('the progress dialog names the device', (tester) async {
      final (_, client) = await createLanEnv(tester);
      client.gate = Completer<void>();
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      await tester.tap(find.text('Studio workstation'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Connecting to Studio workstation'), findsOneWidget);
      expect(ConnectFlow.running.value, isTrue);
      client.gate!.complete();
      await settle(tester);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('Enter on a focused row connects', (tester) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      Focus.of(tester.element(find.text('Studio workstation'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(client.requests.single.peerId, 'lan-studio');
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('a device that needs a password asks for it, then connects directly', (
      tester,
    ) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      await _scan(tester);

      await tester.tap(find.text('Guest room laptop'));
      await settle(tester);
      expect(find.text('Password required'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'nope');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect').last);
      await settle(tester);
      expect(find.text('Wrong password'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'demo123');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(client.requests.map((r) => r.password), [null, 'nope', 'demo123']);
      expect(client.requests.every((r) => r.path == ConnectPath.direct), isTrue);
      expect(client.requests.every((r) => r.peerId == 'pw-lan-laptop'), isTrue);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('a LAN device that fails is explained like any other', (tester) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      await _scan(tester);
      client.failNextConnect(const KdError(KdErrorCode.timeout));

      await tester.tap(find.text('Example desktop'));
      await settle(tester);
      expect(find.text('No answer'), findsOneWidget);
      // Retry goes through the LAN entry again and succeeds.
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(client.requests, hasLength(2));
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });
  });

  group('looks', () {
    for (final zh in [false, true]) {
      for (final dark in [false, true]) {
        for (final size in const [Size(940, 580), Size(560, 700)]) {
          testWidgets(
            'the scanned card fits ${size.width.toInt()}x${size.height.toInt()}'
            '${dark ? ' dark' : ''}${zh ? ' in Chinese' : ''}',
            (tester) async {
              final (env, _) = await createLanEnv(tester);
              await env.settings.update(
                (s) => s.copyWith(
                  language: zh ? LanguageSetting.zh : LanguageSetting.en,
                  theme: dark ? ThemeSetting.dark : ThemeSetting.light,
                ),
              );
              await pumpApp(tester, const HomePage(), size: size);
              await _scan(tester, zh ? '扫描' : 'Scan');
              expect(tester.takeException(), isNull);
              expect(find.text(zh ? '本地网络中的设备' : 'DEVICES ON THIS NETWORK'), findsOneWidget);
              expect(find.text('Studio workstation'), findsOneWidget);
              if (zh) expect(find.text('另有 1 个'), findsOneWidget);
            },
          );
        }
      }
    }

    testWidgets('the error banner and the empty state read in Chinese', (tester) async {
      final (env, client) = await createLanEnv(tester);
      await env.settings.update((s) => s.copyWith(language: LanguageSetting.zh));
      client.scanError = const KdError(KdErrorCode.network);
      await pumpApp(tester, const HomePage());
      await _scan(tester, '扫描');
      expect(find.text('无法扫描网络'), findsOneWidget);

      client.scanError = null;
      client.mockLanDevices = const [];
      await tester.tap(_scanButton('重试'));
      await tester.pump();
      await tester.pump();
      expect(find.text('没有发现设备'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
