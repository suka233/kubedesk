import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/host/host_entry_page.dart';
import 'package:kubedesk_mobile/features/scan/qr_code_view.dart';

import '../../support/harness.dart';

/// Mock whose QR and permission answers the test can steer.
class _TestClient extends MockKubeDeskClient {
  _TestClient({bool registered = true})
    : super(
        options: MockOptions.test(
          platform: DevicePlatform.android,
          initialSettings: AppSettings(serverAddress: registered ? kTestServer : ''),
        ),
      );

  int qrCalls = 0;
  bool failQr = false;
  Completer<String>? holdQr;
  SystemPermissionStatus? answerOnCheck;

  @override
  Future<String> createConnectQr() {
    qrCalls++;
    if (failQr) return Future.error(const KdError(KdErrorCode.network, 'down'));
    final hold = holdQr;
    if (hold != null) return hold.future;
    return super.createConnectQr();
  }

  @override
  Future<SystemPermissionStatus> checkSystemPermissions() async =>
      answerOnCheck ?? await super.checkSystemPermissions();
}

class _PhoneClient extends _TestClient implements PhoneHostClient {
  @override
  bool isScreenSharing = false;
  bool failSharing = false;
  Completer<void>? pendingSharing;
  final sharingCalls = <bool>[];
  @override
  Future<void> setScreenSharing(bool enabled) async {
    sharingCalls.add(enabled);
    await pendingSharing?.future;
    if (failSharing) throw const KdError('permission_denied', 'Sharing was revoked');
    isScreenSharing = enabled;
  }
}

const _granted = SystemPermissionStatus(
  applicable: true,
  screenRecording: true,
  accessibility: true,
);

/// Shows a button that opens the host page, so the test can set up the client
/// before the page starts.
Widget _opener() => Builder(
  builder: (context) => Scaffold(
    body: Center(
      child: FilledButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const HostEntryPage()),
        ),
        child: const Text('open'),
      ),
    ),
  ),
);

Future<_TestClient> _openHost(
  WidgetTester tester, {
  Size size = const Size(390, 2400),
  double textScale = 1,
  void Function(_TestClient client)? prepare,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  bool registered = true,
  bool settle = true,
  _TestClient? provided,
}) async {
  await pumpMobileApp(tester, _opener(), size: size, textScale: textScale, settings: settings);
  final client = provided ?? _TestClient(registered: registered);
  await client.start(dataDir: 'unused');
  prepare?.call(client);
  KubeDeskClient.instance = client;
  await tester.tap(find.text('open'));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // A spinner is running, so wait for the route transition only.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  return client;
}

FilledButton _start(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(const ValueKey('host-start')));

Finder _inCard(String key, String text) =>
    find.descendant(of: find.byKey(ValueKey(key)), matching: find.text(text));

String _qrData(WidgetTester tester) => tester.widget<QrCodeView>(find.byType(QrCodeView)).data;

List<String> _captureClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
    call,
  ) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
    }
    return null;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

