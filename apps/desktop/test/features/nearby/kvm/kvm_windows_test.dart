import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_feature_card.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_hub.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_indicator.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_invite_page.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_texts.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '_kvm_fakes.dart';

KvmIncomingRequest _request({
  List<String>? log,
  DateTime? expires,
  Future<void>? closed,
  Object? approvalError,
}) => KvmIncomingRequest(
  KvmInvite(
    fromId: 'guest-laptop',
    fromName: 'Guest Laptop',
    platform: 'windows',
    accept: () async {
      log?.add('accept');
      if (approvalError != null) throw approvalError;
    },
    reject: () async => log?.add('reject'),
  ),
  fingerprint: 'AAAA-BBBB-CCCC-DDDD-EEEE',
  sas: '426187',
  expiresAt: expires ?? DateTime.now().add(const Duration(seconds: 35)),
  closed: closed ?? Future<void>.value(),
);

void main() {
  group('the invitation', () {
    Future<void> pump(
      WidgetTester tester,
      KvmIncomingRequest request, {
      VoidCallback? onClose,
      DateTime Function()? now,
    }) async {
      await KvmEnv.create(tester);
      await pumpKvm(
        tester,
        SizedBox(
          height: 700,
          child: KvmInvitePage(
            request: request,
            incoming: request,
            onClose: onClose ?? () {},
            now: now ?? DateTime.now,
          ),
        ),
        size: const Size(440, 760),
      );
    }

    testWidgets('says plainly what agreeing means, and who asks', (tester) async {
      await pump(tester, _request());
      expect(find.text('Guest Laptop invites you to share keyboard and mouse'), findsOneWidget);
      expect(
        find.textContaining('can take over your keyboard and mouse when its pointer reaches'),
        findsOneWidget,
      );
      expect(
        find.textContaining('your keyboard and mouse can control it the same way'),
        findsOneWidget,
      );
      expect(find.text('guest-laptop'), findsOneWidget);
      expect(find.textContaining('AAAA'), findsOneWidget);
      expect(find.text('Windows'), findsOneWidget);
      // There is no safety code to compare: the other side cannot show one.
      expect(find.text('426187'), findsNothing);
      expect(find.text('Security code'), findsNothing);
    });

    testWidgets('Agree lets the device in and closes the window', (tester) async {
      final log = <String>[];
      var closed = 0;
      await pump(tester, _request(log: log), onClose: () => closed++);
      await tester.tap(find.byKey(const ValueKey('kvm-invite-allow')));
      await tester.pump();
      await tester.pump();
      expect(log, ['accept']);
      expect(closed, 1);
    });

    testWidgets('Decline refuses it', (tester) async {
      final log = <String>[];
      await pump(tester, _request(log: log));
      await tester.tap(find.byKey(const ValueKey('kvm-invite-reject')));
      await tester.pump();
      await tester.pump();
      expect(log, ['reject']);
    });

    testWidgets('a failed approval appears on the sharing card', (tester) async {
      final request = _request(approvalError: const KdError(KdErrorCode.kvmDesktopUnavailable));
      var closed = 0;
      await pump(tester, request, onClose: () => closed++);
      await tester.tap(find.byKey(const ValueKey('kvm-invite-allow')));
      await flushKvm(tester);
      expect(closed, 1);
      await pumpKvm(tester, const KvmFeatureCard());
      await flushKvm(tester);
      expect(find.text('The desktop is unavailable'), findsOneWidget);
      expect(find.textContaining('Unlock the computer'), findsOneWidget);
    });

    testWidgets('Esc declines, and so does running out of time', (tester) async {
      final log = <String>[];
      await pump(tester, _request(log: log));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();
      expect(log, ['reject']);

      final late = <String>[];
      var clock = DateTime.now();
      await tester.pumpWidget(const SizedBox());
      await pump(
        tester,
        _request(log: late, expires: clock.add(const Duration(seconds: 3))),
        now: () => clock,
      );
      expect(find.text('Auto-rejects in 3 s'), findsOneWidget);
      clock = clock.add(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(late, ['reject']);
    });
  });

  group('the windows of the application', () {
    testWidgets('an invitation opens its own window, and agreeing adds the device', (
      tester,
    ) async {
      final env = await MockKvmEnv.create(tester);
      final client = env.client;
      final coordinator = HostCoordinator(
        client: client,
        workspace: env.workspace,
        kvm: client.kvm,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);

      client.mockKvm.simulateIncoming();
      await tester.pump();
      await tester.pump();
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Sharing invitation');

      await pumpKvm(
        tester,
        SizedBox(height: 700, child: Builder(builder: aux.builder)),
        size: const Size(440, 760),
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('kvm-invite-allow')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(client.mockKvm.current.members.map((m) => m.deviceId), contains('guest-laptop'));
    });
  });

  group('where the keyboard and mouse are', () {
    Future<(KvmEnv, KvmIndicator)> start(
      WidgetTester tester, {
      KvmState Function(String)? state,
    }) async {
      final env = await KvmEnv.create(tester, state: state);
      final indicator = KvmIndicator(
        hub: KvmHub.of(env.fake),
        workspace: env.workspace,
        l10n: () => lookupAppLocalizations(const Locale('en')),
        topLeftFor: (_) => const Offset(300, 600),
      )..start();
      addTearDown(indicator.dispose);
      return (env, indicator);
    }

    testWidgets('nothing is shown while the keyboard and mouse stay here', (tester) async {
      final (env, indicator) = await start(tester);
      await flushKvm(tester);
      expect(indicator.mode, KvmIndicatorMode.none);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('handing them over opens a quiet window for a few seconds', (tester) async {
      final (env, indicator) = await start(tester);
      env.fake.update(role: KvmRole.sending, peerId: 'studio-pc');
      await flushKvm(tester);
      expect(indicator.mode, KvmIndicatorMode.handover);
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Keyboard and mouse sharing');
      // Without taking the keyboard from the other device's session.
      expect(env.host.calls, contains('create:${aux.viewId}:quiet'));

      await pumpKvm(
        tester,
        SizedBox(height: 400, child: Builder(builder: aux.builder)),
        size: const Size(900, 440),
      );
      expect(find.text('The keyboard and mouse are on Studio PC'), findsOneWidget);
      expect(find.text('Move the pointer back over the edge, or press'), findsOneWidget);
      // The shortcut that brings them back is the one that is set.
      expect(find.text('Esc'), findsOneWidget);
      expect(find.text('Ctrl'), findsOneWidget);

      await tester.pump(const Duration(seconds: 7));
      expect(indicator.mode, KvmIndicatorMode.none);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('it follows a shortcut that was changed', (tester) async {
      final (env, indicator) = await start(tester);
      env.fake.update(releaseHotkey: 'Alt+F12');
      env.fake.update(role: KvmRole.sending, peerId: 'studio-pc');
      await flushKvm(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpKvm(
        tester,
        SizedBox(height: 400, child: Builder(builder: aux.builder)),
        size: const Size(900, 440),
      );
      expect(find.text('F12'), findsOneWidget);
      expect(find.text('Alt'), findsOneWidget);
      expect(indicator.mode, KvmIndicatorMode.handover);
      await tester.pump(const Duration(seconds: 7));
    });

    testWidgets('while another device uses this computer it stays, until it stops', (
      tester,
    ) async {
      final (env, indicator) = await start(tester);
      env.fake.update(role: KvmRole.receiving, peerId: 'studio-linux');
      await flushKvm(tester);
      expect(indicator.mode, KvmIndicatorMode.receiving);
      final id = env.workspace.auxWindows.keys.single;
      await tester.pump(const Duration(seconds: 30));
      expect(env.workspace.auxWindows.keys, [id]);
      final window = env.host.windows.firstWhere((w) => w.viewId == id);
      expect(window.content.size, indicator.sizeFor(KvmIndicatorMode.receiving));

      env.fake.update(role: KvmRole.idle, clearPeer: true);
      await flushKvm(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('its notice names the device, and turns sharing off', (tester) async {
      final (env, indicator) = await start(tester);
      env.fake.update(role: KvmRole.receiving, peerId: 'studio-linux');
      await flushKvm(tester);
      final aux = env.workspace.auxWindows.values.single;
      await pumpKvm(
        tester,
        SizedBox(height: 400, child: Builder(builder: aux.builder)),
        size: const Size(900, 440),
      );
      expect(find.text("Studio Linux is using this computer's keyboard and mouse"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kvm-receiving-off')));
      await flushKvm(tester);
      expect(env.fake.calls, ['setEnabled:false']);
      expect(indicator.mode, KvmIndicatorMode.none);
    });

    testWidgets('the bar in the windows tells when this computer is used, and not otherwise', (
      tester,
    ) async {
      final env = await KvmEnv.create(tester);
      await pumpKvm(tester, const HostBanner(), size: const Size(900, 200));
      expect(find.byKey(const ValueKey('kvm-receiving-bar')), findsNothing);
      env.fake.update(role: KvmRole.sending, peerId: 'studio-pc');
      await flushKvm(tester);
      expect(find.byKey(const ValueKey('kvm-receiving-bar')), findsNothing);

      env.fake.update(role: KvmRole.receiving, peerId: 'studio-linux');
      await flushKvm(tester);
      expect(
        find.text(
          'Studio Linux is controlling this computer with its keyboard and mouse (sharing)',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('kvm-bar-off')));
      await flushKvm(tester);
      expect(env.fake.calls, ['setEnabled:false']);
      expect(find.byKey(const ValueKey('kvm-receiving-bar')), findsNothing);
    });

    testWidgets('a coordinator that is given sharing opens and closes the window', (
      tester,
    ) async {
      final env = await KvmEnv.create(tester);
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        kvm: env.fake,
      )..start();
      addTearDown(coordinator.dispose);
      env.fake.update(role: KvmRole.receiving, peerId: 'studio-pc');
      await flushKvm(tester);
      expect(env.workspace.auxWindows, hasLength(1));
      env.fake.update(role: KvmRole.idle, clearPeer: true);
      await flushKvm(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });
  });

  group('the texts of what failed', () {
    final l = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));

    test('every code the core gives has its own message in both languages', () {
      final titles = <String>{};
      for (final code in const [
        KdErrorCode.kvmNeedsDirect,
        KdErrorCode.kvmPermissionMissing,
        KdErrorCode.kvmAccessibilityMissing,
        KdErrorCode.kvmDesktopUnavailable,
        KdErrorCode.kvmAlreadyGrouped,
        KdErrorCode.kvmJoinUnavailable,
        KdErrorCode.kvmInviteDeclined,
        KdErrorCode.kvmRejected,
        KdErrorCode.kvmUnsupported,
        KdErrorCode.kvmPolicyDenied,
        KdErrorCode.kvmGroupFull,
        KdErrorCode.nearAppClosed,
        'something else',
      ]) {
        final english = describeKvmError(l, KdError(code));
        final chinese = describeKvmError(zh, KdError(code));
        expect(english.title, isNotEmpty);
        expect(english.body, isNotEmpty);
        expect(chinese.title, isNot(english.title));
        expect(titles.add(english.title), isTrue, reason: code);
      }
      // The one message about a computer whose app is closed, the same in casts and second screens.
      expect(
        describeKvmError(l, const KdError(KdErrorCode.nearAppClosed)).title,
        "KubeDesk isn't open on the other computer",
      );
      expect(
        describeKvmError(zh, const KdError(KdErrorCode.nearAppClosed)).title,
        '对方电脑上的 KubeDesk 没有打开',
      );
      expect(
        describeKvmError(l, const KdError(KdErrorCode.kvmNeedsDirect)).body,
        contains('relay or a proxy'),
      );
      expect(
        describeKvmError(zh, const KdError(KdErrorCode.kvmNeedsDirect)).body,
        contains('中继或代理'),
      );
      expect(zh.kvmPermInputBody, contains('这台 Mac 可以接收其他电脑的键鼠操作'));
      expect(
        describeKvmError(zh, const KdError(KdErrorCode.kvmInviteDeclined)).title,
        '邀请被拒绝或已超时',
      );
      expect(
        describeKvmError(zh, const KdError(KdErrorCode.kvmAccessibilityMissing)).title,
        '加入分组需要「辅助功能」权限',
      );
    });

    test('only a Windows computer and a Mac can swap Ctrl and Command', () {
      expect(kvmCanSwapCtrlCommand('windows', 'macos'), isTrue);
      expect(kvmCanSwapCtrlCommand('macos', 'windows'), isTrue);
      expect(kvmCanSwapCtrlCommand('macos', 'macos'), isFalse);
      expect(kvmCanSwapCtrlCommand('windows', 'linux'), isFalse);
      expect(kvmCanSwapCtrlCommand('macos', 'linux'), isFalse);
    });

    test('keys are named the way the core reads a shortcut', () {
      String? name(LogicalKeyboardKey key) => hotkeyKeyName(key);
      expect(name(LogicalKeyboardKey.escape), 'Esc');
      expect(name(LogicalKeyboardKey.space), 'Space');
      expect(name(LogicalKeyboardKey.keyK), 'K');
      expect(name(LogicalKeyboardKey.digit7), '7');
      expect(name(LogicalKeyboardKey.f12), 'F12');
      expect(name(LogicalKeyboardKey.arrowUp), 'ArrowUp');
      expect(name(LogicalKeyboardKey.enter), 'Enter');
      expect(name(LogicalKeyboardKey.comma), isNull);
      expect(name(LogicalKeyboardKey.controlLeft), isNull);
      expect(
        hotkeyFrom(
          key: LogicalKeyboardKey.keyK,
          ctrl: true,
          alt: true,
          shift: true,
          meta: true,
        ),
        'Ctrl+Alt+Shift+Cmd+K',
      );
      expect(hotkeyParts('Ctrl+Alt+Shift+Esc'), ['Ctrl', 'Alt', 'Shift', 'Esc']);
    });
  });

  group('who is who in the group', () {
    test('this computer is found by its ID, then by its name and system, then it is the first', () {
      final members = threeDevices('this-id');
      const byId = LocalDevice(
        id: 'studio-pc',
        name: 'x',
        fingerprint: '',
        platform: DevicePlatform.linux,
      );
      expect(localKvmMember(members, byId)!.deviceId, 'studio-pc');
      const byName = LocalDevice(
        name: 'Studio Linux',
        fingerprint: '',
        platform: DevicePlatform.linux,
      );
      expect(localKvmMember(members, byName)!.deviceId, 'studio-linux');
      const unknown = LocalDevice(name: 'Nobody', fingerprint: '', platform: DevicePlatform.ios);
      expect(localKvmMember(members, unknown)!.deviceId, 'this-id');
      expect(localKvmMember(const [], unknown), isNull);
    });
  });
}
