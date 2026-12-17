// Renders reference images of keyboard and mouse sharing on the desktop: the card of the Nearby
// devices page when it is off, idle with three devices, while a screen is dragged and after it
// snapped, with the keyboard and mouse handed over and received, with each missing permission,
// while a password is typed, after each kind of error, with the settings open and in a narrow
// window; the window that asks about an invitation; and what tells where the keyboard and mouse
// are. It only runs when KD_SHOT_DIR names a folder to write them to, and needs a system font
// with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_feature_card.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_hub.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_indicator.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_invite_page.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';

import '../features/nearby/kvm/_kvm_fakes.dart';
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('dark-en', Brightness.dark, Locale('en')),
];

/// The two looks that the pictures of the odd sizes are drawn in.
final _fewer = [_looks.first, _looks.last];

const _wide = Size(1180, 1200);
const _narrow = Size(560, 1500);

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 400));
  await saveShot(tester, 'desktop-kvm-$name');
}

void main() {
  setUpAll(loadShotFonts);

  for (final (look, brightness, locale) in _looks) {
    /// The card of keyboard and mouse sharing, with [state] behind it.
    Future<KvmEnv> pumpCard(
      WidgetTester tester, {
      KvmState Function(String localId)? state,
      List<KvmCandidate>? candidates,
      Size size = _wide,
      bool settingsOpen = false,
    }) async {
      final env = await KvmEnv.create(
        tester,
        state: state,
        candidates: candidates ?? _candidates,
      );
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: KvmFeatureCard(settingsOpen: settingsOpen),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flushKvm(tester);
      return env;
    }

    testWidgets('off ($look)', (tester) async {
      await pumpCard(
        tester,
        state: (id) => kvmState(enabled: false, members: [threeDevices(id).first]),
        size: const Size(1180, 520),
      );
      await _shot(tester, 'off-$look');
    }, skip: !canShoot);

    testWidgets('idle with three devices ($look)', (tester) async {
      await pumpCard(tester);
      await _shot(tester, 'idle-$look');
    }, skip: !canShoot);

    Finder tile(String device, [String display = '1']) =>
        find.byKey(ValueKey('kvm-screen-$device-$display'));

    testWidgets('a screen dragged and let go ($look)', (tester) async {
      final env = await pumpCard(tester);
      final mac = tester.getRect(tile(env.localId));
      final linux = tester.getRect(tile('studio-linux'));
      final gesture = await tester.startGesture(linux.center);
      await gesture.moveBy(const Offset(10, 10));
      await tester.pump();
      await gesture.moveTo(Offset(mac.center.dx - 40, mac.bottom + linux.height / 2 + 30));
      await tester.pump();
      await _shot(tester, 'drag-$look');
      await gesture.up();
      await flushKvm(tester);
      await _shot(tester, 'snapped-$look');
    }, skip: !canShoot);

    testWidgets('handed over ($look)', (tester) async {
      final env = await pumpCard(tester);
      env.fake.update(role: KvmRole.sending, peerId: 'studio-pc');
      await flushKvm(tester);
      await _shot(tester, 'handed-$look');
    }, skip: !canShoot);

    testWidgets('receiving ($look)', (tester) async {
      final env = await pumpCard(tester);
      env.fake.update(role: KvmRole.receiving, peerId: 'studio-linux');
      await flushKvm(tester);
      await _shot(tester, 'received-$look');
    }, skip: !canShoot);

    for (final (name, permission) in [
      ('accessibility', KvmPermission.needAccessibility),
      ('input-monitoring', KvmPermission.needInputMonitoring),
      ('both', KvmPermission.needBoth),
    ]) {
      testWidgets('permission $name ($look)', (tester) async {
        await pumpCard(
          tester,
          state: (id) => kvmState(members: threeDevices(id), permission: permission),
          size: const Size(1180, 760),
        );
        await _shot(tester, 'permission-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('a password is being typed ($look)', (tester) async {
      await pumpCard(
        tester,
        state: (id) => kvmState(members: threeDevices(id), secureInputActive: true),
        size: const Size(1180, 760),
      );
      await _shot(tester, 'secure-input-$look');
    }, skip: !canShoot);

    testWidgets('errors ($look)', (tester) async {
      var round = 0;
      for (final (name, code) in [
        ('needs-direct', KdErrorCode.kvmNeedsDirect),
        ('permission', KdErrorCode.kvmPermissionMissing),
        ('rejected', KdErrorCode.kvmRejected),
        ('unsupported', KdErrorCode.kvmUnsupported),
        ('policy', KdErrorCode.kvmPolicyDenied),
        ('group-full', KdErrorCode.kvmGroupFull),
        ('unknown', 'x'),
      ]) {
        final env = await pumpCard(
          tester,
          state: (id) => kvmState(
            members: [
              threeDevices(id).first,
              kvmMember(
                'relay',
                'Relay Box',
                'linux',
                direct: false,
                screens: [('1', 1920, 1080, 2560, 0)],
              ),
            ],
          ),
          size: const Size(1180, 760),
        );
        env.fake.failures['switchTo'] = KdError(code);
        await tester.tap(find.byKey(const ValueKey('kvm-hand-relay')));
        await flushKvm(tester);
        await _shot(tester, 'error-$name-$look');
        await tester.pumpWidget(const SizedBox());
        round++;
      }
      expect(round, 7);
    }, skip: !canShoot);

    testWidgets('settings ($look)', (tester) async {
      await pumpCard(tester, settingsOpen: true, size: const Size(1180, 1750));
      await _shot(tester, 'settings-$look');
    }, skip: !canShoot);

    testWidgets('the invitation ($look)', (tester) async {
      await KvmEnv.create(tester);
      shotSize(tester, const Size(440, 640));
      final request = KvmIncomingRequest(
        KvmInvite(
          fromId: 'guest-laptop',
          fromName: 'Guest Laptop',
          platform: 'windows',
          accept: () async {},
          reject: () async {},
        ),
        fingerprint: 'AAAA-BBBB-CCCC-DDDD-EEEE',
        sas: '426187',
        expiresAt: DateTime.now().add(const Duration(seconds: 35)),
        closed: Completer<void>().future,
      );
      await tester.pumpWidget(
        shotApp(
          KvmInvitePage(
            request: request,
            incoming: request,
            onClose: () {},
            now: () => request.expiresAt.subtract(const Duration(seconds: 28)),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      await _shot(tester, 'invite-$look');
      await tester.pumpWidget(const SizedBox());
    }, skip: !canShoot);

    testWidgets('the bar in the windows ($look)', (tester) async {
      final env = await KvmEnv.create(tester);
      env.fake.update(role: KvmRole.receiving, peerId: 'studio-linux');
      shotSize(tester, const Size(1000, 140));
      await tester.pumpWidget(
        shotApp(
          const Align(alignment: Alignment.topCenter, child: HostBanner()),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flushKvm(tester);
      await _shot(tester, 'bar-$look');
    }, skip: !canShoot);

    testWidgets('the small windows ($look)', (tester) async {
      final env = await KvmEnv.create(tester);
      Future<void> notice(String name, Widget child, double height) async {
        shotSize(tester, Size(460, height));
        await tester.pumpWidget(shotApp(child, brightness: brightness, locale: locale));
        await tester.pump();
        await _shot(tester, name);
      }

      env.fake.update(role: KvmRole.sending, peerId: 'studio-pc');
      await notice('handover-$look', KvmHandoverNotice(hub: KvmHub.of(env.fake)), 104);
      env.fake.update(role: KvmRole.receiving, peerId: 'studio-linux');
      await notice('receiving-$look', KvmReceivingNotice(hub: KvmHub.of(env.fake)), 120);
    }, skip: !canShoot);

    testWidgets('the whole page ($look)', (tester) async {
      await KvmEnv.create(tester, candidates: _candidates);
      shotSize(tester, const Size(1180, 1900));
      await tester.pumpWidget(
        shotApp(
          NearbyPage(onBack: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flushKvm(tester);
      await _shot(tester, 'page-$look');
    }, skip: !canShoot);
  }

  for (final (look, brightness, locale) in _fewer) {
    Future<KvmEnv> pumpCard(
      WidgetTester tester, {
      KvmState Function(String localId)? state,
      Size size = _narrow,
      bool settingsOpen = false,
    }) async {
      final env = await KvmEnv.create(tester, state: state, candidates: _candidates);
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: KvmFeatureCard(settingsOpen: settingsOpen),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await flushKvm(tester);
      return env;
    }

    testWidgets('a narrow window ($look)', (tester) async {
      await pumpCard(tester);
      await _shot(tester, 'narrow-$look');
    }, skip: !canShoot);

    testWidgets('a narrow window with four devices and the settings open ($look)', (tester) async {
      await pumpCard(
        tester,
        settingsOpen: true,
        size: const Size(560, 2300),
        state: (id) => kvmState(
          members: [
            ...threeDevices(id),
            kvmMember('fourth', 'Fourth', 'windows', screens: [('1', 1366, 768, 0, 1440)]),
          ],
        ),
      );
      await _shot(tester, 'narrow-four-$look');
    }, skip: !canShoot);

    testWidgets('recording the shortcut ($look)', (tester) async {
      await pumpCard(tester, settingsOpen: true, size: const Size(900, 1900));
      await tester.ensureVisible(find.byKey(const ValueKey('kvm-hotkey-record')));
      await tester.tap(find.byKey(const ValueKey('kvm-hotkey-record')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.pump();
      await _shot(tester, 'settings-recording-$look');
    }, skip: !canShoot);

    testWidgets('a layout that was refused ($look)', (tester) async {
      final env = await pumpCard(
        tester,
        size: const Size(900, 1500),
        state: (id) => kvmState(
          members: [
            kvmMember(id, 'Studio Mac', 'macos', screens: [('1', 2560, 1440, 0, 0)]),
            kvmMember('other', 'Other', 'windows', screens: [('1', 1920, 1080, 2560, 0)]),
            kvmMember('third', 'Third', 'linux', screens: [('1', 1920, 1080, 4480, 0)]),
          ],
        ),
      );
      final other = tester.getRect(find.byKey(const ValueKey('kvm-screen-other-1')));
      final third = tester.getRect(find.byKey(const ValueKey('kvm-screen-third-1')));
      final gesture = await tester.startGesture(other.center);
      await gesture.moveBy(const Offset(10, 10));
      await tester.pump();
      await gesture.moveTo(Offset(third.center.dx, third.bottom + other.height / 2 + 14));
      await gesture.up();
      await flushKvm(tester);
      expect(env.fake.calls, isEmpty);
      await _shot(tester, 'layout-refused-$look');
    }, skip: !canShoot);
  }
}

const _candidates = [
  KvmCandidate(deviceId: 'side-desk', name: 'Side Desk', platform: 'macos', sameAccount: true),
  KvmCandidate(
    deviceId: 'guest-laptop',
    name: 'Guest Laptop',
    platform: 'windows',
    sameAccount: false,
  ),
];
