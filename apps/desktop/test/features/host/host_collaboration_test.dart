import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_session_widgets.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

Future<HostEnv> _card(WidgetTester tester, {Size size = const Size(560, 1000)}) async {
  final env = await HostEnv.create(tester);
  await pumpApp(
    tester,
    const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
    size: size,
  );
  return env;
}

/// Controllers join in this order, so their participant IDs are 1, 2, 3.
HostSessionInfo _join(HostEnv env, String name, {Set<Permission>? permissions}) =>
    env.client.simulateHostSession(
      controllerName: name,
      controllerPlatform: DevicePlatform.windows,
      permissions: permissions ?? const {Permission.view, Permission.input},
    );

MockHostRoom _room(HostEnv env) => MockHostRoom(env.client);

/// Short way to the scripted room of the mock host.
class MockHostRoom {
  MockHostRoom(HostSpyClient client) : room = client.mockHostCollaboration.room;

  final MockSessionCollaboration room;

  CollaborationState get state => room.state;
  void holder(int? id, {bool locked = false}) => room.simulateHolder(id, locked: locked);
  void local() => room.simulateLocalActivity(duration: const Duration(seconds: 30));
}

Finder _avatar(HostSessionInfo info) => find.byKey(ValueKey('host-card-avatar-${info.sessionId}'));
Finder _role(HostSessionInfo info) => find.byKey(ValueKey('host-card-role-${info.sessionId}'));

