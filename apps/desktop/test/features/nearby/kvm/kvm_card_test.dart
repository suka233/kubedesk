import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_feature_card.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_settings_opener.dart';

import '_kvm_fakes.dart';

const _side = KvmCandidate(
  deviceId: 'side-desk',
  name: 'Side Desk',
  platform: 'macos',
  sameAccount: true,
);
const _guest = KvmCandidate(
  deviceId: 'guest-laptop',
  name: 'Guest Laptop',
  platform: 'windows',
  sameAccount: false,
);

Future<KvmEnv> _pump(
  WidgetTester tester, {
  KvmState Function(String localId)? state,
  List<KvmCandidate> candidates = const [_side, _guest],
  bool settingsOpen = false,
  Size size = const Size(1100, 1400),
}) async {
  final env = await KvmEnv.create(tester, state: state, candidates: candidates);
  await pumpKvm(tester, KvmFeatureCard(settingsOpen: settingsOpen), size: size);
  return env;
}

/// Taps the widget with [key], scrolling it into view first.
Future<void> _tap(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}

void main() {
  group('the main switch', () {
    testWidgets('off, it says what that means and shows nothing else', (tester) async {
      await _pump(
        tester,
        state: (id) => kvmState(enabled: false, members: [threeDevices(id).first]),
      );
      expect(find.byKey(const ValueKey('kvm-off-note')), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-status')), findsNothing);
      expect(find.byKey(const ValueKey('kvm-member-${'studio-pc'}')), findsNothing);
      expect(tester.widget<Switch>(find.byKey(const ValueKey('kvm-master-switch'))).value, isFalse);
    });

    testWidgets('turning it on asks the core and then shows the group', (tester) async {
      final env = await _pump(
        tester,
        state: (id) => kvmState(enabled: false, members: threeDevices(id)),
      );
      await tester.tap(find.byKey(const ValueKey('kvm-master-switch')));
      await flushKvm(tester);
      expect(env.fake.calls, ['setEnabled:true']);
      expect(find.byKey(const ValueKey('kvm-status')), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-off-note')), findsNothing);
    });

    testWidgets('a refusal by policy is told where it happened', (tester) async {
      final env = await _pump(
        tester,
        state: (id) => kvmState(enabled: false, members: [threeDevices(id).first]),
      );
      env.fake.failures['setEnabled'] = const KdError(KdErrorCode.kvmPolicyDenied);
      await tester.tap(find.byKey(const ValueKey('kvm-master-switch')));
      await flushKvm(tester);
      expect(find.byKey(const ValueKey('kvm-error')), findsOneWidget);
      expect(find.text('Turned off by policy'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await flushKvm(tester);
      expect(find.byKey(const ValueKey('kvm-error')), findsNothing);
    });

    testWidgets('a remote desktop session shows why the sharing switch stays off', (tester) async {
      final env = await _pump(
        tester,
        state: (id) => kvmState(enabled: false, members: [threeDevices(id).first]),
      );
      env.fake.failures['setEnabled'] = const KdError(KdErrorCode.remoteSession);
      final toggle = find.byKey(const ValueKey('kvm-master-switch'));
      await tester.tap(toggle);
      await flushKvm(tester);
      expect(find.text('This is a Remote Desktop session'), findsOneWidget);
      expect(tester.widget<Switch>(toggle).value, isFalse);
    });

    testWidgets('says idle, handed over, or receiving, with the name of the other device', (
      tester,
    ) async {
      final env = await _pump(tester);
      expect(
        find.descendant(of: find.byKey(const ValueKey('kvm-status')), matching: find.text('Idle')),
        findsOneWidget,
      );
      env.fake.update(role: KvmRole.sending, peerId: 'studio-pc');
      await flushKvm(tester);
      expect(find.text('Input handed to Studio PC'), findsWidgets);
      env.fake.update(role: KvmRole.receiving, peerId: 'studio-linux');
      await flushKvm(tester);
      expect(find.text('Receiving input from Studio Linux'), findsWidgets);
      env.fake.update(role: KvmRole.idle, clearPeer: true);
      await flushKvm(tester);
      expect(find.text('Input handed to Studio PC'), findsNothing);
    });

    testWidgets('a system that cannot capture says it can only receive and hides the hand over', (
      tester,
    ) async {
      await _pump(
        tester,
        state: (id) => kvmState(members: threeDevices(id), captureSupported: false),
      );
      expect(find.byKey(const ValueKey('kvm-capture-only')), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-hand-studio-pc')), findsNothing);
    });
  });

  group('the devices of the group', () {
    testWidgets('are listed with this computer marked, and how each can be reached', (
      tester,
    ) async {
      final env = await _pump(
        tester,
        state: (id) => kvmState(
          members: [
            ...threeDevices(id).take(2),
            kvmMember('relay', 'Relay Box', 'linux', direct: false),
            kvmMember('away', 'Away Laptop', 'windows', online: false),
          ],
        ),
      );
      expect(find.text('Studio Mac'), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(ValueKey('kvm-member-${env.localId}')),
          matching: find.text('This computer'),
        ),
        findsOneWidget,
      );
      expect(find.text('Direct'), findsOneWidget);
      expect(find.text('Relay only'), findsOneWidget);
      expect(find.text('Offline'), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-remove-studio')), findsNothing);
      // A device that is offline cannot be handed the keyboard.
      final away = tester.widget<FilledButton>(find.byKey(const ValueKey('kvm-hand-away')));
      expect(away.onPressed, isNull);
    });

    testWidgets('alone, the group says how to get another device in', (tester) async {
      await _pump(
        tester,
        state: (id) => kvmState(members: [threeDevices(id).first]),
      );
      expect(find.byKey(const ValueKey('kvm-members-empty')), findsOneWidget);
      // One device has nothing to arrange.
      expect(find.byKey(const ValueKey('kvm-line-up')), findsNothing);
    });

    testWidgets('the keyboard and mouse can be handed to a device and taken back', (tester) async {
      final env = await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('kvm-hand-studio-pc')));
      await flushKvm(tester);
      expect(env.fake.calls, ['switchTo:studio-pc']);
      expect(find.byKey(const ValueKey('kvm-take-back')), findsOneWidget);
      // Nobody else can be handed anything meanwhile.
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('kvm-hand-studio-linux'))).onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('kvm-take-back')));
      await flushKvm(tester);
      expect(env.fake.calls.last, 'switchTo:null');
      expect(find.byKey(const ValueKey('kvm-take-back')), findsNothing);
    });

    testWidgets('a device that is reached only by relay explains that a direct route is needed', (
      tester,
    ) async {
      final env = await _pump(
        tester,
        state: (id) => kvmState(
          members: [
            threeDevices(id).first,
            kvmMember('relay', 'Relay Box', 'linux', direct: false),
          ],
        ),
      );
      env.fake.failures['switchTo'] = const KdError(KdErrorCode.kvmNeedsDirect);
      await tester.tap(find.byKey(const ValueKey('kvm-hand-relay')));
      await flushKvm(tester);
      expect(find.text('A direct connection is needed'), findsOneWidget);
      expect(find.textContaining('relay or a proxy'), findsOneWidget);
    });

    testWidgets('a device is removed only after confirmation', (tester) async {
      final env = await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('kvm-remove-studio-linux')));
      await tester.pumpAndSettle();
      expect(find.text('Remove Studio Linux?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.fake.calls, isEmpty);

      await tester.tap(find.byKey(const ValueKey('kvm-remove-studio-linux')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('kvm-confirm')));
      await tester.pumpAndSettle();
      expect(env.fake.calls, ['removeMember:studio-linux']);
      expect(find.byKey(const ValueKey('kvm-member-studio-linux')), findsNothing);
    });
  });

  group('inviting', () {
    testWidgets('lists the devices that could join, and an invitation waits for the answer', (
      tester,
    ) async {
      final env = await _pump(tester);
      expect(find.text('Side Desk'), findsOneWidget);
      expect(find.text('Same account'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kvm-invite-side-desk')));
      await flushKvm(tester);
      expect(env.fake.calls, ['invite:side-desk']);
      expect(find.byKey(const ValueKey('kvm-invited-side-desk')), findsOneWidget);
      expect(find.text('Invite again'), findsOneWidget);

      // The device joined: it is not a candidate any more.
      env.fake.setCandidates(const [_guest]);
      await flushKvm(tester);
      expect(find.byKey(const ValueKey('kvm-candidate-side-desk')), findsNothing);
      expect(find.byKey(const ValueKey('kvm-invited-side-desk')), findsNothing);
    });

    testWidgets('says when there is nobody to invite', (tester) async {
      await _pump(tester, candidates: const []);
      expect(find.byKey(const ValueKey('kvm-candidates-none')), findsOneWidget);
    });

    testWidgets('a full group cannot take another device, and says why', (tester) async {
      final env = await _pump(
        tester,
        state: (id) => kvmState(
          members: [
            ...threeDevices(id),
            kvmMember('fourth', 'Fourth', 'windows', screens: [('1', 1920, 1080, 0, 1440)]),
          ],
        ),
      );
      expect(find.byKey(const ValueKey('kvm-group-full')), findsOneWidget);
      expect(
        tester.widget<OutlinedButton>(find.byKey(const ValueKey('kvm-invite-side-desk'))).onPressed,
        isNull,
      );
      expect(env.fake.calls, isEmpty);
    });

    testWidgets('a refused invitation is no longer waited for, and the reason is told', (
      tester,
    ) async {
      final env = await _pump(tester);
      env.fake.failures['invite'] = const KdError(KdErrorCode.kvmGroupFull);
      await tester.tap(find.byKey(const ValueKey('kvm-invite-side-desk')));
      await flushKvm(tester);
      expect(find.text('The group is full'), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-invited-side-desk')), findsNothing);
    });

    testWidgets('invitation errors distinguish no consent from an unavailable Mac', (tester) async {
      final env = await _pump(tester);
      for (final (code, title, body) in [
        (
          KdErrorCode.kvmInviteDeclined,
          'Invitation declined or expired',
          'declined the invitation or did not respond in time',
        ),
        (
          KdErrorCode.kvmAccessibilityMissing,
          'Accessibility permission needed to join',
          'On the Mac joining the group',
        ),
        (KdErrorCode.kvmDesktopUnavailable, 'The desktop is unavailable', 'Unlock the computer'),
      ]) {
        env.fake.failures['invite'] = KdError(code);
        await _tap(tester, const ValueKey('kvm-invite-side-desk'));
        await flushKvm(tester);
        expect(find.text(title), findsOneWidget);
        expect(find.textContaining(body), findsOneWidget);
        expect(find.byKey(const ValueKey('kvm-invited-side-desk')), findsNothing);
      }
    });
  });

  group('permissions of the Mac', () {
    final opened = <KvmSettingsPage>[];

    setUp(() {
      opened.clear();
      kvmSettingsOpener = (page) async {
        opened.add(page);
        return true;
      };
    });

    testWidgets('missing accessibility leads to that page of the settings', (tester) async {
      await _pump(
        tester,
        state: (id) => kvmState(
          members: threeDevices(id),
          permission: KvmPermission.needAccessibility,
        ),
      );
      expect(find.text('Accessibility permission needed'), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-open-input-monitoring')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('kvm-open-accessibility')));
      await tester.pump();
      expect(opened, [KvmSettingsPage.accessibility]);
    });

    testWidgets('enabling without Input Monitoring shows that the Mac can still receive', (
      tester,
    ) async {
      final env = await _pump(
        tester,
        state: (id) => kvmState(
          enabled: false,
          members: threeDevices(id),
          permission: KvmPermission.needInputMonitoring,
        ),
      );
      final toggle = find.byKey(const ValueKey('kvm-master-switch'));
      expect(find.byKey(const ValueKey('kvm-permission')), findsNothing);
      await tester.tap(toggle);
      await flushKvm(tester);
      expect(find.text('Input Monitoring permission needed'), findsOneWidget);
      expect(find.textContaining('This Mac can receive keyboard and mouse input'), findsOneWidget);
      expect(find.textContaining('To switch from this Mac to another computer'), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-open-accessibility')), findsNothing);
      final hand = find.byKey(const ValueKey('kvm-hand-studio-pc'));
      expect(tester.widget<FilledButton>(hand).onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('kvm-open-input-monitoring')));
      await tester.pump();
      expect(opened, [KvmSettingsPage.inputMonitoring]);
      expect(tester.widget<Switch>(toggle).value, isTrue);
      env.fake.update(permission: KvmPermission.granted);
      await flushKvm(tester);
      expect(find.byKey(const ValueKey('kvm-permission')), findsNothing);
      expect(tester.widget<FilledButton>(hand).onPressed, isNotNull);
    });

    testWidgets('missing both offers both pages', (tester) async {
      await _pump(
        tester,
        state: (id) => kvmState(members: threeDevices(id), permission: KvmPermission.needBoth),
      );
      expect(find.text('Two system permissions needed'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kvm-open-accessibility')));
      await tester.tap(find.byKey(const ValueKey('kvm-open-input-monitoring')));
      await tester.pump();
      expect(opened, [KvmSettingsPage.accessibility, KvmSettingsPage.inputMonitoring]);
    });

    testWidgets('a page that cannot be opened is told, and the banner goes when it is given', (
      tester,
    ) async {
      kvmSettingsOpener = (page) async => false;
      final env = await _pump(
        tester,
        state: (id) => kvmState(members: threeDevices(id), permission: KvmPermission.needBoth),
      );
      await tester.tap(find.byKey(const ValueKey('kvm-open-accessibility')));
      await tester.pump();
      await tester.pump();
      expect(find.text("Couldn't open System Settings. Open it by hand."), findsOneWidget);
      env.fake.update(permission: KvmPermission.granted);
      await flushKvm(tester);
      expect(find.byKey(const ValueKey('kvm-permission')), findsNothing);
    });

    testWidgets('where the system has no such permission nothing is shown', (tester) async {
      await _pump(
        tester,
        state: (id) => kvmState(members: threeDevices(id), permission: KvmPermission.notApplicable),
      );
      expect(find.byKey(const ValueKey('kvm-permission')), findsNothing);
    });

    testWidgets('a password being typed says the keyboard cannot be handed over', (tester) async {
      final env = await _pump(tester);
      expect(find.byKey(const ValueKey('kvm-secure-input')), findsNothing);
      env.fake.update(secureInputActive: true);
      await flushKvm(tester);
      expect(find.text('An app is taking a password'), findsOneWidget);
      expect(find.textContaining("can't be handed to other devices"), findsOneWidget);
    });

    testWidgets('on Windows it names the administrator window instead', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final env = await _pump(tester);
      env.fake.update(secureInputActive: true);
      await flushKvm(tester);
      expect(find.text('An app running as administrator is in front'), findsOneWidget);
      expect(find.text('An app is taking a password'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('settings', () {
    testWidgets('are folded away until asked for', (tester) async {
      await _pump(tester);
      expect(find.byKey(const ValueKey('kvm-modifier-switch')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('kvm-settings-toggle')));
      await flushKvm(tester);
      expect(find.byKey(const ValueKey('kvm-modifier-switch')), findsOneWidget);
    });

    testWidgets('show the shortcut, and the switches reach the core', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      expect(find.byKey(const ValueKey('kvm-hotkey')), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
      await _tap(tester, const ValueKey('kvm-modifier-switch'));
      await flushKvm(tester);
      await _tap(tester, const ValueKey('kvm-translate-switch'));
      await flushKvm(tester);
      expect(env.fake.calls, ['setRequireModifier:true', 'setTranslatedKeys:true']);
      expect(env.fake.current.requireModifier, isTrue);
      expect(env.fake.current.translatedKeys, isTrue);
    });

    testWidgets('Ctrl and Command can be swapped only between Windows and Mac', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      // This computer is a Mac: the Windows PC can be swapped, the Linux one not.
      expect(find.byKey(const ValueKey('kvm-swap-studio-pc')), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-swap-studio-linux')), findsNothing);
      await _tap(tester, const ValueKey('kvm-swap-studio-pc'));
      await flushKvm(tester);
      expect(env.fake.calls, ['setSwapCtrlCommand:studio-pc:true']);
      expect(find.text('Swap Ctrl and Command with Studio PC'), findsOneWidget);
    });

    testWidgets('from a Windows computer the Macs of the group can be swapped', (tester) async {
      await _pump(
        tester,
        settingsOpen: true,
        state: (id) => kvmState(
          members: [
            kvmMember(id, 'Studio Mac', 'windows', screens: [('1', 1920, 1080, 0, 0)]),
            kvmMember('mac', 'Desk Mac', 'macos', screens: [('1', 1920, 1080, 1920, 0)]),
            kvmMember('win', 'Other PC', 'windows', screens: [('1', 1920, 1080, 3840, 0)]),
          ],
        ),
      );
      expect(find.byKey(const ValueKey('kvm-swap-mac')), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-swap-win')), findsNothing);
    });

    testWidgets('leaving the group is confirmed first', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      await tester.ensureVisible(find.byKey(const ValueKey('kvm-leave')));
      await tester.tap(find.byKey(const ValueKey('kvm-leave')));
      await tester.pumpAndSettle();
      expect(find.text('Leave the group?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kvm-confirm')));
      await tester.pumpAndSettle();
      expect(env.fake.calls, ['leaveGroup']);
      expect(find.byKey(const ValueKey('kvm-members-empty')), findsOneWidget);
    });

    testWidgets('a failing setting is told at the top', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      env.fake.failures['setTranslatedKeys'] = const KdError(KdErrorCode.kvmUnsupported);
      await _tap(tester, const ValueKey('kvm-translate-switch'));
      await flushKvm(tester);
      expect(find.text('Sharing is not available here'), findsOneWidget);
    });
  });

  group('recording the emergency shortcut', () {
    Future<void> record(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const ValueKey('kvm-hotkey-record')));
      await tester.tap(find.byKey(const ValueKey('kvm-hotkey-record')));
      await tester.pump();
      expect(find.byKey(const ValueKey('kvm-hotkey-recording')), findsOneWidget);
    }

    testWidgets('the keys that are held and the key pressed make the new shortcut', (
      tester,
    ) async {
      final env = await _pump(tester, settingsOpen: true);
      await record(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await flushKvm(tester);
      expect(env.fake.calls, ['setReleaseHotkey:Ctrl+Shift+K']);
      expect(find.byKey(const ValueKey('kvm-hotkey-recording')), findsNothing);
      expect(find.text('K'), findsOneWidget);
    });

    testWidgets('named keys are written the way the core reads them', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      await record(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f12);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f12);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await flushKvm(tester);
      expect(env.fake.calls, ['setReleaseHotkey:Alt+F12']);
    });

    testWidgets('a key without a modifier is not a shortcut', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      await record(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.pump();
      expect(find.byKey(const ValueKey('kvm-hotkey-problem')), findsOneWidget);
      expect(find.textContaining('at least one of Ctrl, Alt, Shift or Cmd'), findsOneWidget);
      expect(env.fake.calls, isEmpty);
    });

    testWidgets('a key that cannot be in a shortcut is told', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      await record(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text("That key can't be used. Try another one."), findsOneWidget);
      expect(env.fake.calls, isEmpty);
    });

    testWidgets('a shortcut the core refuses is told, and recording goes on', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      env.fake.failures['setReleaseHotkey'] = const KdError(KdErrorCode.invalidArgument);
      await record(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await flushKvm(tester);
      expect(find.text("That shortcut can't be used. Try another one."), findsOneWidget);
      expect(find.byKey(const ValueKey('kvm-hotkey-recording')), findsOneWidget);
    });

    testWidgets('Esc on its own and Cancel give up', (tester) async {
      final env = await _pump(tester, settingsOpen: true);
      await record(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(const ValueKey('kvm-hotkey-recording')), findsNothing);
      await record(tester);
      await tester.tap(find.byKey(const ValueKey('kvm-hotkey-cancel')));
      await tester.pump();
      expect(find.byKey(const ValueKey('kvm-hotkey-recording')), findsNothing);
      expect(env.fake.calls, isEmpty);
    });
  });
}
