import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/hid_keys.dart';
import 'package:kubedesk_mobile/features/session/session_clipboard.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

const _imagesChannel = MethodChannel('com.usekube.kubedesk/clipboard_images');

final _png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]);

/// The phone's system clipboard: Flutter's text channel and the image channel of the bridge.
class _Phone {
  _Phone(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          if (failWrites) throw PlatformException(code: 'denied');
          text = (call.arguments as Map)['text'] as String?;
          png = null;
          writes++;
        case 'Clipboard.getData':
          textReads++;
          return text == null ? null : <String, Object?>{'text': text};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_imagesChannel, (call) async {
      switch (call.method) {
        case 'readPng':
          if (imageReadError != null) throw PlatformException(code: imageReadError!);
          return png;
        case 'writePng':
          if (failWrites) throw PlatformException(code: 'invalid_png');
          png = call.arguments as Uint8List;
          text = null;
          writes++;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      messenger.setMockMethodCallHandler(_imagesChannel, null);
    });
  }

  String? text;
  Uint8List? png;
  int writes = 0;
  int textReads = 0;
  bool failWrites = false;
  String? imageReadError;

  /// What the user copies in another app.
  void copyText(String value) {
    text = value;
    png = null;
  }

  void copyImage(Uint8List value) {
    png = value;
    text = null;
  }
}

MockRemoteSession _session({DevicePlatform platform = DevicePlatform.android}) {
  final s = MockRemoteSession(
    options: MockOptions.test(platform: platform),
    sessionId: 'clip-1',
    peerId: 'office-pc',
    peerName: 'Office PC',
  );
  addTearDown(s.close);
  return s;
}

/// Opens the session page. With [syncOff] the user switched clipboard sync off for this
/// device earlier, so the session does not switch it on by itself. Returns the preferences.
Future<MobilePrefs> _pump(
  WidgetTester tester,
  MockRemoteSession session, {
  LanguageSetting language = LanguageSetting.en,
  Size size = kPhone,
  bool syncOff = false,
  MobilePrefs? prefs,
}) async {
  skipSessionCoach();
  prefs ??= MobilePrefs();
  if (syncOff) await prefs.setClipboardOff('office-pc', true);
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    prefs: prefs,
    settings: AppSettings(serverAddress: kTestServer, language: language),
    size: size,
  );
  return prefs;
}

/// Lets the futures of the clipboard work run (they are all microtasks in a test).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// The user leaves the app and comes back.
Future<void> _backgroundTrip(WidgetTester tester) async {
  final b = tester.binding;
  b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  b.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await tester.pump();
  b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await _settle(tester);
}

/// Runs out the note on the picture so that no timer is left behind.
Future<void> _letNotesGo(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
  await tester.pump(const Duration(milliseconds: 500));
}

/// Scrolls the options sheet until [item] is on screen.
Future<void> _scrollTo(WidgetTester tester, Finder item) async {
  await tester.dragUntilVisible(item, find.byType(ListView).first, const Offset(0, -80));
  await tester.pumpAndSettle();
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pumpAndSettle();
}

Finder get _sendButton => find.byKey(const ValueKey('toolbar-send-clipboard'));

List<ClipboardEvent> _sent(List<ClipboardEvent> events) =>
    events.where((e) => e.direction == ClipboardDirection.sent).toList();

/// Collects what the session reports as clipboard events.
List<ClipboardEvent> _record(MockRemoteSession s) {
  final events = <ClipboardEvent>[];
  final sub = s.clipboard.events.listen(events.add);
  addTearDown(sub.cancel);
  return events;
}

