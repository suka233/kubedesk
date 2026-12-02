import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

/// A session that can ask the other computer for administrator permission, and
/// whose answers the test gives by hand.
class _ElevationSession extends MockRemoteSession {
  _ElevationSession([
    this._state = const ElevationState(ElevationPhase.available, portable: true),
  ]) : super(
         options: const MockOptions.test(platform: DevicePlatform.android),
         sessionId: 'elevate',
         peerId: 'office-pc',
         peerName: 'Office PC',
         peerPlatform: DevicePlatform.windows,
       );

  ElevationState _state;
  final _changes = StreamController<ElevationState>.broadcast();
  int requests = 0;
  bool mayRequest = true;
  Object? requestError;

  @override
  ElevationState get elevationState => _state;

  @override
  Stream<ElevationState> get elevationChanges => _changes.stream;

  @override
  bool get canRequestElevation => mayRequest;

  @override
  Future<void> requestElevation() async {
    requests++;
    if (requestError != null) throw requestError!;
  }

  void emit(ElevationPhase phase, {String? reason}) {
    _state = ElevationState(phase, portable: true, reason: reason);
    _changes.add(_state);
  }

  @override
  Future<void> close() {
    unawaited(_changes.close());
    return super.close();
  }
}

const _entry = 'Request administrator permission';
const _waiting = 'Waiting for the other side to approve…';
const _rejected = 'The other side declined the request.';
const _working =
    'Switching to administrator mode. The other side has to confirm the Windows prompt (UAC).';
const _reconnecting = 'Reconnecting…';
const _on = 'Administrator mode is on';

Future<void> _pump(
  WidgetTester tester,
  RemoteSession session, {
  Size size = kPhone,
  AppSettings? settings,
}) async {
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    size: size,
    prefs: MobilePrefs(),
    settings: settings ?? const AppSettings(serverAddress: kTestServer),
    // A request that runs shows a spinner, which never comes to rest.
    settle: false,
  );
  await tester.pump(const Duration(milliseconds: 500));
  if (find.text('Got it').evaluate().isNotEmpty) {
    await tester.tap(find.text('Got it'));
    await tester.pump(const Duration(milliseconds: 300));
  }
}

/// Lets an animation finish while a spinner (which never ends) may be on screen.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// Opens the options sheet. A spinner on the picture never ends, so this does
/// not wait for everything to come to rest.
Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _showEntry(WidgetTester tester) async {
  await _openMore(tester);
  final entry = find.byKey(const ValueKey('session-elevation-entry'));
  await tester.dragUntilVisible(entry, find.byType(ListView).first, const Offset(0, -80));
  await tester.pump(const Duration(milliseconds: 300));
}

Finder get _entryRow => find.byKey(const ValueKey('session-elevation-entry'));

bool _entryEnabled(WidgetTester tester) => tester.widget<KdNavRow>(_entryRow).onTap != null;