void main() {
  group('the card of the sessions', () {
    testWidgets('is as it was with one controller: no colour, no role, no buttons of control', (
      tester,
    ) async {
      final env = await _card(tester);
      final one = _join(env, 'Admin Console');
      await _flush(tester);
      expect(find.byType(HostControllerIcon), findsOneWidget);
      expect(_avatar(one), findsNothing);
      expect(_role(one), findsNothing);
      expect(find.byKey(const ValueKey('host-collab-text')), findsNothing);
      expect(find.text('Hand over'), findsNothing);
      expect(find.text('Take back'), findsNothing);
    });

    testWidgets('says, on top, who of several controllers has the mouse', (tester) async {
      final env = await _card(tester);
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      final room = _room(env);
      await _flush(tester);
      String line() => tester.widget<Text>(find.byKey(const ValueKey('host-collab-text'))).data!;
      String count() => tester.widget<Text>(find.byKey(const ValueKey('host-collab-count'))).data!;
      expect(line(), 'Nobody is operating');
      expect(count(), '2 connected');
      room.holder(1);
      await _flush(tester);
      expect(line(), 'Mia Chen is operating');
      expect(count(), '2 connected');
      room.holder(1, locked: true);
      await _flush(tester);
      expect(line(), 'Mia Chen locked control');
      room.local();
      await _flush(tester);
      expect(line(), 'This computer is in use');
      await tester.pump(const Duration(seconds: 40));
    });

    testWidgets('gives each controller a colour and a role', (tester) async {
      final env = await _card(tester);
      final mia = _join(env, 'Mia Chen');
      final ben = _join(env, 'Ben Okafor');
      final room = _room(env);
      room.holder(1, locked: true);
      await _flush(tester);
      expect(_avatar(mia), findsOneWidget);
      expect(_avatar(ben), findsOneWidget);
      expect(find.byType(HostControllerIcon), findsNothing);
      expect(
        find.descendant(of: _role(mia), matching: find.text('Locked control')),
        findsOneWidget,
      );
      expect(find.descendant(of: _role(ben), matching: find.text('Viewing')), findsOneWidget);
      room.holder(2);
      await _flush(tester);
      expect(find.descendant(of: _role(mia), matching: find.text('Viewing')), findsOneWidget);
      expect(find.descendant(of: _role(ben), matching: find.text('Operating')), findsOneWidget);
    });

    testWidgets('goes back to the plain card when all but one controller have left', (
      tester,
    ) async {
      final env = await _card(tester);
      final mia = _join(env, 'Mia Chen');
      final ben = _join(env, 'Ben Okafor');
      await _flush(tester);
      expect(find.byKey(const ValueKey('host-collab-text')), findsOneWidget);
      await env.client.disconnectHostSession(ben.sessionId);
      await _flush(tester);
      expect(find.byKey(const ValueKey('host-collab-text')), findsNothing);
      expect(_avatar(mia), findsNothing);
      expect(find.byType(HostControllerIcon), findsOneWidget);
    });

    testWidgets('offers to hand control to a controller who does not have it', (tester) async {
      final env = await _card(tester);
      final mia = _join(env, 'Mia Chen');
      final ben = _join(env, 'Ben Okafor');
      final room = _room(env);
      room.holder(1);
      await _flush(tester);
      expect(find.byKey(const ValueKey('host-collab-transfer-1')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('host-collab-transfer-2')));
      await _flush(tester);
      expect(room.state.holderId, 2);
      expect(find.descendant(of: _role(ben), matching: find.text('Operating')), findsOneWidget);
      expect(find.descendant(of: _role(mia), matching: find.text('Viewing')), findsOneWidget);
    });

    testWidgets('does not offer it to a controller who may not operate', (tester) async {
      final env = await _card(tester);
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor', permissions: const {Permission.view});
      await _flush(tester);
      final button = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('host-collab-transfer-2')),
      );
      expect(button.onPressed, isNull);
      expect(find.byTooltip('This person is not allowed to operate'), findsOneWidget);
    });

    testWidgets('lets the person here take control back from the one who has it', (tester) async {
      final env = await _card(tester);
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      final room = _room(env);
      room.holder(1);
      await _flush(tester);
      expect(find.byKey(const ValueKey('host-collab-unlock-1')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('host-collab-reclaim-1')));
      await _flush(tester);
      // The person here operates now, for a moment.
      expect(room.state.mode, CollaborationMode.local);
      expect(find.text('This computer is in use'), findsOneWidget);
      expect(find.text('2 connected'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('lets the person here lift a lock', (tester) async {
      final env = await _card(tester);
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      final room = _room(env);
      room.holder(1, locked: true);
      await _flush(tester);
      await tester.tap(find.byKey(const ValueKey('host-collab-unlock-1')));
      await _flush(tester);
      expect(room.state.mode, CollaborationMode.automatic);
      expect(room.state.holderId, 1);
      expect(find.byKey(const ValueKey('host-collab-unlock-1')), findsNothing);
      expect(find.byKey(const ValueKey('host-collab-reclaim-1')), findsOneWidget);
    });

    testWidgets('says it in Chinese', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      await pumpApp(
        tester,
        const SingleChildScrollView(child: HostSessionsCard(gap: 20)),
        size: const Size(560, 1000),
      );
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      _room(env).holder(1);
      await _flush(tester);
      expect(find.text('Mia Chen 正在操作'), findsOneWidget);
      expect(find.text('共 2 人'), findsOneWidget);
      expect(find.text('收回'), findsOneWidget);
      expect(find.text('转交控制'), findsOneWidget);
      expect(find.text('转交给他'), findsNothing);
    });
  });

  group('the small window', () {
    HostPanelController controller(HostEnv env) {
      final c = HostPanelController(
        client: env.client,
        workspace: env.workspace,
        l10n: _en,
        topLeftFor: (size) => const Offset(900, 60),
      );
      addTearDown(c.dispose);
      return c;
    }

    testWidgets('is the same size with one controller, and grows by a line with two', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      _join(env, 'Mia Chen');
      await _flush(tester);
      expect(c.size.height, HostPanelController.collapsedHeight);
      expect(c.sharedDesktop, isNull);
      _join(env, 'Ben Okafor');
      await _flush(tester);
      expect(
        c.size.height,
        HostPanelController.collapsedHeight + HostPanelController.collaborationBarExtra,
      );
      // The window itself followed.
      final window = env.host.windows.firstWhere((w) => w.viewId == c.viewId);
      expect(window.content.size.height, c.size.height);
      await env.client.disconnectHostSession(env.client.currentHostSessions.last.sessionId);
      await _flush(tester);
      expect(c.size.height, HostPanelController.collapsedHeight);
    });

    testWidgets('says who operates and how many there are, with a quick way to take it back', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      final room = _room(env);
      room.holder(1);
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.text('Mia Chen is operating'), findsOneWidget);
      expect(find.text('2 connected'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('host-collab-reclaim')));
      await _flush(tester);
      expect(room.state.mode, CollaborationMode.local);
      // Nobody of the controllers has the mouse: nothing to take back.
      expect(find.byKey(const ValueKey('host-collab-reclaim')), findsNothing);
      expect(find.text('This computer is in use'), findsOneWidget);
      expect(find.text('2 connected'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('has the line on the expanded panel too, and room for it', (tester) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      const plain = HostPanelController.expandedHeight;
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      _room(env).holder(2, locked: true);
      await _flush(tester);
      c.toggleCollapsed();
      expect(
        c.size.height,
        greaterThanOrEqualTo(plain + HostPanelController.collaborationNoteHeight),
      );
      await pumpApp(tester, HostPanelPage(controller: c), size: c.size);
      expect(find.text('Ben Okafor locked control'), findsOneWidget);
      expect(find.text('2 connected'), findsOneWidget);
      expect(find.byKey(const ValueKey('host-collab-reclaim')), findsOneWidget);
    });

    testWidgets('has no line while one controller is connected', (tester) async {
      final env = await HostEnv.create(tester);
      final c = controller(env)..start();
      _join(env, 'Mia Chen');
      await _flush(tester);
      await pumpApp(tester, HostPanelPage(controller: c), size: Size(420, c.size.height));
      expect(find.byKey(const ValueKey('host-panel-collab')), findsNothing);
    });
  });

  group('the window that asks whether to let one more in', () {
    testWidgets('names the controllers who are already in', (tester) async {
      final env = await HostEnv.create(tester);
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      final request = env.client.simulateIncomingRequest(controllerName: 'Ada Lin');
      await pumpApp(
        tester,
        IncomingRequestPage(request: request, onClose: () {}),
        size: const Size(440, 760),
      );
      expect(find.byKey(const ValueKey('host-online-note')), findsOneWidget);
      expect(
        find.text('Mia Chen and Ben Okafor are already controlling this computer'),
        findsOneWidget,
      );
      expect(
        find.text(
          'The new person starts by watching, and can take over once whoever is operating pauses. You can take control back in the control window at any time.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('says it for one, and for more than two', (tester) async {
      final env = await HostEnv.create(tester);
      _join(env, 'Mia Chen');
      var request = env.client.simulateIncomingRequest(controllerName: 'Ada Lin');
      await pumpApp(
        tester,
        IncomingRequestPage(request: request, onClose: () {}),
        size: const Size(440, 760),
      );
      expect(find.text('Mia Chen is already controlling this computer'), findsOneWidget);
      _join(env, 'Ben Okafor');
      _join(env, 'Eva Kowalski');
      request = env.client.simulateIncomingRequest(controllerName: 'Ada Lin');
      await tester.pumpWidget(const SizedBox());
      await pumpApp(
        tester,
        IncomingRequestPage(request: request, onClose: () {}),
        size: const Size(440, 760),
      );
      expect(
        find.text('Mia Chen, Ben Okafor and 1 other are already controlling this computer'),
        findsOneWidget,
      );
    });

    testWidgets('says nothing while nobody is in', (tester) async {
      final env = await HostEnv.create(tester);
      final request = env.client.simulateIncomingRequest(controllerName: 'Ada Lin');
      await pumpApp(
        tester,
        IncomingRequestPage(request: request, onClose: () {}),
        size: const Size(440, 660),
      );
      expect(find.byKey(const ValueKey('host-online-note')), findsNothing);
    });

    testWidgets('says it in Chinese', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      _join(env, 'Mia Chen');
      _join(env, 'Ben Okafor');
      final request = env.client.simulateIncomingRequest(controllerName: 'Ada Lin');
      await pumpApp(
        tester,
        IncomingRequestPage(request: request, onClose: () {}),
        size: const Size(440, 760),
      );
      expect(find.text('已有 Mia Chen、Ben Okafor 在控制这台电脑'), findsOneWidget);
      expect(
        find.text('新连上的人会先看到画面和其他人的指针，正在操作的人停手后才能接手。你随时可以在控制窗口里收回控制。'),
        findsOneWidget,
      );
    });
  });
}
