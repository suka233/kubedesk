import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';

import '_harness.dart';

/// A session that can ask the other computer for administrator permission,
/// and whose answers the test gives by hand.
class FakeElevationSession extends FakeRemoteSession implements SessionElevationAccess {
  FakeElevationSession([
    this._state = const ElevationState(ElevationPhase.available, portable: true),
  ]);

  ElevationState _state;
  final _changes = StreamController<ElevationState>.broadcast();
  int requests = 0;
  Object? requestError;

  @override
  bool canRequestElevation = true;

  @override
  ElevationState get elevationState => _state;

  @override
  Stream<ElevationState> get elevationChanges => _changes.stream;

  @override
  Future<void> requestElevation() async {
    requests++;
    if (requestError != null) throw requestError!;
  }

  void emit(ElevationPhase phase, {String? reason}) {
    _state = ElevationState(phase, portable: true, reason: reason);
    _changes.add(_state);
  }
}

const _entry = 'Request administrator permission';
const _waiting = 'Waiting for the other side to approve…';
const _rejected = 'The other side declined the request.';
const _working =
    'Switching to administrator mode. The other side has to confirm the Windows prompt (UAC).';
const _reconnecting = 'Reconnecting…';
const _on = 'Administrator mode is on';

Future<void> _pumpPage(
  WidgetTester tester,
  RemoteSession session, {
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  await pumpSession(
    tester,
    SessionPage(session: session),
    size: size,
    controls: FakeWindowControls(),
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// The spinner of the notice (the picture has its own while it waits).
Finder _noticeSpinner() => find.descendant(
  of: find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('session-elevation-notice-'),
  ),
  matching: find.byType(CircularProgressIndicator),
);

MenuItemButton _entryButton(WidgetTester tester, [String label = _entry]) =>
    tester.widget<MenuItemButton>(find.widgetWithText(MenuItemButton, label));

void main() {
  group('the entry in the "more" menu', () {
    testWidgets('is not there for a session that cannot ask', (tester) async {
      await _pumpPage(tester, FakeRemoteSession());
      await openToolbarMore(tester);
      expect(find.text('Send Ctrl+Alt+Del'), findsOneWidget);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('is not there while the other computer cannot switch to administrator mode', (
      tester,
    ) async {
      final s = FakeElevationSession(const ElevationState(ElevationPhase.unavailable));
      await _pumpPage(tester, s);
      await openToolbarMore(tester);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('asks once when pressed, and closes the menu', (tester) async {
      final s = FakeElevationSession();
      await _pumpPage(tester, s);
      await openToolbarMore(tester);
      expect(_entryButton(tester).onPressed, isNotNull);
      await tester.tap(find.text(_entry));
      await _settle(tester);
      expect(s.requests, 1);
      expect(find.text(_entry), findsNothing);
      // Nothing is on screen yet: the other side has not been heard from.
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('is greyed out when the session may not ask', (tester) async {
      final s = FakeElevationSession()..canRequestElevation = false;
      await _pumpPage(tester, s);
      await openToolbarMore(tester);
      expect(find.text(_entry), findsOneWidget);
      expect(_entryButton(tester).onPressed, isNull);
    });

    for (final phase in [
      ElevationPhase.waitingApproval,
      ElevationPhase.elevating,
      ElevationPhase.reconnecting,
      ElevationPhase.administrator,
    ]) {
      testWidgets('is greyed out for ${phase.name}', (tester) async {
        final s = FakeElevationSession(ElevationState(phase, portable: true))
          ..canRequestElevation = false;
        await _pumpPage(tester, s);
        await openToolbarMore(tester);
        expect(_entryButton(tester).onPressed, isNull);
      });
    }

    for (final phase in [ElevationPhase.rejected, ElevationPhase.failed]) {
      testWidgets('can ask again after ${phase.name}', (tester) async {
        final s = FakeElevationSession(ElevationState(phase, portable: true));
        await _pumpPage(tester, s);
        await openToolbarMore(tester);
        expect(_entryButton(tester).onPressed, isNotNull);
      });
    }

    testWidgets('appears when the other computer becomes able to switch', (tester) async {
      final s = FakeElevationSession(const ElevationState(ElevationPhase.unavailable));
      await _pumpPage(tester, s);
      s.emit(ElevationPhase.available);
      await tester.pump();
      await openToolbarMore(tester);
      expect(find.text(_entry), findsOneWidget);
    });

    testWidgets('a request that could not be made is told in a toast', (tester) async {
      final s = FakeElevationSession()..requestError = const KdError('unavailable', 'no');
      await _pumpPage(tester, s);
      await chooseFromToolbarMore(tester, _entry);
      await tester.pump();
      expect(find.text('That did not work. Try again.'), findsOneWidget);
    });
  });

  group('the notice under the toolbar', () {
    testWidgets('says nothing while no request was made', (tester) async {
      await _pumpPage(tester, FakeElevationSession());
      expect(find.byKey(const ValueKey('session-elevation-notice-available')), findsNothing);
      for (final text in [_waiting, _working, _reconnecting, _on, _rejected]) {
        expect(find.text(text), findsNothing);
      }
    });

    testWidgets('waits for approval, then works, then reconnects, then is done', (tester) async {
      final s = FakeElevationSession();
      await _pumpPage(tester, s);

      s.emit(ElevationPhase.waitingApproval);
      await _settle(tester);
      expect(find.text(_waiting), findsOneWidget);
      expect(_noticeSpinner(), findsOneWidget);
      // Still in use: it is not a dialog, and it has no button to close it.
      expect(find.byType(Dialog), findsNothing);
      expect(find.byKey(const ValueKey('session-elevation-dismiss')), findsNothing);

      s.emit(ElevationPhase.elevating);
      await _settle(tester);
      expect(find.text(_waiting), findsNothing);
      expect(find.text(_working), findsOneWidget);

      s.emit(ElevationPhase.reconnecting);
      await _settle(tester);
      expect(find.text(_reconnecting), findsOneWidget);
      expect(_noticeSpinner(), findsOneWidget);

      s.emit(ElevationPhase.administrator);
      await _settle(tester);
      expect(find.text(_on), findsOneWidget);
      expect(_noticeSpinner(), findsNothing);
    });

    testWidgets('a running request stays for as long as it runs', (tester) async {
      final s = FakeElevationSession();
      await _pumpPage(tester, s);
      s.emit(ElevationPhase.waitingApproval);
      await _settle(tester);
      await tester.pump(const Duration(seconds: 60));
      expect(find.text(_waiting), findsOneWidget);
    });

    testWidgets('a declined request is told, can be closed, and goes by itself', (tester) async {
      final s = FakeElevationSession();
      await _pumpPage(tester, s);
      s.emit(ElevationPhase.rejected);
      await _settle(tester);
      expect(find.text(_rejected), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('session-elevation-dismiss')));
      await _settle(tester);
      expect(find.text(_rejected), findsNothing);

      s.emit(ElevationPhase.rejected);
      await _settle(tester);
      expect(find.text(_rejected), findsOneWidget);
      await tester.pump(const Duration(seconds: 13));
      await _settle(tester);
      expect(find.text(_rejected), findsNothing);
    });

    testWidgets('being in administrator mode is said once, and kept as a badge', (tester) async {
      final s = FakeElevationSession(
        const ElevationState(ElevationPhase.administrator, portable: true),
      );
      await _pumpPage(tester, s);
      expect(find.text(_on), findsOneWidget);
      expect(find.byKey(const ValueKey('session-elevation-badge')), findsOneWidget);
      expect(find.text('Administrator'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
      expect(find.text(_on), findsNothing);
      expect(find.byKey(const ValueKey('session-elevation-badge')), findsOneWidget);
    });

    testWidgets('the badge is not there in normal mode', (tester) async {
      final s = FakeElevationSession();
      await _pumpPage(tester, s);
      expect(find.byKey(const ValueKey('session-elevation-badge')), findsNothing);
      s.emit(ElevationPhase.administrator);
      await _settle(tester);
      expect(find.byKey(const ValueKey('session-elevation-badge')), findsOneWidget);
      s.emit(ElevationPhase.available);
      await _settle(tester);
      expect(find.byKey(const ValueKey('session-elevation-badge')), findsNothing);
    });

    testWidgets('keeps the picture usable while it waits', (tester) async {
      final s = FakeElevationSession();
      await _pumpPage(tester, s);
      s.emit(ElevationPhase.waitingApproval);
      await _settle(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: const Offset(500, 300));
      addTearDown(g.removePointer);
      await g.down(const Offset(500, 300));
      await g.up();
      await tester.pump();
      expect(s.log, contains('button left down'));
    });

    for (final (reason, text) in [
      ('consent_timeout', 'The other side did not respond in time, so the request was cancelled.'),
      ('uac_cancelled', 'The other side cancelled the Windows confirmation (UAC).'),
      ('uac_timeout', 'The other side did not finish the Windows confirmation (UAC) in time.'),
      (
        'launcher_changed',
        'The program file on the other computer changed, so it cannot switch to administrator mode. Ask them to reopen the program and try again.',
      ),
      (
        'service_start_failed',
        'Administrator mode did not start. Try again later, or ask them to reopen the program.',
      ),
      (
        'host_state_changed',
        'The other computer changed state, so the request was cancelled. Try again later.',
      ),
      ('something_new', 'Could not turn on administrator mode. Try again later.'),
      (null, 'Could not turn on administrator mode. Try again later.'),
    ]) {
      testWidgets('a failure for ${reason ?? 'no reason'} is told in plain words', (tester) async {
        final s = FakeElevationSession();
        await _pumpPage(tester, s);
        s.emit(ElevationPhase.failed, reason: reason);
        await _settle(tester);
        expect(find.text(text), findsOneWidget);
        // The reason code itself is never shown.
        if (reason != null) expect(find.textContaining(reason), findsNothing);
        expect(find.byKey(const ValueKey('session-elevation-dismiss')), findsOneWidget);
      });
    }

    testWidgets('speaks Chinese', (tester) async {
      final s = FakeElevationSession();
      await _pumpPage(tester, s, locale: const Locale('zh'));
      s.emit(ElevationPhase.waitingApproval);
      await _settle(tester);
      expect(find.text('等待对方同意…'), findsOneWidget);
      s.emit(ElevationPhase.rejected);
      await _settle(tester);
      expect(find.text('对方拒绝了请求。'), findsOneWidget);
      s.emit(ElevationPhase.elevating);
      await _settle(tester);
      expect(find.text('正在提权。对方需要确认 Windows 弹出的管理员确认框（UAC）。'), findsOneWidget);
      s.emit(ElevationPhase.reconnecting);
      await _settle(tester);
      expect(find.text('正在重新连接…'), findsOneWidget);
      s.emit(ElevationPhase.administrator);
      await _settle(tester);
      expect(find.text('已是管理员模式'), findsOneWidget);
      expect(find.text('管理员模式'), findsOneWidget);
      s.emit(ElevationPhase.failed, reason: 'uac_cancelled');
      await _settle(tester);
      expect(find.text('对方取消了 Windows 的管理员确认（UAC）。'), findsOneWidget);
      await openToolbarMore(tester);
      expect(find.text('请求管理员权限'), findsOneWidget);
    });

    for (final (name, size, brightness, locale) in [
      ('480 wide, light, English', const Size(480, 400), Brightness.light, const Locale('en')),
      ('480 wide, dark, Chinese', const Size(480, 400), Brightness.dark, const Locale('zh')),
      ('320 wide, dark, English', const Size(320, 568), Brightness.dark, const Locale('en')),
    ]) {
      testWidgets('does not overflow, $name', (tester) async {
        final s = FakeElevationSession();
        await _pumpPage(tester, s, size: size, brightness: brightness, locale: locale);
        for (final phase in ElevationPhase.values.where(
          (p) => p != ElevationPhase.unavailable && p != ElevationPhase.available,
        )) {
          s.emit(phase, reason: phase == ElevationPhase.failed ? 'launcher_changed' : null);
          await _settle(tester);
          expect(tester.takeException(), isNull, reason: phase.name);
        }
      });
    }
  });

  testWidgets('works through the mock session, from the entry to administrator mode', (
    tester,
  ) async {
    final session = MockRemoteSession(
      options: const MockOptions.test(elevationOutcome: MockElevationOutcome.granted),
      sessionId: 'session-one',
      peerId: 'device-one',
      peerName: 'Example',
      peerPlatform: DevicePlatform.windows,
    );
    addTearDown(session.close);
    await _pumpPage(tester, session);
    await chooseFromToolbarMore(tester, _entry);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(session.elevationState.phase, ElevationPhase.administrator);
    expect(find.text(_on), findsOneWidget);
    expect(find.byKey(const ValueKey('session-elevation-badge')), findsOneWidget);
    await openToolbarMore(tester);
    expect(_entryButton(tester).onPressed, isNull);
  });

  testWidgets('the mock shows a refusal', (tester) async {
    final session = MockRemoteSession(
      options: const MockOptions.test(elevationOutcome: MockElevationOutcome.rejected),
      sessionId: 'session-one',
      peerId: 'device-one',
      peerName: 'Example',
      peerPlatform: DevicePlatform.windows,
    );
    addTearDown(session.close);
    await _pumpPage(tester, session);
    await chooseFromToolbarMore(tester, _entry);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text(_rejected), findsOneWidget);
  });
}