void main() {
  testWidgets('native sharing starts, shows stop, and stops through the same control', (
    tester,
  ) async {
    final client = _PhoneClient()..answerOnCheck = _granted;
    await _openHost(tester, provided: client);
    await tester.tap(find.byKey(const ValueKey('host-start')));
    await tester.pumpAndSettle();
    expect(client.sharingCalls, [true]);
    expect(find.text('Stop sharing'), findsOneWidget);
    expect(find.text('Screen sharing is active'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('host-start')));
    await tester.pumpAndSettle();
    expect(client.sharingCalls, [true, false]);
    expect(find.text('Start sharing'), findsOneWidget);
  });

  testWidgets('sharing failures remain visible and permit retry', (tester) async {
    final client = _PhoneClient()
      ..answerOnCheck = _granted
      ..failSharing = true;
    await _openHost(tester, provided: client);
    await tester.tap(find.byKey(const ValueKey('host-start')));
    await tester.pumpAndSettle();
    expect(find.text('Could not update screen sharing'), findsOneWidget);
    expect(_start(tester).onPressed, isNotNull);
    expect(client.isScreenSharing, false);
  });

  testWidgets('pending sharing disables duplicate requests', (tester) async {
    final pending = Completer<void>();
    final client = _PhoneClient()
      ..answerOnCheck = _granted
      ..pendingSharing = pending;
    await _openHost(tester, provided: client);
    await tester.tap(find.byKey(const ValueKey('host-start')));
    await tester.pump();
    expect(_start(tester).onPressed, isNull);
    expect(client.sharingCalls, [true]);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Stop sharing'), findsOneWidget);
  });
  group('explanation', () {
    testWidgets('explains experimental sharing and focused-field input', (
      tester,
    ) async {
      await _openHost(tester);
      expect(find.text('Share this phone'), findsOneWidget);
      expect(find.text('Experimental'), findsOneWidget);
      expect(find.textContaining('focused fields'), findsOneWidget);
      expect(find.text('What the other person can see'), findsOneWidget);
      expect(find.textContaining('stop at any time'), findsOneWidget);
    });

    testWidgets('each permission explains why in plain language', (tester) async {
      await _openHost(tester);
      expect(find.textContaining('recording indicator'), findsOneWidget);
      expect(find.textContaining('Nothing is installed'), findsOneWidget);
    });
  });

  group('permissions', () {
    testWidgets('start sharing is disabled while permissions are missing', (tester) async {
      await _openHost(tester);
      expect(_inCard('host-card-screen', 'Not granted'), findsOneWidget);
      expect(_inCard('host-card-accessibility', 'Not granted'), findsOneWidget);
      expect(_start(tester).onPressed, isNull);
      expect(find.text('Grant both permissions above to start sharing.'), findsOneWidget);
    });

    testWidgets('one permission is not enough', (tester) async {
      final client = await _openHost(tester);
      client.setSystemPermissions(
        const SystemPermissionStatus(applicable: true, screenRecording: true),
      );
      await tester.idle();
      await tester.pump();
      expect(_inCard('host-card-screen', 'Granted'), findsOneWidget);
      expect(_inCard('host-card-accessibility', 'Not granted'), findsOneWidget);
      expect(_start(tester).onPressed, isNull);
    });

    testWidgets('granting both enables start and a tap explains that nothing starts', (
      tester,
    ) async {
      final client = await _openHost(tester);
      client.setSystemPermissions(_granted);
      await tester.idle();
      await tester.pump();
      expect(_inCard('host-card-screen', 'Granted'), findsOneWidget);
      expect(_inCard('host-card-accessibility', 'Granted'), findsOneWidget);
      expect(_start(tester).onPressed, isNotNull);
      expect(find.text('Grant both permissions above to start sharing.'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('host-start')));
      await tester.pumpAndSettle();
      expect(find.text('Sharing is not available yet'), findsOneWidget);
      expect(find.textContaining('Nothing was started'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Sharing is not available yet'), findsNothing);
    });

    testWidgets('the buttons open the matching system page', (tester) async {
      final client = await _openHost(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('host-card-screen')),
          matching: find.text('Authorise'),
        ),
      );
      await tester.pump();
      expect(client.lastOpenedSettingsPage, SystemPermission.screenRecording);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('host-card-accessibility')),
          matching: find.text('Authorise'),
        ),
      );
      await tester.pump();
      expect(client.lastOpenedSettingsPage, SystemPermission.accessibility);
    });

    testWidgets('a granted permission offers its settings page instead of Authorise', (
      tester,
    ) async {
      final client = await _openHost(tester);
      client.setSystemPermissions(_granted);
      await tester.idle();
      await tester.pump();
      expect(find.text('Authorise'), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('host-card-accessibility')),
          matching: find.text('Open settings'),
        ),
      );
      await tester.pump();
      expect(client.lastOpenedSettingsPage, SystemPermission.accessibility);
    });

    testWidgets('Check again asks the client and shows the answer', (tester) async {
      final client = await _openHost(tester);
      expect(_start(tester).onPressed, isNull);
      client.answerOnCheck = _granted;
      await tester.tap(find.byKey(const ValueKey('host-recheck')));
      await tester.pump();
      await tester.pump();
      expect(_inCard('host-card-screen', 'Granted'), findsOneWidget);
      expect(_start(tester).onPressed, isNotNull);
    });
  });

  group('this phone', () {
    testWidgets('shows the ID and copies it', (tester) async {
      final copied = _captureClipboard(tester);
      final client = await _openHost(tester);
      expect(client.localDevice.id, isNotNull);
      expect(find.text(client.localDevice.id!), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('host-copy-id')));
      await tester.pump();
      expect(copied, [client.localDevice.id]);
    });

    testWidgets('an unregistered phone says so and has no copy button', (tester) async {
      final client = await _openHost(tester, registered: false);
      expect(client.localDevice.id, isNull);
      expect(find.text('Not registered yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('host-copy-id')), findsNothing);
    });

    testWidgets('the one-time password is hidden until shown, copied and refreshed', (
      tester,
    ) async {
      final copied = _captureClipboard(tester);
      final client = await _openHost(tester);
      final otp = client.oneTimePassword;
      expect(find.text(otp), findsNothing);
      expect(find.text('•' * otp.length), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('host-otp-toggle')));
      await tester.pump();
      expect(find.text(otp), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('host-copy-otp')));
      await tester.pump();
      expect(copied.last, otp);

      await tester.tap(find.byKey(const ValueKey('host-otp-refresh')));
      await tester.pumpAndSettle();
      expect(client.oneTimePassword, isNot(otp));
      expect(find.text(client.oneTimePassword), findsOneWidget);
    });
  });

  group('connection code', () {
    testWidgets('renders the code the client created', (tester) async {
      final client = await _openHost(tester);
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(_qrData(tester), await client.createConnectQr());
      final connect = await client.resolveQr(_qrData(tester)) as QrConnect;
      expect(connect.password, client.oneTimePassword);
      expect(find.textContaining('short-lived'), findsOneWidget);
    });

    testWidgets('Refresh code creates a new one', (tester) async {
      final client = await _openHost(tester);
      final before = client.qrCalls;
      await tester.tap(find.byKey(const ValueKey('host-qr-refresh')));
      await tester.pumpAndSettle();
      expect(client.qrCalls, before + 1);
      expect(find.byType(QrCodeView), findsOneWidget);
    });

    testWidgets('refreshing the password makes a code with the new password', (tester) async {
      final client = await _openHost(tester);
      final first = _qrData(tester);
      await tester.tap(find.byKey(const ValueKey('host-otp-refresh')));
      await tester.pumpAndSettle();
      final second = _qrData(tester);
      expect(second, isNot(first));
      expect(second, contains(client.oneTimePassword));
    });

    testWidgets('shows a loading state, then the code', (tester) async {
      final hold = Completer<String>();
      final client = await _openHost(tester, prepare: (c) => c.holdQr = hold, settle: false);
      expect(find.byKey(const ValueKey('host-qr-loading')), findsOneWidget);
      expect(find.text('Creating the code…'), findsOneWidget);
      expect(find.byType(QrCodeView), findsNothing);
      expect(
        tester.widget<TextButton>(find.byKey(const ValueKey('host-qr-refresh'))).onPressed,
        isNull,
      );
      hold.complete(MockQr.connectPayload(peerId: client.localDevice.id!));
      await tester.pumpAndSettle();
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(find.byKey(const ValueKey('host-qr-loading')), findsNothing);
    });

    testWidgets('shows an error with a retry', (tester) async {
      final client = await _openHost(tester, prepare: (c) => c.failQr = true);
      expect(find.text('Could not create the code'), findsOneWidget);
      expect(find.byType(QrCodeView), findsNothing);
      client.failQr = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Could not create the code'), findsNothing);
      expect(find.byType(QrCodeView), findsOneWidget);
    });
  });

  group('iPhone', () {
    testWidgets('explains that this device cannot be controlled', (tester) async {
      await pumpMobileApp(tester, const HostEntryPage(), platform: DevicePlatform.ios);
      expect(find.text('This device cannot be controlled'), findsOneWidget);
      expect(
        find.text('iPhone and iPad can control other devices but cannot be controlled.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('host-start')), findsNothing);
      expect(find.byType(QrCodeView), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('layout', () {
    testWidgets('narrow phone with large text does not overflow', (tester) async {
      await _openHost(tester, size: const Size(320, 3600), textScale: 1.3);
      expect(tester.takeException(), isNull);
      expect(find.byType(QrCodeView), findsOneWidget);
    });

    testWidgets('landscape does not overflow and the start button stays reachable', (tester) async {
      await _openHost(tester, size: const Size(844, 390));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('host-start')), findsOneWidget);
      await tester.scrollUntilVisible(find.byType(QrCodeView), 300);
      expect(tester.takeException(), isNull);
    });

    testWidgets('touch targets are at least 44 high', (tester) async {
      await _openHost(tester);
      final start = tester.getSize(find.byKey(const ValueKey('host-start')));
      expect(start.height, greaterThanOrEqualTo(48));
      for (final key in ['host-copy-id', 'host-otp-toggle', 'host-otp-refresh', 'host-copy-otp']) {
        final size = tester.getSize(find.byKey(ValueKey(key)));
        expect(size.height, greaterThanOrEqualTo(44), reason: key);
        expect(size.width, greaterThanOrEqualTo(44), reason: key);
      }
    });

    testWidgets('Chinese texts', (tester) async {
      await _openHost(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      for (final text in ['共享本机', '实验性', '屏幕录制', '无障碍服务', '开始共享', '连接二维码']) {
        expect(find.text(text), findsWidgets, reason: text);
      }
      expect(tester.takeException(), isNull);
    });
  });
}
