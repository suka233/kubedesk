import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/account_actions.dart';
import 'package:kubedesk_desktop/features/account/account_support.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../onboarding/_harness.dart' show harness, setTestSize;
import '_account_harness.dart';
import '_card_harness.dart';

const _claimBox = ValueKey('sign-in-claim');
const _add = ValueKey('device-claim-add');
const _retry = ValueKey('device-claim-retry');
const _row = ValueKey('device-claim-row');

/// The devices of an account that does not list this computer (`desk-482907`).
const _others = [
  AccountDevice(id: 'office-pc', name: 'Office PC', platform: 'windows', online: true),
  AccountDevice(id: 'nas-1', name: 'Basement NAS', platform: 'linux', online: false),
];

const _local = AccountDevice(
  id: 'desk-482907',
  name: 'Studio Mac',
  platform: 'macos',
  online: true,
);

/// Opens the sign-in dialog the way the home page does (with its toast).
Future<AccountEnv> _openSignIn(
  WidgetTester tester, {
  void Function(AccountSpyClient client)? prepare,
  Locale locale = const Locale('en'),
}) async {
  final env = await AccountEnv.create(tester, signedIn: false);
  prepare?.call(env.client);
  setTestSize(tester, const Size(900, 900));
  await tester.pumpWidget(
    harness(
      Builder(
        builder: (context) => Center(
          child: FilledButton(
            onPressed: () => AccountActions.signIn(context),
            child: const Text('open'),
          ),
        ),
      ),
      locale: locale,
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return env;
}

Future<void> _signInAs(WidgetTester tester, String user) async {
  await tester.enterText(find.byKey(const ValueKey('sign-in-username')), user);
  await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

Finder _toast(String text) => find.descendant(
  of: find.byType(SnackBar),
  matching: find.textContaining(text),
);

void main() {
  group('the choice at sign-in', () {
    testWidgets('is ticked at the start and sent as true', (tester) async {
      final env = await _openSignIn(tester);
      expect(find.text('Add this computer to My devices'), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(find.byKey(_claimBox)).value, isTrue);

      await _signInAs(tester, MockAccounts.plain);
      expect(env.client.signInClaims, [true]);
    });

    testWidgets('unticked is sent as false and nothing about it is said afterwards', (
      tester,
    ) async {
      final env = await _openSignIn(tester, prepare: (c) => c.mockAccountDevices = const []);
      await tester.tap(find.byKey(_claimBox));
      await tester.pump();
      expect(tester.widget<CheckboxListTile>(find.byKey(_claimBox)).value, isFalse);

      await _signInAs(tester, MockAccounts.plain);
      expect(env.client.signInClaims, [false]);
      expect(env.client.mockDeviceClaimAttempts, 0);
      expect(_toast('Signed in as Alex Morgan'), findsOneWidget);
      expect(find.textContaining('My devices'), findsNothing);
    });

    testWidgets('the code step and a second try use the same choice', (tester) async {
      final env = await _openSignIn(tester);
      await tester.tap(find.byKey(_claimBox));
      await tester.pump();

      await _signInAs(tester, MockAccounts.withTotp);
      expect(find.byKey(const ValueKey('sign-in-code')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), '111111');
      await tester.pumpAndSettle();
      // The wrong code is refused; the next try still carries the choice.
      expect(env.client.signInClaims, [false, false]);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), MockAccounts.totpCode);
      await tester.pumpAndSettle();
      expect(env.client.signInClaims, [false, false, false]);
      expect(env.client.account.currentUser?.username, MockAccounts.withTotp);
    });

    testWidgets('is not offered without a server', (tester) async {
      final env = await AccountEnv.create(tester, signedIn: false, serverAddress: '');
      setTestSize(tester, const Size(900, 900));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => FilledButton(
              onPressed: () => showSignInDialog(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(SignInDialog), findsOneWidget);
      expect(find.byKey(_claimBox), findsNothing);
      expect(env.client.signInClaims, isEmpty);
    });

    testWidgets('is not offered on a computer that others cannot control', (tester) async {
      final env = await AccountEnv.create(
        tester,
        signedIn: false,
        platform: DevicePlatform.linux,
        hostPlatformSupport: const HostPlatformSupport(
          level: HostSupportLevel.unavailable,
          reason: HostUnavailableReason.waylandSession,
        ),
      );
      setTestSize(tester, const Size(900, 900));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => FilledButton(
              onPressed: () => showSignInDialog(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(_claimBox), findsNothing);

      await _signInAs(tester, MockAccounts.plain);
      expect(env.client.signInClaims, [false]);
      expect(env.client.mockDeviceClaimAttempts, 0);
    });

    testWidgets('reads in Chinese', (tester) async {
      await _openSignIn(tester, locale: const Locale('zh'));
      expect(find.text('把这台电脑加入我的设备'), findsOneWidget);
    });
  });

  group('what is said after signing in', () {
    // Each result as one line of the toast, with the second line of the toast being it.
    const lines = <DeviceClaimResult, String>{
      DeviceClaimResult.added: 'This computer is now in My devices.',
      DeviceClaimResult.ownedByAnotherAccount:
          'This computer belongs to another account. Ask an administrator.',
      DeviceClaimResult.pending:
          "Can't reach the server. It will be added when the connection is back.",
      DeviceClaimResult.serviceUnavailable:
          'This computer is hosted by the background service. Sign in at the computer to add it.',
      DeviceClaimResult.unsupported:
          'The background service on this computer is too old to add it. Update it, then retry.',
      DeviceClaimResult.differentServer:
          'The background service is set up for a different server than this account.',
      DeviceClaimResult.failed: "Couldn't add this computer to My devices.",
    };
    const retryable = {
      DeviceClaimResult.unsupported,
      DeviceClaimResult.differentServer,
      DeviceClaimResult.failed,
    };

    for (final entry in lines.entries) {
      testWidgets('${entry.key.name}: one toast with the sign-in and the result', (tester) async {
        final env = await _openSignIn(tester, prepare: (c) => c.mockDeviceClaimResult = entry.key);
        await _signInAs(tester, MockAccounts.plain);

        expect(find.byType(SnackBar), findsOneWidget);
        expect(_toast('Signed in as Alex Morgan'), findsOneWidget);
        expect(_toast(entry.value), findsOneWidget);
        expect(
          find.byType(SnackBarAction),
          retryable.contains(entry.key) ? findsOneWidget : findsNothing,
        );
        expect(find.byType(AlertDialog), findsNothing);
        expect(env.client.mockDeviceClaimAttempts, 1);
      });
    }

    testWidgets('an account that already has this computer hears nothing more', (tester) async {
      await _openSignIn(tester);
      await _signInAs(tester, MockAccounts.plain);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(_toast('Signed in as Alex Morgan'), findsOneWidget);
      expect(find.textContaining('My devices'), findsNothing);
    });

    testWidgets('Retry on the toast adds the computer again and reports the new result', (
      tester,
    ) async {
      final env = await _openSignIn(
        tester,
        prepare: (c) {
          c.mockAccountDevices = const [];
          c.mockDeviceClaimResult = DeviceClaimResult.failed;
        },
      );
      await _signInAs(tester, MockAccounts.plain);
      expect(env.client.mockDeviceClaimAttempts, 1);

      env.client.mockDeviceClaimResult = null;
      await tester.tap(find.byType(SnackBarAction));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(env.client.mockDeviceClaimAttempts, 2);
      expect(_toast('This computer is now in My devices.'), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
    });

    testWidgets('the texts read in Chinese', (tester) async {
      await _openSignIn(
        tester,
        locale: const Locale('zh'),
        prepare: (c) => c.mockDeviceClaimResult = DeviceClaimResult.pending,
      );
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
      await tester.enterText(
        find.byKey(const ValueKey('sign-in-password')),
        MockAccounts.password,
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '登录'));
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(_toast('暂时连不上服务器，连上后会自动加入'), findsOneWidget);
    });

    test('every result that has something to say has it in both languages', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final zh = lookupAppLocalizations(const Locale('zh'));
      for (final result in DeviceClaimResult.values) {
        final a = claimNoticeFor(en, result);
        final b = claimNoticeFor(zh, result);
        if (result == DeviceClaimResult.alreadyOwned) {
          expect(a, isNull);
          expect(b, isNull);
          continue;
        }
        expect(a?.text, isNotEmpty, reason: result.name);
        expect(b?.text, isNotEmpty, reason: result.name);
        expect(a?.text, isNot(b?.text), reason: result.name);
      }
      expect(claimNoticeFor(en, null), isNull);
    });
  });

  group('this computer in the list', () {
    testWidgets('comes first, is marked, and cannot be connected to', (tester) async {
      final (_, log) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = const [
          AccountDevice(id: 'zz-pc', name: 'Zz PC', platform: 'windows', online: true),
          AccountDevice(id: 'aa-pc', name: 'Aa PC', platform: 'windows', online: true),
          _local,
        ],
      );
      final order = [
        'Studio Mac',
        'Aa PC',
        'Zz PC',
      ].map((t) => tester.getTopLeft(find.text(t)).dy).toList();
      expect(order, [...order]..sort());
      expect(find.text('This device'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('desk-482907')),
          matching: find.text('This device'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('desk-482907')),
          matching: find.widgetWithText(TextButton, 'Connect'),
        ),
        findsNothing,
      );
      expect(find.widgetWithText(TextButton, 'Connect'), findsNWidgets(2));

      await tester.tap(find.text('Studio Mac'));
      await settleCard(tester);
      expect(log.ids, isEmpty);
    });

    testWidgets('an offline local device still comes first', (tester) async {
      await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = const [
          AccountDevice(id: 'aa-pc', name: 'Aa PC', platform: 'windows', online: true),
          AccountDevice(
            id: 'desk-482907',
            name: 'Studio Mac',
            platform: 'macos',
            online: false,
          ),
        ],
      );
      expect(
        tester.getTopLeft(find.text('Studio Mac')).dy,
        lessThan(tester.getTopLeft(find.text('Aa PC')).dy),
      );
    });

    testWidgets('an iPhone or iPad is listed, said to control only, and has no Connect', (
      tester,
    ) async {
      final (_, log) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = const [
          AccountDevice(id: 'pad-1', name: 'Tablet', platform: 'ios', online: true),
          AccountDevice(id: 'office-pc', name: 'Office PC', platform: 'windows', online: true),
          _local,
        ],
      );
      expect(find.text('Can only control other devices'), findsOneWidget);
      final pad = find.byKey(const ValueKey('pad-1'));
      expect(
        find.descendant(of: pad, matching: find.text('Can only control other devices')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: pad, matching: find.widgetWithText(TextButton, 'Connect')),
        findsNothing,
      );
      expect(find.widgetWithText(TextButton, 'Connect'), findsOneWidget);

      await tester.tap(find.text('Tablet'));
      await settleCard(tester);
      expect(log.ids, isEmpty);
      await tester.tap(find.text('Office PC'));
      await settleCard(tester);
      expect(log.ids, ['office-pc']);
    });

    testWidgets('the words read in Chinese', (tester) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = const [
          AccountDevice(id: 'pad-1', name: 'Tablet', platform: 'ios', online: true),
          _local,
        ],
      );
      await env.useChineseAndDark(tester);
      await settleCard(tester);
      expect(find.text('只能控制别的设备'), findsOneWidget);
      expect(find.text('本机'), findsOneWidget);
    });
  });

  group('taking a device out of My devices', () {
    Finder more(String id) => find.byKey(ValueKey('device-more-$id'));

    Future<void> open(WidgetTester tester, String id) async {
      await tester.tap(more(id));
      await settleCard(tester);
      await tester.tap(find.byKey(const ValueKey('menu-remove-device')));
      await settleCard(tester);
    }

    testWidgets('only the owner has the menu', (tester) async {
      await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = const [
          AccountDevice(
            id: 'mine',
            name: 'Mine',
            platform: 'windows',
            online: true,
            ownerId: 'user-1',
          ),
          AccountDevice(
            id: 'theirs',
            name: 'Theirs',
            platform: 'windows',
            online: true,
            ownerId: 'user-9',
          ),
          AccountDevice(id: 'nobody', name: 'Nobody', platform: 'windows', online: true),
        ],
      );
      expect(more('mine'), findsOneWidget);
      expect(more('theirs'), findsNothing);
      // A device the server gives no owner is the account's own as far as the mock goes;
      // one that stays unowned in the list has no menu.
      expect(find.byKey(const ValueKey('menu-remove-device')), findsNothing);
    });

    testWidgets('asks first, then releases the device and reads the list again', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      expect(find.text('Office PC'), findsOneWidget);
      final before = env.client.mockAccountCalls.where((c) => c == 'devices').length;

      await open(tester, 'office-pc');
      expect(find.text('Remove “Office PC” from My devices?'), findsOneWidget);
      expect(
        find.text(
          "Removing it from My devices doesn't delete the device or disconnect it. It just stops "
          'showing in your list. Sign in on that device again, or add it manually, to bring it '
          'back.',
        ),
        findsOneWidget,
      );
      // Nothing happened yet.
      expect(env.client.mockAccountDevices.any((d) => d.id == 'office-pc'), isTrue);

      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await settleCard(tester);
      expect(env.client.mockAccountDevices.any((d) => d.id == 'office-pc'), isFalse);
      expect(find.text('Office PC'), findsNothing);
      expect(find.text('Removed from My devices'), findsOneWidget);
      expect(env.client.mockAccountCalls.where((c) => c == 'devices').length, greaterThan(before));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('Cancel leaves it', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      await open(tester, 'office-pc');
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await settleCard(tester);
      expect(env.client.mockAccountDevices.any((d) => d.id == 'office-pc'), isTrue);
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('Removed from My devices'), findsNothing);
    });

    testWidgets('a refusal says so and keeps the device', (tester) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.failNext('releaseDevice', const KdError(KdErrorCode.network)),
      );
      await open(tester, 'office-pc');
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await settleCard(tester);
      expect(find.text("Couldn't remove it. Try again."), findsOneWidget);
      expect(find.text('Office PC'), findsOneWidget);
      expect(env.client.mockAccountDevices.any((d) => d.id == 'office-pc'), isTrue);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('this computer can be removed too, and can then be added again', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      expect(find.text('This device'), findsOneWidget);
      expect(find.byKey(_add), findsNothing);

      await open(tester, 'desk-482907');
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await settleCard(tester);
      expect(find.text('This device'), findsNothing);
      expect(env.client.mockAccountDevices.any((d) => d.id == 'desk-482907'), isFalse);
      expect(find.byKey(_add), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a computer that cannot be controlled is not offered to My devices', (
      tester,
    ) async {
      await pumpAccountCard(
        tester,
        platform: DevicePlatform.linux,
        hostPlatformSupport: const HostPlatformSupport(
          level: HostSupportLevel.unavailable,
          reason: HostUnavailableReason.waylandSession,
        ),
        prepare: (env) => env.client.mockAccountDevices = _others,
      );
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.byKey(_add), findsNothing);
      expect(find.byKey(_row), findsNothing);
    });

    testWidgets('a Linux computer that can be controlled is offered as usual', (tester) async {
      await pumpAccountCard(
        tester,
        platform: DevicePlatform.linux,
        hostPlatformSupport: const HostPlatformSupport(level: HostSupportLevel.experimental),
        prepare: (env) => env.client.mockAccountDevices = _others,
      );
      expect(find.byKey(_add), findsOneWidget);
    });

    testWidgets('the menu keeps the forget-password entry of a saved password', (tester) async {
      await pumpAccountCard(
        tester,
        prepare: (env) => env.client.simulateSavedPassword('office-pc'),
      );
      await tester.tap(more('office-pc'));
      await settleCard(tester);
      expect(find.byKey(const ValueKey('menu-forget-password')), findsOneWidget);
      expect(find.byKey(const ValueKey('menu-remove-device')), findsOneWidget);
    });

    testWidgets('reads in Chinese', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      await env.useChineseAndDark(tester);
      await settleCard(tester);
      await open(tester, 'office-pc');
      expect(find.text('把「Office PC」从我的设备移除？'), findsOneWidget);
      expect(find.textContaining('不会被删除，也不会断开'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '移除'), findsOneWidget);
    });
  });

  group('when this computer is not in the list', () {
    Future<(AccountEnv, ConnectLog)> pumpWithout(
      WidgetTester tester, {
      void Function(AccountEnv env)? prepare,
    }) => pumpAccountCard(
      tester,
      prepare: (env) {
        env.client.mockAccountDevices = _others;
        prepare?.call(env);
      },
    );

    testWidgets('a button offers to add it; it is not there when the computer is listed', (
      tester,
    ) async {
      await pumpWithout(tester);
      expect(find.byKey(_add), findsOneWidget);
      expect(find.text('Add this computer to My devices'), findsOneWidget);
    });

    testWidgets('there is none while this computer is in the list', (tester) async {
      await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = [..._others, _local],
      );
      expect(find.byKey(_row), findsNothing);
    });

    testWidgets('adding it shows the computer first and says so, without another round', (
      tester,
    ) async {
      final (env, _) = await pumpWithout(tester);
      final calls = env.client.mockAccountCalls.where((c) => c == 'devices').length;
      await tester.tap(find.byKey(_add));
      await settleCard(tester);

      expect(env.client.mockDeviceClaimAttempts, 1);
      expect(_toast('This computer is now in My devices.'), findsOneWidget);
      // The list is read once more when the add arrives; the button is gone.
      expect(env.client.mockAccountCalls.where((c) => c == 'devices').length, calls + 1);
      expect(find.byKey(_row), findsNothing);
      expect(
        tester.getTopLeft(find.text('Studio Mac')).dy,
        lessThan(tester.getTopLeft(find.text('Office PC')).dy),
      );
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the button is busy while the add runs and cannot be pressed twice', (
      tester,
    ) async {
      final gate = Completer<void>();
      final (env, _) = await pumpWithout(tester, prepare: (e) => e.client.claimGate = gate);
      await tester.tap(find.byKey(_add));
      await tester.pump();
      expect(tester.widget<OutlinedButton>(find.byKey(_add)).onPressed, isNull);
      expect(
        find.descendant(of: find.byKey(_add), matching: find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );

      gate.complete();
      await settleCard(tester);
      expect(env.client.mockDeviceClaimAttempts, 1);
      expect(find.byKey(_add), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('waiting for the server: a quiet line, no button, and the add arrives later', (
      tester,
    ) async {
      final (env, _) = await pumpWithout(tester, prepare: (e) => e.client.simulateServerOffline());
      await tester.tap(find.byKey(_add));
      await settleCard(tester);
      expect(
        _toast("Can't reach the server. It will be added when the connection is back."),
        findsOneWidget,
      );
      expect(env.client.mockDeviceClaimAttempts, 1);
      await tester.pump(const Duration(seconds: 5));

      // The line says it; there is no button to press again.
      expect(find.byKey(_row), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(_row),
          matching: find.text(
            "Can't reach the server. It will be added when the connection is back.",
          ),
        ),
        findsOneWidget,
      );
      expect(find.byKey(_add), findsNothing);
      expect(find.byKey(_retry), findsNothing);

      // The server comes back: the computer is added by itself, without a toast.
      env.client.setServerStatus(const ServerStatus.online('desk-482907'));
      await settleCard(tester);
      await settleCard(tester);
      expect(env.client.mockDeviceClaimAttempts, 2);
      expect(find.byKey(_row), findsNothing);
      expect(find.text('Studio Mac'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('owned by another account: said once, no button to try again', (tester) async {
      await pumpWithout(
        tester,
        prepare: (e) => e.client.mockDeviceClaimResult = DeviceClaimResult.ownedByAnotherAccount,
      );
      await tester.tap(find.byKey(_add));
      await settleCard(tester);
      expect(
        find.descendant(
          of: find.byKey(_row),
          matching: find.text('This computer belongs to another account. Ask an administrator.'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(_add), findsNothing);
      expect(find.byKey(_retry), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    for (final result in [
      DeviceClaimResult.unsupported,
      DeviceClaimResult.differentServer,
      DeviceClaimResult.failed,
    ]) {
      testWidgets('${result.name}: a short line with Retry', (tester) async {
        final (env, _) = await pumpWithout(
          tester,
          prepare: (e) => e.client.mockDeviceClaimResult = result,
        );
        await tester.tap(find.byKey(_add));
        await settleCard(tester);
        await tester.pump(const Duration(seconds: 7));
        expect(find.byKey(_retry), findsOneWidget);
        expect(find.byKey(_add), findsNothing);

        env.client.mockDeviceClaimResult = null;
        await tester.tap(find.byKey(_retry));
        await settleCard(tester);
        expect(env.client.mockDeviceClaimAttempts, 2);
        expect(find.byKey(_row), findsNothing);
        await tester.pump(const Duration(seconds: 5));
      });
    }

    testWidgets('an account that already owns it gets the list read again', (tester) async {
      final (env, _) = await pumpWithout(tester);
      // The server has it already; the list on screen is old.
      env.client.mockAccountDevices = [..._others, _local];
      env.client.mockDeviceClaimResult = DeviceClaimResult.alreadyOwned;
      await tester.tap(find.byKey(_add));
      await settleCard(tester);
      expect(find.text('Studio Mac'), findsOneWidget);
      expect(find.byKey(_row), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('an add that finishes elsewhere refreshes the list without a word', (
      tester,
    ) async {
      final (env, _) = await pumpWithout(tester);
      await env.client.claimThisDevice();
      await settleCard(tester);
      expect(find.text('Studio Mac'), findsOneWidget);
      expect(find.byKey(_row), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('nothing is offered while the background service serves another login', (
      tester,
    ) async {
      final (env, _) = await pumpWithout(
        tester,
        prepare: (e) => e.client.setHostServiceConnection(HostServiceConnection.otherSession),
      );
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.byKey(_row), findsNothing);
      expect(find.byKey(_add), findsNothing);

      // Back at the computer: the button appears without reloading the card.
      env.client.setHostServiceConnection(HostServiceConnection.attached);
      await settleCard(tester);
      expect(find.byKey(_add), findsOneWidget);
    });

    testWidgets('reads in Chinese and dark', (tester) async {
      final (env, _) = await pumpWithout(tester);
      await env.useChineseAndDark(tester);
      await settleCard(tester);
      expect(find.text('把这台电脑加入我的设备'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an empty list still offers it', (tester) async {
      await pumpAccountCard(tester, prepare: (env) => env.client.mockAccountDevices = const []);
      expect(find.text('No devices yet'), findsOneWidget);
      expect(find.byKey(_add), findsOneWidget);
    });
  });
}
