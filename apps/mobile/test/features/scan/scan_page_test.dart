import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/scan/scan_page.dart';
import 'package:kubedesk_mobile/features/scan/scanner_backend.dart';

import '../../support/harness.dart';
import 'fake_backend.dart';
import 'scan_support.dart';

bool get _scannerOpen => find.byType(ScanPage).evaluate().isNotEmpty;

class _FailingApproval extends MockKubeDeskClient {
  _FailingApproval(this.error) : super(options: const MockOptions.test());

  final KdError error;

  @override
  Future<void> approveWebLogin(String requestId) async => throw error;
}

void main() {
  group('camera view', () {
    testWidgets('shows the hint of the intent and the manual entry button', (tester) async {
      for (final (intent, hint) in [
        (ScanIntent.any, 'Scan a KubeDesk QR code'),
        (ScanIntent.login, 'Scan the sign-in code on the web console'),
        (ScanIntent.connect, 'Scan the code on the device you want to control'),
      ]) {
        await openScanner(tester, intent: intent);
        expect(find.text(hint), findsOneWidget, reason: '$intent');
        expect(find.text('Enter code manually'), findsOneWidget);
        expect(find.byKey(const ValueKey('fake-preview')), findsOneWidget);
        await tester.tap(find.byTooltip('Close scanner'));
        await tester.pumpAndSettle();
        expect(_scannerOpen, isFalse);
      }
    });

    testWidgets('close button leaves the scanner', (tester) async {
      await openScanner(tester);
      await tester.tap(find.byTooltip('Close scanner'));
      await tester.pumpAndSettle();
      expect(_scannerOpen, isFalse);
    });

    testWidgets('the torch button toggles the flashlight when the camera has one', (tester) async {
      final fake = await openScanner(tester);
      await tester.tap(find.byTooltip('Turn on flashlight'));
      await tester.pumpAndSettle();
      expect(fake.torchCalls, [true]);
      await tester.tap(find.byTooltip('Turn off flashlight'));
      await tester.pumpAndSettle();
      expect(fake.torchCalls, [true, false]);
    });

    testWidgets('no torch button without a flashlight', (tester) async {
      await openScanner(tester, backend: FakeScannerBackend(torch: false));
      expect(find.byTooltip('Turn on flashlight'), findsNothing);
    });

    testWidgets('the camera stops in the background and starts again on return', (tester) async {
      final fake = await openScanner(tester);
      expect(fake.startCalls, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(fake.stopCalls, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(fake.stopCalls, greaterThanOrEqualTo(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 2);
      expect(find.byKey(const ValueKey('fake-preview')), findsOneWidget);
    });
  });

  group('camera unavailable', () {
    testWidgets('permission denied explains how to allow it and can retry', (tester) async {
      final fake = FakeScannerBackend(afterStart: ScannerStatus.denied);
      await openScanner(tester, backend: fake);
      expect(find.text('Camera access is off'), findsOneWidget);
      expect(find.textContaining('allow Camera'), findsOneWidget);
      expect(find.text('Enter code manually'), findsOneWidget);
      fake.afterStart = ScannerStatus.ready;
      await tester.tap(find.text('I allowed it, try again'));
      await tester.pumpAndSettle();
      expect(fake.startCalls, 2);
      expect(find.text('Camera access is off'), findsNothing);
      expect(find.byKey(const ValueKey('fake-preview')), findsOneWidget);
    });

    testWidgets('no camera offers manual entry only', (tester) async {
      await openScanner(tester, backend: FakeScannerBackend(afterStart: ScannerStatus.noCamera));
      expect(find.text('No camera available'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(find.text('Enter code manually'), findsOneWidget);
    });

    testWidgets('a camera that cannot start can be retried', (tester) async {
      final fake = FakeScannerBackend(afterStart: ScannerStatus.failed);
      await openScanner(tester, backend: fake);
      expect(find.text('The camera could not start'), findsOneWidget);
      fake.afterStart = ScannerStatus.ready;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('The camera could not start'), findsNothing);
    });

    testWidgets('a code typed by hand works without a camera', (tester) async {
      await openScanner(tester, backend: FakeScannerBackend(afterStart: ScannerStatus.noCamera));
      await tester.tap(find.text('Enter code manually'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), MockQr.loginPayload());
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to web console'), findsOneWidget);
    });
  });

  group('web sign-in', () {
    testWidgets('shows who asks and signs in on approval', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      await scan(tester, fake, MockQr.loginPayload(requestId: 'r1'));
      expect(find.text('Sign in to web console'), findsOneWidget);
      expect(find.text('Chrome on Windows'), findsOneWidget);
      expect(find.text('https://rd.example.com'), findsOneWidget);
      expect(find.text('alex'), findsOneWidget);
      expect(find.textContaining('Expires in'), findsOneWidget);

      await tester.tap(find.text('Approve sign-in'));
      await settle(tester);
      expect(find.text('Signed in on the web console'), findsOneWidget);
      final client = KubeDeskClient.instance as MockKubeDeskClient;
      expect(client.approvedWebLogins, ['r1']);

      // The sheet closes by itself, then the scanner.
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.text('Signed in on the web console'), findsNothing);
      expect(_scannerOpen, isFalse);
    });

    testWidgets('the Done button closes right away', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      await scan(tester, fake, MockQr.loginPayload());
      await tester.tap(find.text('Approve sign-in'));
      await settle(tester);
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(_scannerOpen, isFalse);
    });

    testWidgets('reject tells the server and closes the scanner', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      await scan(tester, fake, MockQr.loginPayload(requestId: 'r2'));
      await tester.tap(find.text('Reject'));
      await settle(tester);
      final client = KubeDeskClient.instance as MockKubeDeskClient;
      expect(client.rejectedWebLogins, ['r2']);
      expect(client.approvedWebLogins, isEmpty);
      expect(_scannerOpen, isFalse);
    });

    testWidgets('a phone without an account cannot approve', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      (KubeDeskClient.instance as MockKubeDeskClient).signedInAccount = null;
      await scan(tester, fake, MockQr.loginPayload());
      expect(find.text('This phone is not signed in'), findsOneWidget);
      final approve = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Approve sign-in'),
      );
      expect(approve.onPressed, isNull);
      expect(find.text('Reject'), findsOneWidget);
    });

    testWidgets('a network error can be retried', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      await scan(tester, fake, MockQr.loginPayload(requestId: 'slowfail'));
      await tester.tap(find.text('Approve sign-in'));
      await settle(tester);
      expect(find.text('Sign-in did not go through'), findsOneWidget);
      expect(find.textContaining('Network problem'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Signed in on the web console'), findsNothing);
    });

    for (final (code, text) in [
      (KdErrorCode.qrExpired, 'Code expired, refresh the page and scan again.'),
      (KdErrorCode.notSignedIn, 'This phone is not signed in to an account.'),
    ]) {
      testWidgets('$code is explained and cannot be retried', (tester) async {
        final fake = await openScanner(tester, intent: ScanIntent.login);
        KubeDeskClient.instance = _FailingApproval(KdError(code));
        await scan(tester, fake, MockQr.loginPayload());
        await tester.tap(find.text('Approve sign-in'));
        await settle(tester);
        expect(find.text(text), findsOneWidget);
        final approve = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Approve sign-in'),
        );
        expect(approve.onPressed, isNull);
      });
    }

    testWidgets('an unknown error shows its code', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      KubeDeskClient.instance = _FailingApproval(const KdError('boom'));
      await scan(tester, fake, MockQr.loginPayload());
      await tester.tap(find.text('Approve sign-in'));
      await settle(tester);
      expect(find.text('Sign-in failed (boom).'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });
  });

  group('connection codes', () {
    testWidgets('asks before connecting and passes the one-time password on', (tester) async {
      final connects = <ConnectRequest>[];
      final fake = await openScanner(tester, intent: ScanIntent.connect, connects: connects);
      await scan(tester, fake, MockQr.connectPayload());
      expect(find.text('Connect to this device?'), findsOneWidget);
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('Windows'), findsOneWidget);
      expect(find.text('office-pc'), findsOneWidget);
      expect(find.textContaining('one-time password'), findsOneWidget);
      expect(find.text('Different server'), findsNothing);
      expect(connects, isEmpty);

      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(connects, hasLength(1));
      expect(connects.single.peerId, 'office-pc');
      expect(connects.single.password, 'demo123');
    });

    testWidgets('a code without a password says so', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.connect);
      await scan(tester, fake, MockQr.connectPayload(password: null));
      expect(find.textContaining('no password'), findsOneWidget);
    });

    testWidgets('warns when the device is on another server', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.connect);
      await scan(tester, fake, MockQr.connectPayload(serverAddress: 'https://other.example.com'));
      expect(find.text('Different server'), findsOneWidget);
      expect(find.textContaining('other.example.com'), findsWidgets);
    });

    testWidgets('the same server with other spelling is not a difference', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.connect);
      await scan(tester, fake, MockQr.connectPayload(serverAddress: 'HTTPS://RD.example.com/'));
      expect(find.text('Different server'), findsNothing);
    });

    testWidgets('cancel keeps scanning and ignores the same code for a while', (tester) async {
      final connects = <ConnectRequest>[];
      final fake = await openScanner(tester, intent: ScanIntent.connect, connects: connects);
      final payload = MockQr.connectPayload();
      await scan(tester, fake, payload);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(connects, isEmpty);
      expect(_scannerOpen, isTrue);
      await scan(tester, fake, payload);
      expect(find.text('Connect to this device?'), findsNothing);
      await scan(tester, fake, MockQr.connectPayload(peerId: 'mac-mini', peerName: 'Mac mini'));
      expect(find.text('Connect to this device?'), findsOneWidget);
    });
  });

  group('wrong or bad codes', () {
    testWidgets('a connection code in the sign-in scanner is explained', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      await scan(tester, fake, MockQr.connectPayload());
      expect(find.textContaining('That is a connection code'), findsOneWidget);
      expect(find.text('Connect to this device?'), findsNothing);
      expect(_scannerOpen, isTrue);
    });

    testWidgets('a sign-in code in the connect scanner is explained', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.connect);
      await scan(tester, fake, MockQr.loginPayload());
      expect(find.textContaining('That is a sign-in code'), findsOneWidget);
      expect(find.text('Sign in to web console'), findsNothing);
    });

    testWidgets('the any scanner takes both kinds', (tester) async {
      final fake = await openScanner(tester);
      await scan(tester, fake, MockQr.loginPayload());
      expect(find.text('Sign in to web console'), findsOneWidget);
    });

    testWidgets('text that is not a code of this app gets a short notice', (tester) async {
      final fake = await openScanner(tester);
      await scan(tester, fake, 'https://example.com/page');
      expect(find.text('This is not a KubeDesk code.'), findsOneWidget);
      expect(_scannerOpen, isTrue);
      // The notice goes away by itself.
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('This is not a KubeDesk code.'), findsNothing);
    });

    testWidgets('an expired code asks for a fresh one', (tester) async {
      final fake = await openScanner(tester);
      await scan(tester, fake, MockQr.loginPayload(requestId: 'expired'));
      expect(find.textContaining('has expired'), findsOneWidget);
    });
  });

  group('manual entry', () {
    testWidgets('needs text before it can continue and reads a pasted code', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.getData') {
          return <String, Object?>{'text': MockQr.connectPayload()};
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final fake = await openScanner(tester);
      expect(fake.startCalls, 1);
      await tester.tap(find.text('Enter code manually'));
      await settle(tester);
      final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue'));
      expect(button.onPressed, isNull);
      await tester.tap(find.byTooltip('Paste'));
      await settle(tester);
      await tester.tap(find.text('Continue'));
      await settle(tester);
      expect(find.text('Connect to this device?'), findsOneWidget);
    });

    testWidgets('an unknown text is reported', (tester) async {
      await openScanner(tester);
      await tester.tap(find.text('Enter code manually'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(find.text('This is not a KubeDesk code.'), findsOneWidget);
    });
  });

  group('layouts', () {
    for (final (name, size, scale) in [
      ('small phone with large text', kSmallPhone, 1.3),
      ('landscape', kPhoneLandscape, 1.0),
      ('landscape with large text', kPhoneLandscape, 1.3),
    ]) {
      testWidgets('camera view and sheets fit: $name', (tester) async {
        final fake = await openScanner(
          tester,
          intent: ScanIntent.connect,
          size: size,
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
        await scan(tester, fake, MockQr.loginPayload());
        expect(find.textContaining('That is a sign-in code'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await scan(
          tester,
          fake,
          MockQr.connectPayload(
            peerName: 'Design workstation in the second floor studio',
            serverAddress: 'https://remote-desktop.long-example-name.example.com',
          ),
        );
        expect(find.text('Connect'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      });

      testWidgets('sign-in sheet fits: $name', (tester) async {
        final fake = await openScanner(tester, size: size, textScale: scale);
        await scan(
          tester,
          fake,
          MockQr.loginPayload(clientLabel: 'Firefox 140 on Ubuntu Linux 24.04 LTS'),
        );
        expect(find.text('Approve sign-in'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Approve sign-in'));
        await settle(tester);
        expect(tester.takeException(), isNull);
      });

      testWidgets('unavailable states fit: $name', (tester) async {
        await openScanner(
          tester,
          backend: FakeScannerBackend(afterStart: ScannerStatus.denied),
          size: size,
          textScale: scale,
        );
        expect(find.text('Camera access is off'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Chinese', () {
    testWidgets('hint and sheets are translated', (tester) async {
      final fake = await openScanner(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      expect(find.text('扫描 KubeDesk 二维码'), findsOneWidget);
      expect(find.text('手动输入'), findsOneWidget);
      await scan(tester, fake, MockQr.loginPayload());
      expect(find.text('登录网页后台'), findsOneWidget);
      expect(find.text('批准登录'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
    });

    testWidgets('the connection sheet is translated', (tester) async {
      final fake = await openScanner(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      await scan(tester, fake, MockQr.connectPayload());
      expect(find.text('连接到这台设备？'), findsOneWidget);
      expect(find.text('连接'), findsOneWidget);
    });
  });
}
