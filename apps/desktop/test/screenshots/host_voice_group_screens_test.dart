// Renders reference images of the voice call of several controllers, as the
// person at the controlled computer sees it: the box on the card of the main
// window, and the small window in its slim and its expanded form, with this
// computer in the call and out of it. It only runs when KD_SHOT_DIR names a
// folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/host/host_voice.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../features/host/_host_harness.dart';
import '_shot_support.dart';

const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.light, 'en', 'light-en'),
  (Brightness.dark, 'zh', 'dark-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

const _voicePermissions = {Permission.view, Permission.input, Permission.voice};

/// Three controllers join, in this order, so their IDs are 1, 2, 3, and all of
/// them are in the voice call: the first talks, the second just listens, the
/// third has the microphone off. With [localIn] this computer is in the call too.
Future<HostSpyClient> _call(WidgetTester tester, HostEnv env, {required bool localIn}) async {
  final client = env.client;
  addTearDown(() => HostVoice.of(client)?.dispose());
  for (final (name, platform) in [
    ('Mia Chen', DevicePlatform.windows),
    ('林悦', DevicePlatform.macos),
    ('Ben Okafor', DevicePlatform.web),
  ]) {
    client.simulateHostSession(
      controllerName: name,
      controllerPlatform: platform,
      permissions: _voicePermissions,
    );
  }
  final room = client.mockHostCollaboration.room
    ..simulateVoiceJoin(1)
    ..simulateVoiceJoin(2)
    ..simulateVoiceJoin(3)
    ..simulateVoiceLevel(1, 0.05)
    ..simulateVoiceMute(3, true);
  if (localIn) room.simulateVoiceJoin(0);
  // The client closes the roster before it ends the calls that are in it.
  addTearDown(() => room.simulateVoiceLeave(0));
  await tester.pump();
  await tester.pump();
  return client;
}

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    for (final localIn in [true, false]) {
      final state = localIn ? 'in' : 'out';

      testWidgets('the card with the voice call, this computer $state ($name)', (tester) async {
        final env = await HostEnv.create(tester);
        await _call(tester, env, localIn: localIn);
        shotSize(tester, const Size(560, 1020));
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
        await saveShot(tester, 'host-voice-card-$state-$name');
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));
      }, skip: !canShoot);

      testWidgets('the card in a narrow window, this computer $state ($name)', (tester) async {
        final env = await HostEnv.create(tester);
        await _call(tester, env, localIn: localIn);
        shotSize(tester, const Size(340, 860));
        await tester.pumpWidget(
          shotApp(
            const SingleChildScrollView(
              padding: EdgeInsets.all(12),
              child: HostSessionsCard(gap: 20),
            ),
            brightness: brightness,
            locale: Locale(language),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'host-voice-card-narrow-$state-$name');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));
      }, skip: !canShoot);

      testWidgets('the expanded small window with the voice call, this computer $state ($name)', (
        tester,
      ) async {
        final env = await HostEnv.create(tester);
        final controller = HostPanelController(
          client: env.client,
          workspace: env.workspace,
          l10n: () => lookupAppLocalizations(Locale(language)),
          topLeftFor: (size) => const Offset(900, 60),
        )..start();
        addTearDown(controller.dispose);
        await _call(tester, env, localIn: localIn);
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
        await saveShot(tester, 'host-voice-panel-expanded-$state-$name');
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));
      }, skip: !canShoot);

      testWidgets('the slim small window with the voice call, this computer $state ($name)', (
        tester,
      ) async {
        final env = await HostEnv.create(tester);
        final controller = HostPanelController(
          client: env.client,
          workspace: env.workspace,
          l10n: () => lookupAppLocalizations(Locale(language)),
          topLeftFor: (size) => const Offset(900, 60),
        )..start();
        addTearDown(controller.dispose);
        await _call(tester, env, localIn: localIn);
        shotSize(tester, Size(420, controller.size.height));
        await tester.pumpWidget(
          shotApp(
            HostPanelPage(controller: controller),
            brightness: brightness,
            locale: Locale(language),
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await saveShot(tester, 'host-voice-panel-slim-$state-$name');
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));
      }, skip: !canShoot);
    }

    // The question about the microphone, which comes before this computer joins.
    testWidgets('the card with the question about the microphone ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      await _call(tester, env, localIn: false);
      env.client.simulateMicrophonePermission(MicrophonePermission.notDetermined);
      shotSize(tester, const Size(560, 1020));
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
      await tester.tap(find.byKey(const ValueKey('host-voice-join')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'host-voice-guide-card-explain-$name');
      env.client.simulateMicrophonePermission(MicrophonePermission.denied);
      await tester.tap(find.byKey(const ValueKey('voice-mic-dismiss')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('host-voice-join')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'host-voice-guide-card-denied-$name');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);

    for (final collapsed in [true, false]) {
      final form = collapsed ? 'slim' : 'expanded';
      testWidgets('the $form small window with the question about the microphone ($name)', (
        tester,
      ) async {
        final env = await HostEnv.create(tester);
        final controller = HostPanelController(
          client: env.client,
          workspace: env.workspace,
          l10n: () => lookupAppLocalizations(Locale(language)),
          topLeftFor: (size) => const Offset(900, 60),
        )..start();
        addTearDown(controller.dispose);
        await _call(tester, env, localIn: false);
        env.client.simulateMicrophonePermission(
          collapsed ? MicrophonePermission.notDetermined : MicrophonePermission.denied,
        );
        if (!collapsed) controller.toggleCollapsed();
        shotSize(tester, Size(420, controller.size.height + 200));
        await tester.pumpWidget(
          shotApp(
            HostPanelPage(controller: controller),
            brightness: brightness,
            locale: Locale(language),
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await tester.tap(find.byKey(const ValueKey('host-voice-join')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        // The window is as high as the panel asks for, as it is on the screen.
        shotSize(tester, Size(420, controller.size.height));
        await tester.pump(const Duration(milliseconds: 100));
        await saveShot(tester, 'host-voice-guide-panel-$form-$name');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));
      }, skip: !canShoot);
    }
  }
}
