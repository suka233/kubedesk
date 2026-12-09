import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/account/account_card.dart';
import 'package:kubedesk_desktop/features/account/account_support.dart';
import 'package:kubedesk_desktop/features/account/devices_controller.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '../home/_harness.dart' show pumpApp;
import '_account_harness.dart';
import '_card_harness.dart';

/// First line of the note the card shows while signed out.
const _signedOutLead = 'You can connect by ID without signing in.';

int _deviceCalls(AccountEnv env) => env.client.mockAccountCalls.where((c) => c == 'devices').length;

void main() {
  group('signed out', () {
    testWidgets('says signing in is optional and opens the dialog from a text button', (
      tester,
    ) async {
      await pumpAccountCard(tester, signedIn: false);

      expect(find.text(_signedOutLead), findsOneWidget);
      expect(
        find.text(
          'Accounts are created by the server administrator. Sign in to sync your device list.',
        ),
        findsOneWidget,
      );
      expect(find.byType(KdSegmented<Object?>), findsNothing);
      expect(find.text('My devices'), findsNothing);
      // A quiet note: no card around it, no filled button in it.
      expect(find.byType(KdCard), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.widgetWithText(TextButton, 'Sign in'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Sign in'));
      await settleCard(tester);
      expect(find.byType(SignInDialog), findsOneWidget);
    });

    testWidgets('a narrow card wraps the note instead of overflowing', (tester) async {
      await pumpAccountCard(tester, signedIn: false, width: 300);
      expect(find.text(_signedOutLead), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Sign in'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the note is in Chinese too', (tester) async {
      final (env, _) = await pumpAccountCard(tester, signedIn: false);
      await env.useChineseAndDark(tester);
      await settleCard(tester);
      expect(find.text('不登录也能用 ID 连接。'), findsOneWidget);
      expect(find.text('账号由服务器管理员创建，登录后同步设备列表。'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '登录'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('signing in and out switches the card', (tester) async {
      final (env, _) = await pumpAccountCard(tester, signedIn: false);
      expect(find.text('Office PC'), findsNothing);

      env.client.signedInAccount = MockAccounts.plain;
      await settleCard(tester);
      expect(find.text(_signedOutLead), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('My devices'), findsOneWidget);
      expect(find.text('Address books'), findsOneWidget);

      env.client.signedInAccount = null;
      await settleCard(tester);
      expect(find.text(_signedOutLead), findsOneWidget);
      expect(find.text('Office PC'), findsNothing);
    });

    testWidgets('the card is absent for a client without accounts', (tester) async {
      await AccountEnv.create(tester);
      expect(accountServiceOrNull(), isNotNull);
      // A card built while the client has no account service renders nothing.
      final bare = _NoAccountClient();
      KubeDeskClient.instance = bare;
      await pumpApp(tester, AccountCard(gap: 16, onConnect: (_) {}));
      expect(find.byType(KdCard), findsNothing);
    });
  });

  group('restoring the account at launch', () {
    Future<AccountEnv> pumpRestoring(WidgetTester tester) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.beginAccountRestore(),
      );
      return env;
    }

    testWidgets('shows the loading state, not the invitation to sign in', (tester) async {
      final env = await pumpRestoring(tester);
      expect(find.text('Loading your devices…'), findsOneWidget);
      expect(find.byType(KdProgressBar), findsOneWidget);
      expect(find.text(_signedOutLead), findsNothing);
      expect(find.widgetWithText(TextButton, 'Sign in'), findsNothing);
      expect(find.byType(KdSegmented<Object?>), findsNothing);
      expect(_deviceCalls(env), 0);
    });

    testWidgets('brings the lists when the saved account comes back', (tester) async {
      final env = await pumpRestoring(tester);
      env.client.signedInAccount = MockAccounts.plain;
      await settleCard(tester);
      expect(find.text('Loading your devices…'), findsNothing);
      expect(find.text(_signedOutLead), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('My devices'), findsOneWidget);
      expect(_deviceCalls(env), 1);
    });

    testWidgets('shows the invitation when nobody was signed in', (tester) async {
      final env = await pumpRestoring(tester);
      env.client.signedInAccount = null;
      await settleCard(tester);
      expect(find.text('Loading your devices…'), findsNothing);
      expect(find.text(_signedOutLead), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Sign in'), findsOneWidget);
      expect(_deviceCalls(env), 0);
    });
  });

  group('device list', () {
    testWidgets('shows online devices first with alias, ID, platform and tags', (tester) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = const [
          AccountDevice(
            id: 'zeta-pc',
            name: 'Zeta PC',
            platform: 'windows',
            online: true,
            tags: ['work', 'lab', 'extra'],
          ),
          AccountDevice(
            id: 'mac-mini',
            name: 'Mac mini (living room)',
            alias: 'Living room Mac',
            platform: 'macos',
            online: true,
          ),
          AccountDevice(id: 'old-box', name: 'Old box', platform: 'linux', online: false),
        ],
      );

      expect(find.text('Living room Mac'), findsOneWidget);
      expect(find.text('Mac mini (living room)'), findsOneWidget);
      expect(find.text('mac-mini'), findsOneWidget);
      expect(find.text('macOS'), findsOneWidget);
      expect(find.text('Zeta PC'), findsOneWidget);
      expect(find.text('zeta-pc'), findsOneWidget);
      expect(find.text('work'), findsOneWidget);
      expect(find.text('lab'), findsOneWidget);
      expect(find.text('+1'), findsOneWidget);
      expect(find.text('extra'), findsNothing);

      // Online devices first; among them by the name that is shown.
      final order = [
        'Living room Mac',
        'Zeta PC',
        'Old box',
      ].map((t) => tester.getTopLeft(find.text(t)).dy).toList();
      expect(order, [...order]..sort());
      expect(env.client.mockAccountCalls, contains('devices'));
    });

    testWidgets('an offline device is dimmed, says when it was last seen and cannot connect', (
      tester,
    ) async {
      final (_, log) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = [
          AccountDevice(
            id: 'build-box',
            name: 'Build box',
            platform: 'linux',
            online: false,
            lastSeenAt: DateTime.now().subtract(const Duration(minutes: 5)),
          ),
          const AccountDevice(id: 'ghost', name: 'Ghost', platform: 'windows', online: false),
        ],
      );

      expect(find.text('Last seen 5 minutes ago'), findsOneWidget);
      expect(find.text('Offline'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Connect'), findsNothing);
      expect(find.byTooltip('Device is offline'), findsNWidgets(2));

      await tester.tap(find.text('Build box'));
      await settleCard(tester);
      expect(log.ids, isEmpty);
    });

    testWidgets('this computer is marked and cannot be connected to', (tester) async {
      final (env, log) = await pumpAccountCard(tester);
      expect(env.client.localDevice.id, 'desk-482907');
      expect(find.text('This device'), findsOneWidget);
      // Four other devices are online; the row of this computer has no button.
      expect(find.widgetWithText(TextButton, 'Connect'), findsNWidgets(4));
      expect(find.byTooltip('This is the computer you are using.'), findsOneWidget);

      await tester.tap(find.text('Studio Mac'));
      await settleCard(tester);
      expect(log.ids, isEmpty);
    });

    testWidgets('tapping an online row, its button or Enter connects to its ID', (tester) async {
      final (_, log) = await pumpAccountCard(tester);

      await tester.tap(find.text('Office PC'));
      await settleCard(tester);
      expect(log.ids, ['office-pc']);

      await tester.tap(find.widgetWithText(TextButton, 'Connect').first);
      await settleCard(tester);
      expect(log.ids.length, 2);

      log.ids.clear();
      Focus.of(tester.element(find.text('Office PC'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settleCard(tester);
      expect(log.ids, ['office-pc']);
    });

    testWidgets('nothing connects while another connection is being made', (tester) async {
      final (_, log) = await pumpAccountCard(tester);
      ConnectFlow.running.value = true;
      addTearDown(() => ConnectFlow.running.value = false);
      await tester.pump();

      await tester.tap(find.text('Office PC'));
      await tester.pump();
      expect(log.ids, isEmpty);
      final button = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Connect').first);
      expect(button.onPressed, isNull);
    });

    testWidgets('shows six rows and a toggle for the rest', (tester) async {
      await pumpAccountCard(
        tester,
        prepare: (env) => env.client.mockAccountDevices = [
          for (var i = 1; i <= 9; i++)
            AccountDevice(id: 'pc-$i', name: 'PC $i', platform: 'windows', online: true),
        ],
      );

      expect(find.text('PC 6'), findsOneWidget);
      expect(find.text('PC 7'), findsNothing);
      await tester.tap(find.text('Show all 9'));
      await tester.pump();
      expect(find.text('PC 9'), findsOneWidget);
      await tester.tap(find.text('Show less'));
      await tester.pump();
      expect(find.text('PC 7'), findsNothing);
    });

    testWidgets('an empty list says so', (tester) async {
      await pumpAccountCard(tester, prepare: (env) => env.client.mockAccountDevices = const []);
      expect(find.text('No devices yet'), findsOneWidget);
    });
  });

  group('refreshing and errors', () {
    testWidgets('the refresh button loads the list again', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      expect(_deviceCalls(env), 1);

      env.client.mockAccountDevices = [
        ...env.client.mockAccountDevices,
        const AccountDevice(id: 'new-one', name: 'Brand new PC', platform: 'windows', online: true),
      ];
      await tester.tap(find.byTooltip('Refresh'));
      await settleCard(tester);
      expect(_deviceCalls(env), 2);
      expect(find.text('Brand new PC'), findsOneWidget);
    });

    testWidgets('a failed load offers a retry', (tester) async {
      final (env, _) = await pumpAccountCard(
        tester,
        prepare: (env) => env.client.failNext('devices', const KdError(KdErrorCode.network)),
      );
      expect(find.text("Couldn't load your devices"), findsOneWidget);
      expect(find.text('Office PC'), findsNothing);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Retry'));
      await settleCard(tester);
      expect(find.text("Couldn't load your devices"), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
      // The failed first call never reached the service.
      expect(_deviceCalls(env), 1);
    });

    testWidgets('the list refreshes by itself and keeps what it has when that fails', (
      tester,
    ) async {
      final (env, _) = await pumpAccountCard(tester);
      expect(_deviceCalls(env), 1);

      await tester.pump(kDevicesRefreshInterval + const Duration(seconds: 1));
      await tester.pump();
      expect(_deviceCalls(env), 2);

      env.client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.pump(kDevicesRefreshInterval);
      await tester.pump();
      // The failed call is swallowed before the service counts it.
      expect(_deviceCalls(env), 2);
      expect(find.text("Couldn't load your devices"), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
    });

    testWidgets('not_signed_in from the server falls back to the invitation', (tester) async {
      await pumpAccountCard(
        tester,
        prepare: (env) => env.client.failNext('devices', const KdError(KdErrorCode.notSignedIn)),
      );
      expect(find.text(_signedOutLead), findsOneWidget);
      expect(find.text("Couldn't load your devices"), findsNothing);
    });
  });

  group('looks', () {
    testWidgets('Chinese and dark', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      await env.useChineseAndDark(tester);
      await settleCard(tester);

      expect(find.text('我的设备'), findsOneWidget);
      expect(find.text('地址簿'), findsOneWidget);
      expect(find.text('本机'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '连接'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a narrow column does not overflow', (tester) async {
      final (env, _) = await pumpAccountCard(tester, width: 380);
      expect(tester.takeException(), isNull);
      await env.useChineseAndDark(tester);
      await settleCard(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('inside the home page', (tester) async {
      await AccountEnv.create(tester);
      await pumpApp(tester, const HomePage(), size: const Size(1100, 1500));
      await settleCard(tester);
      expect(find.text('My devices'), findsOneWidget);
      expect(find.text('Living room Mac'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  test('devices sort online first, then by the name shown', () {
    final sorted = DevicesController.sorted(const [
      AccountDevice(id: 'c', name: 'Charlie', platform: 'linux', online: false),
      AccountDevice(id: 'b', name: 'Bravo', alias: 'Alpha', platform: 'linux', online: true),
      AccountDevice(id: 'a', name: 'Zulu', platform: 'linux', online: true),
    ]);
    expect(sorted.map((d) => d.id), ['b', 'a', 'c']);
  });

  test('platform names map to platforms', () {
    expect(devicePlatformFromName('windows'), DevicePlatform.windows);
    expect(devicePlatformFromName('MacOS'), DevicePlatform.macos);
    expect(devicePlatformFromName('toaster'), DevicePlatform.unknown);
  });
}

/// A client with no account service.
class _NoAccountClient extends _Bare {}

class _Bare implements KubeDeskClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
