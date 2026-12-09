import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '_harness.dart';

const experimental = HostPlatformSupport(
  level: HostSupportLevel.experimental,
  sessionType: 'x11',
);
const wayland = HostPlatformSupport(
  level: HostSupportLevel.unavailable,
  reason: HostUnavailableReason.waylandSession,
  sessionType: 'wayland',
);
const noDisplay = HostPlatformSupport(
  level: HostSupportLevel.unavailable,
  reason: HostUnavailableReason.noDisplay,
);

/// A Linux desktop whose hosting support is [support].
SpyClient Function(MockOptions options) linuxClient(HostPlatformSupport support) =>
    (options) => SpyClient(
      options: MockOptions.test(
        platform: DevicePlatform.linux,
        initialSettings: options.initialSettings,
        hostPlatformSupport: support,
      ),
    );

final _experimental = find.byKey(const ValueKey('host-support-experimental'));
final _unavailable = find.byKey(const ValueKey('host-support-unavailable'));
final _howToHost = find.byKey(const ValueKey('host-support-wayland-how'));

Future<void> _pumpCard(WidgetTester tester, {Size size = const Size(460, 1100)}) async {
  await pumpApp(tester, const SingleChildScrollView(child: DeviceCard()), size: size);
  await tester.pump();
  await tester.pump();
}

void main() {
  group('an X11 session, where hosting is experimental', () {
    testWidgets('keeps the ID and the password, and says what is limited', (tester) async {
      await createEnv(tester, createClient: linuxClient(experimental));
      await _pumpCard(tester);

      expect(_experimental, findsOneWidget);
      expect(find.text('Experimental'), findsOneWidget);
      expect(
        find.text(
          'Others can connect only while this app is open. '
          'Unattended access, the lock screen and the login screen are not supported.',
        ),
        findsOneWidget,
      );
      // Everything for being controlled is still there.
      expect(find.text('YOUR ID'), findsOneWidget);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
      expect(find.text('Device fingerprint'), findsOneWidget);
      expect(_unavailable, findsNothing);
      // The device is shown as the Linux computer it is.
      expect(find.text('Linux'), findsOneWidget);
      expect(find.byIcon(Icons.terminal_rounded), findsOneWidget);
      // Unattended access does not exist on Linux, so nothing offers it.
      expect(find.byKey(const ValueKey('home-unattended-row')), findsNothing);
      expect(find.text('Unattended access'), findsNothing);
    });

    testWidgets('reads in Chinese and in the dark', (tester) async {
      final env = await createEnv(tester, createClient: linuxClient(experimental));
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      await _pumpCard(tester, size: const Size(380, 1100));

      expect(find.text('实验性'), findsOneWidget);
      expect(find.text('只有 App 开着时才能被连接。不支持无人值守，也不能操作锁屏和登录界面。'), findsOneWidget);
    });
  });

  group('a Wayland session, where this computer cannot be controlled', () {
    testWidgets('puts a reason and the way out where the ID and password were', (tester) async {
      await createEnv(tester, createClient: linuxClient(wayland));
      await _pumpCard(tester);

      expect(_unavailable, findsOneWidget);
      expect(find.textContaining('be controlled for now'), findsOneWidget);
      expect(find.textContaining('This is a Wayland session.'), findsOneWidget);
      expect(find.textContaining('You can still control other devices.'), findsOneWidget);
      expect(
        find.text(
          'To be controlled: sign out, then choose the X11 (Xorg) session on the login screen.',
        ),
        findsOneWidget,
      );
      // Nothing that lets somebody connect to this computer.
      expect(find.text('YOUR ID'), findsNothing);
      expect(find.text('ONE-TIME PASSWORD'), findsNothing);
      expect(find.text('Fixed password'), findsNothing);
      expect(find.text('Invite a guest'), findsNothing);
      expect(find.text('Device fingerprint'), findsNothing);
      expect(find.byKey(const ValueKey('home-unattended-row')), findsNothing);
      expect(_experimental, findsNothing);
      // The computer itself is still named and can be renamed.
      expect(find.text('Linux'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-rename-device')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-server-status')), findsOneWidget);
    });

    testWidgets('reads in Chinese and in the dark', (tester) async {
      final env = await createEnv(tester, createClient: linuxClient(wayland));
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      await _pumpCard(tester, size: const Size(380, 1100));

      expect(find.text('这台电脑暂时不能被远程控制'), findsOneWidget);
      expect(find.textContaining('当前是 Wayland 会话'), findsOneWidget);
      expect(find.text('想被控制：注销后，在登录界面选择 X11（Xorg）会话。'), findsOneWidget);
      expect(find.text('设备指纹'), findsNothing);
    });

    testWidgets('does not take away connecting to other devices', (tester) async {
      final env = await createEnv(tester, createClient: linuxClient(wayland));
      await pumpApp(tester, const HomePage());

      expect(_unavailable, findsOneWidget);
      await typeId(tester, 'demo');
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await settle(tester);
      expect(env.client.requests.single.peerId, 'demo');
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });
  });

  group('no display, where this computer cannot be controlled either', () {
    testWidgets('says briefly that no display was found', (tester) async {
      await createEnv(tester, createClient: linuxClient(noDisplay));
      await _pumpCard(tester);

      expect(_unavailable, findsOneWidget);
      expect(find.textContaining('be controlled for now'), findsOneWidget);
      expect(
        find.text('No display was found. You can still control other devices.'),
        findsOneWidget,
      );
      // The Wayland advice does not fit here.
      expect(_howToHost, findsNothing);
      expect(find.textContaining('Wayland'), findsNothing);
      expect(find.text('YOUR ID'), findsNothing);
      expect(find.text('ONE-TIME PASSWORD'), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      final env = await createEnv(tester, createClient: linuxClient(noDisplay));
      await setLanguage(tester, env, LanguageSetting.zh);
      await _pumpCard(tester);
      expect(find.text('没有找到显示器。仍然可以控制其他设备。'), findsOneWidget);
    });
  });

  group('the desktops that can be controlled in full', () {
    for (final platform in [DevicePlatform.macos, DevicePlatform.windows]) {
      testWidgets('show no note on ${platform.name}', (tester) async {
        await createEnv(
          tester,
          createClient: (options) => SpyClient(
            options: MockOptions.test(platform: platform, initialSettings: options.initialSettings),
          ),
        );
        await _pumpCard(tester);

        expect(_experimental, findsNothing);
        expect(_unavailable, findsNothing);
        expect(find.text('YOUR ID'), findsOneWidget);
        expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
        expect(find.text('Device fingerprint'), findsOneWidget);
        expect(find.text('Unattended access'), findsOneWidget);
      });
    }
  });
}
