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
const portalUnavailable = HostPlatformSupport(
  level: HostSupportLevel.unavailable,
  reason: HostUnavailableReason.portalUnavailable,
  sessionType: 'wayland',
);

/// A Wayland session that is shared through the desktop portal.
HostPlatformSupport portal(HostConsent consent, {bool viewOnly = false}) => HostPlatformSupport(
  level: HostSupportLevel.experimental,
  sessionType: 'wayland',
  backend: HostCaptureBackend.portal,
  consent: consent,
  viewOnly: viewOnly,
);

/// A Linux desktop whose hosting support is [support]. With [service], the deb
/// package's background service is installed; it hosts the computer while it runs.
SpyClient Function(MockOptions options) linuxClient(
  HostPlatformSupport support, {
  MockLinuxServiceMaintenance? service,
}) => (options) {
  final client = SpyClient(
    options: MockOptions.test(
      platform: DevicePlatform.linux,
      initialSettings: options.initialSettings,
      hostPlatformSupport: support,
    ),
    maintenance: service,
  );
  if (service?.running ?? false) client.setHostBackend(HostBackend.service);
  return client;
};

final _experimental = find.byKey(const ValueKey('host-support-experimental'));
final _unavailable = find.byKey(const ValueKey('host-support-unavailable'));
final _howToHost = find.byKey(const ValueKey('host-support-wayland-how'));
final _consent = find.byKey(const ValueKey('host-support-consent'));
final _viewOnly = find.byKey(const ValueKey('host-support-view-only'));
final _portalInstall = find.byKey(const ValueKey('host-support-portal-install'));
final _portalX11 = find.byKey(const ValueKey('host-support-portal-x11'));
final _unattendedRow = find.byKey(const ValueKey('home-unattended-row'));
// What the note says about the service, and its absence.
const _appOnly =
    'Others can connect only while this app is open. '
    'Unattended access, the lock screen and the login screen are not supported.';
const _serviceRuns =
    'The background service starts with this computer, so others can connect '
    'even when this app is closed. Turn on unattended access in Settings.';
const _serviceStopped =
    'The background service is installed but not running. '
    'For now, others can connect only while this app is open.';
const _once =
    'The first time someone connects, the system asks you to choose the screen '
    'to share and to allow control. It won’t ask again.';
const _eachTime =
    'Every new connection makes the system ask you to confirm sharing, '
    'so someone has to be at this computer to allow it.';
