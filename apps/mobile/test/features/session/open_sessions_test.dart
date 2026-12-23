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
      await tester.tap(find.byType(SessionThumbnail).last);
      await tester.pump();
      // At once, without waiting for an animation.
      expect(_shownPeer, 'office-pc');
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
