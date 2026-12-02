import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_input_method.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '_harness.dart';

/// What a Mac of the Chinese kind reports, and a plain one.
const _pinyin = RemoteInputSource(id: 'pinyin', localizedName: '简体拼音', asciiCapable: false);
const _abc = RemoteInputSource(id: 'abc', localizedName: 'ABC', asciiCapable: true);

MockRemoteSession _session({DevicePlatform peer = DevicePlatform.macos}) {
  final s = MockRemoteSession(
    options: const MockOptions.test(),
    sessionId: 'input-1',
    peerId: 'home-mac',
    peerName: 'Home Mac',
    peerPlatform: peer,
  );
  addTearDown(s.close);
  return s;
}

Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  DevicePlatform peer = DevicePlatform.macos,
  Brightness brightness = Brightness.light,
}) async {
  final s = _session(peer: peer);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    brightness: brightness,
  );
  // The toolbar stays on screen however long a test runs.
  SessionViewState.of(s).toolbarPinned = true;
  // Gives the picture its keyboard focus, which connects the input method.
  await tester.pump(const Duration(milliseconds: 50));
  return s;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 350));
}

/// Opens "Input method" in the more menu and chooses [label], then closes the
/// menu (it stays open after a choice), which gives the picture its focus back.
Future<void> _chooseInputMethod(WidgetTester tester, String label) async {
  await openToolbarMore(tester);
  await tester.tap(find.text('Input method'));
  await _settle(tester);
  await tester.tap(find.text(label));
  await _settle(tester);
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(tester);
}

final _all = SessionPermission.values.toSet()..remove(SessionPermission.camera);
final _withoutInput = _all.difference({SessionPermission.input});

const _local = "Use this computer's input method";
const _remote = "Use the other computer's input method";

Future<void> _typeA(WidgetTester tester) async {
  await tester.sendKeyDownEvent(
    LogicalKeyboardKey.keyA,
    physicalKey: PhysicalKeyboardKey.keyA,
    character: 'a',
  );
}

