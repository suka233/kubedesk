import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_open.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';

import '../account/_card_harness.dart';
import '../session/_harness.dart';

final _item = find.byType(RdpMenuItem);

/// Runs [body] as on [system]; the client of Windows is always there.
void _testOn(TargetPlatform system, String description, WidgetTesterCallback body) =>
    testWidgets(description, body, variant: TargetPlatformVariant.only(system));

Future<void> _openMenu(WidgetTester tester, Finder button) async {
  await tester.tap(button);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  _testOn(TargetPlatform.windows, 'My devices: online Windows computers, also of others', (
    tester,
  ) async {
    await pumpAccountCard(
      tester,
      prepare: (env) {
        env.client.mockAccountDevices = const [
          AccountDevice(
            id: 'office-pc',
            name: 'Office PC',
            alias: 'Reception',
            platform: 'windows',
            online: true,
            ownerId: 'user-1',
          ),
          AccountDevice(
            id: 'lab-pc',
            name: 'Lab PC',
            platform: 'windows',
            online: true,
            ownerId: 'user-9',
          ),
          AccountDevice(
            id: 'old-pc',
            name: 'Old PC',
            platform: 'windows',
            online: false,
            ownerId: 'user-1',
          ),
          AccountDevice(
            id: 'mac-mini',
            name: 'Mac mini',
            platform: 'macos',
            online: true,
            ownerId: 'user-1',
          ),
        ];
      },
    );
    for (final (id, offered, removable) in [
      ('office-pc', true, true),
      ('lab-pc', true, false),
      ('old-pc', false, true),
      ('mac-mini', false, true),
    ]) {
      final more = find.byKey(ValueKey('device-more-$id'));
      await _openMenu(tester, more);
      expect(_item, offered ? findsOneWidget : findsNothing, reason: id);
      expect(
        find.byKey(const ValueKey('menu-remove-device')),
        removable ? findsOneWidget : findsNothing,
        reason: id,
      );
      if (id == 'office-pc') {
        final item = tester.widget<RdpMenuItem>(_item);
        expect((item.peerId, item.name), ('office-pc', 'Reception'));
      }
      await _openMenu(tester, more);
      expect(find.byKey(const ValueKey('menu-remove-device')), findsNothing);
    }

    await _openMenu(tester, find.byKey(const ValueKey('device-more-office-pc')));
    await tester.tap(_item);
    await settleCard(tester);
    expect(find.byType(RdpIntroDialog), findsOneWidget);
  });

  _testOn(TargetPlatform.linux, 'My devices: not from a system without a client', (tester) async {
    await pumpAccountCard(
      tester,
      prepare: (env) => env.client.mockAccountDevices = const [
        AccountDevice(
          id: 'lab-pc',
          name: 'Lab PC',
          platform: 'windows',
          online: true,
          ownerId: 'user-9',
        ),
      ],
    );
    expect(find.text('Lab PC'), findsOneWidget);
    expect(find.byKey(const ValueKey('device-more-lab-pc')), findsNothing);
  });

  _testOn(TargetPlatform.macOS, 'address book: entries that are Windows computers', (tester) async {
    final (env, _) = await pumpAccountCard(tester);
    env.client.entryDevice['office-pc'] = (platform: DevicePlatform.windows, deviceName: null);
    env.client.entryDevice['mac-mini'] = (platform: DevicePlatform.macos, deviceName: null);
    await tester.tap(find.text('Address books'));
    await settleCard(tester);
    final offered = <String>{};
    final menus = find.byTooltip('More actions');
    expect(menus, findsAtLeastNWidgets(2));
    for (var i = 0; i < menus.evaluate().length; i++) {
      await _openMenu(tester, menus.at(i));
      for (final item in tester.widgetList<RdpMenuItem>(_item)) {
        offered.add(item.peerId);
      }
      await _openMenu(tester, menus.at(i));
    }
    expect(offered, {'office-pc'});
  });

  _testOn(TargetPlatform.windows, 'session: off, with the reason, while ports are not forwarded', (
    tester,
  ) async {
    final session = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'session-1',
      peerId: 'office-pc',
      peerName: 'Office PC',
      peerPlatform: DevicePlatform.windows,
    );
    addTearDown(session.close);
    await pumpSession(tester, SessionPage(session: session), controls: FakeWindowControls());
    session.simulatePermissions(
      SessionPermission.values.toSet()..remove(SessionPermission.tunnel),
    );
    await tester.pump();
    await openToolbarMore(tester);
    final button = find.descendant(of: _item, matching: find.byType(MenuItemButton));
    expect(tester.widget<MenuItemButton>(button).onPressed, isNull);
    expect(find.text('Port forwarding is not allowed'), findsOneWidget);

    session.simulatePermissions(SessionPermission.values.toSet());
    await tester.pump();
    await tester.pump();
    expect(tester.widget<MenuItemButton>(button).onPressed, isNotNull);
    expect(find.text('Port forwarding is not allowed'), findsNothing);
  });

  for (final (system, offered) in [
    (TargetPlatform.macOS, true),
    (TargetPlatform.windows, true),
    (TargetPlatform.linux, false),
  ]) {
    _testOn(system, 'session: ${offered ? 'offered' : 'not offered'} on ${system.name}', (
      tester,
    ) async {
      final session = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: session), controls: FakeWindowControls());
      await tester.pump();
      await openToolbarMore(tester);
      expect(_item, offered ? findsOneWidget : findsNothing);
      if (offered) {
        final item = tester.widget<RdpMenuItem>(_item);
        expect((item.peerId, item.name), (session.peerId, session.peerName));
      }
    });
  }
}
