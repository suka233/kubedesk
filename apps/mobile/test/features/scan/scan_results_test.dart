import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/scan/scan_results.dart';

import '../../support/harness.dart';

QrWebLogin login({Duration validFor = const Duration(minutes: 2), String? account = 'alex'}) =>
    QrWebLogin(
      requestId: 'req-1',
      serverAddress: 'https://rd.example.com',
      clientLabel: 'Safari on macOS',
      expiresAt: DateTime(2026, 1, 1, 12).add(validFor),
      accountName: account,
    );

/// The sign-in sheet has a ticking countdown, so these pumps never settle.
Future<void> pumpSheet(WidgetTester tester, Widget sheet) async {
  await pumpMobileApp(tester, Scaffold(body: sheet), settle: false);
  await tester.pump();
}

FilledButton approveButton(WidgetTester tester) =>
    tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Approve sign-in'));

void main() {
  group('sameServer', () {
    test('ignores case, spaces and trailing slashes', () {
      expect(sameServer('https://rd.example.com', 'HTTPS://RD.example.com/'), isTrue);
      expect(sameServer(' https://rd.example.com// ', 'https://rd.example.com'), isTrue);
    });

    test('tells different servers apart', () {
      expect(sameServer('https://rd.example.com', 'https://other.example.com'), isFalse);
      expect(sameServer('https://rd.example.com', 'http://rd.example.com'), isFalse);
      expect(sameServer('https://rd.example.com', ''), isFalse);
    });
  });

  group('sign-in countdown', () {
    testWidgets('counts down and disables approval when the time is up', (tester) async {
      var now = DateTime(2026, 1, 1, 12);
      await pumpSheet(
        tester,
        LoginConfirmSheet(
          login: login(validFor: const Duration(seconds: 3)),
          now: () => now,
        ),
      );
      expect(find.text('Expires in 0:03'), findsOneWidget);
      expect(approveButton(tester).onPressed, isNotNull);

      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Expires in 0:02'), findsOneWidget);

      now = now.add(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('Expires in'), findsNothing);
      expect(find.textContaining('has expired'), findsOneWidget);
      expect(approveButton(tester).onPressed, isNull);
      // The ticker stops by itself: nothing left to wait for.
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a code that is already expired shows no countdown', (tester) async {
      await pumpSheet(
        tester,
        LoginConfirmSheet(
          login: login(validFor: const Duration(seconds: -5)),
          now: () => DateTime(2026, 1, 1, 12),
        ),
      );
      expect(find.textContaining('Expires in'), findsNothing);
      expect(find.textContaining('has expired'), findsOneWidget);
      expect(approveButton(tester).onPressed, isNull);
    });

    testWidgets('leaves no timer behind when the sheet goes away', (tester) async {
      await pumpSheet(
        tester,
        LoginConfirmSheet(login: login(), now: () => DateTime(2026, 1, 1, 12)),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('minutes are shown as m:ss', (tester) async {
      await pumpSheet(
        tester,
        LoginConfirmSheet(login: login(), now: () => DateTime(2026, 1, 1, 12)),
      );
      expect(find.text('Expires in 2:00'), findsOneWidget);
    });
  });

  group('sign-in details', () {
    testWidgets('lists browser, server and account', (tester) async {
      await pumpSheet(tester, LoginConfirmSheet(login: login()));
      expect(find.text('Safari on macOS'), findsOneWidget);
      expect(find.text('https://rd.example.com'), findsOneWidget);
      expect(find.text('alex'), findsOneWidget);
      expect(find.text('Browser'), findsOneWidget);
      expect(find.text('Server'), findsOneWidget);
      expect(find.text('Account'), findsOneWidget);
    });

    testWidgets('rows without a value are left out', (tester) async {
      await pumpSheet(
        tester,
        LoginConfirmSheet(
          login: QrWebLogin(
            requestId: 'r',
            serverAddress: '',
            clientLabel: '',
            expiresAt: DateTime.now().add(const Duration(minutes: 1)),
            accountName: 'alex',
          ),
        ),
      );
      expect(find.text('Browser'), findsNothing);
      expect(find.text('Server'), findsNothing);
      expect(find.text('Account'), findsOneWidget);
    });

    testWidgets('the buttons stay reachable on a short screen', (tester) async {
      await pumpMobileApp(
        tester,
        Scaffold(body: LoginConfirmSheet(login: login())),
        size: const Size(844, 390),
        textScale: 1.3,
        settle: false,
      );
      await tester.pump();
      final bottom = tester.getBottomLeft(find.text('Reject')).dy;
      expect(bottom, lessThanOrEqualTo(390));
      expect(tester.takeException(), isNull);
    });
  });

  group('connection details', () {
    testWidgets('shows the device and what the code carries', (tester) async {
      await pumpSheet(
        tester,
        const ConnectConfirmSheet(
          connect: QrConnect(
            peerId: 'mac-mini',
            peerName: 'Mac mini',
            platform: DevicePlatform.macos,
            password: 'abc',
          ),
        ),
      );
      expect(find.text('Mac mini'), findsOneWidget);
      expect(find.text('macOS'), findsOneWidget);
      expect(find.text('mac-mini'), findsOneWidget);
      expect(find.byIcon(Icons.laptop_mac_rounded), findsOneWidget);
      expect(find.textContaining('one-time password'), findsOneWidget);
    });

    testWidgets('compares against the configured server it is given', (tester) async {
      await pumpSheet(
        tester,
        const ConnectConfirmSheet(
          configuredServer: 'https://other.example.com',
          connect: QrConnect(
            peerId: 'a',
            peerName: 'A',
            platform: DevicePlatform.linux,
            serverAddress: 'https://rd.example.com',
          ),
        ),
      );
      expect(find.text('Different server'), findsOneWidget);
    });

    testWidgets('a phone with no server set sees a code from any server as different', (
      tester,
    ) async {
      await pumpMobileApp(
        tester,
        const Scaffold(
          body: ConnectConfirmSheet(
            connect: QrConnect(
              peerId: 'a',
              peerName: 'A',
              platform: DevicePlatform.linux,
              serverAddress: 'https://rd.example.com',
            ),
          ),
        ),
        settings: const AppSettings(),
      );
      expect(find.text('Different server'), findsOneWidget);
    });

    testWidgets('buttons are at least 48 high', (tester) async {
      await pumpSheet(
        tester,
        ConnectConfirmSheet(
          connect: MockQr.resolve(MockQr.connectPayload()) as QrConnect,
        ),
      );
      expect(
        tester.getSize(find.widgetWithText(FilledButton, 'Connect')).height,
        greaterThanOrEqualTo(48),
      );
      expect(
        tester.getSize(find.widgetWithText(OutlinedButton, 'Cancel')).height,
        greaterThanOrEqualTo(kdMinTouchTarget),
      );
    });
  });
}
