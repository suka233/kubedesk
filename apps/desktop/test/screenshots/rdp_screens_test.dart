// Renders reference images of Remote Desktop on the desktop: the entry in the menu of a device
// and of a session, the dialogs before and instead of it, and the rows of the home page. Only
// runs when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_open.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_tunnels.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/desktop_process.dart';

import '../features/home/_harness.dart';
import '../features/session/_harness.dart' show FakeRemoteSession, openToolbarMore;
import '_shot_support.dart';

const _devices = [
  AccountDevice(
    id: 'office-pc',
    name: 'Office PC',
    platform: 'windows',
    online: true,
    ownerId: 'user-1',
  ),
  AccountDevice(
    id: 'mac-mini',
    name: 'Mac mini',
    platform: 'macos',
    online: true,
    ownerId: 'user-1',
  ),
  AccountDevice(
    id: 'front-desk',
    name: 'Front desk PC',
    platform: 'windows',
    online: true,
    ownerId: 'user-9',
  ),
];

void main() {
  setUpAll(loadShotFonts);

  // Light in Chinese, dark in English, so that both languages are seen.
  const looks = [
    ('zh-light', Brightness.light, Locale('zh')),
    ('en-dark', Brightness.dark, Locale('en')),
  ];

  Future<SpyClient> pumpHome(
    WidgetTester tester,
    Brightness brightness,
    Locale locale, {
    RemotePortStatus port = RemotePortStatus.open,
  }) async {
    final env = await createEnv(
      tester,
      createClient: (options) => SpyClient(
        options: MockOptions.test(
          initialSettings: options.initialSettings,
          initialAccount: MockAccounts.plain,
          remotePortStatus: port,
        ),
      ),
    );
    env.client.mockAccountDevices = _devices;
    // Tall enough for the device list to show without scrolling.
    shotSize(tester, const Size(1100, 1000));
    await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return env.client;
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('device-more-office-pc')));
    await settleMenu(tester);
  }

  void shot(String name, WidgetTesterCallback body) => testWidgets(
    name,
    body,
    skip: !canShoot,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final (look, brightness, locale) in looks) {
    shot('menu and first use $look', (tester) async {
      desktopProcess = (_, _) async => ProcessResult(1, 0, '', '');
      addTearDown(() => desktopProcess = Process.run);
      await pumpHome(tester, brightness, locale);
      await openMenu(tester);
      await saveShot(tester, 'device-menu-$look');
      await tester.tap(find.byType(RdpMenuItem));
      await settle(tester);
      await saveShot(tester, 'first-use-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final status in [
      RemotePortStatus.refused,
      RemotePortStatus.denied,
      RemotePortStatus.loginBound,
    ]) {
      shot('${status.name} $look', (tester) async {
        desktopProcess = (_, _) async => ProcessResult(1, 0, '', '');
        addTearDown(() => desktopProcess = Process.run);
        await pumpHome(tester, brightness, locale, port: status);
        await SettingsController.instance.update((s) => s.copyWith(remoteDesktopExplained: true));
        await openMenu(tester);
        await tester.tap(find.byType(RdpMenuItem));
        await settle(tester);
        await saveShot(tester, 'failure-${status.name}-$look');
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    shot('no client $look', (tester) async {
      desktopProcess = (_, _) async => ProcessResult(1, 1, '', '');
      addTearDown(() => desktopProcess = Process.run);
      await pumpHome(tester, brightness, locale);
      await openMenu(tester);
      await tester.tap(find.byType(RdpMenuItem));
      await settle(tester);
      await saveShot(tester, 'no-client-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    shot('home rows $look', (tester) async {
      final client = await pumpHome(tester, brightness, locale);
      for (final (id, name, prepare) in <(String, String, void Function(MockRemoteSession))>[
        ('office-pc', 'Office PC', (s) => s.mockForwards.single.simulateConnections(1)),
        ('front-desk', 'Front desk PC', (_) {}),
        ('lab-pc', 'Lab PC', (s) => s.simulateLinkReconnecting()),
        ('old-pc', 'Old PC', (s) => s.simulateRemoteDisconnect()),
      ]) {
        final session =
            (await tester.runAsync(
                  () => client.connect(ConnectRequest(peerId: id, tunnelOnly: true)),
                ))!
                as MockRemoteSession;
        final forward = await session.openPortForward(remoteHost: '127.0.0.1', remotePort: 3389);
        RdpTunnels.instance.add(peerId: id, name: name, session: session, forward: forward);
        prepare(session);
      }
      await settle(tester);
      await saveShot(tester, 'home-rows-$look');
      for (final tunnel in RdpTunnels.instance.all) {
        unawaited(tunnel.close());
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    shot('session menu without port forwarding $look', (tester) async {
      shotSize(tester, const Size(1000, 720));
      final session = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'session-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.windows,
      );
      addTearDown(session.close);
      await tester.pumpWidget(
        shotApp(
          SessionPage(session: session),
          brightness: brightness,
          locale: locale,
        ),
      );
      session.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.tunnel),
      );
      await tester.pump();
      await openToolbarMore(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(RdpMenuItem)));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 300));
      await saveShot(tester, 'session-menu-denied-$look');
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    shot('session menu $look', (tester) async {
      shotSize(tester, const Size(1000, 720));
      await tester.pumpWidget(
        shotApp(
          SessionPage(session: FakeRemoteSession()),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      await openToolbarMore(tester);
      await saveShot(tester, 'session-menu-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
