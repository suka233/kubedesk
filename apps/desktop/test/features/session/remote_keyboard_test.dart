import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/input_rules.dart';
import 'package:kubedesk_desktop/features/session/remote_keyboard.dart';

import '_harness.dart';

const _a = 0x00070004; // USB HID usage of the A key
const _enter = 0x00070028;
const _shiftLeft = 0x000700e1;

KeyEvent _down(
  PhysicalKeyboardKey p,
  LogicalKeyboardKey l, {
  String? character,
  bool repeat = false,
}) => repeat
    ? KeyRepeatEvent(
        physicalKey: p,
        logicalKey: l,
        character: character,
        timeStamp: Duration.zero,
      )
    : KeyDownEvent(
        physicalKey: p,
        logicalKey: l,
        character: character,
        timeStamp: Duration.zero,
      );

KeyEvent _up(PhysicalKeyboardKey p, LogicalKeyboardKey l) =>
    KeyUpEvent(physicalKey: p, logicalKey: l, timeStamp: Duration.zero);

KeyEvent keyADown({bool repeat = false}) => _down(
  PhysicalKeyboardKey.keyA,
  LogicalKeyboardKey.keyA,
  character: 'a',
  repeat: repeat,
);
KeyEvent keyAUp() => _up(PhysicalKeyboardKey.keyA, LogicalKeyboardKey.keyA);

RemoteKeyboard make(
  FakeRemoteSession s, {
  Modifiers mods = const Modifiers(),
  bool ime = false,
  TargetPlatform platform = TargetPlatform.windows,
}) => RemoteKeyboard(session: s, modifiers: () => mods, platform: platform)..imeAttached = ime;

void _windowsEditingValue(
  TestTextInput input,
  String text, {
  TextRange composing = TextRange.empty,
}) => input.updateEditingValue(
  TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
    composing: composing,
  ),
);