void main() {
  group('the input method of the other computer', () {
    testWidgets(
      'Windows changes the input context with the picture focus and mode',
      (
        tester,
      ) async {
        const channel = MethodChannel('kubedesk/windows');
        final calls = <MethodCall>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        final session = _session();
        final controls = FakeWindowControls();
        await pumpSession(tester, SessionPage(session: session), controls: controls);
        await tester.pump(const Duration(milliseconds: 50));

        final input = tester.testTextInput;
        final viewId = tester.view.viewId;
        expect(input.hasAnyClients, isTrue);
        expect(input.setClientArgs?['viewId'], viewId);
        final textMethods = input.log.map((call) => call.method).toList();
        expect(textMethods, contains('TextInput.show'));
        expect(textMethods, isNot(contains('TextInput.setCaretRect')));
        final transformIndex = textMethods.indexOf('TextInput.setEditableSizeAndTransform');
        expect(transformIndex, greaterThan(textMethods.indexOf('TextInput.setClient')));
        expect(textMethods.indexOf('TextInput.setMarkedTextRect'), greaterThan(transformIndex));
        expect(calls, isEmpty);

        SessionViewState.of(session).inputMethodMode = InputMethodMode.remote;
        await tester.pump();
        expect(input.hasAnyClients, isFalse);
        await _typeA(tester);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
        expect(session.debugInputLog.where((e) => e.startsWith('key')), hasLength(2));

        controls.focusedValue.value = false;
        await tester.pump();
        controls.focusedValue.value = true;
        await tester.pump();
        SessionViewState.of(session).inputMethodMode = InputMethodMode.local;
        await tester.pump();
        expect(input.hasAnyClients, isTrue);

        SessionViewState.of(session).inputMethodMode = InputMethodMode.remote;
        await tester.pump();
        expect(input.hasAnyClients, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());

        final owner = calls.first.arguments['owner'];
        expect(owner, isA<int>());
        expect(calls.map((call) => call.method), everyElement('setImeSuppressed'));
        expect(calls.map((call) => call.arguments), [
          for (final suppressed in [true, false, true, false, true, false])
            {'viewId': viewId, 'owner': owner, 'suppressed': suppressed},
        ]);
      },
      variant: const TargetPlatformVariant({TargetPlatform.windows}),
    );

    testWidgets('is not connected, and keys go out as keys at once', (tester) async {
      final s = await _pump(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue);

      SessionViewState.of(s).inputMethodMode = InputMethodMode.remote;
      await tester.pump();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse);

      // Without an input method to wait for, a plain key is not held back.
      await _typeA(tester);
      expect(s.debugInputLog.where((e) => e.startsWith('key')), hasLength(1));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA, physicalKey: PhysicalKeyboardKey.keyA);
      await tester.pump();
    });

    testWidgets('while this computer composes, a plain key waits for the input method', (
      tester,
    ) async {
      final s = await _pump(tester);
      await _typeA(tester);
      expect(s.debugInputLog.where((e) => e.startsWith('key')), isEmpty);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.debugInputLog.where((e) => e.startsWith('key')), hasLength(1));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA, physicalKey: PhysicalKeyboardKey.keyA);
      await tester.pump();
    });

    testWidgets('is chosen in the more menu, and this computer\'s is connected again after', (
      tester,
    ) async {
      final s = await _pump(tester);
      expect(s.inputMethodMode, InputMethodMode.local);

      await _chooseInputMethod(tester, _remote);
      expect(s.inputMethodMode, InputMethodMode.remote);
      expect(SessionViewState.of(s).inputMethodMode, InputMethodMode.remote);
      expect(tester.testTextInput.hasAnyClients, isFalse);

      await _chooseInputMethod(tester, _local);
      expect(s.inputMethodMode, InputMethodMode.local);
      expect(SessionViewState.of(s).inputMethodMode, InputMethodMode.local);
      expect(tester.testTextInput.hasAnyClients, isTrue);
    });

    testWidgets('the menu says what each choice does and marks the one in use', (tester) async {
      await _pump(tester);
      await openToolbarMore(tester);
      await tester.tap(find.text('Input method'));
      await _settle(tester);
      expect(find.text('Type here; the finished text is sent.'), findsOneWidget);
      expect(
        find.text('Keys are sent as they are; the other computer composes the text.'),
        findsOneWidget,
      );
      Finder check(String key) => find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byIcon(Icons.check_rounded),
      );
      expect(check('input-method-local'), findsOneWidget);
      expect(check('input-method-remote'), findsNothing);
    });

    testWidgets('a session that is greyed for lack of input has the entry greyed too', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.simulatePermissions(_withoutInput);
      await tester.pump();
      await openToolbarMore(tester);
      final entry = find.ancestor(
        of: find.text('Input method'),
        matching: find.byType(MenuItemButton),
      );
      expect(tester.widget<MenuItemButton>(entry.first).onPressed, isNull);
    });
  });

  group('the mark of its input source', () {
    testWidgets('is not there while this computer composes', (tester) async {
      await _pump(tester);
      expect(find.byKey(const ValueKey('session-input-source')), findsNothing);
    });

    testWidgets('shows the source, and a click switches to the next one', (tester) async {
      final s = await _pump(tester);
      await _chooseInputMethod(tester, _remote);
      expect(s.remoteInputSource, _pinyin);

      final mark = find.byKey(const ValueKey('session-input-source'));
      expect(find.descendant(of: mark, matching: find.text('中')), findsOneWidget);
      // The full name is the tooltip.
      expect(
        find.byTooltip('Input source of the other computer: 简体拼音\nClick to switch to the next one'),
        findsOneWidget,
      );

      await tester.tap(mark);
      await tester.pump();
      await tester.pump();
      expect(s.remoteInputSource, _abc);
      expect(find.descendant(of: mark, matching: find.text('A')), findsOneWidget);
      expect(find.descendant(of: mark, matching: find.text('中')), findsNothing);
    });

    testWidgets('is not there when the other computer reports no source', (tester) async {
      final s = await _pump(tester, peer: DevicePlatform.windows);
      expect(s.remoteInputSource, isNull);
      await _chooseInputMethod(tester, _remote);
      expect(s.inputMethodMode, InputMethodMode.remote);
      expect(find.byKey(const ValueKey('session-input-source')), findsNothing);
    });

    testWidgets('goes away when the report does, and comes back with the next one', (
      tester,
    ) async {
      final s = await _pump(tester);
      await _chooseInputMethod(tester, _remote);
      expect(find.byKey(const ValueKey('session-input-source')), findsOneWidget);

      s.simulatePermissions(_withoutInput);
      await tester.pump();
      await tester.pump();
      expect(s.remoteInputSource, isNull);
      expect(find.byKey(const ValueKey('session-input-source')), findsNothing);

      s.simulatePermissions(_all);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('session-input-source')), findsOneWidget);
    });

    testWidgets('reads in the dark theme too', (tester) async {
      await _pump(tester, brightness: Brightness.dark);
      await _chooseInputMethod(tester, _remote);
      expect(find.byKey(const ValueKey('session-input-source')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the Mac-style shortcuts entry', () {
    Finder entry() => find.byKey(const ValueKey('mac-shortcut-mapping'));

    testWidgets('is there when a computer that is not a Mac controls a Mac', (tester) async {
      final s = await _pump(tester);
      await openToolbarMore(tester);
      expect(entry(), findsOneWidget);
      expect(find.text('Ctrl acts as Command, Win as Control'), findsOneWidget);
      expect(s.macShortcutMapping, isTrue);
      expect(
        find.descendant(of: entry(), matching: find.byIcon(Icons.check_rounded)),
        findsOneWidget,
      );
    });

    testWidgets('turns the mapping off and on for the session', (tester) async {
      final s = await _pump(tester);
      await openToolbarMore(tester);
      await tester.tap(entry());
      await _settle(tester);
      expect(s.macShortcutMapping, isFalse);
      expect(
        find.descendant(of: entry(), matching: find.byIcon(Icons.check_rounded)),
        findsNothing,
      );
      await tester.tap(entry());
      await _settle(tester);
      expect(s.macShortcutMapping, isTrue);
    });

    testWidgets('is not there when the other computer is not a Mac', (tester) async {
      await _pump(tester, peer: DevicePlatform.windows);
      await openToolbarMore(tester);
      expect(find.text('Keyboard mode'), findsOneWidget);
      expect(entry(), findsNothing);
    });

    testWidgets('is not there when this computer is a Mac', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        await _pump(tester);
        await openToolbarMore(tester);
        expect(find.text('Keyboard mode'), findsOneWidget);
        expect(entry(), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('is greyed while the other side does not allow input', (tester) async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      KubeDeskClient.instance = client;
      final s = _session();
      expect(
        client.currentRecentConnections.map((entry) => entry.peerId),
        isNot(contains(s.peerId)),
      );
      s.simulatePermissions(_withoutInput);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      SessionViewState.of(s).toolbarPinned = true;
      await tester.pump();
      expect(s.remoteInputSource, isNull);
      await openToolbarMore(tester);
      expect(tester.widget<MenuItemButton>(entry()).onPressed, isNull);
    });
  });

  group('what the session knows of the other side', () {
    test('a Mac that reports its input source is a Mac', () {
      expect(peerIsMac(_session()), isTrue);
    });

    test('another kind of computer is not', () {
      expect(peerIsMac(_session(peer: DevicePlatform.windows)), isFalse);
      expect(peerIsMac(_session(peer: DevicePlatform.linux)), isFalse);
    });

    test('the mapping applies from another kind of computer to a Mac only', () {
      final mac = _session();
      expect(macShortcutMappingApplies(mac, local: TargetPlatform.windows), isTrue);
      expect(macShortcutMappingApplies(mac, local: TargetPlatform.linux), isTrue);
      expect(macShortcutMappingApplies(mac, local: TargetPlatform.macOS), isFalse);
      expect(
        macShortcutMappingApplies(
          _session(peer: DevicePlatform.windows),
          local: TargetPlatform.windows,
        ),
        isFalse,
      );
    });

    test('a view starts with the mode already selected on its session', () async {
      final s = _session();
      await s.setInputMethodMode(InputMethodMode.remote);
      expect(SessionViewState.of(s).inputMethodMode, InputMethodMode.remote);
    });
  });

  group('the mark of an input source', () {
    String mark(String id, String name, {bool ascii = false}) =>
        inputSourceMark(RemoteInputSource(id: id, localizedName: name, asciiCapable: ascii));

    test('is A where the source types ASCII', () {
      expect(mark('com.apple.keylayout.ABC', 'ABC', ascii: true), 'A');
      expect(mark('com.apple.keylayout.US', 'U.S.', ascii: true), 'A');
    });

    test('is 中 for the Chinese ones, by their identifier or by their name', () {
      expect(mark('com.apple.inputmethod.SCIM.ITABC', 'Pinyin - Simplified'), '中');
      expect(mark('com.apple.inputmethod.TCIM.Zhuyin', 'Zhuyin - Traditional'), '中');
      expect(mark('com.example.unknown', '搜狗拼音'), '中');
      expect(mark('x', '简体拼音'), '中');
    });

    test('is the first letter of the name for any other', () {
      expect(mark('com.apple.inputmethod.Kotoeri.Hiragana', 'ひらがな'), 'ひ');
      expect(mark('com.apple.inputmethod.Korean.2SetKorean', '한국어'), '한');
      expect(mark('com.apple.keylayout.Russian', 'russian'), 'R');
      expect(mark('com.example.x', ''), 'C');
    });

    test('is not 中 for a Japanese name that uses Han characters too', () {
      expect(mark('com.apple.inputmethod.Kotoeri.Japanese', '日本語かな'), '日');
    });
  });
}
