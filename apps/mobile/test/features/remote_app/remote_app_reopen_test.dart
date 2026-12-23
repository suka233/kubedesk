import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/open_session_widgets.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/session_overlays.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';
import '../../support/workspace_page.dart' show key, settle;
import '_support.dart';

/// A Mac that numbers its applications anew for every connection.
class _Mac extends AppSession {
  int _first = 0;
  bool safariInstalled = true;

  /// The applications that were asked for, with those that did not open.
  final List<String> asked = [];

  @override
  Future<List<WorkspaceApp>> listAppViewApps() async => [
    for (final app in await super.listAppViewApps())
      if (safariInstalled || app.name != 'Safari')
        WorkspaceApp(
          id: app.id + _first,
          name: app.name,
          running: app.running,
          launchable: app.launchable,
          identifier: app.identifier,
        ),
  ];

  @override
  Future<AppViewWindowCatalog> listAppViewChoices(int appId) =>
      super.listAppViewChoices(appId - _first);

  @override
  Future<AppViewDisplay> startAppView(int appId, MatchWindowSize size, {bool seamless = false}) {
    asked.add(kApps.where((app) => app.id == appId - _first).firstOrNull?.name ?? 'unknown');
    return super.startAppView(appId - _first, size, seamless: seamless);
  }

  /// The connection comes back; [occupant] has the screen for applications by then.
  void back({int? occupant}) {
    _first += 100;
    simulateReopened(appViewOccupant: occupant);
  }
}

final _page = find.byType(SessionPage);
final _opening = find.text('Opening Safari…');

Future<_Mac> _start(WidgetTester tester, {bool inSafari = true}) async {
  skipSessionCoach();
  addTearDown(resetSessionCoach);
  final prefs = MobilePrefs();
  await prefs.markKeptNoteSeen();
  await pumpMobileApp(tester, const HomePage(), prefs: prefs);
  final mac = _Mac();
  addTearDown(mac.close);
  final context = tester.element(find.byType(HomePage));
  unawaited(
    AppRoutes.openSession(
      context,
      mac,
      request: const ConnectRequest(peerId: 'mac-mini'),
      openApps: true,
    ),
  );
  await settle(tester);
  if (inSafari) {
    await tester.tap(key('remote-app-1'));
    await settle(tester);
    expect(mac.showsApp, isTrue);
  }
  return mac;
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settle(tester);
}

Future<void> _return(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(SessionThumbnail));
  await tester.tap(find.byType(SessionThumbnail));
  await settle(tester);
  expect(_page, findsOneWidget);
}

Future<void> _letNotesGo(WidgetTester tester) => tester.pump(const Duration(seconds: 6));

