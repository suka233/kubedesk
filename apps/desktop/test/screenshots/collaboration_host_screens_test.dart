// Renders reference images of several people controlling one computer, as the
// person at that computer sees it: the card with the sessions, the small window
// that tells somebody is in control, and the window that asks whether to let one
// more in. It only runs when KD_SHOT_DIR names a folder to write them to, and
// needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../features/host/_host_harness.dart';
import '_shot_support.dart';

const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.light, 'en', 'light-en'),
  (Brightness.dark, 'zh', 'dark-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

/// Three controllers join, in this order; participant IDs follow it from 1.
Future<HostSpyClient> _threeControllers(WidgetTester tester, HostEnv env) async {
  env.client
    ..simulateHostSession(controllerName: 'Mia Chen', controllerPlatform: DevicePlatform.windows)
    ..simulateHostSession(controllerName: '林悦', controllerPlatform: DevicePlatform.macos)
    ..simulateHostSession(controllerName: 'Ben Okafor', controllerPlatform: DevicePlatform.web);
  await tester.pump();
  await tester.pump();
  return env.client;
}

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    testWidgets('the card with three controllers ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      final client = await _threeControllers(tester, env);
      client.mockHostCollaboration.room.simulateHolder(1, locked: true);
      shotSize(tester, const Size(560, 820));
      await tester.pumpWidget(
        shotApp(
          const SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: HostSessionsCard(gap: 20),
          ),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'host-card-3-people-$name');

      // The person here uses the computer.
      client.mockHostCollaboration.room.simulateHolder(2);
      client.mockHostCollaboration.room.simulateLocalActivity(
        duration: const Duration(seconds: 20),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'host-card-local-$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the small window with three controllers ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      final controller = HostPanelController(
        client: env.client,
        workspace: env.workspace,
        l10n: () => lookupAppLocalizations(Locale(language)),
        topLeftFor: (size) => const Offset(900, 60),
      )..start();
      addTearDown(controller.dispose);
      final client = await _threeControllers(tester, env);
      client.mockHostCollaboration.room.simulateHolder(1);
      await tester.pump();
      shotSize(tester, Size(420, controller.size.height));
      await tester.pumpWidget(
        shotApp(
          HostPanelPage(controller: controller),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await saveShot(tester, 'host-panel-slim-3-people-$name');

      controller.toggleCollapsed();
      shotSize(tester, Size(420, controller.size.height));
      await tester.pumpWidget(
        shotApp(
          HostPanelPage(controller: controller),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await saveShot(tester, 'host-panel-expanded-3-people-$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    testWidgets('the window that asks whether to let one more in ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      final client = await _threeControllers(tester, env);
      final request = client.simulateIncomingRequest(
        controllerName: 'Ravi Patel',
        requireApproval: true,
      );
      shotSize(tester, const Size(440, 796));
      await tester.pumpWidget(
        shotApp(
          IncomingRequestPage(request: request, onClose: () {}),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'host-incoming-request-$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 40));
    }, skip: !canShoot);
  }
}
