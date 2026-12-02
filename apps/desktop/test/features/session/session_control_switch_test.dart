import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../voice/_voice_fakes.dart';
import '_harness.dart';

const _sessionId = 'fake-1';
const _entry = 'Swap control direction';
const _waiting = 'Waiting for Office PC to agree to swap. You can keep working meanwhile.';

class _Env {
  _Env(this.access, this.session, this.controls);

  final FakeControlSwitch access;
  final FakeRemoteSession session;
  final FakeWindowControls controls;
}

Future<_Env> _pump(
  WidgetTester tester, {
  FakeControlSwitch? access,
  bool withAccess = true,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  bool arrivedBySwap = false,
}) async {
  final switchAccess = access ?? FakeControlSwitch();
  final session = FakeRemoteSession();
  final controls = FakeWindowControls();
  SessionViewState.of(session)
    ..toolbarPinned = true
    ..swapNotePending = arrivedBySwap;
  await pumpSession(
    tester,
    SessionPage(session: session, controlSwitch: withAccess ? switchAccess : null),
    size: size,
    controls: controls,
    tab: TabState(id: 'tab-1', kind: TabKind.session, session: session),
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
  return _Env(switchAccess, session, controls);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

MenuItemButton _entryButton(WidgetTester tester) =>
    tester.widget<MenuItemButton>(find.widgetWithText(MenuItemButton, _entry));

/// The text of the tooltip around the entry.
String? _tooltipOf(WidgetTester tester) => tester
    .widget<Tooltip>(
      find.ancestor(
        of: find.widgetWithText(MenuItemButton, _entry),
        matching: find.byType(Tooltip),
      ),
    )
    .message;

void main() {
  group('the entry in the "more" menu', () {
    testWidgets('is not there where the application cannot swap', (tester) async {
      await _pump(tester, withAccess: false);
      await openToolbarMore(tester);
      expect(find.text('Send Ctrl+Alt+Del'), findsOneWidget);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('is usable when swapping is possible, and says what it does', (tester) async {
      final env = await _pump(tester);
      await openToolbarMore(tester);
      expect(_entryButton(tester).onPressed, isNotNull);
      expect(_tooltipOf(tester), 'Let the other side control this computer instead.');
      expect(env.access.requests, isEmpty);
    });

    testWidgets('asks the core once when pressed, and closes the menu', (tester) async {
      final env = await _pump(tester);
      await openToolbarMore(tester);
      await tester.tap(find.text(_entry));
      await _settle(tester);
      expect(env.access.requests, [_sessionId]);
      expect(find.text(_entry), findsNothing);
      // Right away, before the other side said anything: waiting.
      expect(find.text(_waiting), findsOneWidget);
    });

    testWidgets('checks again every time the menu opens', (tester) async {
      final env = await _pump(tester);
      final before = env.access.availabilityChecks;
      await openToolbarMore(tester);
      expect(env.access.availabilityChecks, greaterThan(before));
    });

    final reasons = <ControlSwitchReason, String>{
      ControlSwitchReason.peerUnsupported: 'The other side does not support swapping.',
      ControlSwitchReason.hostUnavailable:
          'Hosting is not running on this computer, so the other side cannot control it. Turn it on first.',
      ControlSwitchReason.unsupportedPlatform:
          'Swapping works only in the desktop app on macOS and Windows.',
      ControlSwitchReason.busy: 'A swap request is already in progress.',
      ControlSwitchReason.unavailable: 'Swapping is not available right now.',
    };
    for (final MapEntry(key: reason, value: why) in reasons.entries) {
      testWidgets('is greyed out for ${reason.code}: hovering and pressing say why', (
        tester,
      ) async {
        final env = await _pump(tester);
        env.access.availability = ControlSwitchAvailability(reason);
        await openToolbarMore(tester);
        expect(find.text(_entry), findsOneWidget);
        expect(_entryButton(tester).onPressed, isNull);
        expect(_tooltipOf(tester), why);

        // Pressing the greyed-out row says it too, and asks for nothing.
        await tester.tap(find.text(_entry));
        await tester.pump();
        expect(
          find.descendant(of: find.byType(SnackBar), matching: find.text(why)),
          findsOneWidget,
        );
        expect(env.access.requests, isEmpty);
      });
    }

    testWidgets('is greyed out while a request is out, whatever the core says', (tester) async {
      final env = await _pump(tester);
      await openToolbarMore(tester);
      await tester.tap(find.text(_entry));
      await _settle(tester);
      env.access.emit(_sessionId, ControlSwitchPhase.requested);
      await _settle(tester);
      await openToolbarMore(tester);
      expect(_entryButton(tester).onPressed, isNull);
      expect(_tooltipOf(tester), 'A swap request is already in progress.');
    });
  });

  group('how the request goes', () {
    Future<_Env> asked(WidgetTester tester, {FakeControlSwitch? access}) async {
      final env = await _pump(tester, access: access);
      await openToolbarMore(tester);
      await tester.tap(find.text(_entry));
      await _settle(tester);
      return env;
    }

    testWidgets('waiting, then connecting, then done, with the old session untouched', (
      tester,
    ) async {
      final env = await asked(tester);
      env.access.emit(_sessionId, ControlSwitchPhase.requested);
      await _settle(tester);
      expect(find.text(_waiting), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('session-switch-notice-requested')),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      // Not a dialog: the session stays in use, and its picture is as it was.
      expect(find.byType(Dialog), findsNothing);
      expect(find.byKey(const ValueKey('session-switch-dismiss')), findsNothing);

      env.access.emit(_sessionId, ControlSwitchPhase.connecting);
      await _settle(tester);
      expect(find.text('Office PC agreed. Setting up the new connection…'), findsOneWidget);
      expect(find.text(_waiting), findsNothing);
      expect(env.session.count('close'), 0);
    });

    final failures = <(String, ControlSwitchReason, String)>[
      (
        'declined',
        ControlSwitchReason.declined,
        'Office PC declined. This connection is unchanged.',
      ),
      (
        'not answered in time',
        ControlSwitchReason.timedOut,
        'Office PC did not answer in time. This connection is unchanged.',
      ),
      (
        'connection failed',
        ControlSwitchReason.connectionFailed,
        'The new connection could not be set up. This connection is unchanged. Try again later.',
      ),
      (
        'credential expired',
        ControlSwitchReason.credentialExpired,
        'The new connection could not be set up. This connection is unchanged. Try again later.',
      ),
      (
        'unavailable on the other side',
        ControlSwitchReason.peerUnsupported,
        'The other side does not support swapping.',
      ),
    ];
    for (final (name, reason, text) in failures) {
      testWidgets('$name: told, the session is untouched, and it can be tried again', (
        tester,
      ) async {
        final env = await asked(tester);
        env.access.emit(_sessionId, ControlSwitchPhase.requested);
        env.access.emit(_sessionId, ControlSwitchPhase.failed, reason: reason);
        await _settle(tester);

        expect(find.text(text), findsOneWidget);
        expect(find.byKey(const ValueKey('session-switch-dismiss')), findsOneWidget);
        // The original session did not move: no "ended" card, nothing closed.
        expect(env.session.count('close'), 0);
        expect(find.text('Disconnected'), findsNothing);
        expect(env.controls.closedTabs, isEmpty);

        // Closing the notice, and the entry works again.
        await tester.tap(find.byKey(const ValueKey('session-switch-dismiss')));
        await _settle(tester);
        expect(find.text(text), findsNothing);
        await openToolbarMore(tester);
        expect(_entryButton(tester).onPressed, isNotNull);
      });
    }

    testWidgets('a refusal goes away by itself after a while', (tester) async {
      final env = await asked(tester);
      env.access.emit(_sessionId, ControlSwitchPhase.failed, reason: ControlSwitchReason.declined);
      await _settle(tester);
      expect(find.textContaining('declined'), findsOneWidget);
      await tester.pump(const Duration(seconds: 13));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('declined'), findsNothing);
    });

    testWidgets('a request that could not be sent is a toast, not a notice', (tester) async {
      final access = FakeControlSwitch()..requestError = const KdError('peer_unsupported');
      final env = await asked(tester, access: access);
      expect(env.access.requests, [_sessionId]);
      expect(find.text('The other side does not support swapping.'), findsOneWidget);
      expect(find.text(_waiting), findsNothing);

      await tester.pump(const Duration(seconds: 4));
      env.access.requestError = StateError('anything else');
      await openToolbarMore(tester);
      await tester.tap(find.text(_entry));
      await _settle(tester);
      // The first toast leaves before the next one shows.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(env.access.requests, [_sessionId, _sessionId]);
      expect(
        find.text('The request could not be sent. This connection is unchanged.'),
        findsOneWidget,
      );
    });

    testWidgets('events about another session are not ours', (tester) async {
      final env = await asked(tester);
      env.access.emit('another', ControlSwitchPhase.failed, reason: ControlSwitchReason.declined);
      await _settle(tester);
      expect(find.textContaining('declined'), findsNothing);
      expect(find.text(_waiting), findsOneWidget);
    });

    testWidgets('the incoming side of a request is not shown here', (tester) async {
      final env = await _pump(tester);
      env.access.emit(_sessionId, ControlSwitchPhase.incoming, peerName: 'Alex');
      await _settle(tester);
      expect(find.byKey(const ValueKey('session-switch-notice-incoming')), findsNothing);
      expect(find.byType(Dialog), findsNothing);
    });
  });

  group('when the other side takes over', () {
    testWidgets('the notice says who controls whom now, and the tab closes when the session does', (
      tester,
    ) async {
      final env = await _pump(tester);
      await openToolbarMore(tester);
      await tester.tap(find.text(_entry));
      await _settle(tester);
      env.access.emit(_sessionId, ControlSwitchPhase.requested);
      env.access.emit(_sessionId, ControlSwitchPhase.connecting);
      env.access.emit(_sessionId, ControlSwitchPhase.completed);
      await _settle(tester);

      expect(
        find.text('Swapped: Office PC now controls this computer. This window closes by itself.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('session-switch-dismiss')), findsNothing);

      // The core closes the old session; no "ended" card appears in between.
      await env.session.close();
      await _settle(tester);
      expect(find.text('Disconnected'), findsNothing);
      expect(find.text('Reconnect'), findsNothing);
      expect(
        find.text('Swapped: Office PC now controls this computer. This window closes by itself.'),
        findsOneWidget,
      );
      // The notice is up for a moment before the tab goes.
      expect(env.controls.closedTabs, isEmpty);

      await tester.pump(const Duration(milliseconds: 1700));
      expect(env.controls.closedTabs, ['tab-1']);
    });

    testWidgets('a session that closes first waits for the notice to be read', (tester) async {
      final env = await _pump(tester);
      await env.session.close();
      await _settle(tester);
      // Closed for another reason: the usual card, and the tab stays.
      expect(env.controls.closedTabs, isEmpty);
    });

    testWidgets('a session that stays open is not closed by the interface', (tester) async {
      final env = await _pump(tester);
      env.access.emit(_sessionId, ControlSwitchPhase.completed);
      await _settle(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(env.controls.closedTabs, isEmpty);
      expect(env.session.count('close'), 0);
    });
  });

  group('a session opened by swapping', () {
    testWidgets('says for a while that this side controls now, and can be closed', (tester) async {
      await _pump(tester, arrivedBySwap: true);
      expect(find.text("You are now controlling Office PC's computer."), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('session-switch-arrival-dismiss')));
      await _settle(tester);
      expect(find.text("You are now controlling Office PC's computer."), findsNothing);
    });

    testWidgets('goes away by itself, and is said once only', (tester) async {
      final env = await _pump(tester, arrivedBySwap: true);
      await tester.pump(const Duration(seconds: 9));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text("You are now controlling Office PC's computer."), findsNothing);
      expect(SessionViewState.of(env.session).swapNotePending, isFalse);
    });

    testWidgets('an ordinary session has no such note', (tester) async {
      await _pump(tester);
      expect(find.textContaining('You are now controlling'), findsNothing);
    });
  });

  group('layout and language', () {
    for (final (size, label) in [
      (const Size(480, 520), '480 wide'),
      (const Size(320, 568), '320 by 568'),
    ]) {
      for (final brightness in Brightness.values) {
        for (final locale in const [Locale('en'), Locale('zh')]) {
          testWidgets('every notice fits $label (${brightness.name}, ${locale.languageCode})', (
            tester,
          ) async {
            final env = await _pump(
              tester,
              size: size,
              brightness: brightness,
              locale: locale,
              arrivedBySwap: true,
            );
            for (final phase in [
              ControlSwitchPhase.requested,
              ControlSwitchPhase.connecting,
            ]) {
              env.access.emit(_sessionId, phase);
              await _settle(tester);
              expect(tester.takeException(), isNull, reason: phase.name);
            }
            for (final reason in ControlSwitchReason.values) {
              env.access.emit(_sessionId, ControlSwitchPhase.failed, reason: reason);
              await _settle(tester);
              expect(tester.takeException(), isNull, reason: reason.code);
            }
            env.access.emit(_sessionId, ControlSwitchPhase.completed);
            await _settle(tester);
            expect(tester.takeException(), isNull);
          });
        }
      }
    }

    testWidgets('the words come in Chinese too', (tester) async {
      final env = await _pump(tester, locale: const Locale('zh'));
      await openToolbarMore(tester);
      expect(find.text('互换控制方向'), findsOneWidget);
      await tester.tap(find.text('互换控制方向'));
      await _settle(tester);
      expect(find.text('等待 Office PC 同意互换，期间可以继续操作。'), findsOneWidget);
      env.access.emit(_sessionId, ControlSwitchPhase.failed, reason: ControlSwitchReason.declined);
      await _settle(tester);
      expect(find.text('Office PC 拒绝了互换。当前连接没有变化。'), findsOneWidget);
    });
  });

  group('with the mock client', () {
    testWidgets('a full swap from the toolbar ends in a closed tab', (tester) async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final session = await client.connect(const ConnectRequest(peerId: 'office-pc'));
      final controls = FakeWindowControls();
      SessionViewState.of(session).toolbarPinned = true;
      await pumpSession(
        tester,
        SessionPage(session: session, controlSwitch: client),
        controls: controls,
        tab: TabState(id: 'tab-1', kind: TabKind.session, session: session),
      );
      await tester.pump();
      await openToolbarMore(tester);
      await tester.tap(find.text(_entry));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 100));
      await _settle(tester);

      // The other side took over: this computer is hosted by it now.
      expect(client.currentHostSessions, hasLength(1));
      expect(find.textContaining('now controls this computer'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1700));
      expect(controls.closedTabs, ['tab-1']);
    });
  });
}
