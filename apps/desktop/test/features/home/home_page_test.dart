import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/onboarding/onboarding_page.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

Finder _connectButton() => find.widgetWithText(FilledButton, 'Connect');

void main() {
  group('connecting from the home page', () {
    testWidgets('the connect button needs an ID and Enter connects', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());

      expect(tester.widget<FilledButton>(_connectButton()).onPressed, isNull);
      await typeId(tester, 'demo');
      expect(tester.widget<FilledButton>(_connectButton()).onPressed, isNotNull);

      await submitField(tester);
      await settle(tester);

      expect(env.client.requests.single.peerId, 'demo');
      expect(env.workspace.mainWindow.tabs.map((t) => t.id), ['home', 'tab-mock-1']);
      expect(env.workspace.mainWindow.activeTab!.title, 'Remote demo');
    });

    testWidgets('Enter does nothing while the field is empty', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await tester.tap(idField());
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests, isEmpty);
    });

    testWidgets('the button connects; spaces around the ID are trimmed when it connects', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      // Names and aliases contain spaces, so the field keeps what is typed.
      await typeId(tester, ' demo ');
      expect(tester.widget<TextField>(idField()).controller!.text, ' demo ');
      await tester.tap(_connectButton());
      await settle(tester);
      expect(env.client.requests.single.peerId, 'demo');
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('view only and the route reach the connect request', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await typeId(tester, 'demo');
      await tester.tap(find.text('View only'));
      await tester.tap(find.text('Relay'));
      await tester.pump();
      await tester.tap(_connectButton());
      await settle(tester);

      final request = env.client.requests.single;
      expect(request.viewOnly, isTrue);
      expect(request.path, ConnectPath.relay);
      final session = env.client.mockSessions.single;
      expect(session.viewOnly, isTrue);
    });

    testWidgets('the button shows progress and blocks a second connection', (tester) async {
      final env = await createEnv(tester);
      env.client.gate = Completer<void>();
      await pumpApp(tester, const HomePage());
      await typeId(tester, 'demo');
      await tester.tap(_connectButton());
      await settle(tester);

      expect(find.text('Connecting to demo'), findsOneWidget);
      expect(ConnectFlow.running.value, isTrue);
      // A second start while one is running is ignored.
      final ctx = tester.element(find.byType(HomePage, skipOffstage: false));
      await ConnectFlow.run(ctx, const ConnectRequest(peerId: 'other'));
      expect(env.client.requests, hasLength(1));

      env.client.gate!.complete();
      await settle(tester);
      expect(ConnectFlow.running.value, isFalse);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });
  });

  group('this device', () {
    testWidgets('shows the ID, the server status and copies the ID', (tester) async {
      final env = await createEnv(tester);
      final copied = captureClipboard(tester);
      await pumpApp(tester, const HomePage());

      expect(find.text('Studio Mac'), findsOneWidget);
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.text('desk-482907'), findsOneWidget);

      await tester.tap(find.byTooltip('Copy ID'));
      await tester.pump();
      expect(copied.single, 'desk-482907');
      expect(env.client.localDevice.id, 'desk-482907');
    });

    testWidgets('server status follows the client', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());

      env.client.setServerStatus(const ServerStatus.connecting());
      await tester.pump();
      expect(find.text('Reconnecting…'), findsOneWidget);

      env.client.simulateServerOffline();
      await tester.pump();
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.text('Server settings'), findsOneWidget);

      env.client.setServerStatus(
        const ServerStatus.error(KdErrorCode.network, 'Cannot reach the server'),
      );
      await tester.pump();
      expect(find.text("Can't reach the server"), findsOneWidget);
      // The core's message is detail, not the main text.
      expect(find.text('Cannot reach the server'), findsNothing);
      expect(find.byKey(const ValueKey('server-error-explanation')), findsOneWidget);

      env.client.setServerStatus(const ServerStatus.online('desk-482907'));
      await tester.pump();
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.text('Server settings'), findsNothing);
    });

    testWidgets('before registration the ID area is a hint', (tester) async {
      await createEnv(tester, settings: const AppSettings(serverAddress: 'https://example.com'));
      // Replace the client by one that never registered.
      final fresh = SpyClient(options: const MockOptions.test());
      KubeDeskClient.instance = fresh;
      await tester.runAsync(() => fresh.start(dataDir: '.'));
      fresh.setSystemPermissions(grantedPermissions);
      await pumpApp(tester, const HomePage());
      expect(find.text('Not registered'), findsOneWidget);
      expect(find.text('Connect to a server to get an ID for this device.'), findsOneWidget);
    });

    testWidgets('one-time password: hidden, shown, refreshed and copied', (tester) async {
      final env = await createEnv(tester);
      final copied = captureClipboard(tester);
      await pumpApp(tester, const HomePage());

      final otp = env.client.oneTimePassword;
      expect(find.text('••••••'), findsOneWidget);
      expect(find.text(otp), findsNothing);

      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(find.text(otp), findsOneWidget);
      expect(find.byTooltip('Hide password'), findsOneWidget);

      await tester.tap(find.byTooltip('Copy password'));
      await tester.pump();
      expect(copied.single, otp);
      expect(find.text('Password copied'), findsOneWidget);

      await tester.tap(find.byTooltip('Generate a new password'));
      await tester.pump(const Duration(milliseconds: 500));
      final fresh = env.client.oneTimePassword;
      expect(fresh, isNot(otp));
      expect(find.text(fresh), findsOneWidget);

      await tester.tap(find.byTooltip('Hide password'));
      await tester.pump();
      expect(find.text('••••••'), findsOneWidget);
    });

    testWidgets('the fixed password row reflects whether one is set', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      expect(find.text('Not set'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Set up'), findsOneWidget);

      await env.client.setFixedPassword('secret-1');
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, const HomePage());
      expect(find.text('Set'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Change'), findsOneWidget);
    });

    testWidgets('missing system permissions raise a banner that goes away', (tester) async {
      final env = await createEnv(tester, permissionsMissing: true);
      await pumpApp(tester, const HomePage());
      await tester.pump();
      expect(find.text('Permissions needed'), findsOneWidget);
      expect(find.text('Grant permissions'), findsOneWidget);

      env.client.setSystemPermissions(grantedPermissions);
      await tester.pump();
      expect(find.text('Permissions needed'), findsNothing);
    });
  });

  group('recent connections', () {
    testWidgets('lists the entries; a click fills the ID, a double click connects', (
      tester,
    ) async {
      final env = await createEnv(tester);
      // Tall enough for the recent entries below the account card.
      await pumpApp(tester, const HomePage(), size: const Size(1100, 1200));
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('Mac mini (living room)'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget);

      await tester.tap(find.text('Office PC'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.widget<TextField>(idField()).controller!.text, 'office-pc');
      expect(env.client.requests, isEmpty);

      await tester.tap(find.text('Mac mini (living room)'));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('Mac mini (living room)'));
      await settle(tester);
      expect(env.client.requests.single.peerId, 'mac-mini');
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('hovering shows Connect, the menu offers view only and removal', (tester) async {
      final env = await createEnv(tester);
      // Tall enough for every entry below the account and network devices cards.
      await pumpApp(tester, const HomePage(), size: const Size(1100, 1400));

      await hover(tester, find.text('Office PC'));
      await tester.tap(find.widgetWithText(TextButton, 'Connect').first);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
      expect(env.client.requests.single.viewOnly, isFalse);

      // Back on the home tab (the new tab is active, the page is still alive).
      await hover(tester, find.text('Build box'));
      await tester.tap(find.byTooltip('More actions').at(2));
      await settleMenu(tester);
      await tester.tap(find.text('Connect (view only)'));
      await settle(tester);
      expect(env.client.requests.last.peerId, 'build-box');
      expect(env.client.requests.last.viewOnly, isTrue);

      await hover(tester, find.text('Front desk PC'));
      await tester.tap(find.byTooltip('More actions').last);
      await settleMenu(tester);
      await tester.tap(find.text('Remove from list'));
      await settleMenu(tester);
      expect(find.text('Front desk PC'), findsNothing);
      expect(
        env.client.currentRecentConnections.where((r) => r.peerId == 'front-desk'),
        isEmpty,
      );
    });

    testWidgets('Enter on a focused row connects, Space fills the ID', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      Focus.of(tester.element(find.text('Office PC'))).requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      final text = tester.widget<TextField>(idField()).controller!.text;
      expect(text, 'office-pc');
      // Filling moves focus to the field; go back to the row for Enter.
      Focus.of(tester.element(find.text('Office PC'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(env.client.requests.single.peerId, text);
    });

    testWidgets('an empty list shows an empty state', (tester) async {
      final env = await createEnv(tester);
      for (final r in List.of(env.client.currentRecentConnections)) {
        await env.client.removeRecentConnection(r.peerId);
      }
      await pumpApp(tester, const HomePage());
      expect(find.text('No recent connections'), findsOneWidget);
    });
  });

  group('navigation', () {
    testWidgets('settings open over the home page and keep what was typed', (tester) async {
      await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await typeId(tester, 'typed-id');

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);

      HomeNavigation.openHome();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsNothing);
      expect(tester.widget<TextField>(idField()).controller!.text, 'typed-id');
    });

    testWidgets('the gear opens the settings, and Back from there is the home page', (
      tester,
    ) async {
      await createEnv(tester);
      await pumpApp(tester, const HomePage());

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      // Opened without a setting in mind: the page stays at its top.
      expect(HomeNavigation.settingsTarget.value, isNull);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(HomeNavigation.route.value, HomeRoute.home);
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.text('Connect to a remote device'), findsOneWidget);
    });

    testWidgets('without a server the first-run page shows until it is skipped', (tester) async {
      await createEnv(tester, settings: const AppSettings());
      await pumpApp(tester, const HomePage());
      expect(find.byType(OnboardingPage), findsOneWidget);
      expect(find.text('Connect to a remote device'), findsNothing);

      HomeNavigation.onboardingSkipped.value = true;
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingPage), findsNothing);
      expect(find.text('Connect to a remote device'), findsOneWidget);
      expect(find.text('No server set'), findsOneWidget);
    });
  });

  group('layout', () {
    for (final size in const [Size(940, 580), Size(1100, 680), Size(820, 700), Size(560, 700)]) {
      for (final dark in [false, true]) {
        testWidgets('fits ${size.width.toInt()}x${size.height.toInt()}'
            '${dark ? ' dark' : ''} in Chinese', (tester) async {
          final env = await createEnv(tester, permissionsMissing: true);
          await env.settings.update(
            (s) => s.copyWith(
              language: LanguageSetting.zh,
              theme: dark ? ThemeSetting.dark : ThemeSetting.light,
            ),
          );
          await pumpApp(tester, const HomePage(), size: size);
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text('连接到远程设备'), findsOneWidget);
          expect(find.text('需要系统权限'), findsOneWidget);
        });
      }
    }

    testWidgets('the mouse wheel scrolls the page and its scroll bar', (tester) async {
      await createEnv(tester, permissionsMissing: true);
      await pumpApp(tester, const HomePage(), size: const Size(940, 580));
      final view = find.byType(SingleChildScrollView).first;
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: view, matching: find.byType(Scrollable)).first,
          )
          .position;
      expect(position.maxScrollExtent, greaterThan(0));

      await tester.sendEventToBinding(
        PointerScrollEvent(position: tester.getCenter(view), scrollDelta: const Offset(0, 100)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(tester.takeException(), isNull);
      expect(position.pixels, greaterThan(0));
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('hosts the page in the real workspace tab content', (tester) async {
      final env = await createEnv(tester);
      expect(env.workspace.mainWindow.tabs.single.kind, TabKind.home);
    });
  });
}
