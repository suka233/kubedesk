import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/nearby/cast_hub.dart';
import 'package:kubedesk_desktop/features/nearby/cast_sender_bar.dart';
import 'package:kubedesk_desktop/features/nearby/cast_sender_panel.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '_cast_fakes.dart';
import '_nearby_env.dart';

FakeSending _live(FakeCast fake, int target) {
  fake.startCast(castTestTargets[target], const CastOptions(source: castTestScreen));
  return fake.goLive();
}

void main() {
  group('the bar in every window', () {
    testWidgets('is not there while nothing is cast, nor while a cast only connects', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, const CastSenderBar());
      expect(find.byKey(const ValueKey('cast-sender-bar')), findsNothing);

      env.cast!.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      await flush(tester);
      expect(find.byKey(const ValueKey('cast-sender-bar')), findsNothing);
    });

    testWidgets('tells who gets the picture and what is shown, and stops the cast', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, const CastSenderBar());
      _live(env.cast!, 0);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('cast-sender-bar')), findsOneWidget);
      expect(find.textContaining('Casting to Living Room PC'), findsOneWidget);
      expect(find.textContaining('Showing Main Display'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('cast-sender-stop')));
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(env.cast!.active, isEmpty);
      expect(find.byKey(const ValueKey('cast-sender-bar')), findsNothing);
    });

    testWidgets('names the first of several and stops them all', (tester) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, const CastSenderBar());
      _live(env.cast!, 0);
      _live(env.cast!, 1);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('Casting to Living Room PC and 1 other device'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-sender-stop')));
      await flush(tester);
      expect(env.cast!.stopAllCalls, 1);
      expect(env.cast!.active, isEmpty);
    });

    testWidgets('is part of the banner of every window', (tester) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, const HostBanner());
      _live(env.cast!, 0);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('cast-sender-bar')), findsOneWidget);
    });

    testWidgets('fits a narrow window with a long name', (tester) async {
      final env = await NearbyEnv.create(
        tester,
        cast: FakeCast(
          targetList: const [
            CastTarget(
              id: 'long',
              name: 'The conference room display on the third floor of the east wing',
              platform: 'windows',
              reach: CastReach.lan,
              acceptsCasts: true,
              trusted: true,
            ),
          ],
        ),
      );
      await pumpNearby(tester, const CastSenderBar(), size: const Size(420, 300));
      env.cast!.startCast(
        env.cast!.targetList.single,
        const CastOptions(source: castTestScreen),
      );
      env.cast!.goLive();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });
  });

  group('the small window on top of all others', () {
    CastSenderPanel panel(NearbyEnv env) => CastSenderPanel(
      hub: CastHub.of(env.cast!),
      workspace: env.workspace,
      l10n: () => lookupAppLocalizations(const Locale('en')),
      topLeftFor: (_) => const Offset(400, 40),
    );

    testWidgets('opens when a cast goes live, quietly, and closes when the last one ends', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester);
      final p = panel(env)..start();
      addTearDown(p.dispose);
      expect(env.workspace.auxWindows, isEmpty);

      env.cast!.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      await flush(tester);
      // Still connecting: the dialog that started it says how that goes.
      expect(env.workspace.auxWindows, isEmpty);

      env.cast!.goLive();
      await flush(tester);
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Casting');
      expect(env.host.calls, contains('create:${aux.viewId}:quiet'));
      final window = env.host.windows.firstWhere((w) => w.viewId == aux.viewId);
      expect(window.content.size, const Size(CastSenderPanel.width, CastSenderPanel.baseHeight));

      await env.cast!.stopSending();
      await flush(tester);
      expect(env.workspace.auxWindows, isEmpty);
    });

    testWidgets('grows by a row for each cast, and keeps one window', (tester) async {
      final env = await NearbyEnv.create(tester);
      final p = panel(env)..start();
      addTearDown(p.dispose);
      _live(env.cast!, 0);
      await flush(tester);
      _live(env.cast!, 1);
      await flush(tester);

      expect(env.workspace.auxWindows, hasLength(1));
      final window = env.host.windows.firstWhere((w) => w.viewId == p.viewId);
      expect(window.content.size, p.sizeFor(2));
      expect(p.sizeFor(2).height, greaterThan(p.sizeFor(1).height));
    });

    testWidgets('closing it hides it until the next cast', (tester) async {
      final env = await NearbyEnv.create(tester);
      final p = panel(env)..start();
      addTearDown(p.dispose);
      _live(env.cast!, 0);
      await flush(tester);
      env.workspace.closeAuxWindow(p.viewId!, userInitiated: true);
      await flush(tester);
      expect(env.workspace.auxWindows, isEmpty);

      // The same cast does not bring it back, even when another joins.
      _live(env.cast!, 1);
      await flush(tester);
      expect(env.workspace.auxWindows, isEmpty);

      await env.cast!.stopSending();
      await flush(tester);
      _live(env.cast!, 0);
      await flush(tester);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('its content stops each cast', (tester) async {
      final env = await NearbyEnv.create(tester);
      final fake = env.cast!;
      _live(fake, 0);
      final second = _live(fake, 1);
      await pumpNearby(
        tester,
        CastSenderPanelPage(hub: CastHub.of(fake)),
        size: const Size(400, 200),
      );
      expect(find.text('Casting to Living Room PC'), findsOneWidget);
      expect(find.text('Casting to Kitchen Tablet'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('cast-panel-stop-${second.id}')));
      await flush(tester);
      expect(fake.active.map((c) => c.target.id), ['living-room']);
      await tester.tap(find.byKey(ValueKey('cast-panel-stop-${fake.active.single.id}')));
      await flush(tester);
      expect(fake.active, isEmpty);
    });
  });
}
