import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';
import '../../support/workspace_page.dart' show key, settle;
import '_support.dart';

final _list = key('remote-apps-search');
final _card = key('collab-in-use');

/// Connects to a Mac on which Robin uses Notes.
Future<AppSession> _connect(
  WidgetTester tester, {
  bool? trusted,
  bool openApps = false,
  bool silent = false,
}) async {
  skipSessionCoach();
  addTearDown(resetSessionCoach);
  final prefs = MobilePrefs();
  await prefs.markKeptNoteSeen();
  await pumpMobileApp(tester, const HomePage(), prefs: prefs);
  final mac = AppSession(occupantName: 'Robin', trusted: trusted)..silent = silent;
  addTearDown(mac.close);
  final context = tester.element(find.byType(HomePage));
  unawaited(AppRoutes.openSession(context, mac, openApps: openApps));
  await settle(tester);
  return mac;
}

Future<void> _tap(WidgetTester tester, String name) async {
  await tester.ensureVisible(key(name));
  await tester.tap(key(name));
  await settle(tester);
}

/// Chooses Safari, and agrees to take over.
Future<void> _takeOver(WidgetTester tester) async {
  await _tap(tester, 'remote-app-1');
  await _tap(tester, 'remote-app-confirm');
}

Future<void> _letNotesGo(WidgetTester tester) => tester.pump(const Duration(seconds: 6));

void main() {
  testWidgets('one confirmation takes over and opens the application', (tester) async {
    final mac = await _connect(tester, trusted: true, openApps: true);
    expect(find.text('Robin is using: remote app Notes'), findsOneWidget);
    expect(find.textContaining('Choose an app to take over'), findsOneWidget);

    await _tap(tester, 'remote-app-1');
    expect(find.text('Take over and open Safari?'), findsOneWidget);
    expect(find.textContaining('Robin is disconnected right away'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(mac.people, contains('Robin'));
    expect(_list, findsOneWidget);

    await _takeOver(tester);
    expect(mac.people, isNot(contains('Robin')));
    expect(_list, findsNothing);
    expect(mac.shown.name, 'Safari');
    await _letNotesGo(tester);
  });

  testWidgets('it waits until the windows of the other person are back', (tester) async {
    final mac = await _connect(tester, trusted: true, openApps: true);
    mac.room.onDisconnect = null;
    await _takeOver(tester);
    expect(mac.people, isNot(contains('Robin')));
    expect(find.text('Disconnecting Robin…'), findsOneWidget);
    await _tap(tester, 'remote-app-2');
    expect(key('remote-app-confirm'), findsNothing);
    expect(mac.sizes, isEmpty);

    mac.simulateAppViewOccupancy(null);
    await settle(tester);
    expect(mac.shown.name, 'Safari');
    expect(mac.sizes, hasLength(1));
    await _letNotesGo(tester);
  });

  testWidgets('somebody who does not go is told, and can be tried again', (tester) async {
    final mac = await _connect(tester, trusted: true, openApps: true);
    mac.room.stays = true;
    await _takeOver(tester);
    expect(find.text('Disconnecting Robin…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
    expect(
      find.text(
        'Could not take over from Robin: the other computer did not finish in time, try again',
      ),
      findsOneWidget,
    );
    expect(mac.sizes, isEmpty);

    mac.room.stays = false;
    await _takeOver(tester);
    expect(mac.shown.name, 'Safari');
    await _letNotesGo(tester);
  });

  testWidgets('a refusal is told', (tester) async {
    final mac = await _connect(tester, trusted: true, openApps: true);
    await _tap(tester, 'remote-app-1');
    mac.room.simulateDisconnectPermission(false);
    await _tap(tester, 'remote-app-confirm');
    expect(
      find.text('Could not take over from Robin: this connection is not allowed to do that'),
      findsOneWidget,
    );
    expect(mac.people, contains('Robin'));
    await _letNotesGo(tester);
  });

  testWidgets('nothing opens for somebody who left the list meanwhile', (tester) async {
    final mac = await _connect(tester, trusted: true, openApps: true);
    mac.room.stays = true;
    await _takeOver(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);

    // Coming back to the list, the right to take over is still there.
    await _tap(tester, 'toolbar-apps');
    expect(find.textContaining('Choose an app to take over'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    mac
      ..room.simulateLeave(mac.appViewState.occupantParticipantId!)
      ..simulateAppViewOccupancy(null);
    await settle(tester);
    expect(find.byType(SessionPage), findsOneWidget);
    expect(mac.sizes, isEmpty);
    await _letNotesGo(tester);
  });

  for (final trusted in [false, null]) {
    testWidgets('without the right to it the list only explains ($trusted)', (tester) async {
      final mac = await _connect(tester, trusted: trusted, openApps: true);
      expect(key('remote-apps-occupied'), findsOneWidget);
      expect(find.textContaining('once that is over'), findsOneWidget);
      // A computer that lets nobody take over does not say how to.
      expect(
        find.textContaining('connect with the fixed password'),
        trusted == null ? findsNothing : findsOneWidget,
      );
      expect(find.textContaining('Choose an app'), findsNothing);
      await _tap(tester, 'remote-app-1');
      expect(key('remote-app-confirm'), findsNothing);
      expect(mac.people, contains('Robin'));
      expect(mac.sizes, isEmpty);
    });
  }

  group('the card about who uses the computer', () {
    testWidgets('stays away from a list that was asked for from home', (tester) async {
      final mac = await _connect(tester, trusted: true, openApps: true);
      expect(_list, findsOneWidget);
      expect(find.byKey(const ValueKey('collab-in-use'), skipOffstage: false), findsNothing);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(_card, findsNothing);
      expect(mac.people, contains('Robin'));
    });

    testWidgets('does not flash up before such a list', (tester) async {
      final mac = await _connect(tester, trusted: true, openApps: true, silent: true);
      expect(_list, findsNothing);
      expect(_card, findsNothing);
      mac
        ..silent = false
        ..simulateAppViewOccupancy(null);
      await settle(tester);
      expect(_list, findsOneWidget);
    });

    testWidgets('gives way to the list', (tester) async {
      await _connect(tester, trusted: true);
      expect(_card, findsOneWidget);
      await _tap(tester, 'toolbar-apps');
      expect(_list, findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(_card, findsNothing);
    });

    testWidgets('does not cover an application', (tester) async {
      final mac = await _connect(tester, trusted: true, openApps: true);
      await _takeOver(tester);
      final mira = mac.room.simulateJoin('Mira');
      mac.room.simulateUse(mira, matchingWindow: true);
      await settle(tester);
      expect(mac.showsApp, isTrue);
      expect(_card, findsNothing);
      await _letNotesGo(tester);
    });
  });
}
