import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/account/account_card.dart';

import '../home/_harness.dart' show pumpApp;
import '_account_harness.dart';

/// IDs the card was asked to connect to.
class ConnectLog {
  final List<String> ids = [];
}

/// Creates the account environment and shows the card alone in a scrolling
/// page [width] wide (the full window when null).
Future<(AccountEnv, ConnectLog)> pumpAccountCard(
  WidgetTester tester, {
  bool signedIn = true,
  double? width,
  Size size = const Size(1100, 1400),
  void Function(AccountEnv env)? prepare,
  DevicePlatform platform = DevicePlatform.macos,
  HostPlatformSupport hostPlatformSupport = const HostPlatformSupport.supported(),
}) async {
  final env = await AccountEnv.create(
    tester,
    signedIn: signedIn,
    platform: platform,
    hostPlatformSupport: hostPlatformSupport,
  );
  prepare?.call(env);
  final log = ConnectLog();
  Widget card = AccountCard(gap: 0, onConnect: log.ids.add);
  if (width != null) card = SizedBox(width: width, child: card);
  await pumpApp(
    tester,
    SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Align(alignment: Alignment.topLeft, child: card),
    ),
    size: size,
  );
  await settleCard(tester);
  return (env, log);
}

/// Lets loads and dialog animations finish.
Future<void> settleCard(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// Shows the card for the environment that [AccountEnv.create] already installed.
Future<void> pumpAccountCardFor(WidgetTester tester, ConnectLog log) async {
  await pumpApp(
    tester,
    SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Align(
        alignment: Alignment.topLeft,
        child: AccountCard(gap: 0, onConnect: log.ids.add),
      ),
    ),
    size: const Size(1100, 1400),
  );
  await settleCard(tester);
}