const _onlyShares =
    'This computer’s desktop portal can only share the screen. '
    'Others can see it but can’t control it.';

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
      expect(find.text(_appOnly), findsOneWidget);
      // Nothing is asked of the system on X11, and nothing is only viewed.
      expect(_consent, findsNothing);
      expect(_viewOnly, findsNothing);
      // Everything for being controlled is still there.
      expect(find.text('YOUR ID'), findsOneWidget);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
      expect(find.text('Device fingerprint'), findsOneWidget);
      expect(_unavailable, findsNothing);
      // The device is shown as the Linux computer it is.
      expect(find.text('Linux'), findsOneWidget);
      expect(find.byIcon(Icons.terminal_rounded), findsOneWidget);
      // Without the background service there is no unattended access to offer.
      expect(_unattendedRow, findsNothing);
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

  group('with the background service of the deb package', () {
    testWidgets('says it starts with the computer and offers unattended access', (tester) async {
      await createEnv(
        tester,
        createClient: linuxClient(experimental, service: MockLinuxServiceMaintenance()),
      );
      await _pumpCard(tester);

      expect(_experimental, findsOneWidget);
      expect(find.text('Experimental'), findsOneWidget);
      expect(find.text(_serviceRuns), findsOneWidget);
      expect(find.text(_appOnly), findsNothing);
      // The line about the Windows service, with its administrator windows, is not for Linux.
      expect(find.byKey(const ValueKey('device-card-service-note')), findsNothing);
      expect(find.textContaining('administrator windows'), findsNothing);
      // The ID and the passwords stay, and unattended access is on the card now.
      expect(find.text('YOUR ID'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
      expect(_unattendedRow, findsOneWidget);
      expect(find.text('Unattended access'), findsOneWidget);
    });

    testWidgets('says so when the service is installed but not running', (tester) async {
      await createEnv(
        tester,
        createClient: linuxClient(
          experimental,
          service: MockLinuxServiceMaintenance(running: false),
        ),
      );
      await _pumpCard(tester);

      expect(find.text(_serviceStopped), findsOneWidget);
      expect(find.text(_serviceRuns), findsNothing);
      expect(find.text(_appOnly), findsNothing);
      // The row is there; its setup guide says the service has to be started first.
      expect(_unattendedRow, findsOneWidget);
    });

    testWidgets('follows the service when it starts and stops', (tester) async {
      final env = await createEnv(
        tester,
        createClient: linuxClient(
          experimental,
          service: MockLinuxServiceMaintenance(running: false),
        ),
      );
      await _pumpCard(tester);
      expect(find.text(_serviceStopped), findsOneWidget);

      env.client.setHostBackend(HostBackend.service);
      await tester.pump();
      await tester.pump();
      expect(find.text(_serviceRuns), findsOneWidget);

      env.client.setHostBackend(HostBackend.app);
      await tester.pump();
      await tester.pump();
      expect(find.text(_serviceStopped), findsOneWidget);
    });

    testWidgets('reads in Chinese and in the dark', (tester) async {
      final env = await createEnv(
        tester,
        createClient: linuxClient(experimental, service: MockLinuxServiceMaintenance()),
      );
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      await _pumpCard(tester, size: const Size(380, 1100));

      expect(find.text('后台服务随系统启动，App 关着也能被连接。无人值守在设置里开启。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('has no service on a computer that has none', (tester) async {
      await createEnv(tester, createClient: linuxClient(experimental));
      await _pumpCard(tester);
      expect(find.text(_serviceRuns), findsNothing);
      expect(find.text(_serviceStopped), findsNothing);
    });
  });

  group('where the service lets only administrators change its settings', () {
    testWidgets('leaves out what this sign-in cannot do, and says why', (tester) async {
      await createEnv(
        tester,
        createClient: linuxClient(
          experimental,
          service: MockLinuxServiceMaintenance(readOnly: true),
        ),
      );
      await _pumpCard(tester);
      await tester.pump();

      // The passwords stay readable; making a new one or setting the fixed one is not possible.
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
      expect(find.byTooltip('Generate a new password'), findsNothing);
      expect(find.byTooltip('Copy password'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
      expect(find.text('Not set Only an administrator can change this.'), findsOneWidget);
      expect(find.text('Set up'), findsNothing);
    });

    testWidgets('an administrator keeps both', (tester) async {
      await createEnv(
        tester,
        createClient: linuxClient(experimental, service: MockLinuxServiceMaintenance()),
      );
      await _pumpCard(tester);
      await tester.pump();

      expect(find.byTooltip('Generate a new password'), findsOneWidget);
      expect(find.text('Set up'), findsOneWidget);
      expect(find.textContaining('Only an administrator'), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      final env = await createEnv(
        tester,
        createClient: linuxClient(
          experimental,
          service: MockLinuxServiceMaintenance(readOnly: true),
        ),
      );
      await setLanguage(tester, env, LanguageSetting.zh);
      await _pumpCard(tester);
      await tester.pump();
      expect(find.text('未设置 只有管理员可以修改。'), findsOneWidget);
    });
  });

  group('a Wayland session shared through the desktop portal', () {
    testWidgets('says what the system asks the first time, and then no more', (tester) async {
      await createEnv(tester, createClient: linuxClient(portal(HostConsent.once)));
      await _pumpCard(tester);

      expect(_experimental, findsOneWidget);
      expect(find.text('Experimental'), findsOneWidget);
      expect(find.text(_appOnly), findsOneWidget);
      expect(_consent, findsOneWidget);
      expect(find.text(_once), findsOneWidget);
      expect(find.text(_eachTime), findsNothing);
      expect(_viewOnly, findsNothing);
      // It can be controlled: the ID and the passwords are there.
      expect(_unavailable, findsNothing);
      expect(find.text('YOUR ID'), findsOneWidget);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);
    });

    testWidgets('says that every new connection asks again', (tester) async {
      await createEnv(tester, createClient: linuxClient(portal(HostConsent.eachTime)));
      await _pumpCard(tester);

      expect(find.text(_eachTime), findsOneWidget);
      expect(find.text(_once), findsNothing);
      expect(_viewOnly, findsNothing);
    });

    testWidgets('says when others can only look', (tester) async {
      await createEnv(
        tester,
        createClient: linuxClient(portal(HostConsent.eachTime, viewOnly: true)),
      );
      await _pumpCard(tester);

      expect(_viewOnly, findsOneWidget);
      expect(find.text(_onlyShares), findsOneWidget);
      expect(find.text(_eachTime), findsOneWidget);
      // Still a computer that can be connected to.
      expect(find.text('YOUR ID'), findsOneWidget);
    });

    testWidgets('puts the service and the system dialog together', (tester) async {
      await createEnv(
        tester,
        createClient: linuxClient(
          portal(HostConsent.once),
          service: MockLinuxServiceMaintenance(),
        ),
      );
      await _pumpCard(tester);

      expect(find.text(_serviceRuns), findsOneWidget);
      expect(find.text(_once), findsOneWidget);
      expect(find.text(_appOnly), findsNothing);
    });

    testWidgets('reads in Chinese and in the dark', (tester) async {
      final env = await createEnv(
        tester,
        createClient: linuxClient(portal(HostConsent.eachTime, viewOnly: true)),
      );
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      await _pumpCard(tester, size: const Size(380, 1100));

      expect(find.text('实验性'), findsOneWidget);
      expect(find.text('每次有新的连接，系统都会弹窗请你确认共享，需要有人在电脑前点允许。'), findsOneWidget);
      expect(find.text('这台电脑的桌面门户只能共享画面，对方只能看，不能操作。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('first-time wording in Chinese', (tester) async {
      final env = await createEnv(tester, createClient: linuxClient(portal(HostConsent.once)));
      await setLanguage(tester, env, LanguageSetting.zh);
      await _pumpCard(tester);
      expect(find.text('第一次被连接时，系统会弹窗让你选择共享的屏幕并允许控制，之后不再询问。'), findsOneWidget);
    });
  });

  group('a Wayland session without the screen-sharing portal', () {
    testWidgets('names the portals to install and the X11 way out', (tester) async {
      await createEnv(tester, createClient: linuxClient(portalUnavailable));
      await _pumpCard(tester);

      expect(_unavailable, findsOneWidget);
      expect(find.textContaining('be controlled for now'), findsOneWidget);
      expect(
        find.text(
          'This is a Wayland session, and the desktop portal that shares the screen is missing. '
          'You can still control other devices.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'To be controlled: install xdg-desktop-portal-gnome (GNOME) or '
          'xdg-desktop-portal-kde (KDE), then restart this app.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Or sign out and choose the X11 (Xorg) session on the login screen.'),
        findsOneWidget,
      );
      // The older advice, for a bridge that does not know the portal, is not shown.
      expect(_howToHost, findsNothing);
      expect(find.textContaining('isn’t supported yet'), findsNothing);
      expect(find.text('YOUR ID'), findsNothing);
      expect(find.text('ONE-TIME PASSWORD'), findsNothing);
      expect(_experimental, findsNothing);
      expect(_unattendedRow, findsNothing);
    });

    testWidgets('reads in Chinese and in the dark', (tester) async {
      final env = await createEnv(tester, createClient: linuxClient(portalUnavailable));
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      await _pumpCard(tester, size: const Size(380, 1100));

      expect(find.text('当前是 Wayland 会话，缺少共享屏幕所需的桌面门户。仍然可以控制其他设备。'), findsOneWidget);
      expect(_portalInstall, findsOneWidget);
      expect(_portalX11, findsOneWidget);
      expect(find.text('也可以注销后，在登录界面选择 X11（Xorg）会话。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not take away connecting to other devices', (tester) async {
      final env = await createEnv(tester, createClient: linuxClient(portalUnavailable));
      await pumpApp(tester, const HomePage());

      await typeId(tester, 'demo');
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await settle(tester);
      expect(env.client.requests.single.peerId, 'demo');
    });
  });

  group('a Wayland session, where this computer cannot be controlled (an older bridge)', () {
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
