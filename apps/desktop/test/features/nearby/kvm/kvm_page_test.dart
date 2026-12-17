import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_hub.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';

import '_kvm_fakes.dart';

void main() {
  testWidgets('the card of sharing is on the Nearby devices page, under the others', (
    tester,
  ) async {
    await KvmEnv.create(tester);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpKvm(
      tester,
      SizedBox(height: 2300, child: NearbyPage(onBack: () {})),
      size: const Size(1200, 2400),
    );
    final cast = tester.getRect(find.byKey(const ValueKey('nearby-cast')));
    final second = tester.getRect(find.byKey(const ValueKey('nearby-second-screen')));
    final keyboard = tester.getRect(find.byKey(const ValueKey('nearby-keyboard')));
    expect(second.top, greaterThanOrEqualTo(cast.bottom));
    expect(keyboard.top, greaterThanOrEqualTo(second.bottom));
    expect(keyboard.width, closeTo(cast.width, 1));
    // No "coming soon" is left on it, and the switch is in its body.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('nearby-keyboard')),
        matching: find.text('Coming soon'),
      ),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('kvm-master-switch')), findsOneWidget);
  });

  testWidgets('the header of the card tells what is going on', (tester) async {
    final env = await KvmEnv.create(tester);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpKvm(
      tester,
      SizedBox(height: 2300, child: NearbyPage(onBack: () {})),
      size: const Size(1200, 2400),
    );
    env.fake.update(role: KvmRole.sending, peerId: 'studio-pc');
    await flushKvm(tester);
    // Once in the header of the card, once in the line under the switch.
    expect(find.text('Input handed to Studio PC'), findsNWidgets(2));
  });

  testWidgets('one hub serves every reader of the same interface', (tester) async {
    final env = await KvmEnv.create(tester);
    expect(identical(KvmHub.of(env.fake), KvmHub.current), isTrue);
    final hub = KvmHub.current;
    expect(hub.others.map((m) => m.deviceId), ['studio-pc', 'studio-linux']);
    expect(hub.local!.deviceId, env.localId);
    expect(hub.hasRoom, isTrue);
    env.fake.update(role: KvmRole.sending, peerId: 'studio-linux');
    await tester.pump();
    expect(hub.peer!.name, 'Studio Linux');
    env.fake.update(role: KvmRole.idle, clearPeer: true);
    await tester.pump();
    expect(hub.peer, isNull);
  });
}
