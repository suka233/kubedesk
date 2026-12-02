import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/input_rules.dart';

KeyEvent down(
  PhysicalKeyboardKey physical,
  LogicalKeyboardKey logical, [
  String? character,
]) => KeyDownEvent(
  physicalKey: physical,
  logicalKey: logical,
  character: character,
  timeStamp: Duration.zero,
);

void main() {
  group('isLocalShortcut', () {
    final w = down(PhysicalKeyboardKey.keyW, LogicalKeyboardKey.keyW, 'w');
    final digit3 = down(
      PhysicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit3,
      '3',
    );
    final tab = down(PhysicalKeyboardKey.tab, LogicalKeyboardKey.tab);
    final c = down(PhysicalKeyboardKey.keyC, LogicalKeyboardKey.keyC, 'c');

    test('macOS: Command+W, Command+1..9, Command+Tab stay local', () {
      const cmd = Modifiers(meta: true);
      for (final e in [w, digit3, tab]) {
        expect(
          isLocalShortcut(e, platform: TargetPlatform.macOS, modifiers: cmd),
          isTrue,
        );
      }
      expect(
        isLocalShortcut(
          down(PhysicalKeyboardKey.keyQ, LogicalKeyboardKey.keyQ),
          platform: TargetPlatform.macOS,
          modifiers: cmd,
        ),
        isTrue,
      );
    });

    test(
      'macOS: other Command shortcuts and plain keys go to the remote side',
      () {
        expect(
          isLocalShortcut(
            c,
            platform: TargetPlatform.macOS,
            modifiers: const Modifiers(meta: true),
          ),
          isFalse,
        );
        expect(
          isLocalShortcut(
            w,
            platform: TargetPlatform.macOS,
            modifiers: const Modifiers(),
          ),
          isFalse,
        );
        expect(
          isLocalShortcut(
            w,
            platform: TargetPlatform.macOS,
            modifiers: const Modifiers(ctrl: true),
          ),
          isFalse,
        );
      },
    );

    test(
      'Windows: Ctrl+Shift+W and Ctrl+Shift+1..9 stay local, Ctrl+W goes remote',
      () {
        const both = Modifiers(ctrl: true, shift: true);
        expect(
          isLocalShortcut(w, platform: TargetPlatform.windows, modifiers: both),
          isTrue,
        );
        expect(
          isLocalShortcut(
            digit3,
            platform: TargetPlatform.windows,
            modifiers: both,
          ),
          isTrue,
        );
        expect(
          isLocalShortcut(
            tab,
            platform: TargetPlatform.windows,
            modifiers: both,
          ),
          isTrue,
        );
        expect(
          isLocalShortcut(
            w,
            platform: TargetPlatform.windows,
            modifiers: const Modifiers(ctrl: true),
          ),
          isFalse,
        );
        expect(
          isLocalShortcut(
            digit3,
            platform: TargetPlatform.windows,
            modifiers: const Modifiers(shift: true),
          ),
          isFalse,
        );
        // The Command key does not mean anything special on Windows.
        expect(
          isLocalShortcut(
            w,
            platform: TargetPlatform.windows,
            modifiers: const Modifiers(meta: true),
          ),
          isFalse,
        );
      },
    );

    test('Ctrl+Alt+Shift+T (focus the toolbar) is local everywhere', () {
      final t = down(PhysicalKeyboardKey.keyT, LogicalKeyboardKey.keyT, 't');
      const m = Modifiers(ctrl: true, alt: true, shift: true);
      expect(
        isLocalShortcut(t, platform: TargetPlatform.windows, modifiers: m),
        isTrue,
      );
      expect(
        isLocalShortcut(t, platform: TargetPlatform.macOS, modifiers: m),
        isTrue,
      );
      expect(
        isLocalShortcut(
          t,
          platform: TargetPlatform.windows,
          modifiers: const Modifiers(ctrl: true, alt: true),
        ),
        isFalse,
      );
    });
  });

  group('isPrintableCharacter', () {
    test(
      'accepts letters, digits, space and CJK; rejects control characters',
      () {
        for (final c in ['a', 'Z', '7', ' ', '你', '!', 'é']) {
          expect(isPrintableCharacter(c), isTrue, reason: c);
        }
        for (final c in [null, '', '\r', '\n', '\t', '\b', '\x1b', '\x7f']) {
          expect(isPrintableCharacter(c), isFalse, reason: '$c');
        }
      },
    );
  });

  group('isModifierLogicalKey', () {
    test('covers shift, control, alt, meta and lock keys', () {
      expect(isModifierLogicalKey(LogicalKeyboardKey.shiftLeft), isTrue);
      expect(isModifierLogicalKey(LogicalKeyboardKey.metaRight), isTrue);
      expect(isModifierLogicalKey(LogicalKeyboardKey.capsLock), isTrue);
      expect(isModifierLogicalKey(LogicalKeyboardKey.keyA), isFalse);
      expect(isModifierLogicalKey(LogicalKeyboardKey.enter), isFalse);
    });
  });

  group('planKey', () {
    KeyAction plan({
      bool isLocal = false,
      bool isModifier = false,
      bool printable = true,
      bool command = false,
      bool composing = false,
      bool ime = true,
      bool repeat = false,
      bool sent = false,
    }) => planKey(
      isLocal: isLocal,
      isModifier: isModifier,
      printable: printable,
      commandModifier: command,
      composing: composing,
      imeAttached: ime,
      isRepeat: repeat,
      alreadySent: sent,
    );

    test('local shortcuts are never sent, even while composing', () {
      expect(plan(isLocal: true), KeyAction.local);
      expect(plan(isLocal: true, composing: true), KeyAction.local);
    });

    test('modifier keys are always sent', () {
      expect(plan(isModifier: true, printable: false), KeyAction.sendNow);
      expect(
        plan(isModifier: true, printable: false, composing: true),
        KeyAction.sendNow,
      );
    });

    test('while composing every other key belongs to the input method', () {
      expect(plan(composing: true), KeyAction.imeOwned);
      expect(plan(composing: true, printable: false), KeyAction.imeOwned);
      expect(plan(composing: true, command: true), KeyAction.imeOwned);
    });

    test(
      'non-printable keys and command combinations are sent immediately',
      () {
        expect(plan(printable: false), KeyAction.sendNow);
        expect(plan(command: true), KeyAction.sendNow);
      },
    );

    test(
      'a plain printable key waits for the input method only when one is attached',
      () {
        expect(plan(), KeyAction.deferToIme);
        expect(plan(ime: false), KeyAction.sendNow);
      },
    );

    test('repeats of a key that was already sent are sent again', () {
      expect(plan(repeat: true, sent: true), KeyAction.sendNow);
      expect(plan(repeat: true, sent: false), KeyAction.deferToIme);
    });
  });

  group('shouldSendCommittedText', () {
    test('drops text that repeats a key that was already sent', () {
      expect(shouldSendCommittedText('a', const ['a']), isFalse);
      expect(shouldSendCommittedText('你', const ['a']), isTrue);
      expect(shouldSendCommittedText('', const []), isFalse);
      expect(shouldSendCommittedText('ab', const ['a', 'b']), isTrue);
    });
  });
}