void main() {
  setUp(resetSessionCoach);

  group('the row of the options sheet', () {
    testWidgets('is not there while the other computer cannot switch', (tester) async {
      final s = _ElevationSession(const ElevationState(ElevationPhase.unavailable));
      await _pump(tester, s);
      await _openMore(tester);
      await tester.dragUntilVisible(
        find.text('Send Ctrl+Alt+Del'),
        find.byType(ListView).first,
        const Offset(0, -80),
      );
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('is not there for a computer that has no such mode', (tester) async {
      final s = MockRemoteSession(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 'plain',
        peerId: 'pc',
        peerName: 'PC',
        peerPlatform: DevicePlatform.macos,
      );
      addTearDown(s.close);
      await _pump(tester, s);
      await _openMore(tester);
      expect(find.text(_entry), findsNothing);
    });

    testWidgets('asks once when tapped, and the sheet closes', (tester) async {
      final s = _ElevationSession();
      await _pump(tester, s);
      await _showEntry(tester);
      expect(_entryEnabled(tester), isTrue);
      expect(find.text('Windows asks the person at the computer to confirm.'), findsOneWidget);
      await tester.tap(find.text(_entry));
      await tester.pumpAndSettle();
      expect(s.requests, 1);
      expect(find.text(_entry), findsNothing);
      expect(find.text('Options'), findsNothing);
    });

    testWidgets('is greyed out when the session may not ask', (tester) async {
      final s = _ElevationSession()..mayRequest = false;
      await _pump(tester, s);
      await _showEntry(tester);
      expect(_entryEnabled(tester), isFalse);
      await tester.tap(find.text(_entry), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(s.requests, 0);
    });

    for (final (phase, why) in [
      (ElevationPhase.waitingApproval, 'A request is in progress'),
      (ElevationPhase.elevating, 'A request is in progress'),
      (ElevationPhase.reconnecting, 'A request is in progress'),
      (ElevationPhase.administrator, 'Administrator mode is on'),
    ]) {
      testWidgets('is greyed out for ${phase.name}, with the reason', (tester) async {
        final s = _ElevationSession(ElevationState(phase, portable: true))..mayRequest = false;
        await _pump(tester, s);
        await _showEntry(tester);
        expect(_entryEnabled(tester), isFalse);
        expect(find.descendant(of: _entryRow, matching: find.text(why)), findsOneWidget);
      });
    }

    testWidgets('can ask again after a refusal', (tester) async {
      final s = _ElevationSession(const ElevationState(ElevationPhase.rejected, portable: true));
      await _pump(tester, s);
      await _showEntry(tester);
      expect(_entryEnabled(tester), isTrue);
    });

    testWidgets('a request that could not be made is told on the picture', (tester) async {
      final s = _ElevationSession()..requestError = const KdError('unavailable', 'no');
      await _pump(tester, s);
      await _showEntry(tester);
      await tester.tap(find.text(_entry));
      await tester.pumpAndSettle();
      expect(find.text('That did not work. Please try again.'), findsOneWidget);
    });
  });

  group('the notice at the top of the picture', () {
    testWidgets('waits for approval, works, reconnects and is done', (tester) async {
      final s = _ElevationSession();
      await _pump(tester, s);
      expect(find.text(_waiting), findsNothing);

      s.emit(ElevationPhase.waitingApproval);
      await _settle(tester);
      expect(find.text(_waiting), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('session-elevation-notice-waitingApproval')),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      // The picture stays in use: nothing covers it.
      expect(find.byType(BottomSheet), findsNothing);

      s.emit(ElevationPhase.elevating);
      await _settle(tester);
      expect(find.text(_working), findsOneWidget);
      expect(find.text(_waiting), findsNothing);

      s.emit(ElevationPhase.reconnecting);
      await _settle(tester);
      expect(find.text(_reconnecting), findsOneWidget);

      s.emit(ElevationPhase.administrator);
      await _settle(tester);
      expect(find.text(_on), findsOneWidget);
      expect(find.byKey(const ValueKey('session-elevation-badge')), findsOneWidget);
    });

    testWidgets('a running request stays for as long as it runs', (tester) async {
      final s = _ElevationSession();
      await _pump(tester, s);
      s.emit(ElevationPhase.waitingApproval);
      await _settle(tester);
      await tester.pump(const Duration(seconds: 60));
      expect(find.text(_waiting), findsOneWidget);
    });

    testWidgets('a refusal is told and goes by itself', (tester) async {
      final s = _ElevationSession();
      await _pump(tester, s);
      s.emit(ElevationPhase.rejected);
      await _settle(tester);
      expect(find.text(_rejected), findsOneWidget);
      await tester.pump(const Duration(seconds: 13));
      await _settle(tester);
      expect(find.text(_rejected), findsNothing);
    });

    testWidgets('being in administrator mode is told once and kept as a badge', (tester) async {
      final s = _ElevationSession(
        const ElevationState(ElevationPhase.administrator, portable: true),
      );
      await _pump(tester, s);
      expect(find.text(_on), findsOneWidget);
      expect(find.text('Administrator'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
      expect(find.text(_on), findsNothing);
      expect(find.byKey(const ValueKey('session-elevation-badge')), findsOneWidget);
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
    ]) {
      testWidgets('a failure for $reason is told in plain words', (tester) async {
        final s = _ElevationSession();
        await _pump(tester, s);
        s.emit(ElevationPhase.failed, reason: reason);
        await _settle(tester);
        expect(find.text(text), findsOneWidget);
        expect(find.textContaining(reason), findsNothing);
      });
    }

    testWidgets('speaks Chinese', (tester) async {
      final s = _ElevationSession();
      await _pump(
        tester,
        s,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      s.emit(ElevationPhase.waitingApproval);
      await _settle(tester);
      expect(find.text('等待对方同意…'), findsOneWidget);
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
      s.emit(ElevationPhase.rejected);
      await _settle(tester);
      expect(find.text('对方拒绝了请求。'), findsOneWidget);
    });

    for (final (name, size, settings) in [
      (
        '320 by 568, dark, English',
        const Size(320, 568),
        const AppSettings(serverAddress: kTestServer, theme: ThemeSetting.dark),
      ),
      (
        '320 by 568, light, Chinese',
        const Size(320, 568),
        const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      ),
      ('landscape', kPhoneLandscape, const AppSettings(serverAddress: kTestServer)),
    ]) {
      testWidgets('does not overflow, $name', (tester) async {
        final s = _ElevationSession();
        await _pump(tester, s, size: size, settings: settings);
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

  testWidgets('works through the mock session, from the row to administrator mode', (
    tester,
  ) async {
    final s = MockRemoteSession(
      options: const MockOptions.test(
        platform: DevicePlatform.android,
        elevationOutcome: MockElevationOutcome.granted,
      ),
      sessionId: 'elevate',
      peerId: 'office-pc',
      peerName: 'Office PC',
      peerPlatform: DevicePlatform.windows,
    );
    addTearDown(s.close);
    await _pump(tester, s);
    await _showEntry(tester);
    await tester.tap(find.text(_entry));
    await tester.pumpAndSettle();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(s.elevationState.phase, ElevationPhase.administrator);
    expect(find.text(_on), findsOneWidget);
    expect(find.byKey(const ValueKey('session-elevation-badge')), findsOneWidget);
  });
}
