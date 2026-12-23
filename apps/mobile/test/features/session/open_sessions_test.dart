import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/open_session.dart';
import 'package:kubedesk_mobile/features/session/open_session_widgets.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';
import '../../support/voice_fakes.dart';
import '../connect/settle.dart';

const _keptNote = '“Office PC” stays connected. Return to it or disconnect it on the home page.';
const _mac = 'Mac mini (living room)';

final _switchButton = find.byKey(const ValueKey('toolbar-switch'));

/// The remote picture of the session page, not a thumbnail of one.
Finder get _page => find.byType(SessionPage);
String get _shownPeer => (_page.evaluate().single.widget as SessionPage).session.peerId;

MockRemoteSession _session(String peerId, {String? name}) {
  final s = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 'session-$peerId',
    peerId: peerId,
    peerName: name ?? peerId,
  );
  addTearDown(s.close);
  return s;
}

/// The home page, past the hints and the first-time note unless [firstTime].
Future<MockKubeDeskClient> _pumpHome(
  WidgetTester tester, {
  bool firstTime = false,
  Size size = kPhone,
}) async {
  skipSessionCoach();
  final prefs = MobilePrefs();
  if (!firstTime) await prefs.markKeptNoteSeen();
  return pumpMobileApp(tester, const HomePage(), prefs: prefs, size: size);
}

Future<MockRemoteSession> _connect(
  WidgetTester tester,
  MockKubeDeskClient client,
  String peerId,
) async {
  unawaited(ConnectFlow.run(tester.element(find.byType(HomePage)), ConnectRequest(peerId: peerId)));
  await settle(tester);
  return client.mockSessions.last;
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settle(tester);
}

