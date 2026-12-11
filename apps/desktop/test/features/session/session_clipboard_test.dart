import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_clipboard.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/clipboard_memory.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '../../windowing/pump.dart';
import '_harness.dart';

/// A clipboard that starts off, as a session's does, and that tests can feed.
class _Clipboard implements ClipboardSync {
  _Clipboard({this.enabled = false});

  @override
  bool enabled;

  /// What the session was asked to switch it to, in order.
  final List<bool> calls = [];
  ClipboardEvent? _last;
  final _changes = StreamController<bool>.broadcast();
  final _events = StreamController<ClipboardEvent>.broadcast();

  @override
  Stream<bool> get enabledChanges => _changes.stream;
  @override
  ClipboardEvent? get last => _last;
  @override
  Stream<ClipboardEvent> get events => _events.stream;

  @override
  Future<void> setEnabled(bool value) async {
    calls.add(value);
    enabled = value;
    _changes.add(value);
  }

  void receive(ClipboardKind kind, String summary) {
    _last = ClipboardEvent(
      direction: ClipboardDirection.received,
      kind: kind,
      summary: summary,
      at: DateTime(2026),
    );
    _events.add(_last!);
  }

  void send(String summary) {
    _last = ClipboardEvent(
      direction: ClipboardDirection.sent,
      kind: ClipboardKind.text,
      summary: summary,
      at: DateTime(2026),
    );
    _events.add(_last!);
  }
}

/// A session whose clipboard tests control; it has no assistance interface, so
/// every permission counts as granted.
class _Session extends FakeRemoteSession {
  _Session({bool enabled = false}) : clip = _Clipboard(enabled: enabled);

  final _Clipboard clip;

  @override
  ClipboardSync get clipboard => clip;
}

class _PeerClipboard {
  (_DesktopSession, ClipboardContent)? current;
}

class _DesktopSession extends MockRemoteSession implements DesktopClipboardAccess {
  _DesktopSession(String name, this.system)
    : super(options: const MockOptions.test(), sessionId: name, peerId: name, peerName: name);

  final _PeerClipboard system;
  final receivedOnPeer = <ClipboardContent>[];

  void copyOnPeer(ClipboardContent content) {
    system.current = (this, content);
    switch (content) {
      case ClipboardText(:final text):
        clipboard.simulateReceived(text);
      case ClipboardPng(:final bytes):
        clipboard.simulateReceivedImage(bytes);
    }
  }

  @override
  Future<void> syncClipboardFromOtherSession() async {
    if (system.current case (final source, final content) when source != this) {
      receivedOnPeer.add(content);
    }
  }
}

Future<_Session> _pump(WidgetTester tester, {bool enabled = false}) async {
  final s = _Session(enabled: enabled);
  await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  return s;
}

Finder get _note => find.byKey(const ValueKey('session-clipboard-note'));

/// Lets a notice that is up go away.
Future<void> _expire(WidgetTester tester) async {
  await tester.pump(SessionClipboard.noticeTime);
  await tester.pump(const Duration(milliseconds: 400));
}

KdIconButton _button(WidgetTester tester) =>
    tester.widget<KdIconButton>(find.byKey(const ValueKey('session-clipboard')));