void main() {
  setUp(() => ConnectFlow.running.value = false);

  testWidgets('an application that a lost connection took comes back by itself', (tester) async {
    final mac = await _start(tester);
    mac.simulateReopening();
    await settle(tester);
    expect(find.byType(RestoringOverlay).hitTestable(), findsOneWidget);
    expect(mac.showsApp, isTrue, reason: 'the last picture is still the one of the application');

    mac.hold = Completer();
    mac.back();
    await settle(tester);
    expect(find.byType(RestoringOverlay), findsNothing);
    expect(mac.showsApp, isFalse);
    expect(_opening, findsOneWidget);
    expect(find.textContaining('interrupted'), findsNothing);

    mac.hold!.complete();
    await settle(tester);
    expect(mac.showsApp, isTrue);
    expect(mac.shown.name, 'Safari');
    expect(mac.asked, ['Safari', 'Safari']);
    expect(_opening, findsNothing);

    // The next time as well.
    mac.simulateReopening();
    await settle(tester);
    mac.back();
    await settle(tester);
    expect(mac.showsApp, isTrue);
    expect(mac.asked, hasLength(3));
    await _letNotesGo(tester);
  });

  testWidgets('an application that cannot come back is told once and not tried again', (
    tester,
  ) async {
    final mac = await _start(tester);
    mac
      ..safariInstalled = false
      ..simulateReopening();
    await settle(tester);
    mac.back();
    await settle(tester);
    expect(mac.showsApp, isFalse);
    expect(
      find.text("Safari could not be opened: the app is no longer on the other computer's list"),
      findsOneWidget,
    );
    await _letNotesGo(tester);

    mac.safariInstalled = true;
    await _back(tester);
    expect(_page, findsNothing);
    await _return(tester);
    mac.simulateReopening();
    await settle(tester);
    mac.back();
    await settle(tester);
    expect(mac.asked, ['Safari']);
    expect(mac.showsApp, isFalse);
    expect(find.textContaining('could not be opened'), findsNothing);
    await _letNotesGo(tester);
  });

  testWidgets('nobody who took the place meanwhile is disturbed', (tester) async {
    final mac = await _start(tester);
    mac.simulateReopening();
    await settle(tester);
    final robin = mac.room.simulateJoin('Robin');
    mac.back(occupant: robin);
    await settle(tester);
    expect(mac.showsApp, isFalse);
    expect(mac.appViewState.occupantParticipantId, robin);
    expect(
      find.text('Safari could not be opened: Robin is using a remote app'),
      findsOneWidget,
    );

    mac.simulateAppViewOccupancy(null);
    await _letNotesGo(tester);
    expect(mac.asked, ['Safari'], reason: 'the phone did not even ask');
    expect(mac.people, contains('Robin'));
  });

  testWidgets('what the lost connection still holds is waited for', (tester) async {
    final mac = await _start(tester);
    mac.simulateReopening();
    await settle(tester);
    // Nobody who is there has this number.
    mac.back(occupant: 99);
    await settle(tester);
    expect(mac.asked, ['Safari']);
    expect(_opening, findsOneWidget);

    mac.simulateAppViewOccupancy(null);
    await settle(tester);
    expect(mac.showsApp, isTrue);
    await _letNotesGo(tester);
  });

  testWidgets('back while the connection is restored goes home, and the application waits there', (
    tester,
  ) async {
    final mac = await _start(tester);
    mac.simulateReopening();
    await settle(tester);
    await _back(tester);
    expect(_page, findsNothing);
    expect(OpenSessions.instance.all.single.session, mac);
    expect((mac.background, mac.currentState.isClosed), (true, false));

    mac.back();
    await settle(tester);
    await _letNotesGo(tester);
    expect(mac.asked, ['Safari'], reason: 'nobody looks at it');
    expect(mac.showsApp, isFalse);

    await _return(tester);
    expect(mac.background, isFalse);
    expect(mac.asked, ['Safari', 'Safari']);
    expect(mac.showsApp, isTrue);
    await _letNotesGo(tester);
  });

  testWidgets('with the phone at something else, the application waits as well', (tester) async {
    final mac = await _start(tester);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    mac.simulateReopening();
    await tester.pump(const Duration(seconds: 1));
    mac.back();
    await tester.pump(const Duration(seconds: 1));
    expect(mac.asked, ['Safari']);

    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(mac.asked, ['Safari', 'Safari']);
    expect(mac.showsApp, isTrue);
    await _letNotesGo(tester);
  });

  testWidgets('back leaves the page also while the other computer restarts', (tester) async {
    final mac = await _start(tester);
    final restarted = Completer<void>();
    mac.mockRestartGate = restarted.future;
    unawaited(mac.power(RemotePowerAction.restart, reconnect: true));
    await settle(tester);
    expect(find.byType(RestartWaitOverlay), findsOneWidget);
    await _back(tester);
    expect(_page, findsNothing);
    expect(OpenSessions.instance.all.single.session, mac);
    restarted.complete();
    await settle(tester);
    await _letNotesGo(tester);
  });

  for (final another in [true, false]) {
    testWidgets('with the list open, ${another ? 'what is chosen there' : 'the last one'} opens', (
      tester,
    ) async {
      final mac = await _start(tester);
      await tester.tap(key('toolbar-apps'));
      await settle(tester);
      mac.simulateReopening();
      await settle(tester);
      mac.back();
      await settle(tester);
      expect(key('remote-apps-search'), findsOneWidget);
      expect(mac.asked, ['Safari']);

      if (another) {
        await tester.ensureVisible(key('remote-app-103'));
        await tester.tap(key('remote-app-103'));
        await settle(tester);
      } else {
        await _back(tester);
      }
      expect(_page, findsOneWidget);
      expect(mac.asked, ['Safari', another ? 'Notes' : 'Safari']);
      expect(mac.shown.name, another ? 'Notes' : 'Safari');
      await _letNotesGo(tester);
    });
  }

  testWidgets('an ended session says who ended it and can be opened again, without the list', (
    tester,
  ) async {
    final mac = await _start(tester, inSafari: false);
    expect(key('remote-apps-search'), findsOneWidget);
    await _back(tester);
    mac.simulateParticipantDisconnect('Robin');
    await settle(tester);
    expect(
      find.descendant(of: find.byType(EndedOverlay), matching: find.textContaining('Robin')),
      findsOneWidget,
    );
    await tester.tap(find.text('Reconnect'));
    await settle(tester);
    expect(find.byType(EndedOverlay), findsNothing);
    expect(OpenSessions.instance.all.single.session, isNot(mac));
    expect(key('remote-apps-search'), findsNothing);
    await _letNotesGo(tester);
  });
}