/// Lets the note on the picture and the toast run out.
Future<void> _letNotesGo(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() => ConnectFlow.running.value = false);
  tearDown(resetSessionCoach);

  group('leaving the page', () {
    testWidgets('back goes home and keeps the session, which the first time is said', (
      tester,
    ) async {
      final client = await _pumpHome(tester, firstTime: true);
      final office = await _connect(tester, client, 'office-pc');
      expect(_page, findsOneWidget);
      expect(office.background, isFalse);

      await _back(tester);
      expect(_page, findsNothing);
      expect(find.text(_keptNote), findsOneWidget);
      expect(office.currentState.isClosed, isFalse);
      expect(office.background, isTrue);
      expect(find.text('Open sessions'), findsOneWidget);
      expect(find.widgetWithText(OpenSessionsSection, 'Office PC'), findsOneWidget);

      await _letNotesGo(tester);
      await tester.tap(find.byType(SessionThumbnail));
      await settle(tester);
      expect(_shownPeer, 'office-pc');
      expect(client.mockSessions, hasLength(1));
      expect(office.background, isFalse);
      await _back(tester);
      expect(find.text(_keptNote), findsNothing);
      await _letNotesGo(tester);
    });

    testWidgets('the zoom, the toolbar and view only are as they were left', (tester) async {
      final client = await _pumpHome(tester);
      await _connect(tester, client, 'office-pc');
      final open = OpenSessions.instance.current!;
      open.view.zoomBy(2.5, const Offset(100, 300));
      final picture = open.view.picture;
      await open.session.setViewOnly(true);
      await tester.tap(find.byTooltip('Hide toolbar'));
      await settle(tester);

      await _back(tester);
      await tester.tap(find.byType(SessionThumbnail));
      await settle(tester);
      expect(OpenSessions.instance.current, same(open));
      expect(open.view.picture, picture);
      expect(open.engine.viewOnly, isTrue);
      expect(find.byTooltip('Show toolbar'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('files that are on their way go on', (tester) async {
      await _pumpHome(tester);
      final office = MockRemoteSession(
        options: const MockOptions.test(holdTransfers: true),
        sessionId: 'files-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.macos,
      );
      addTearDown(office.close);
      unawaited(AppRoutes.openSession(tester.element(find.byType(HomePage)), office));
      await settle(tester);
      final files = office.files;
      final home = await files.localHome();
      final job = await files.upload(['$home/Desktop/todo.txt'], '$home/Documents');
      TransferJob now() => files.currentJobs.firstWhere((j) => j.id == job.id);
      await _back(tester);
      expect(office.background, isTrue);
      expect(now().state, TransferState.running);
      office.files.debugAdvance(const Duration(hours: 1));
      expect(now().state, TransferState.done);
      await _letNotesGo(tester);
    });

    testWidgets('disconnecting ends it for good', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      await _back(tester);
      await tester.tap(find.byTooltip('Disconnect from Office PC'));
      await settle(tester);
      expect(office.currentState.isClosed, isFalse);
      await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
      await settle(tester);
      expect(office.currentState.isClosed, isTrue);
      expect(find.text('Open sessions'), findsNothing);
      expect(OpenSessions.instance.all, isEmpty);
    });

    testWidgets('disconnecting from the options leaves the page too', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.dragUntilVisible(
        find.text('Disconnect'),
        find.byType(ListView).first,
        const Offset(0, -120),
      );
      await settle(tester);
      await tester.tap(find.text('Disconnect'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
      await settle(tester);
      expect(_page, findsNothing);
      expect(office.currentState.isClosed, isTrue);
      expect(OpenSessions.instance.all, isEmpty);
    });

    testWidgets('an iPhone swipes the page away from the edge', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final client = await _pumpHome(tester);
      await MobilePrefs.instance.setTouchMode(TouchMode.touchpad);
      final office = await _connect(tester, client, 'office-pc');
      final finger = await tester.startGesture(const Offset(5, 300));
      for (var i = 0; i < 3; i++) {
        await finger.moveBy(const Offset(20, 0));
        await tester.pump(const Duration(milliseconds: 20));
      }
      // Once it is a swipe the pointer of the computer stays where it is.
      final sent = office.debugInputLog.length;
      for (var i = 0; i < 10; i++) {
        await finger.moveBy(const Offset(20, 0));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await finger.up();
      expect(office.debugInputLog.skip(sent).where((e) => e != 'release-all'), isEmpty);
      await settle(tester);
      expect(_page, findsNothing);
      expect(office.background, isTrue);
      await _letNotesGo(tester);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('switching', () {
    testWidgets('a card shows the other computer in the same page', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      await tester.tap(_switchButton);
      await settle(tester);
      expect(find.text('Current'), findsOneWidget);
      await tester.tap(find.text('Connect to another device'));
      await settle(tester);
      expect(_page, findsNothing);
      expect(office.background, isTrue);

      final mac = await _connect(tester, client, 'mac-mini');
      expect(_shownPeer, 'mac-mini');
      final route = ModalRoute.of(tester.element(_page));
      await tester.tap(_switchButton);
      await settle(tester);
      expect(find.byType(SessionThumbnail), findsNWidgets(2));
      List<String> cards() => [
        for (final card in tester.widgetList<SessionThumbnail>(find.byType(SessionThumbnail)))
          card.open.session.peerId,
      ];
      expect(cards(), ['mac-mini', 'office-pc']);
      await tester.tap(find.byType(SessionThumbnail).last);
      await tester.pump();
      // At once, without waiting for an animation.
      expect(_shownPeer, 'office-pc');
      await tester.pump(const Duration(milliseconds: 50));
      expect(cards(), ['mac-mini', 'office-pc'], reason: 'the list stays as it is while it closes');
      await settle(tester);
      expect(ModalRoute.of(tester.element(_page)), same(route));
      expect(find.byType(SessionThumbnail), findsNothing);
      expect(find.text('Office PC'), findsOneWidget, reason: 'the name comes up on the picture');
      expect((office.background, mac.background), (false, true));

      // A key goes to the computer on screen.
      final before = mac.debugInputLog.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      expect(office.debugInputLog, isNotEmpty);
      expect(mac.debugInputLog, hasLength(before));
      await _back(tester);
      expect(find.byType(HomePage), findsOneWidget);
      expect(_page, findsNothing);
      await _letNotesGo(tester);
    });

    testWidgets('a long press on the button goes back and forth between the last two', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      await _connect(tester, client, 'office-pc');
      // With nothing to go back to it opens the list.
      await tester.longPress(_switchButton);
      await settle(tester);
      expect(find.text('Switch session'), findsOneWidget);
      await tester.tap(find.byType(SessionThumbnail));
      await settle(tester);

      await _back(tester);
      await _connect(tester, client, 'mac-mini');
      await _back(tester);
      await _connect(tester, client, 'build-box');
      for (final peer in ['mac-mini', 'build-box', 'mac-mini']) {
        await tester.longPress(_switchButton);
        await settle(tester);
        expect(_shownPeer, peer);
      }
      expect(find.text('Switch session'), findsNothing);
      await tester.tap(find.byTooltip('Hide toolbar'));
      await settle(tester);
      await tester.longPress(find.byTooltip('Show toolbar'));
      await settle(tester);
      expect(_shownPeer, 'build-box');
      await _letNotesGo(tester);
    });

    testWidgets('nothing stays pressed on the computer that is left', (tester) async {
      final client = await _pumpHome(tester);
      await _connect(tester, client, 'mac-mini');
      await _back(tester);
      final office = await _connect(tester, client, 'office-pc');
      String button() => office.debugInputLog.lastWhere((e) => e.startsWith('button'));
      // A finger that stays and then moves: a drag.
      final gesture = await tester.startGesture(const Offset(150, 420));
      await tester.pump(const Duration(seconds: 1));
      await gesture.moveBy(const Offset(60, 0));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      expect(office.debugInputLog, contains('key 0x70004 down'));
      expect(button(), 'button left down');

      unawaited(AppRoutes.showSession(tester.element(_page), OpenSessions.instance.previous!));
      await settle(tester);
      expect(_shownPeer, 'mac-mini');
      expect(button(), 'button left up');
      expect(office.debugInputLog, contains('release-all'));
      await gesture.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await _letNotesGo(tester);
    });

    testWidgets('the current one can be disconnected in the list', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      await _back(tester);
      final mac = await _connect(tester, client, 'mac-mini');
      await tester.tap(_switchButton);
      await settle(tester);
      await tester.tap(find.byTooltip('Disconnect from Office PC'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
      await settle(tester);
      expect(office.currentState.isClosed, isTrue);
      expect(find.byType(SessionThumbnail), findsOneWidget);
      expect(_shownPeer, 'mac-mini');

      await tester.tap(find.byTooltip('Disconnect from $_mac'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
      await settle(tester);
      expect(mac.currentState.isClosed, isTrue);
      expect(_page, findsNothing);
      expect(find.text('Open sessions'), findsNothing);
      await _letNotesGo(tester);
    });

    testWidgets('fits a phone that lies down', (tester) async {
      final client = await _pumpHome(tester, size: kPhoneLandscape);
      for (final peer in ['office-pc', 'mac-mini', 'build-box']) {
        await _connect(tester, client, peer);
        await _back(tester);
      }
      await tester.tap(find.byType(SessionThumbnail).first);
      await settle(tester);
      await tester.tap(_switchButton);
      await settle(tester);
      final cards = tester.widgetList(find.byType(SessionThumbnail)).length;
      expect(cards, 3);
      final tops = {
        for (var i = 0; i < cards; i++) tester.getTopLeft(find.byType(SessionThumbnail).at(i)).dy,
      };
      expect(tops, hasLength(1));
      await tester.ensureVisible(find.text('Connect to another device'));
      expect(tester.takeException(), isNull);
      await _letNotesGo(tester);
    });
  });

  group('connecting', () {
    testWidgets('a device that is connected already is shown again', (tester) async {
      final client = await _pumpHome(tester);
      await _connect(tester, client, 'office-pc');
      await _back(tester);
      await _connect(tester, client, ' OFFICE-PC');
      expect(_shownPeer, 'office-pc');
      expect(client.mockSessions, hasLength(1));
      await _letNotesGo(tester);
    });

    testWidgets('a scanned device that is connected already takes the place of the scanner', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      await _connect(tester, client, 'office-pc');
      await _back(tester);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
      unawaited(
        navigator.push(MaterialPageRoute<void>(builder: (_) => const Text('the scanner'))),
      );
      await settle(tester);
      unawaited(
        ConnectFlow.run(
          tester.element(find.text('the scanner')),
          const ConnectRequest(peerId: 'office-pc'),
          replaceCurrentRoute: true,
        ),
      );
      await settle(tester);
      expect(_shownPeer, 'office-pc');
      expect(client.mockSessions, hasLength(1));
      await _back(tester);
      expect(find.text('the scanner'), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('a session that opens over another one takes its page', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      final mac = await client.connect(const ConnectRequest(peerId: 'mac-mini'));
      unawaited(AppRoutes.openSession(tester.element(_page), mac));
      await settle(tester);
      expect(_shownPeer, 'mac-mini');
      expect(office.background, isTrue);
      await _back(tester);
      expect(_page, findsNothing);
      expect(find.byType(SessionThumbnail), findsNWidgets(2));
      await _letNotesGo(tester);
    });

    testWidgets('a fifth one needs room first', (tester) async {
      final client = await _pumpHome(tester);
      final sessions = <MockRemoteSession>[];
      for (final peer in ['office-pc', 'mac-mini', 'build-box', 'spare-pc']) {
        sessions.add(await _connect(tester, client, peer));
        await _back(tester);
      }
      await _connect(tester, client, 'fifth-pc');
      expect(find.text('4 sessions are open already'), findsOneWidget);
      expect(client.mockSessions, hasLength(4));
      // Leaving the question connects nothing.
      await _back(tester);
      expect(_page, findsNothing);
      expect(client.mockSessions, hasLength(4));

      await _connect(tester, client, 'fifth-pc');
      await tester.tap(find.widgetWithText(TextButton, 'Disconnect').last);
      await settle(tester);
      expect(sessions.map((s) => s.currentState.isClosed), [true, false, false, false]);
      expect(_shownPeer, 'fifth-pc');
      expect(OpenSessions.instance.all, hasLength(4));
      await _letNotesGo(tester);
    });
  });

  group('a session in the background', () {
    testWidgets('that ends does not disturb the one on screen', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      await _back(tester);
      await _connect(tester, client, 'mac-mini');
      office.simulateHostDisconnect();
      await settle(tester);
      expect(_shownPeer, 'mac-mini');
      expect(find.text('Back to home'), findsNothing);

      await tester.tap(_switchButton);
      await settle(tester);
      expect(find.text('Disconnected'), findsOneWidget);
      await tester.tap(find.byType(SessionThumbnail).last);
      await settle(tester);
      expect(_shownPeer, 'office-pc');
      await tester.tap(find.text('Back to home'));
      await settle(tester);
      expect(_page, findsNothing);
      expect(find.byType(SessionThumbnail), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('that ended is taken off the home page once it was looked at', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      await _back(tester);
      office.simulateRemoteDisconnect();
      await settle(tester);
      expect(find.text('Disconnected'), findsOneWidget);
      await tester.tap(find.byType(SessionThumbnail));
      await settle(tester);
      await tester.tap(find.text('Back to home'));
      await settle(tester);
      expect(_page, findsNothing);
      expect(find.text('Open sessions'), findsNothing);
      await _letNotesGo(tester);
    });

    testWidgets('that reconnects says so', (tester) async {
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      await _back(tester);
      expect(find.text('Connected'), findsOneWidget);
      office.simulateLinkReconnecting();
      await settle(tester);
      expect(find.text('Reconnecting'), findsOneWidget);
      office.simulateLinkRecovered();
      await settle(tester);
      expect(find.text('Connected'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('leaves the clipboard of the phone alone', (tester) async {
      String? phone;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') phone = (call.arguments as Map)['text'] as String?;
        if (call.method == 'Clipboard.getData' && phone != null) return {'text': phone};
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final client = await _pumpHome(tester);
      final office = await _connect(tester, client, 'office-pc');
      final sent = <ClipboardEvent>[];
      final sub = office.clipboard.events
          .where((e) => e.direction == ClipboardDirection.sent)
          .listen(sent.add);
      addTearDown(sub.cancel);
      await _back(tester);
      final mac = await _connect(tester, client, 'mac-mini');

      office.simulateClipboardReceived('from the office');
      await settle(tester);
      expect(phone, isNull);
      mac.simulateClipboardReceived('from the mac');
      await settle(tester);
      expect(phone, 'from the mac');
      expect(sent, isEmpty);

      // What came from one computer can be pasted on the next.
      await tester.longPress(_switchButton);
      await settle(tester);
      expect(sent, hasLength(1));
      await _letNotesGo(tester);
    });

    test('has no voice call, but a ringing one may still be answered', () async {
      final session = _session('office-pc');
      final client = FakeVoiceClient();
      final call = client.of(session.sessionId);
      final open = OpenSession(session, voice: client);
      final page = Object();
      open.attach(page);
      call.ring();
      await pumpEventQueue();
      open.detach(page);
      expect(call.log, isEmpty);
      open.attach(page);
      call.active();
      await pumpEventQueue();
      open.detach(page);
      expect(call.log, ['hangUp 1']);
      open.close();
    });
  });

  group('a session that was lost', () {
    const peers = ['office-pc', 'mac-mini', 'build-box', 'spare-pc'];

    /// All of [peers], left for the home page.
    Future<List<MockRemoteSession>> openAll(WidgetTester tester, MockKubeDeskClient client) async {
      final sessions = <MockRemoteSession>[];
      for (final peer in peers) {
        sessions.add(await _connect(tester, client, peer));
        await _back(tester);
      }
      await _letNotesGo(tester);
      return sessions;
    }

    Finder card(String peerId) => find.byKey(
      ObjectKey(OpenSessions.instance.all.firstWhere((s) => s.session.peerId == peerId)),
    );

    void says(String peerId, String status) => expect(
      find.descendant(of: card(peerId), matching: find.text(status)),
      findsOneWidget,
      reason: '$peerId is $status',
    );

    testWidgets('comes back by itself, each on its own, and stays in the background', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      final [office, mac, build, spare] = await openAll(tester, client);
      final all = OpenSessions.instance.all;
      for (final s in [office, mac, build, spare]) {
        s.simulateReopening();
      }
      await settle(tester);
      for (final peer in peers) {
        says(peer, 'Reconnecting');
      }

      office.simulateReopened();
      build.simulateReopened();
      mac.mockEndSession(KdErrorCode.connectionLost);
      await settle(tester);
      says('office-pc', 'Connected');
      says('build-box', 'Connected');
      says('mac-mini', 'Disconnected');
      says('spare-pc', 'Reconnecting');
      expect(OpenSessions.instance.all, all);
      expect((office.background, build.background), (true, true));

      // The one that is still coming back can be given up without the others.
      await tester.tap(card('spare-pc'));
      await settle(tester);
      expect(find.text('Restoring the connection…'), findsOneWidget);
      await tester.tap(find.text('Cancel and disconnect'));
      await settle(tester);
      expect(_page, findsNothing);
      expect(spare.currentState.isClosed, isTrue);
      expect((office.currentState.isClosed, build.currentState.isClosed), (false, false));
      expect(OpenSessions.instance.all, all.where((s) => s.session != spare));

      await tester.tap(card('office-pc'));
      await settle(tester);
      expect(_shownPeer, 'office-pc');
      expect(find.text('Restoring the connection…'), findsNothing);
      expect((office.background, build.background), (false, true));
      await _letNotesGo(tester);
    });

    testWidgets('and could not be restored only says so on its card', (tester) async {
      final client = await _pumpHome(tester);
      final [office, ...] = await openAll(tester, client);
      final home = ModalRoute.of(tester.element(find.byType(HomePage)))!;
      office.simulateReopening();
      await settle(tester);
      office.mockEndSession(KdErrorCode.disconnectedByHost);
      await settle(tester);
      says('office-pc', 'Disconnected');
      expect(home.isCurrent, isTrue);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('Session ended'), findsNothing);
    });

    testWidgets('is connected again in its place, however many others there are', (tester) async {
      final client = await _pumpHome(tester);
      final [_, mac, ...] = await openAll(tester, client);
      mac.mockEndSession(KdErrorCode.connectionLost);
      await settle(tester);
      await _connect(tester, client, 'fifth-pc');
      await _back(tester);
      await _letNotesGo(tester);
      expect(OpenSessions.instance.full, isTrue);

      await tester.tap(card('mac-mini'));
      await settle(tester);
      List<String> names() => [for (final s in OpenSessions.instance.all) s.name];
      final before = names();
      expect(before, hasLength(5));
      await tester.tap(find.text('Reconnect'));
      await settle(tester);
      expect(find.text('Session ended'), findsNothing);
      expect(_shownPeer, 'mac-mini');
      expect(names(), before);
      expect(OpenSessions.instance.current!.session, client.mockSessions.last);

      // It is one of the open sessions like any other.
      await _back(tester);
      says('mac-mini', 'Connected');
      expect(client.mockSessions.last.background, isTrue);
      client.mockSessions.last.mockEndSession(KdErrorCode.connectionLost);
      await settle(tester);
      says('mac-mini', 'Disconnected');
      await _letNotesGo(tester);
    });

    test('is replaced where it is in the list', () async {
      final sessions = OpenSessions();
      final [first, second, third] = [
        for (final peer in ['a', 'b', 'c']) sessions.add(_session(peer)),
      ];
      final next = _session('b');
      sessions.replace(second, next);
      expect(sessions.all.map((s) => s.session), [third.session, next, first.session]);
      expect(sessions.current, third);
      sessions.all.toList().forEach(sessions.close);
    });

    testWidgets('lets go of the page, also from the window workspace', (tester) async {
      await _pumpHome(tester);
      final session = MockRemoteSession(
        options: const MockOptions.test(
          platform: DevicePlatform.android,
          workspaceSupported: true,
        ),
        sessionId: 'windows-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      unawaited(AppRoutes.openSession(tester.element(find.byType(HomePage)), session));
      await settle(tester);
      final open = OpenSessions.instance.all.single;
      unawaited(open.workspace!.enter());
      await settle(tester);
      expect(open.inWorkspace, isTrue);

      session.simulateReopening();
      await settle(tester);
      expect(find.text('Restoring the connection…'), findsOneWidget);
      await _back(tester);
      expect(_page, findsNothing);
      expect(OpenSessions.instance.all.single, open);
      expect((session.background, session.currentState.isClosed), (true, false));
      session.simulateReopened();
      await settle(tester);
      await _letNotesGo(tester);
    });

    test('has the whole screen on the phone again', () async {
      final session = MockRemoteSession(
        options: const MockOptions.test(
          platform: DevicePlatform.android,
          workspaceSupported: true,
        ),
        sessionId: 'windows-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      final open = OpenSession(session)..attach(Object());
      final left = open.workspace!;
      unawaited(left.enter());
      expect(open.inWorkspace, isTrue);
      session.simulateReopening();
      session.simulateReopened();
      await pumpEventQueue();
      expect(open.inWorkspace, isFalse);
      expect(open.workspace, isNot(anyOf(isNull, same(left))));
      expect(open.engine.mode, MobilePrefs.instance.touchMode);
      open.close();
    });
  });

  test('a page that comes before the old one has gone keeps the session in front', () async {
    final session = _session('office-pc');
    final open = OpenSession(session);
    final (first, second) = (Object(), Object());
    open
      ..attach(first)
      ..attach(second)
      ..detach(first);
    expect(session.background, isFalse);
    open.detach(second);
    expect(session.background, isTrue);
    open.close();
    await pumpEventQueue();
    expect(session.currentState.isClosed, isTrue);
  });
}