void main() {
  setUp(() {
    androidSdkProbe = () async => null;
  });
  tearDown(() {
    androidSdkProbe = readAndroidSdk;
  });

  group('what the other computer copies', () {
    testWidgets('text goes to the phone clipboard and a note says so', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceived('from the desk');
      await _settle(tester);
      expect(phone.text, 'from the desk');
      expect(find.text('Copied to this phone'), findsOneWidget);
      await _letNotesGo(tester);
      expect(find.text('Copied to this phone'), findsNothing);
    });

    testWidgets('the note is in Chinese when the app is', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s, language: LanguageSetting.zh);
      s.clipboard.simulateReceived('hello');
      await _settle(tester);
      expect(find.text('已复制到手机'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('an image goes through the image interface', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceivedImage(_png);
      await _settle(tester);
      expect(phone.png, _png);
      expect(phone.text, isNull);
      expect(find.text('Copied to this phone'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('Android 13 and later put up their own notice: the app does not repeat it', (
      tester,
    ) async {
      final phone = _Phone(tester);
      androidSdkProbe = () async => 34;
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceived('quiet');
      await _settle(tester);
      expect(phone.text, 'quiet');
      expect(find.text('Copied to this phone'), findsNothing);
      await _letNotesGo(tester);
    });

    testWidgets('Android 12, and a version that cannot be read, still get the note', (
      tester,
    ) async {
      _Phone(tester);
      androidSdkProbe = () async => 32;
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceived('one');
      await _settle(tester);
      expect(find.text('Copied to this phone'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('an iPhone gets the note whatever the probe says', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        _Phone(tester);
        androidSdkProbe = () async => 34;
        final s = _session(platform: DevicePlatform.ios);
        await _pump(tester, s);
        s.clipboard.simulateReceived('one');
        await _settle(tester);
        expect(find.text('Copied to this phone'), findsOneWidget);
        await _letNotesGo(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('an empty copy does not wipe the phone clipboard', (tester) async {
      final phone = _Phone(tester)..copyText('keep me');
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceived('');
      await _settle(tester);
      expect(phone.text, 'keep me');
      expect(phone.writes, 0);
      expect(find.text('Copied to this phone'), findsNothing);
    });

    testWidgets('a clipboard that cannot be written is said so', (tester) async {
      final phone = _Phone(tester)..failWrites = true;
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceived('lost');
      await _settle(tester);
      expect(find.text('Couldn’t copy to this phone’s clipboard'), findsOneWidget);
      expect(find.text('Copied to this phone'), findsNothing);
      // It did not count as synced: the next trip does not treat the failed write as done.
      expect(phone.text, isNull);
      await _letNotesGo(tester);
    });

    testWidgets('with sync off nothing is written', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      await _pump(tester, s, syncOff: true);
      s.clipboard.simulateReceived('ignored');
      await _settle(tester);
      expect(phone.writes, 0);
    });

    testWidgets('what arrives right after the session is up is not lost', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      // Sync switched itself on, and the first item arrives right behind it.
      s.clipboard.simulateReceived('first');
      await _settle(tester);
      expect(phone.text, 'first');
      await _letNotesGo(tester);
    });

    testWidgets('a session of a platform that keeps its clipboard writes nothing', (tester) async {
      final phone = _Phone(tester);
      final s = _session(platform: DevicePlatform.windows);
      await _pump(tester, s);
      s.clipboard.simulateReceived('desktop');
      await _settle(tester);
      expect(phone.writes, 0);
      expect(find.text('Copied to this phone'), findsNothing);
      expect(_sendButton, findsNothing);
    });

    testWidgets('after the session ended nothing more is written', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      s.simulateRemoteDisconnect();
      await _settle(tester);
      s.clipboard.simulateReceived('too late');
      await _settle(tester);
      expect(phone.writes, 0);
      await _letNotesGo(tester);
    });
  });

  group('coming back to the app', () {
    testWidgets('what changed on the phone is sent, once', (tester) async {
      final phone = _Phone(tester)..copyText('copied elsewhere');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);

      await _backgroundTrip(tester);
      expect(_sent(events).map((e) => e.summary), ['copied elsewhere']);
      expect(find.text('Clipboard sent to the computer'), findsOneWidget);
      await _letNotesGo(tester);

      // The same content again: nothing new goes.
      await _backgroundTrip(tester);
      expect(_sent(events), hasLength(1));

      phone.copyText('and now this');
      await _backgroundTrip(tester);
      expect(_sent(events).map((e) => e.summary), ['copied elsewhere', 'and now this']);
      await _letNotesGo(tester);
    });

    testWidgets('what the other side gave and the phone wrote does not go back', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      s.clipboard.simulateReceived('from the desk');
      await _settle(tester);
      expect(phone.text, 'from the desk');
      await _letNotesGo(tester);

      await _backgroundTrip(tester);
      expect(_sent(events), isEmpty);

      // Something else copied on the phone is sent.
      phone.copyText('mine');
      await _backgroundTrip(tester);
      expect(_sent(events).map((e) => e.summary), ['mine']);
      await _letNotesGo(tester);
    });

    testWidgets('an image that the phone wrote does not go back either', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      s.clipboard.simulateReceivedImage(_png);
      await _settle(tester);
      await _letNotesGo(tester);
      expect(phone.png, _png);
      await _backgroundTrip(tester);
      expect(_sent(events), isEmpty);

      // An image copied on the phone goes, as an image.
      final mine = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 9, 9]);
      phone.copyImage(mine);
      await _backgroundTrip(tester);
      expect(_sent(events).map((e) => e.kind), [ClipboardKind.image]);
      await _letNotesGo(tester);
    });

    testWidgets('a system dialog that only dims the app is no return', (tester) async {
      _Phone(tester).copyText('there');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);
      expect(events, isEmpty);
    });

    testWidgets('with sync off the phone clipboard is not even read', (tester) async {
      final phone = _Phone(tester)..copyText('private');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s, syncOff: true);
      await _backgroundTrip(tester);
      expect(phone.textReads, 0);
      expect(events, isEmpty);
    });

    testWidgets('an empty clipboard sends nothing and says nothing', (tester) async {
      _Phone(tester);
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      await _backgroundTrip(tester);
      expect(events, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a clipboard the other side may not take is left alone', (tester) async {
      final phone = _Phone(tester)..copyText('mine');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      s.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.clipboardWrite),
      );
      await tester.pump();
      await _backgroundTrip(tester);
      expect(phone.textReads, 0);
      expect(events, isEmpty);
      await _letNotesGo(tester);
    });
  });

  group('the toolbar button', () {
    testWidgets('is there while the app manages the clipboard', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      expect(_sendButton, findsOneWidget);
      expect(find.byTooltip('Send clipboard'), findsOneWidget);
    });

    testWidgets('sends what is on the phone and says so', (tester) async {
      _Phone(tester).copyText('hello desk');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(_sent(events).map((e) => e.summary), ['hello desk']);
      expect(find.text('Clipboard sent to the computer'), findsOneWidget);
      await _letNotesGo(tester);

      // Tapping again sends it again: the user asked.
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(_sent(events), hasLength(2));
      await _letNotesGo(tester);
    });

    testWidgets('sends an image when there is no text', (tester) async {
      _Phone(tester).copyImage(_png);
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(_sent(events).map((e) => e.kind), [ClipboardKind.image]);
      await _letNotesGo(tester);
    });

    testWidgets('with sync off it says where to turn it on', (tester) async {
      final phone = _Phone(tester)..copyText('x');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s, syncOff: true);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(find.text('Clipboard sync is off. Turn it on under More.'), findsOneWidget);
      expect(events, isEmpty);
      expect(phone.textReads, 0);
      await _letNotesGo(tester);
    });

    testWidgets('an empty phone clipboard is said', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(find.text('This phone’s clipboard is empty'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('when the other side does not allow it, it says so', (tester) async {
      _Phone(tester).copyText('x');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      s.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.clipboardWrite),
      );
      await tester.pump();
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(find.text('The other side doesn’t allow sending the clipboard'), findsOneWidget);
      expect(events, isEmpty);
      await _letNotesGo(tester);
    });

    testWidgets('an image too large for the phone to read is said', (tester) async {
      _Phone(tester).imageReadError = 'image_too_large';
      final s = _session();
      await _pump(tester, s);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(find.text('The image is too large to send'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('a clipboard that cannot be read is said', (tester) async {
      _Phone(tester).imageReadError = 'clipboard_access';
      final s = _session();
      await _pump(tester, s);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(find.text('Couldn’t read this phone’s clipboard'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('an item that is too large is said, and not tried again at every return', (
      tester,
    ) async {
      _Phone(tester).copyText('huge');
      final refusing = _RefusingClipboard();
      final s = _SessionWith(refusing);
      addTearDown(s.close);
      await _pump(tester, s);
      await _backgroundTrip(tester);
      expect(find.text('Too large to send'), findsOneWidget);
      expect(refusing.attempts, 1);
      await _letNotesGo(tester);
      await _backgroundTrip(tester);
      expect(refusing.attempts, 1);
      // The button always tries: the user asked.
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(refusing.attempts, 2);
      expect(find.text('Too large to send'), findsOneWidget);
      await _letNotesGo(tester);
    });

    testWidgets('shows progress while it sends', (tester) async {
      _Phone(tester).copyText('slow');
      final gate = Completer<void>();
      final s = _SessionWith(_SlowClipboard(gate.future));
      addTearDown(s.close);
      await _pump(tester, s);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(
        find.descendant(of: _sendButton, matching: find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );
      gate.complete();
      await _settle(tester);
      expect(
        find.descendant(of: _sendButton, matching: find.byType(CircularProgressIndicator)),
        findsNothing,
      );
      await _letNotesGo(tester);
    });

    testWidgets('the whole bar still fits a narrow phone with every button', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s, size: kSmallPhone);
      // Zoom the picture so that its reset button joins the others.
      final a = await tester.startGesture(const Offset(130, 300), pointer: 1);
      final b = await tester.startGesture(const Offset(190, 300), pointer: 2);
      for (var i = 0; i < 8; i++) {
        await a.moveBy(const Offset(-10, 0));
        await b.moveBy(const Offset(10, 0));
      }
      await a.up();
      await b.up();
      await tester.pump();
      expect(find.byTooltip('Fit to screen'), findsOneWidget);
      expect(_sendButton, findsOneWidget);
      expect(tester.takeException(), isNull);
      final bar = tester.getRect(find.byKey(const ValueKey('expanded')));
      expect(bar.left, greaterThanOrEqualTo(0));
      expect(bar.right, lessThanOrEqualTo(kSmallPhone.width));
    });
  });

  group('the paste shortcut from the phone keyboard', () {
    testWidgets('Ctrl and V send the phone clipboard first', (tester) async {
      _Phone(tester).copyText('paste me');
      final s = _session();
      // What the other side had received when the V first showed up in its input.
      final inputsAtSend = <int>[];
      final sub = s.clipboard.events.listen((e) {
        if (e.direction == ClipboardDirection.sent) {
          inputsAtSend.add(
            s.debugInputLog.where((l) => l.contains(Hid.keyV.toRadixString(16))).length,
          );
        }
      });
      addTearDown(sub.cancel);
      final events = _record(s);
      await _pump(tester, s);

      await tester.tap(find.byTooltip('Special keys'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ctrl'));
      await tester.pump();
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('  v');
      await _settle(tester);

      expect(_sent(events).map((e) => e.summary), ['paste me']);
      expect(inputsAtSend, [0], reason: 'the V was not sent before the clipboard');
      final log = s.debugInputLog;
      final vDown = log.indexWhere((l) => l == 'key 0x${Hid.keyV.toRadixString(16)} down');
      expect(vDown, isNonNegative);
      expect(s.debugKeysDown, isEmpty);
      await _letNotesGo(tester);
    });

    testWidgets('the same clipboard is not sent twice for two pastes', (tester) async {
      _Phone(tester).copyText('again');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      await tester.tap(find.byTooltip('Special keys'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('Ctrl'));
        await tester.pump();
        tester.testTextInput.enterText('  v');
        await _settle(tester);
      }
      expect(_sent(events), hasLength(1));
      final downs = s.debugInputLog.where((l) => l == 'key 0x${Hid.keyV.toRadixString(16)} down');
      expect(downs, hasLength(2));
      await _letNotesGo(tester);
    });

    testWidgets('with sync off the shortcut goes out as it is', (tester) async {
      final phone = _Phone(tester)..copyText('private');
      final s = _session();
      await _pump(tester, s, syncOff: true);
      await tester.tap(find.byTooltip('Special keys'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ctrl'));
      await tester.pump();
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('  v');
      await _settle(tester);
      expect(phone.textReads, 0);
      expect(s.debugInputLog, contains('key 0x${Hid.keyV.toRadixString(16)} down'));
    });

    testWidgets('a session that keeps its own clipboard sends the shortcut at once', (
      tester,
    ) async {
      final phone = _Phone(tester)..copyText('x');
      final s = _session(platform: DevicePlatform.windows);
      await _pump(tester, s);
      await tester.tap(find.byTooltip('Special keys'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ctrl'));
      await tester.pump();
      await tester.tap(find.byTooltip('Show keyboard'));
      await tester.pumpAndSettle();
      tester.testTextInput.enterText('  v');
      // No waiting at all.
      expect(s.debugInputLog, contains('key 0x${Hid.keyV.toRadixString(16)} down'));
      expect(phone.textReads, 0);
    });
  });

  group('the switch and what is said under it', () {
    Finder switchOf() => find.descendant(
      of: find.byKey(const ValueKey('session-clipboard-row')),
      matching: find.byType(Switch),
    );

    testWidgets('shows what the session really does, and turning it on works', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s, syncOff: true);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(switchOf()).value, isFalse);
      expect(s.clipboard.enabled, isFalse);
      expect(find.textContaining('Off. Turn on to copy text and images'), findsOneWidget);
      expect(find.byKey(const ValueKey('session-clipboard-how')), findsOneWidget);

      await tester.tap(find.text('Clipboard sync'));
      await tester.pumpAndSettle();
      expect(s.clipboard.enabled, isTrue);
      expect(tester.widget<Switch>(switchOf()).value, isTrue);
      expect(find.text('On. Text and images are copied both ways.'), findsOneWidget);
    });

    testWidgets('follows a change that did not come from the switch', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      expect(tester.widget<Switch>(switchOf()).value, isTrue);
      await s.clipboard.setEnabled(false);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(switchOf()).value, isFalse);
      await s.clipboard.setEnabled(true);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(switchOf()).value, isTrue);
    });

    testWidgets('names the last item that arrived', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      s.clipboard.simulateReceived('news from the desk');
      await tester.pumpAndSettle();
      expect(find.text('Last received: news from the desk'), findsOneWidget);
      s.clipboard.simulateReceivedImage(_png);
      await tester.pumpAndSettle();
      expect(find.text('Last received: Image'), findsOneWidget);
    });

    testWidgets('a refusal is shown and the switch stays where it really is', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      // A clipboard that has been closed refuses to change.
      s.clipboard.dispose();
      await tester.tap(find.text('Clipboard sync'));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(switchOf()).value, isFalse);
      expect(find.byKey(const ValueKey('session-clipboard-error')), findsOneWidget);
      expect(find.text('Couldn’t change clipboard sync. Try again.'), findsOneWidget);
    });

    testWidgets('files cannot be synced: the note and the way to file transfer', (tester) async {
      _Phone(tester);
      final files = _FilesClipboard();
      final s = _SessionWith(files);
      addTearDown(s.close);
      await _pump(tester, s);
      files.simulateFiles();
      await _settle(tester);
      // The note on the picture.
      expect(
        find.text('What the computer copied can’t be synced. For files, use file transfer.'),
        findsOneWidget,
      );
      await _letNotesGo(tester);

      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-unsupported')));
      await tester.pumpAndSettle();
      expect(find.text('This can’t be copied'), findsOneWidget);
      expect(
        find.text('The clipboard syncs text and images only. To move files, use file transfer.'),
        findsOneWidget,
      );
      expect(find.text('On. Text and images are copied both ways.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('session-clipboard-open-files')));
      await tester.pumpAndSettle();
      expect(find.text('Session options'), findsNothing);
    });

    testWidgets('the row is dimmed and says why when the other side allows neither way', (
      tester,
    ) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      s.simulatePermissions(
        SessionPermission.values.toSet()
          ..remove(SessionPermission.clipboardWrite)
          ..remove(SessionPermission.clipboardRead),
      );
      await tester.pump();
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      expect(find.text('Not allowed by the other side'), findsWidgets);
      expect(find.byKey(const ValueKey('session-clipboard-how')), findsNothing);
    });
  });

  group('sync switches itself on', () {
    Finder switchOf() => find.descendant(
      of: find.byKey(const ValueKey('session-clipboard-row')),
      matching: find.byType(Switch),
    );

    testWidgets('once the session is up and the other side allows it', (tester) async {
      _Phone(tester);
      final s = _session();
      expect(s.clipboard.enabled, isFalse);
      final prefs = await _pump(tester, s);
      await _settle(tester);
      expect(s.clipboard.enabled, isTrue);
      // Nothing is remembered for a device the user made no choice for.
      expect(prefs.clipboardOffFor('office-pc'), isFalse);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      expect(tester.widget<Switch>(switchOf()).value, isTrue);
    });

    testWidgets('a copy on the other computer arrives without anyone touching a switch', (
      tester,
    ) async {
      final phone = _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceived('straight away');
      await _settle(tester);
      expect(phone.text, 'straight away');
      await _letNotesGo(tester);
    });

    testWidgets('not for a device the user switched it off for', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s, syncOff: true);
      await _settle(tester);
      expect(s.clipboard.enabled, isFalse);
    });

    testWidgets('the device is told apart by its ID, not by how it is written', (tester) async {
      _Phone(tester);
      final prefs = MobilePrefs();
      await prefs.setClipboardOff('  Office-PC ', true);
      final s = _session();
      await _pump(tester, s, prefs: prefs);
      expect(s.clipboard.enabled, isFalse);
    });

    testWidgets('switching it off is remembered for that device only', (tester) async {
      _Phone(tester);
      final first = _session();
      final prefs = await _pump(tester, first);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      await tester.tap(find.text('Clipboard sync'));
      await tester.pumpAndSettle();
      expect(first.clipboard.enabled, isFalse);
      expect(prefs.clipboardOffFor('office-pc'), isTrue);
      expect(prefs.clipboardOffFor('other-pc'), isFalse);

      // The next session with the same device stays off, another device switches on.
      await tester.pumpWidget(const SizedBox());
      final again = _session();
      await _pump(tester, again, prefs: prefs);
      expect(again.clipboard.enabled, isFalse);
      final other = MockRemoteSession(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 'clip-2',
        peerId: 'other-pc',
        peerName: 'Other PC',
      );
      addTearDown(other.close);
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, other, prefs: prefs);
      expect(other.clipboard.enabled, isTrue);
    });

    testWidgets('switching it on again forgets the device', (tester) async {
      _Phone(tester);
      final s = _session();
      final prefs = await _pump(tester, s, syncOff: true);
      expect(prefs.clipboardOffFor('office-pc'), isTrue);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      await tester.tap(find.text('Clipboard sync'));
      await tester.pumpAndSettle();
      expect(s.clipboard.enabled, isTrue);
      expect(prefs.clipboardOffFor('office-pc'), isFalse);

      await tester.pumpWidget(const SizedBox());
      final again = _session();
      await _pump(tester, again, prefs: prefs);
      expect(again.clipboard.enabled, isTrue);
    });

    testWidgets('a refused change is not remembered', (tester) async {
      _Phone(tester);
      final s = _session();
      final prefs = await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      s.clipboard.dispose();
      await tester.tap(find.text('Clipboard sync'));
      await tester.pumpAndSettle();
      expect(prefs.clipboardOffFor('office-pc'), isFalse);
    });

    testWidgets('not while the other side allows no clipboard; once it does', (tester) async {
      _Phone(tester);
      final s = _session();
      s.simulatePermissions(
        SessionPermission.values.toSet()
          ..remove(SessionPermission.clipboardRead)
          ..remove(SessionPermission.clipboardWrite),
      );
      await _pump(tester, s);
      await _settle(tester);
      expect(s.clipboard.enabled, isFalse);

      s.simulatePermissions(SessionPermission.values.toSet());
      await _settle(tester);
      expect(s.clipboard.enabled, isTrue);
      await _letNotesGo(tester);
    });

    testWidgets('one direction is enough', (tester) async {
      _Phone(tester);
      final s = _session();
      s.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.clipboardWrite),
      );
      await _pump(tester, s);
      await _settle(tester);
      expect(s.clipboard.enabled, isTrue);
    });

    testWidgets('it does not come back by itself once the user switched it off', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-row')));
      await tester.tap(find.text('Clipboard sync'));
      await tester.pumpAndSettle();
      expect(s.clipboard.enabled, isFalse);
      s.simulatePermissions(
        SessionPermission.values.toSet()..remove(SessionPermission.clipboardWrite),
      );
      await tester.pump();
      s.simulatePermissions(SessionPermission.values.toSet());
      await _settle(tester);
      expect(s.clipboard.enabled, isFalse);
    });

    testWidgets('a session that cannot switch it on carries on without it', (tester) async {
      _Phone(tester);
      final stubborn = _StubbornClipboard();
      final s = _SessionWith(stubborn);
      addTearDown(s.close);
      final prefs = await _pump(tester, s);
      await _settle(tester);
      expect(stubborn.attempts, 1);
      expect(s.clipboard.enabled, isFalse);
      expect(prefs.clipboardOffFor('office-pc'), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a session whose platform keeps its clipboard is left as it is', (tester) async {
      _Phone(tester);
      final s = _session(platform: DevicePlatform.windows);
      final prefs = await _pump(tester, s);
      // The mock of such a session starts with sync on; nothing here touches it.
      expect(s.clipboard.enabled, isTrue);
      await _openMore(tester);
      await _scrollTo(tester, find.text('Clipboard sync'));
      await tester.tap(find.text('Clipboard sync'));
      await tester.pumpAndSettle();
      expect(s.clipboard.enabled, isFalse);
      expect(prefs.clipboardOffFor('office-pc'), isFalse);
    });
  });

  group('reading the phone clipboard by itself', () {
    testWidgets('Android reads it on returning to the app', (tester) async {
      final phone = _Phone(tester)..copyText('copied elsewhere');
      final s = _session();
      final events = _record(s);
      await _pump(tester, s);
      await _backgroundTrip(tester);
      expect(phone.textReads, greaterThan(0));
      expect(_sent(events).map((e) => e.summary), ['copied elsewhere']);
      await _letNotesGo(tester);
    });

    testWidgets('an iPhone does not: coming back to the app reads nothing', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final phone = _Phone(tester)..copyText('copied elsewhere');
        final s = _session(platform: DevicePlatform.ios);
        final events = _record(s);
        await _pump(tester, s);
        expect(s.clipboard.enabled, isTrue);
        await _backgroundTrip(tester);
        await _backgroundTrip(tester);
        expect(phone.textReads, 0);
        expect(events, isEmpty);
        await _letNotesGo(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('an iPhone reads it for the toolbar button', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final phone = _Phone(tester)..copyText('by hand');
        final s = _session(platform: DevicePlatform.ios);
        final events = _record(s);
        await _pump(tester, s);
        await tester.tap(_sendButton);
        await _settle(tester);
        expect(phone.textReads, 1);
        expect(_sent(events).map((e) => e.summary), ['by hand']);
        await _letNotesGo(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('an iPhone reads it before a paste shortcut', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final phone = _Phone(tester)..copyText('paste me');
        final s = _session(platform: DevicePlatform.ios);
        final events = _record(s);
        await _pump(tester, s);
        await tester.tap(find.byTooltip('Special keys'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ctrl'));
        await tester.pump();
        await tester.tap(find.byTooltip('Show keyboard'));
        await tester.pumpAndSettle();
        tester.testTextInput.enterText('  v');
        await _settle(tester);
        expect(phone.textReads, 1);
        expect(_sent(events).map((e) => e.summary), ['paste me']);
        await _letNotesGo(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('the words under the switch say when it is sent, by platform', (tester) async {
      _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      await _openMore(tester);
      await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-how')));
      expect(find.textContaining('when you come back to the app'), findsOneWidget);
      expect(find.textContaining('iOS asks'), findsNothing);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await tester.pumpWidget(const SizedBox());
        final phone = _session(platform: DevicePlatform.ios);
        await _pump(tester, phone);
        await _openMore(tester);
        await _scrollTo(tester, find.byKey(const ValueKey('session-clipboard-how')));
        expect(find.textContaining('come back to the app'), findsNothing);
        expect(find.textContaining('when you tap the clipboard button'), findsOneWidget);
        expect(find.textContaining('iOS asks you to allow'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('the end of the session', () {
    testWidgets('stops listening to the clipboard', (tester) async {
      final phone = _Phone(tester);
      final s = _session();
      await _pump(tester, s);
      s.clipboard.simulateReceived('one');
      await _settle(tester);
      expect(phone.writes, 1);
      await _letNotesGo(tester);
      await tester.pumpWidget(const SizedBox());
      s.clipboard.simulateReceived('two');
      await _settle(tester);
      expect(phone.writes, 1);
    });
  });
}

/// A session with a scripted clipboard.
class _SessionWith extends MockRemoteSession {
  _SessionWith(this._clipboard)
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 'scripted-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );

  final MockClipboardSync _clipboard;

  @override
  MockClipboardSync get clipboard => _clipboard;
}

/// Cannot be switched on or off.
class _StubbornClipboard extends MockClipboardSync {
  _StubbornClipboard() : super(appManaged: true);

  int attempts = 0;

  @override
  Future<void> setEnabled(bool enabled) async {
    attempts++;
    throw const KdError('unsupported', 'no');
  }
}

/// Takes its time to send.
class _SlowClipboard extends MockClipboardSync {
  _SlowClipboard(this.gate) : super(appManaged: true);

  final Future<void> gate;

  @override
  Future<void> send(ClipboardContent content) async {
    await gate;
    await super.send(content);
  }
}

/// Refuses what it is given, for its size.
class _RefusingClipboard extends MockClipboardSync {
  _RefusingClipboard() : super(appManaged: true);

  int attempts = 0;

  @override
  Future<void> send(ClipboardContent content) async {
    attempts++;
    throw const KdError(KdErrorCode.invalidArgument, 'too large');
  }
}

/// The other side copied files.
class _FilesClipboard extends MockClipboardSync {
  _FilesClipboard() : super(appManaged: true);

  final _events = StreamController<ClipboardEvent>.broadcast();
  ClipboardEvent? _last;

  @override
  Stream<ClipboardEvent> get events => _events.stream;

  @override
  ClipboardEvent? get last => _last ?? super.last;

  void simulateFiles() {
    final event = ClipboardEvent(
      direction: ClipboardDirection.received,
      kind: ClipboardKind.files,
      summary: 'Unsupported content',
      at: DateTime.now(),
      supported: false,
    );
    _last = event;
    _events.add(event);
  }
}
