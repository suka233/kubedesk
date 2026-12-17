import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/host/host_entry_page.dart';
import 'package:kubedesk_mobile/features/scan/scan_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';

Future<MockKubeDeskClient> _pumpHome(
  WidgetTester tester, {
  DevicePlatform platform = DevicePlatform.android,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  Size size = kPhone,
  double textScale = 1,
  String? account,
}) => pumpMobileApp(
  tester,
  const HomePage(),
  platform: platform,
  settings: settings,
  size: size,
  textScale: textScale,
  account: account,
);

Finder get _idField => find.byKey(const ValueKey('connect-id'));
Finder get _connectButton => find.byKey(const ValueKey('connect-button'));

Future<void> _openMore(WidgetTester tester, String name) async {
  final row = find.byKey(ValueKey('recent-$name'));
  await tester.ensureVisible(row);
  await tester.tap(find.descendant(of: row, matching: find.byTooltip('More actions')));
  await settle(tester);
}

void main() {
  group('connect card', () {
    testWidgets('the connect button follows the ID field', (tester) async {
      await _pumpHome(tester);
      expect(tester.widget<FilledButton>(_connectButton).onPressed, isNull);
      await tester.enterText(_idField, 'office-pc');
      await tester.pump();
      expect(tester.widget<FilledButton>(_connectButton).onPressed, isNotNull);
      // A blank ID does not count.
      await tester.enterText(_idField, '   ');
      await tester.pump();
      expect(tester.widget<FilledButton>(_connectButton).onPressed, isNull);
    });

    testWidgets('connects with the typed ID and opens the session page', (tester) async {
      final client = await _pumpHome(tester);
      await tester.enterText(_idField, 'office-pc');
      await tester.pump();
      await tester.tap(_connectButton);
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions.single.peerId, 'office-pc');
      expect(client.mockSessions.single.viewOnly, isFalse);
    });

    testWidgets('the keyboard "go" action connects too', (tester) async {
      final client = await _pumpHome(tester);
      await tester.enterText(_idField, 'mac-mini');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await settle(tester);
      expect(client.mockSessions.single.peerId, 'mac-mini');
    });

    testWidgets('view only and the route come from the options', (tester) async {
      final client = await _pumpHome(tester);
      expect(find.byKey(const ValueKey('view-only-switch')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('options-toggle')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('view-only-switch')));
      await tester.tap(find.text('Relay'));
      await tester.pump();
      await tester.enterText(_idField, 'office-pc');
      await tester.pump();
      await tester.tap(_connectButton);
      await settle(tester);
      expect(client.mockSessions.single.viewOnly, isTrue);
    });

    testWidgets('clear empties the field and paste fills it from the clipboard', (tester) async {
      await _pumpHome(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.getData') return <String, Object?>{'text': ' desk-1  extra'};
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.tap(find.byTooltip('Paste ID'));
      await settle(tester);
      expect(tester.widget<TextField>(_idField).controller!.text, 'desk-1');
      await tester.tap(find.byTooltip('Clear'));
      await tester.pump();
      expect(tester.widget<TextField>(_idField).controller!.text, isEmpty);
    });
  });

  group('recent connections', () {
    testWidgets('lists them and connects with a tap', (tester) async {
      final client = await _pumpHome(tester);
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('Build box'), findsOneWidget);
      // The row of Nearby devices above the list takes room, so the list may start low.
      await tester.ensureVisible(find.text('Office PC'));
      await tester.pump();
      await tester.tap(find.text('Office PC'));
      await settle(tester);
      expect(client.mockSessions.single.peerId, 'office-pc');
    });

    testWidgets('the actions sheet connects view only', (tester) async {
      final client = await _pumpHome(tester);
      await _openMore(tester, 'mac-mini');
      await tester.tap(find.text('Connect (view only)'));
      await settle(tester);
      expect(client.mockSessions.single.peerId, 'mac-mini');
      expect(client.mockSessions.single.viewOnly, isTrue);
    });

    testWidgets('the actions sheet can put the ID into the field', (tester) async {
      await _pumpHome(tester);
      await _openMore(tester, 'build-box');
      await tester.tap(find.text('Use this ID'));
      await settle(tester);
      expect(tester.widget<TextField>(_idField).controller!.text, 'build-box');
      expect(find.byType(SessionPage), findsNothing);
    });

    testWidgets('the actions sheet removes an entry', (tester) async {
      final client = await _pumpHome(tester);
      expect(client.currentRecentConnections.any((r) => r.peerId == 'office-pc'), isTrue);
      await _openMore(tester, 'office-pc');
      await tester.tap(find.text('Remove from list'));
      await settle(tester);
      expect(find.text('Office PC'), findsNothing);
      expect(client.currentRecentConnections.any((r) => r.peerId == 'office-pc'), isFalse);
    });

    testWidgets('long press opens the same sheet', (tester) async {
      await _pumpHome(tester);
      // The "My devices" card above the list pushes the rows below the fold.
      await tester.ensureVisible(find.text('Design iMac'));
      await tester.longPress(find.text('Design iMac'));
      await settle(tester);
      expect(find.text('Connect (view only)'), findsOneWidget);
    });

    testWidgets('shows an empty state after the last one is removed', (tester) async {
      final client = await _pumpHome(tester);
      for (final r in client.currentRecentConnections) {
        await client.removeRecentConnection(r.peerId);
      }
      await settle(tester);
      expect(find.text('No recent connections'), findsOneWidget);
    });
  });

  group('server status', () {
    testWidgets('follows the connection to the server', (tester) async {
      final client = await _pumpHome(tester);
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.text('Server settings'), findsNothing);

      client.setServerStatus(const ServerStatus.connecting());
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Reconnecting…'), findsOneWidget);

      client.simulateServerOffline();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.text('Server settings'), findsOneWidget);

      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, 'down'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text("Can't reach the server"), findsOneWidget);
    });

    testWidgets('says so when no server is set', (tester) async {
      await _pumpHome(tester, settings: const AppSettings());
      expect(find.text('No server set'), findsOneWidget);
    });

    testWidgets('the pill and the button open the settings', (tester) async {
      final client = await _pumpHome(tester);
      await tester.tap(find.byKey(const ValueKey('server-status')));
      await settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);

      Navigator.of(tester.element(find.byType(SettingsPage))).pop();
      await settle(tester);
      client.simulateServerOffline();
      await settle(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Server settings'));
      await settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
    });
  });

  group('navigation', () {
    testWidgets('the scan button and the header icon open the scanner', (tester) async {
      await _pumpHome(tester);
      await tester.tap(find.byKey(const ValueKey('scan-button')));
      await settle(tester);
      expect(tester.widget<ScanPage>(find.byType(ScanPage)).intent, ScanIntent.any);

      Navigator.of(tester.element(find.byType(ScanPage))).pop();
      await settle(tester);
      await tester.tap(find.byTooltip('Scan a QR code'));
      await settle(tester);
      expect(find.byType(ScanPage), findsOneWidget);
    });

    testWidgets('the settings icon opens the settings', (tester) async {
      await _pumpHome(tester);
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('the host entry exists on Android only', (tester) async {
      await _pumpHome(tester);
      final entry = find.byKey(const ValueKey('host-entry'));
      await tester.ensureVisible(entry);
      expect(find.text('Experimental'), findsOneWidget);
      await tester.tap(entry);
      await settle(tester);
      expect(find.byType(HostEntryPage), findsOneWidget);
    });

    testWidgets('an iPhone has neither host entry nor device card', (tester) async {
      await _pumpHome(tester, platform: DevicePlatform.ios);
      expect(find.byKey(const ValueKey('host-entry')), findsNothing);
      expect(find.text('This device'), findsNothing);
      expect(find.text('Recent connections'), findsOneWidget);
    });
  });

  group('this device', () {
    testWidgets('shows the ID and hides the one-time password until asked', (tester) async {
      final client = await _pumpHome(tester);
      await tester.ensureVisible(find.text('One-time password'.toUpperCase()));
      expect(find.text('desk-482907'), findsOneWidget);
      final otp = client.oneTimePassword;
      expect(find.text(otp), findsNothing);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(find.text(otp), findsOneWidget);
      await tester.tap(find.byTooltip('Generate a new password'));
      await settle(tester);
      expect(find.text(otp), findsNothing);
      expect(find.text(client.oneTimePassword), findsOneWidget);
    });
  });

  group('gate', () {
    testWidgets('a configured server shows the home page', (tester) async {
      await pumpMobileApp(tester, const HomeGate());
      expect(find.text('Connect to a remote device'), findsOneWidget);
      expect(find.text('Welcome to KubeDesk Dev'), findsNothing);
    });
  });

  group('language and layout', () {
    testWidgets('Chinese texts', (tester) async {
      await _pumpHome(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      expect(find.text('连接到远程设备'), findsOneWidget);
      expect(find.text('服务器已连接'), findsOneWidget);
      expect(find.text('最近连接'), findsOneWidget);
      expect(find.text('扫描二维码'), findsOneWidget);
    });

    for (final (name, size, scale, platform) in [
      ('small phone', kSmallPhone, 1.0, DevicePlatform.android),
      ('small phone, large text', kSmallPhone, 1.3, DevicePlatform.android),
      ('phone, large text', kPhone, 1.3, DevicePlatform.ios),
      ('landscape', kPhoneLandscape, 1.0, DevicePlatform.android),
      ('landscape, large text', kPhoneLandscape, 1.3, DevicePlatform.ios),
    ]) {
      testWidgets('does not overflow: $name', (tester) async {
        await _pumpHome(tester, size: size, textScale: scale, platform: platform);
        expect(tester.takeException(), isNull);
        // Open the options, then the actions sheet of a recent entry.
        await tester.ensureVisible(find.byKey(const ValueKey('options-toggle')));
        await tester.tap(find.byKey(const ValueKey('options-toggle')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await _openMore(tester, 'office-pc');
        expect(tester.takeException(), isNull);
        expect(find.text('Remove from list'), findsOneWidget);
      });
    }

    testWidgets('dark theme builds', (tester) async {
      await _pumpHome(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, theme: ThemeSetting.dark),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Connect to a remote device'), findsOneWidget);
    });

    testWidgets('touch targets are at least 44 high', (tester) async {
      await _pumpHome(tester);
      for (final finder in [
        _connectButton,
        find.byKey(const ValueKey('scan-button')),
        find.byKey(const ValueKey('options-toggle')),
        find.byTooltip('Settings'),
        find.byTooltip('Scan a QR code'),
      ]) {
        expect(tester.getSize(finder).height, greaterThanOrEqualTo(44), reason: '$finder');
      }
    });
  });

  test('the session route has a stable name', () {
    expect(AppRoutes.sessionRouteName, 'session');
  });
}
