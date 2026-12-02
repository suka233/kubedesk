import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/host/share_dialog.dart';
import 'package:kubedesk_desktop/features/settings/settings_widgets.dart';

import '../home/_harness.dart' show captureClipboard, pumpApp;
import '_host_harness.dart';

class _Clock {
  _Clock(this.value);

  DateTime value;
  DateTime call() => value;
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// Opens the dialog the way the device card does and returns the fake clock.
Future<_Clock> _open(WidgetTester tester, {Size size = const Size(900, 900)}) async {
  final clock = _Clock(DateTime.now());
  await pumpApp(
    tester,
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showDialog<void>(
          context: context,
          builder: (_) => GuestShareDialog(now: clock.call),
        ),
        child: const Text('open'),
      ),
    ),
    size: size,
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return clock;
}

PermissionToggleChip _chip(WidgetTester tester, String label) =>
    tester.widget<PermissionToggleChip>(
      find.byWidgetPredicate((w) => w is PermissionToggleChip && w.label == label),
    );

Future<void> _create(WidgetTester tester, {String label = 'Create link'}) async {
  await tester.tap(find.widgetWithText(FilledButton, label));
  await _flush(tester);
}

void main() {
  testWidgets('starts with viewing and chat, valid for five minutes', (tester) async {
    await HostEnv.create(tester);
    await _open(tester);

    expect(find.text('Invite a guest'), findsOneWidget);
    final view = _chip(tester, 'View screen');
    expect(view.selected, isTrue);
    expect(view.locked, isTrue);
    expect(_chip(tester, 'Chat').selected, isTrue);
    for (final label in ['Keyboard and mouse', 'Clipboard', 'File transfer', 'Audio']) {
      expect(_chip(tester, label).selected, isFalse, reason: label);
    }
    expect(
      tester.widget<KdSegmented<Duration>>(find.byType(KdSegmented<Duration>)).value,
      const Duration(minutes: 5),
    );
    expect(find.text('5 min'), findsOneWidget);
    expect(find.text('15 min'), findsOneWidget);
    expect(find.text('1 hour'), findsOneWidget);
  });

  testWidgets('creates a link with the chosen access and shows it with a QR code', (tester) async {
    final env = await HostEnv.create(tester);
    env.client.guestApproval = (_) async => true;
    await _open(tester);

    await tester.tap(find.text('Keyboard and mouse'));
    await tester.tap(find.text('Chat'));
    await tester.tap(find.text('15 min'));
    await tester.pump();
    await _create(tester);

    expect(find.textContaining('kubedesk://guest?'), findsOneWidget);
    final qr = tester.widget<KdQrCode>(find.byType(KdQrCode));
    expect(qr.data, startsWith('kubedesk://guest?'));
    expect(find.textContaining(RegExp(r'^Expires at \d\d:\d\d')), findsOneWidget);
    expect(find.textContaining(RegExp(r'1[45]:\d\d left')), findsOneWidget);
    expect(
      find.text('The link works once and you still have to confirm the connection.'),
      findsOneWidget,
    );
    expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget);
    expect(find.text('Create another'), findsOneWidget);

    // What the link grants: viewing and input, no chat any more.
    final session = await tester.runAsync(() => env.client.connectGuest(qr.data));
    expect(session!.assistance.grantedPermissions, {
      SessionPermission.view,
      SessionPermission.input,
    });
    await tester.runAsync(session.close);
  });

  testWidgets('groups clipboard and files as read and write', (tester) async {
    final env = await HostEnv.create(tester);
    env.client.guestApproval = (_) async => true;
    await _open(tester);
    await tester.tap(find.text('Clipboard'));
    await tester.tap(find.text('File transfer'));
    await tester.pump();
    await _create(tester);

    final qr = tester.widget<KdQrCode>(find.byType(KdQrCode));
    final session = await tester.runAsync(() => env.client.connectGuest(qr.data));
    expect(session!.assistance.grantedPermissions, {
      SessionPermission.view,
      SessionPermission.chat,
      SessionPermission.clipboardRead,
      SessionPermission.clipboardWrite,
      SessionPermission.fileRead,
      SessionPermission.fileWrite,
    });
    // The granted items are listed as chips under the link.
    expect(find.text('Read clipboard'), findsOneWidget);
    expect(find.text('Write files'), findsOneWidget);
    await tester.runAsync(session.close);
  });

  testWidgets('the link can be copied', (tester) async {
    await HostEnv.create(tester);
    final copied = captureClipboard(tester);
    await _open(tester);
    await _create(tester);

    await tester.tap(find.byTooltip('Copy link'));
    await tester.pump();
    expect(copied, hasLength(1));
    expect(copied.single, startsWith('kubedesk://guest?'));
  });

  testWidgets('counts down and turns into an expired state', (tester) async {
    await HostEnv.create(tester);
    final clock = await _open(tester);
    await _create(tester);
    expect(find.textContaining('left'), findsOneWidget);

    clock.value = clock.value.add(const Duration(minutes: 4, seconds: 30));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining(RegExp(r'0:[23]\d left')), findsOneWidget);
    expect(find.text('This link has expired'), findsNothing);

    clock.value = clock.value.add(const Duration(minutes: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('This link has expired'), findsOneWidget);
    expect(find.textContaining('left'), findsNothing);
    expect(
      tester
          .widget<Opacity>(
            find.ancestor(of: find.byType(KdQrCode), matching: find.byType(Opacity)).first,
          )
          .opacity,
      lessThan(1),
    );
  });

  testWidgets('Create another returns to the form', (tester) async {
    await HostEnv.create(tester);
    await _open(tester);
    await _create(tester);
    await tester.tap(find.text('Create another'));
    await _flush(tester);
    expect(find.byType(KdQrCode), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Create link'), findsOneWidget);
    expect(find.text('What the guest can do'.toUpperCase()), findsOneWidget);
  });

  testWidgets('Done closes the dialog', (tester) async {
    await HostEnv.create(tester);
    await _open(tester);
    await _create(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(GuestShareDialog), findsNothing);
  });

  /// Lets a dialog open or close.
  Future<void> settleDialog(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Closes the sign-in dialog the way a finished sign-in does.
  Future<void> closeSignIn(WidgetTester tester, {required bool signedIn}) async {
    Navigator.of(tester.element(find.byType(SignInDialog))).pop(signedIn);
    await settleDialog(tester);
  }

  testWidgets('without a signed-in account the sign-in dialog opens at once', (tester) async {
    final env = await HostEnv.create(tester);
    env.client.signedInAccount = null;
    await _open(tester);
    await _create(tester);
    await settleDialog(tester);

    expect(find.byType(SignInDialog), findsOneWidget);
    // Nothing sends the user to the settings any more.
    expect(HomeNavigation.route.value, HomeRoute.home);
    expect(find.byType(KdQrCode), findsNothing);
  });

  testWidgets('cancelling the sign-in leaves a banner that asks again', (tester) async {
    final env = await HostEnv.create(tester);
    env.client.signedInAccount = null;
    await _open(tester);
    await _create(tester);
    await settleDialog(tester);
    await closeSignIn(tester, signedIn: false);

    expect(find.byType(SignInDialog), findsNothing);
    expect(find.byType(GuestShareDialog), findsOneWidget);
    expect(find.text('Sign-in required'), findsOneWidget);
    expect(
      find.text('Creating guest links needs a signed-in account on your server.'),
      findsOneWidget,
    );
    expect(find.text('Open settings'), findsNothing);
    expect(find.byType(KdQrCode), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await settleDialog(tester);
    expect(find.byType(SignInDialog), findsOneWidget);
    await closeSignIn(tester, signedIn: false);
    expect(HomeNavigation.route.value, HomeRoute.home);
  });

  testWidgets('signing in creates the link without another click', (tester) async {
    final env = await HostEnv.create(tester);
    env.client.signedInAccount = null;
    await _open(tester);
    await _create(tester);
    await settleDialog(tester);

    env.client.signedInAccount = 'alex';
    await closeSignIn(tester, signedIn: true);
    await _flush(tester);

    expect(find.byType(SignInDialog), findsNothing);
    expect(find.text('Sign-in required'), findsNothing);
    expect(find.byType(KdQrCode), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget);
  });

  testWidgets('a sign-in that did not take asks only once more through the banner', (
    tester,
  ) async {
    final env = await HostEnv.create(tester);
    env.client.signedInAccount = null;
    await _open(tester);
    await _create(tester);
    await settleDialog(tester);
    // The dialog reports success but the account is still missing.
    await closeSignIn(tester, signedIn: true);
    await _flush(tester);

    expect(find.byType(SignInDialog), findsNothing);
    expect(find.text('Sign-in required'), findsOneWidget);
    expect(find.byType(KdQrCode), findsNothing);
  });

  testWidgets('any other failure is explained and can be retried', (tester) async {
    final env = await HostEnv.create(tester);
    env.client.failNextShare = const KdError(KdErrorCode.network);
    await _open(tester);
    await _create(tester);
    expect(find.text('Could not create the link'), findsOneWidget);
    expect(find.text('Sign-in required'), findsNothing);

    await _create(tester);
    expect(find.text('Could not create the link'), findsNothing);
    expect(find.byType(KdQrCode), findsOneWidget);
  });

  testWidgets('reads in Chinese and dark in a small window without overflowing', (tester) async {
    final env = await HostEnv.create(tester);
    await env.useChineseAndDark(tester);
    await _open(tester, size: const Size(480, 700));
    expect(tester.takeException(), isNull);
    expect(find.text('邀请访客'), findsOneWidget);
    await _create(tester, label: '生成链接');
    expect(tester.takeException(), isNull);
    expect(find.textContaining('过期'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
  });
}
