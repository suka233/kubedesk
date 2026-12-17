import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_feature_card.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_layout.dart';

import '_kvm_fakes.dart';

Finder _tile(String device, [String display = '1']) =>
    find.byKey(ValueKey('kvm-screen-$device-$display'));

Future<KvmEnv> _pump(
  WidgetTester tester, {
  KvmState Function(String localId)? state,
  Size size = const Size(1100, 1500),
}) async {
  final env = await KvmEnv.create(tester, state: state);
  await pumpKvm(tester, const KvmFeatureCard(), size: size);
  return env;
}

KvmScreen _placed(KvmEnv env, String device, [String display = '1']) =>
    env.fake.lastLayout!.firstWhere((s) => s.deviceId == device && s.displayId == display);

Future<TestGesture> _grab(WidgetTester tester, Finder tile) async {
  final gesture = await tester.startGesture(tester.getCenter(tile));
  // A first small move starts the drag.
  await gesture.moveBy(const Offset(8, 8));
  await tester.pump();
  return gesture;
}

void main() {
  testWidgets('draws every screen of every device, this computer apart', (tester) async {
    await _pump(tester);
    expect(_tile('studio-pc', '1'), findsOneWidget);
    expect(_tile('studio-pc', '2'), findsOneWidget);
    expect(_tile('studio-linux'), findsOneWidget);
    // The screens keep their shapes and lie where the group puts them.
    final mac = tester.getRect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('kvm-screen-') &&
            (w.key! as ValueKey<String>).value.endsWith('-1') &&
            !(w.key! as ValueKey<String>).value.contains('studio'),
      ),
    );
    final pc1 = tester.getRect(_tile('studio-pc', '1'));
    final pc2 = tester.getRect(_tile('studio-pc', '2'));
    expect(pc1.left, closeTo(mac.right, 1));
    expect(pc2.top, closeTo(pc1.bottom, 1));
    expect(mac.width / mac.height, closeTo(2560 / 1440, 0.02));
    expect(find.text('This computer'), findsWidgets);
    expect(find.text('Screen 2 · 1920 × 1080'), findsOneWidget);
  });

  testWidgets('a screen dragged shows where it would land and which edges connect', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byKey(const ValueKey('kvm-ghost')), findsNothing);
    final linux = tester.getRect(_tile('studio-linux'));
    final pc2 = tester.getRect(_tile('studio-pc', '2'));
    final gesture = await _grab(tester, _tile('studio-linux'));
    // Towards the left of the lower screen of the Windows computer.
    await gesture.moveTo(Offset(pc2.right + linux.width / 2 + 20, pc2.center.dy));
    await tester.pump();
    expect(find.byKey(const ValueKey('kvm-ghost')), findsOneWidget);
    final ghost = tester.getRect(find.byKey(const ValueKey('kvm-ghost')));
    expect(ghost.left, closeTo(pc2.right, 1));
    await gesture.up();
    await flushKvm(tester);
  });

  testWidgets('let go, a screen snaps next to the nearest edge and the new arrangement is sent', (
    tester,
  ) async {
    final env = await _pump(tester);
    final mac = tester.getRect(_tile(env.localId));
    final linux = tester.getRect(_tile('studio-linux'));
    final gesture = await _grab(tester, _tile('studio-linux'));
    await gesture.moveTo(
      Offset(mac.center.dx + 30, mac.bottom + linux.height / 2 + 14),
    );
    await tester.pump();
    await gesture.up();
    await flushKvm(tester);

    expect(env.fake.calls, ['setLayout']);
    final layout = env.fake.lastLayout!;
    expect(layout, hasLength(4));
    final linuxScreen = _placed(env, 'studio-linux');
    // Flush under the Mac: its top edge is the Mac's bottom edge.
    expect(linuxScreen.y, 1440);
    expect(linuxScreen.x, inInclusiveRange(-1920 + 1, 2560 - 16));
    // Nothing else moved.
    expect(_placed(env, 'studio-pc', '1').x, 2560);
    expect(_placed(env, env.localId).x, 0);
    expect(kvmComponents(layout), 1);
    // The drawing shows it.
    final after = tester.getRect(_tile('studio-linux'));
    expect(after.top, closeTo(tester.getRect(_tile(env.localId)).bottom, 1.5));
  });

  testWidgets('screens of one device are dragged together', (tester) async {
    final env = await _pump(tester);
    final pc1 = tester.getRect(_tile('studio-pc', '1'));
    final mac = tester.getRect(_tile(env.localId));
    // Under the Mac.
    final gesture = await _grab(tester, _tile('studio-pc', '1'));
    await gesture.moveTo(Offset(mac.center.dx, mac.bottom + pc1.height / 2 + 12));
    await tester.pump();
    await gesture.up();
    await flushKvm(tester);
    final one = _placed(env, 'studio-pc', '1');
    final two = _placed(env, 'studio-pc', '2');
    // Still one above the other, as they were.
    expect(two.x, one.x);
    expect(two.y - one.y, 1080);
    expect(one.y, 1440);
  });

  testWidgets('a move that would cut the group in two is refused and the screen goes back', (
    tester,
  ) async {
    final env = await _pump(
      tester,
      state: (id) => kvmState(
        members: [
          kvmMember(id, 'Studio Mac', 'macos', screens: [('1', 2560, 1440, 0, 0)]),
          kvmMember('other', 'Other', 'windows', screens: [('1', 1920, 1080, 2560, 0)]),
          kvmMember('third', 'Third', 'linux', screens: [('1', 1920, 1080, 4480, 0)]),
        ],
      ),
    );
    // The Windows computer is the link between the Mac and the third screen.
    final mac = tester.getRect(_tile(env.localId));
    final other = tester.getRect(_tile('other'));
    final third = tester.getRect(_tile('third'));
    final gesture = await _grab(tester, _tile('other'));
    await gesture.moveTo(Offset(third.center.dx, third.bottom + other.height / 2 + 14));
    await tester.pump();
    await gesture.up();
    await flushKvm(tester);
    expect(env.fake.calls, isEmpty);
    expect(find.byKey(const ValueKey('kvm-layout-issue')), findsOneWidget);
    expect(find.textContaining('cut some screens off'), findsOneWidget);
    expect(tester.getRect(_tile('other')).topLeft, other.topLeft);
    expect(tester.getRect(_tile(env.localId)).topLeft, mac.topLeft);
  });

  testWidgets('a screen cannot be put where there is no place for it', (tester) async {
    final env = await _pump(
      tester,
      state: (id) => kvmState(
        members: [
          kvmMember(id, 'Studio Mac', 'macos', screens: [('1', 1000, 500, 0, 0)]),
          kvmMember('other', 'Other', 'windows', screens: [('1', 1000, 500, 1000, 0)]),
        ],
      ),
    );
    // Dropped half on the other screen: it goes next to it, not on it.
    final other = tester.getRect(_tile('other'));
    final gesture = await _grab(tester, _tile(env.localId));
    await gesture.moveTo(other.center);
    await tester.pump();
    await gesture.up();
    await flushKvm(tester);
    if (env.fake.lastLayout != null) {
      final layout = env.fake.lastLayout!;
      expect(kvmCovers(layout[0].rect, layout[1].rect), isFalse);
      expect(kvmComponents(layout), 1);
    }
  });

  testWidgets('Line them up puts the devices in a row, this computer first', (tester) async {
    final env = await _pump(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('kvm-line-up')));
    await tester.tap(find.byKey(const ValueKey('kvm-line-up')));
    await flushKvm(tester);
    expect(env.fake.calls, ['setLayout']);
    final layout = env.fake.lastLayout!;
    expect(layout.first.deviceId, env.localId);
    expect(layout.first.x, 0);
    expect(kvmComponents(layout), 1);
  });

  testWidgets('a layout the core refuses is told, and the drawing goes back', (tester) async {
    final env = await _pump(tester);
    env.fake.failures['setLayout'] = const KdError(KdErrorCode.invalidArgument);
    final before = tester.getRect(_tile('studio-linux'));
    final mac = tester.getRect(_tile(env.localId));
    final gesture = await _grab(tester, _tile('studio-linux'));
    await gesture.moveTo(Offset(mac.center.dx, mac.bottom + before.height / 2 + 14));
    await tester.pump();
    await gesture.up();
    await flushKvm(tester);
    expect(find.byKey(const ValueKey('kvm-error')), findsOneWidget);
    // The message above the drawing moves it; compare with the Mac, which did not move.
    final after = tester.getRect(_tile('studio-linux'));
    final macAfter = tester.getRect(_tile(env.localId));
    expect(after.top - macAfter.top, closeTo(before.top - mac.top, 0.5));
    expect(after.left - macAfter.left, closeTo(before.left - mac.left, 0.5));
  });

  group('with the keyboard', () {
    Future<void> focus(WidgetTester tester, Finder tile) async {
      final inner = find.descendant(of: tile, matching: find.byType(AnimatedContainer)).first;
      Focus.of(tester.element(inner)).requestFocus();
      await tester.pump();
    }

    testWidgets('Space picks a screen up, the arrows move it and Space puts it down', (
      tester,
    ) async {
      final env = await _pump(tester);
      await focus(tester, _tile('studio-linux'));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(
        find.text('Picked up. Move it with the arrow keys, Space puts it down.'),
        findsOneWidget,
      );
      for (var i = 0; i < 14; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      }
      await tester.pump();
      expect(find.byKey(const ValueKey('kvm-ghost')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await flushKvm(tester);
      expect(env.fake.calls, ['setLayout']);
      final linux = _placed(env, 'studio-linux');
      // Moved down: now below the level of the Mac's top, still against the Mac's left edge.
      expect(linux.y, greaterThan(180));
      expect(kvmComponents(env.fake.lastLayout!), 1);
    });

    testWidgets('Esc puts it back where it was', (tester) async {
      final env = await _pump(tester);
      final before = tester.getRect(_tile('studio-linux'));
      await focus(tester, _tile('studio-linux'));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await flushKvm(tester);
      expect(env.fake.calls, isEmpty);
      expect(tester.getRect(_tile('studio-linux')).topLeft, before.topLeft);
      expect(find.byKey(const ValueKey('kvm-ghost')), findsNothing);
    });
  });

  testWidgets('fits a narrow window and a group of four devices', (tester) async {
    await _pump(
      tester,
      size: const Size(520, 1800),
      state: (id) => kvmState(
        members: [
          ...threeDevices(id),
          kvmMember('fourth', 'Fourth', 'windows', screens: [('1', 1366, 768, 0, 1440)]),
        ],
      ),
    );
    expect(tester.takeException(), isNull);
    expect(_tile('fourth'), findsOneWidget);
  });
}
