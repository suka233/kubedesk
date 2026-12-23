import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/remote_app/remote_app_controller.dart';
import 'package:kubedesk_mobile/features/session/open_session_widgets.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';
import '../../support/workspace_page.dart' show key, settle;
import '_support.dart';

final _page = find.byType(SessionPage);
final _list = key('remote-apps-search');

Future<MockKubeDeskClient> _pumpHome(WidgetTester tester) async {
  skipSessionCoach();
  addTearDown(resetSessionCoach);
  final prefs = MobilePrefs();
  await prefs.markKeptNoteSeen();
  return pumpMobileApp(tester, const HomePage(), prefs: prefs);
}

/// Connects to [session], a Mac with applications unless given, and shows it.
Future<void> _show(WidgetTester tester, RemoteSession session, {bool openApps = false}) async {
  final context = tester.element(find.byType(HomePage));
  unawaited(AppRoutes.openSession(context, session, openApps: openApps));
  await settle(tester);
}

Future<void> _choose(WidgetTester tester, String row) async {
  await tester.ensureVisible(key(row));
  await tester.tap(key(row));
  await settle(tester);
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settle(tester);
}

/// Goes home from an application, which back does not do at once.
Future<void> _goHome(WidgetTester tester) async {
  await tester.tap(key('toolbar-switch'));
  await settle(tester);
  await tester.tap(find.text('Connect to another device'));
  await settle(tester);
  expect(_page, findsNothing);
}

/// Back to the session from the home page.
Future<void> _return(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(SessionThumbnail));
  await tester.tap(find.byType(SessionThumbnail));
  await settle(tester);
  expect(_page, findsOneWidget);
}

Future<void> _letNotesGo(WidgetTester tester) => tester.pump(const Duration(seconds: 6));