void main() {
  tearDown(() => ClipboardMemory.instance = null);

  testWidgets('switching tabs shares remote text and images only with a writable clipboard', (
    tester,
  ) async {
    final host = FakeWindowHost()
      ..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    final ws = Workspace.instance = Workspace(host: host);
    await ws.init();
    addTearDown(ws.dispose);
    final system = _PeerClipboard();
    final a = _DesktopSession('Source', system);
    final b = _DesktopSession('Destination', system);
    ws.openSession(b);
    ws.openSession(a);
    await pumpShell(tester, ws, ws.mainWindow);

    Future<void> select(_DesktopSession session) async {
      await tester.tap(find.text(session.peerName));
      await tester.pump();
    }

    const text = ClipboardText('Copied on the source');
    a.copyOnPeer(text);
    await tester.pump();
    expect(b.receivedOnPeer, isEmpty);
    await select(b);
    expect(b.receivedOnPeer, [text]);

    await select(a);
    final png = ClipboardPng(Uint8List.fromList([1, 2, 3]));
    a.copyOnPeer(png);
    await tester.pump();
    await select(b);
    expect(b.receivedOnPeer, [text, png]);

    // A remote copy can arrive after the tab switch.
    const late = ClipboardText('Arrived after switching');
    a.copyOnPeer(late);
    await tester.pump();
    expect(b.receivedOnPeer, [text, png, late]);
    await select(a);
    expect(a.receivedOnPeer, isEmpty);

    final grants = b.grantedPermissions;
    b.simulatePermissions(grants.difference({SessionPermission.clipboardWrite}));
    await select(b);
    expect(b.receivedOnPeer, [text, png, late]);
    await select(a);
    b.simulatePermissions(grants);
    await b.clipboard.setEnabled(false);
    await select(b);
    expect(b.receivedOnPeer, [text, png, late]);
    await ws.closeTab(Workspace.sessionTabId(a));
    await ws.closeTab(Workspace.sessionTabId(b));
    await tester.pump();
  });

  group('sync starts by itself', () {
    testWidgets('once the session is up and the clipboard is allowed', (tester) async {
      final s = await _pump(tester);
      expect(s.clip.calls, [true]);
      expect(s.clip.enabled, isTrue);
    });

    testWidgets('and only once, whatever the page does after', (tester) async {
      final s = await _pump(tester);
      await tester.pumpWidget(const SizedBox());
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(s.clip.calls, [true]);
    });

    testWidgets('unless the user left it off for this device', (tester) async {
      ClipboardMemory.instance = ClipboardMemory(initial: const {'office-pc': false});
      final s = await _pump(tester);
      expect(s.clip.calls, isEmpty);
      expect(s.clip.enabled, isFalse);
    });

    testWidgets('and a device the user left it on for starts on', (tester) async {
      ClipboardMemory.instance = ClipboardMemory(initial: const {'office-pc': true});
      final s = await _pump(tester);
      expect(s.clip.enabled, isTrue);
    });

    testWidgets('not for another device than the one left off', (tester) async {
      ClipboardMemory.instance = ClipboardMemory(initial: const {'another-pc': false});
      final s = await _pump(tester);
      expect(s.clip.enabled, isTrue);
    });

    testWidgets('and is left alone where it is on already', (tester) async {
      final s = await _pump(tester, enabled: true);
      expect(s.clip.calls, isEmpty);
    });

    testWidgets('as soon as the other side allows the clipboard, not before', (tester) async {
      final s = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'clip-1',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.windows,
      );
      addTearDown(s.close);
      await s.clipboard.setEnabled(false);
      final all = SessionPermission.values.toSet()..remove(SessionPermission.camera);
      s.simulatePermissions(
        all.difference({SessionPermission.clipboardRead, SessionPermission.clipboardWrite}),
      );
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await tester.pump();
      expect(s.clipboard.enabled, isFalse);

      // One direction is enough.
      s.simulatePermissions(all.difference({SessionPermission.clipboardWrite}));
      await tester.pump();
      expect(s.clipboard.enabled, isTrue);
    });
  });

  group('the user\'s choice for a device', () {
    testWidgets('switching it off is remembered, and it stays off in the session', (tester) async {
      final memory = ClipboardMemory.instance = ClipboardMemory();
      final s = await _pump(tester);
      expect(s.clip.enabled, isTrue);
      expect(memory.of('office-pc'), isNull);

      await tester.tap(find.byKey(const ValueKey('session-clipboard')));
      await tester.pump();
      expect(s.clip.enabled, isFalse);
      expect(memory.of('office-pc'), isFalse);
      expect(s.clip.calls, [true, false]);
    });

    testWidgets('and the next session with the device does not switch it on', (tester) async {
      final memory = ClipboardMemory.instance = ClipboardMemory();
      final first = await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('session-clipboard')));
      await tester.pump();
      expect(first.clip.enabled, isFalse);
      await tester.pumpWidget(const SizedBox());

      final second = await _pump(tester);
      expect(second.clip.calls, isEmpty);
      expect(second.clip.enabled, isFalse);
      expect(memory.of('office-pc'), isFalse);
    });

    testWidgets('switching it on again is remembered, and the next one starts on', (tester) async {
      final memory = ClipboardMemory.instance = ClipboardMemory(
        initial: const {'office-pc': false},
      );
      final first = await _pump(tester);
      expect(first.clip.enabled, isFalse);
      await tester.tap(find.byKey(const ValueKey('session-clipboard')));
      await tester.pump();
      expect(first.clip.enabled, isTrue);
      expect(memory.of('office-pc'), isTrue);
      await tester.pumpWidget(const SizedBox());

      final second = await _pump(tester);
      expect(second.clip.enabled, isTrue);
    });

    test('a choice the session did not take is not remembered', () async {
      final memory = ClipboardMemory.instance = ClipboardMemory();
      await expectLater(SessionClipboard.of(_Failing()).setEnabled(false), throwsStateError);
      expect(memory.of('failing-pc'), isNull);
    });
  });

  group('the toolbar button', () {
    testWidgets('is lit with a plain clipboard while sync is on', (tester) async {
      final s = await _pump(tester);
      expect(s.clip.enabled, isTrue);
      final button = _button(tester);
      expect(button.selected, isTrue);
      expect(button.icon, Icons.content_paste_rounded);
      expect(button.tooltip, contains('Clipboard sync is on'));
    });

    testWidgets('is dark with a crossed-out clipboard while it is off', (tester) async {
      ClipboardMemory.instance = ClipboardMemory(initial: const {'office-pc': false});
      await _pump(tester);
      final button = _button(tester);
      expect(button.selected, isFalse);
      expect(button.icon, Icons.content_paste_off_rounded);
      expect(button.tooltip, contains('Clipboard sync is off'));
    });
  });

  group('what the other computer copies', () {
    testWidgets('is told in a notice that goes away by itself', (tester) async {
      final s = await _pump(tester);
      expect(_note, findsNothing);

      s.clip.receive(ClipboardKind.text, 'hello world');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(_note, findsOneWidget);
      expect(find.text('Copied to this computer'), findsOneWidget);
      expect(find.text('hello world'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1000));
      expect(_note, findsOneWidget);
      await _expire(tester);
      expect(_note, findsNothing);
    });

    testWidgets('shows only the start of a long text', (tester) async {
      final s = await _pump(tester);
      s.clip.receive(ClipboardKind.text, 'The quick brown fox jumps over the lazy dog');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('The quick brown fox …'), findsOneWidget);
      await _expire(tester);
    });

    testWidgets('names the kind of an image or files and nothing else', (tester) async {
      final s = await _pump(tester);
      s.clip.receive(ClipboardKind.image, 'screenshot.png');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Image'), findsOneWidget);
      expect(find.text('screenshot.png'), findsNothing);
      await _expire(tester);

      s.clip.receive(ClipboardKind.files, 'report.pdf');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Files'), findsOneWidget);
      expect(find.text('report.pdf'), findsNothing);
      await _expire(tester);
    });

    testWidgets('a text the core does not describe is told as text', (tester) async {
      final s = await _pump(tester);
      s.clip.receive(ClipboardKind.text, 'Text');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Copied to this computer'), findsOneWidget);
      expect(find.text('Text'), findsOneWidget);
      await _expire(tester);
    });

    testWidgets('one after another share a notice, which lasts from the last of them', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.clip.receive(ClipboardKind.text, 'first');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('×2'), findsNothing);

      await tester.pump(const Duration(milliseconds: 1000));
      s.clip.receive(ClipboardKind.text, 'second');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      s.clip.receive(ClipboardKind.text, 'third');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(_note, findsOneWidget);
      expect(find.text('Copied to this computer'), findsOneWidget);
      expect(find.text('third'), findsOneWidget);
      expect(find.text('first'), findsNothing);
      expect(find.text('×3'), findsOneWidget);

      // 1.25 s after the first one, but not after the last one.
      await tester.pump(const Duration(milliseconds: 1000));
      expect(_note, findsOneWidget);
      await _expire(tester);
      expect(_note, findsNothing);

      // The count starts again with the next burst.
      s.clip.receive(ClipboardKind.text, 'fourth');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('fourth'), findsOneWidget);
      expect(find.textContaining('×'), findsNothing);
      await _expire(tester);
    });

    testWidgets('what this computer sent is not told', (tester) async {
      final s = await _pump(tester);
      s.clip.send('from here');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(_note, findsNothing);
    });

    testWidgets('does not take the keyboard from the picture or catch the pointer', (
      tester,
    ) async {
      final s = await _pump(tester);
      final focused = FocusManager.instance.primaryFocus;
      s.clip.receive(ClipboardKind.text, 'hello');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(FocusManager.instance.primaryFocus, focused);
      final ignoring = find.descendant(of: _note, matching: find.byType(IgnorePointer));
      expect(ignoring, findsWidgets);
      await _expire(tester);
    });

    testWidgets('reads in the dark theme and in Chinese', (tester) async {
      final s = _Session();
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      s.clip.receive(ClipboardKind.image, 'x');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('已复制到本机'), findsOneWidget);
      expect(find.text('图片'), findsOneWidget);
      await _expire(tester);
    });
  });

  group('the start of a copied text', () {
    test('is one line of at most twenty characters', () {
      expect(clipboardPreview('hello'), 'hello');
      expect(clipboardPreview('line one\nline two\n'), 'line one line two');
      expect(clipboardPreview('  spaced   out  '), 'spaced out');
      expect(clipboardPreview('一二三四五六七八九十一二三四五六七八九十'), '一二三四五六七八九十一二三四五六七八九十');
      expect(clipboardPreview('一二三四五六七八九十一二三四五六七八九十一'), '一二三四五六七八九十一二三四五六七八九十…');
    });

    test('is nothing where there is nothing to show', () {
      expect(clipboardPreview(''), isNull);
      expect(clipboardPreview(' \n '), isNull);
      expect(clipboardPreview('Text'), isNull);
    });
  });
}

/// A session whose clipboard cannot be switched.
class _Failing extends FakeRemoteSession {
  @override
  String get peerId => 'failing-pc';

  @override
  ClipboardSync get clipboard => _FailingClipboard();
}

class _FailingClipboard extends FakeClipboard {
  @override
  Future<void> setEnabled(bool enabled) async => throw StateError('no');
}