void main() {
  const window = Duration(milliseconds: 40);

  group('without an input method', () {
    testWidgets('a plain key is sent as a key press and release', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      final k = make(s);
      expect(k.handleKeyEvent(keyADown()), KeyEventResult.handled);
      expect(k.handleKeyEvent(keyAUp()), KeyEventResult.handled);
      expect(s.log, ['key $_a down', 'key $_a up']);
    });

    testWidgets('translate mode also passes the character', (tester) async {
      final s = FakeRemoteSession();
      await s.setKeyboardMode(KeyboardMode.translate);
      s.log.clear();
      final k = make(s);
      k.handleKeyEvent(keyADown());
      expect(s.log, ['key $_a down char=a']);
    });

    testWidgets('key repeat sends another press', (tester) async {
      final s = FakeRemoteSession();
      final k = make(s);
      k.handleKeyEvent(keyADown());
      k.handleKeyEvent(keyADown(repeat: true));
      k.handleKeyEvent(keyADown(repeat: true));
      k.handleKeyEvent(keyAUp());
      expect(s.log, [
        'key $_a down',
        'key $_a down',
        'key $_a down',
        'key $_a up',
      ]);
    });

    testWidgets(
      'non-printable keys carry no character even in translate mode',
      (tester) async {
        final s = FakeRemoteSession();
        await s.setKeyboardMode(KeyboardMode.translate);
        s.log.clear();
        final k = make(s);
        k.handleKeyEvent(
          _down(
            PhysicalKeyboardKey.enter,
            LogicalKeyboardKey.enter,
            character: '\r',
          ),
        );
        expect(s.log, ['key $_enter down']);
      },
    );

    testWidgets('modifier keys are sent like any other key', (tester) async {
      final s = FakeRemoteSession();
      final k = make(s);
      expect(
        k.handleKeyEvent(
          _down(PhysicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftLeft),
        ),
        KeyEventResult.handled,
      );
      expect(s.log, ['key $_shiftLeft down']);
    });

    testWidgets('Ctrl+C goes to the remote side without a character', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      await s.setKeyboardMode(KeyboardMode.translate);
      s.log.clear();
      final k = make(s, mods: const Modifiers(ctrl: true));
      final r = k.handleKeyEvent(
        _down(
          PhysicalKeyboardKey.keyC,
          LogicalKeyboardKey.keyC,
          character: '\x03',
        ),
      );
      expect(r, KeyEventResult.handled);
      expect(s.log, ['key ${PhysicalKeyboardKey.keyC.usbHidUsage} down']);
    });

    testWidgets('local shortcuts are left alone', (tester) async {
      final s = FakeRemoteSession();
      final k = make(
        s,
        mods: const Modifiers(meta: true),
        platform: TargetPlatform.macOS,
      );
      final r = k.handleKeyEvent(
        _down(
          PhysicalKeyboardKey.keyW,
          LogicalKeyboardKey.keyW,
          character: 'w',
        ),
      );
      expect(r, KeyEventResult.ignored);
      expect(s.log, isEmpty);
    });

    testWidgets('a release without a press is ignored', (tester) async {
      final s = FakeRemoteSession();
      final k = make(s);
      expect(k.handleKeyEvent(keyAUp()), KeyEventResult.ignored);
      expect(s.log, isEmpty);
    });
  });

  group('with an input method attached', () {
    testWidgets(
      'a plain key is held back, then sent when no composition starts',
      (tester) async {
        final s = FakeRemoteSession();
        final k = make(s, ime: true);
        expect(k.handleKeyEvent(keyADown()), KeyEventResult.ignored);
        expect(s.log, isEmpty);
        await tester.pump(window);
        expect(s.log, ['key $_a down']);
        expect(k.handleKeyEvent(keyAUp()), KeyEventResult.handled);
        expect(s.log, ['key $_a down', 'key $_a up']);
      },
    );

    testWidgets('releasing a held-back key sends press and release together', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      final k = make(s, ime: true);
      k.handleKeyEvent(keyADown());
      expect(k.handleKeyEvent(keyAUp()), KeyEventResult.handled);
      expect(s.log, ['key $_a down', 'key $_a up']);
      await tester.pump(window);
      expect(s.log.length, 2);
    });

    testWidgets('a composition that starts inside the window claims the key', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      final k = make(s, ime: true);
      k.handleKeyEvent(keyADown());
      k.onComposingChanged(true);
      await tester.pump(window);
      expect(s.log, isEmpty);
      expect(k.handleKeyEvent(keyAUp()), KeyEventResult.ignored);
      k.onComposingChanged(false);
      k.onCommitted('你');
      expect(s.log, ['text 你']);
    });

    testWidgets(
      'text inserted by the platform for the held-back key is dropped',
      (tester) async {
        final s = FakeRemoteSession();
        final k = make(s, ime: true);
        k.handleKeyEvent(keyADown());
        k.onCommitted('a');
        expect(s.log, ['key $_a down']);
        await tester.pump(window);
        expect(s.log, ['key $_a down']);
      },
    );

    testWidgets(
      'text echoed after the key was sent is dropped; other text is sent',
      (tester) async {
        final s = FakeRemoteSession();
        final k = make(s, ime: true);
        k.handleKeyEvent(keyADown());
        await tester.pump(window);
        s.log.clear();
        k.onCommitted('a');
        expect(s.log, isEmpty);
        k.onCommitted('你好');
        expect(s.log, ['text 你好']);
      },
    );

    testWidgets('while composing, navigation keys belong to the input method', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      final k = make(s, ime: true);
      k.onComposingChanged(true);
      final r = k.handleKeyEvent(
        _down(
          PhysicalKeyboardKey.enter,
          LogicalKeyboardKey.enter,
          character: '\r',
        ),
      );
      expect(r, KeyEventResult.ignored);
      expect(
        k.handleKeyEvent(
          _up(PhysicalKeyboardKey.enter, LogicalKeyboardKey.enter),
        ),
        KeyEventResult.ignored,
      );
      expect(s.log, isEmpty);
      // Modifiers still reach the remote side.
      k.handleKeyEvent(
        _down(PhysicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftLeft),
      );
      expect(s.log, ['key $_shiftLeft down']);
    });

    testWidgets('Ctrl+key is not deferred', (tester) async {
      final s = FakeRemoteSession();
      final k = make(s, ime: true, mods: const Modifiers(ctrl: true));
      expect(
        k.handleKeyEvent(
          _down(
            PhysicalKeyboardKey.keyV,
            LogicalKeyboardKey.keyV,
            character: 'v',
          ),
        ),
        KeyEventResult.handled,
      );
      expect(s.log, ['key ${PhysicalKeyboardKey.keyV.usbHidUsage} down']);
    });

    testWidgets(
      'AltGr characters on Windows are treated as text, not as a command',
      (tester) async {
        final s = FakeRemoteSession();
        final k = make(
          s,
          ime: true,
          mods: const Modifiers(ctrl: true, alt: true),
        );
        final r = k.handleKeyEvent(
          _down(
            PhysicalKeyboardKey.keyQ,
            LogicalKeyboardKey.keyQ,
            character: '@',
          ),
        );
        expect(r, KeyEventResult.ignored);
        expect(s.log, isEmpty);
        await tester.pump(window);
        expect(s.log, ['key ${PhysicalKeyboardKey.keyQ.usbHidUsage} down']);
      },
    );
  });

  group('Windows text input channel', () {
    testWidgets('commit is delivered once, after the native composition ends', (tester) async {
      final session = FakeRemoteSession();
      final keyboard = make(session);
      final bridge = ImeBridge(keyboard: keyboard)..attach(viewId: 7);
      addTearDown(bridge.detach);
      final input = tester.testTextInput;
      expect(input.setClientArgs?['viewId'], 7);
      expect(input.setClientArgs?['enableDeltaModel'], isFalse);
      expect(input.isVisible, isTrue);

      keyboard.handleKeyEvent(keyADown());
      // ComposeBegin, then a preedit update and the GCS_RESULTSTR update.
      _windowsEditingValue(input, '', composing: const TextRange.collapsed(0));
      expect(keyboard.composing, isTrue);
      expect(keyboard.handleKeyEvent(keyAUp()), KeyEventResult.ignored);
      _windowsEditingValue(input, 'nihao', composing: const TextRange(start: 0, end: 5));
      _windowsEditingValue(input, '你好', composing: const TextRange(start: 0, end: 2));
      await tester.pump(window);
      expect(session.log, isEmpty);

      // ComposeCommit updates the native model silently. ComposeEnd sends it.
      _windowsEditingValue(input, '你好');
      _windowsEditingValue(input, '你好');
      expect(keyboard.composing, isFalse);
      expect(session.log, ['text 你好']);
    });

    testWidgets('committed prefixes survive continued and canceled composition', (tester) async {
      final session = FakeRemoteSession();
      final bridge = ImeBridge(keyboard: make(session))..attach(viewId: 7);
      addTearDown(bridge.detach);
      final input = tester.testTextInput;

      _windowsEditingValue(input, '', composing: const TextRange.collapsed(0));
      _windowsEditingValue(input, '你', composing: const TextRange(start: 0, end: 1));
      // A result and a new preedit can arrive in the same WM_IME_COMPOSITION.
      _windowsEditingValue(input, '你h', composing: const TextRange(start: 1, end: 2));
      expect(session.log, ['text 你']);
      // Cancel removes the active preedit and leaves the committed prefix.
      _windowsEditingValue(input, '你', composing: const TextRange.collapsed(1));
      _windowsEditingValue(input, '你');
      expect(session.log, ['text 你']);
    });

    testWidgets('direct English insertion echoes keys, but a composed match is text', (
      tester,
    ) async {
      final session = FakeRemoteSession();
      final keyboard = make(session);
      final bridge = ImeBridge(keyboard: keyboard)..attach(viewId: 7);
      addTearDown(bridge.detach);
      final input = tester.testTextInput;
      final b = PhysicalKeyboardKey.keyB.usbHidUsage;

      keyboard.handleKeyEvent(keyADown());
      _windowsEditingValue(input, 'a');
      keyboard.handleKeyEvent(keyAUp());
      // The next WM_CHAR arrives after the keyboard decision has elapsed.
      keyboard.handleKeyEvent(
        _down(PhysicalKeyboardKey.keyB, LogicalKeyboardKey.keyB, character: 'b'),
      );
      await tester.pump(window);
      _windowsEditingValue(input, 'ab');
      keyboard.handleKeyEvent(_up(PhysicalKeyboardKey.keyB, LogicalKeyboardKey.keyB));
      final keys = ['key $_a down', 'key $_a up', 'key $b down', 'key $b up'];
      expect(session.log, keys);

      _windowsEditingValue(input, 'ab', composing: const TextRange.collapsed(2));
      _windowsEditingValue(input, 'aba', composing: const TextRange(start: 2, end: 3));
      _windowsEditingValue(input, 'aba');
      expect(session.log, [...keys, 'text a']);
    });
  });

  group('releaseAll', () {
    testWidgets('releases through the session and forgets held-back keys', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      final k = make(s, ime: true);
      k.handleKeyEvent(keyADown());
      k.releaseAll();
      await tester.pump(window);
      expect(s.log, ['releaseAll']);
    });

    testWidgets('a key released after releaseAll is not reported twice', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      final k = make(s);
      k.handleKeyEvent(keyADown());
      k.releaseAll();
      expect(k.handleKeyEvent(keyAUp()), KeyEventResult.ignored);
      expect(s.log, ['key $_a down', 'releaseAll']);
    });
  });
}