void main() {
  setUp(() => ConnectFlow.running.value = false);

  testWidgets('an application stays open while another session is on screen', (tester) async {
    await _pumpHome(tester);
    final mac = AppSession();
    addTearDown(mac.close);
    await _show(tester, mac, openApps: true);
    await _choose(tester, 'remote-app-1');
    final shown = mac.shown;
    final picture = tester.getRect(find.byType(RemoteSurface));
    expect(mac.showsApp, isTrue);

    await _goHome(tester);
    expect((mac.background, mac.showsApp), (true, true));
    final office = MockRemoteSession(
      options: const MockOptions.test(platform: DevicePlatform.android),
      sessionId: 'office',
      peerId: 'office-pc',
      peerName: 'Office PC',
    );
    addTearDown(office.close);
    await _show(tester, office);
    expect(key('toolbar-apps'), findsNothing);

    await tester.longPress(key('toolbar-switch'));
    await settle(tester);
    await tester.pump(RemoteAppController.settle);
    await settle(tester);
    expect((mac.background, office.background), (false, true));
    expect(mac.shown.id, shown.id);
    expect(mac.shown.name, 'Safari');
    expect(mac.sizes, hasLength(1), reason: 'the screen was neither built anew nor resized');
    expect(tester.getRect(find.byType(RemoteSurface)), picture);
    await tester.tap(key('toolbar-apps'));
    await settle(tester);
    expect(find.text('Release notes'), findsOneWidget, reason: 'the list still knows the app');
    await _letNotesGo(tester);
  });

  testWidgets('back leaves the application, then the page, and the session goes on', (
    tester,
  ) async {
    await _pumpHome(tester);
    final mac = AppSession();
    addTearDown(mac.close);
    await _show(tester, mac, openApps: true);
    await _choose(tester, 'remote-app-1');

    await _back(tester);
    expect(mac.showsApp, isFalse);
    expect(_page, findsOneWidget);
    expect(mac.background, isFalse);
    await _back(tester);
    expect(_page, findsNothing);
    expect(mac.background, isTrue);
    expect(mac.currentState.isClosed, isFalse);
    await _letNotesGo(tester);
  });

  testWidgets('leaving the page while an application opens finds it open later', (tester) async {
    await _pumpHome(tester);
    final mac = AppSession()..hold = Completer();
    addTearDown(mac.close);
    await _show(tester, mac, openApps: true);
    await _choose(tester, 'remote-app-1');
    expect(find.text('Opening Safari…'), findsOneWidget);
    await _back(tester);
    expect(_page, findsNothing);
    mac.hold!.complete();
    await settle(tester);
    expect((mac.background, mac.showsApp), (true, true));

    await tester.tap(find.byType(SessionThumbnail));
    await settle(tester);
    expect(find.text('Opening Safari…'), findsNothing);
    expect(mac.showsApp, isTrue);
    await _letNotesGo(tester);
  });

  testWidgets('a phone turned meanwhile gets the application in its new shape', (tester) async {
    await _pumpHome(tester);
    final mac = AppSession();
    addTearDown(mac.close);
    await _show(tester, mac, openApps: true);
    await _choose(tester, 'remote-app-1');
    await _goHome(tester);
    tester.view.physicalSize = kPhoneLandscape * 3;
    await settle(tester);
    expect(mac.sizes, hasLength(1));

    await tester.tap(find.byType(SessionThumbnail));
    await settle(tester);
    await tester.pump(RemoteAppController.settle);
    await settle(tester);
    expect(mac.sizes, hasLength(2));
    expect(mac.shown.width, greaterThan(mac.shown.height));
    await _letNotesGo(tester);
  });

  for (final (what, happen, words) in [
    (
      'quit',
      (AppSession mac) => mac.simulateAppViewEnd(AppViewEndReason.appExited),
      'Safari has quit on the other computer',
    ),
    (
      'was taken over',
      (AppSession mac) => mac.simulateAppViewTakenOver(mac.room.simulateJoin('Robin')),
      'Robin took over the remote app',
    ),
  ]) {
    testWidgets('an application that $what in the background is told on return', (tester) async {
      await _pumpHome(tester);
      final mac = AppSession();
      addTearDown(mac.close);
      await _show(tester, mac, openApps: true);
      await _choose(tester, 'remote-app-1');
      await _goHome(tester);
      happen(mac);
      await _letNotesGo(tester);
      expect(find.text(words), findsNothing);

      await _return(tester);
      expect(find.text(words), findsOneWidget);
      await _letNotesGo(tester);
      await settle(tester);
      expect(find.text(words), findsNothing);

      // Only that once.
      await _back(tester);
      await _return(tester);
      expect(find.text(words), findsNothing);
      await _letNotesGo(tester);
    });
  }

  for (final early in [true, false]) {
    testWidgets('an application that did not open is told on return, '
        '${early ? 'also later' : 'whatever page asked for it'}', (tester) async {
      await _pumpHome(tester);
      final mac = AppSession()..hold = Completer();
      addTearDown(mac.close);
      await _show(tester, mac, openApps: true);
      await _choose(tester, 'remote-app-1');
      await _back(tester);
      expect(_page, findsNothing);
      if (early) await _return(tester);
      mac.hold!.completeError(const KdError('app_view_no_window'));
      await settle(tester);
      if (!early) await _return(tester);
      expect(
        find.text('Safari could not be opened: the app did not open a window in time'),
        findsOneWidget,
      );
      await _letNotesGo(tester);
    });
  }

  testWidgets('what happens while the phone is locked waits for its user', (tester) async {
    await _pumpHome(tester);
    final mac = AppSession();
    addTearDown(mac.close);
    await _show(tester, mac, openApps: true);
    await _choose(tester, 'remote-app-1');
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    mac.simulateAppViewEnd(AppViewEndReason.appExited);
    await tester.pump(const Duration(minutes: 1));
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(find.text('Safari has quit on the other computer'), findsOneWidget);
    await _letNotesGo(tester);
  });

  testWidgets('"Open app" for a connected device uses its session', (tester) async {
    final client = await _pumpHome(tester);
    final mac = AppSession();
    addTearDown(mac.close);
    await _show(tester, mac);
    expect(_list, findsNothing);
    await _back(tester);

    Future<void> openApp() async {
      final row = find.byKey(const ValueKey('recent-mac-mini'));
      await tester.ensureVisible(row);
      await settle(tester);
      await tester.tap(
        find.descendant(of: row, matching: find.byIcon(Icons.more_horiz_rounded)),
      );
      await settle(tester);
      await tester.tap(find.text('Open app'));
      await settle(tester);
    }

    await openApp();
    expect(client.mockSessions, isEmpty, reason: 'no second connection');
    expect(OpenSessions.instance.all.single.session, same(mac));
    expect(_list, findsOneWidget);
    await _choose(tester, 'remote-app-1');
    expect(mac.showsApp, isTrue);

    // With an application open already, the list comes over it.
    await _goHome(tester);
    await openApp();
    expect(find.text('Release notes'), findsOneWidget);
    await _back(tester);
    expect(mac.showsApp, isTrue);
    expect(_page, findsOneWidget);

    // Only that once: the page comes back without the list.
    await _goHome(tester);
    await tester.ensureVisible(find.byType(SessionThumbnail));
    await tester.tap(find.byType(SessionThumbnail));
    await settle(tester);
    expect(_page, findsOneWidget);
    expect(_list, findsNothing);
    expect(mac.showsApp, isTrue);
    await _letNotesGo(tester);
  });

  testWidgets('an older computer shows no way in, and is explained when asked for', (tester) async {
    await _pumpHome(tester);
    final mac = AppSession(windows: null);
    addTearDown(mac.close);
    await _show(tester, mac, openApps: true);
    expect(key('toolbar-apps'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(find.textContaining('Single apps cannot be opened'), findsOneWidget);
    await _letNotesGo(tester);
  });
}
