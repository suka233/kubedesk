import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/hid_keys.dart';
import 'package:kubedesk_mobile/features/session/modifier_state.dart';
import 'package:kubedesk_mobile/features/session/remote_keys.dart';

MockRemoteSession newSession({KeyboardMode mode = KeyboardMode.mapped}) => MockRemoteSession(
  options: const MockOptions.test(),
  sessionId: 's1',
  peerId: 'office-pc',
  peerName: 'Office PC',
  keyboardMode: mode,
);

String hex(int usage) => '0x${usage.toRadixString(16)}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Hid', () {
    test('maps characters to US layout keys regardless of case', () {
      expect(Hid.forCharacter('a'), PhysicalKeyboardKey.keyA.usbHidUsage);
      expect(Hid.forCharacter('C'), PhysicalKeyboardKey.keyC.usbHidUsage);
      expect(Hid.forCharacter('1'), PhysicalKeyboardKey.digit1.usbHidUsage);
      expect(Hid.forCharacter('0'), PhysicalKeyboardKey.digit0.usbHidUsage);
      expect(Hid.forCharacter(' '), PhysicalKeyboardKey.space.usbHidUsage);
      expect(Hid.forCharacter('/'), PhysicalKeyboardKey.slash.usbHidUsage);
      expect(Hid.forCharacter('!'), isNull);
      expect(Hid.forCharacter('你'), isNull);
      expect(Hid.forCharacter('ab'), isNull);
    });

    test('has twelve function keys in order', () {
      expect(Hid.functionKeys, hasLength(12));
      expect(Hid.functionKeys.first, PhysicalKeyboardKey.f1.usbHidUsage);
      expect(Hid.functionKeys.last, PhysicalKeyboardKey.f12.usbHidUsage);
    });
  });

  group('sticky modifiers', () {
    test('a tap latches for one key; the key releases it', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      keys.modifiers.toggle(Modifier.ctrl);
      expect(keys.modifiers.of(Modifier.ctrl), ModifierLatch.once);
      expect(s.debugKeysDown, {Hid.ctrl});
      keys.type('c');
      expect(s.debugInputLog.where((l) => l.startsWith('key')).toList(), [
        'key ${hex(Hid.ctrl)} down',
        'key ${hex(Hid.forCharacter('c')!)} down',
        'key ${hex(Hid.forCharacter('c')!)} up',
        'key ${hex(Hid.ctrl)} up',
      ]);
      expect(keys.modifiers.any, isFalse);
      expect(s.debugKeysDown, isEmpty);
    });

    test('a long press holds the modifier over several keys until it is tapped again', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      keys.modifiers.lock(Modifier.alt);
      expect(keys.modifiers.of(Modifier.alt), ModifierLatch.locked);
      keys
        ..tap(Hid.tab)
        ..tap(Hid.tab);
      expect(s.debugKeysDown, {Hid.alt});
      keys.modifiers.toggle(Modifier.alt);
      expect(s.debugKeysDown, isEmpty);
      expect(keys.modifiers.of(Modifier.alt), ModifierLatch.off);
    });

    test('several modifiers combine', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      keys.modifiers
        ..toggle(Modifier.ctrl)
        ..toggle(Modifier.shift);
      keys.tap(Hid.escape);
      expect(s.debugKeysDown, isEmpty);
      final log = s.debugInputLog.where((l) => l.startsWith('key')).toList();
      expect(log.first, 'key ${hex(Hid.ctrl)} down');
      expect(log, contains('key ${hex(Hid.escape)} down'));
    });

    test('plain text is sent as text, text with a modifier as keys', () {
      final s = newSession();
      final keys = RemoteKeys(s)..type('hello 你好');
      expect(s.debugInputLog, ['text hello 你好']);
      keys.modifiers.toggle(Modifier.ctrl);
      keys.type('!');
      // No US key for it: falls back to text and still ends the one-shot.
      expect(s.debugInputLog.any((l) => l == 'text !'), isTrue);
      expect(keys.modifiers.any, isFalse);
    });

    test('translate mode passes the character along', () {
      final s = newSession(mode: KeyboardMode.translate);
      RemoteKeys(s).tap(Hid.forCharacter('a')!, character: 'a');
      expect(s.debugInputLog.first, endsWith("down 'a'"));
    });

    test('releaseAll lets go of modifiers and held keys', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      keys.modifiers.lock(Modifier.meta);
      keys.down(Hid.arrowLeft);
      keys.releaseAll();
      expect(s.debugKeysDown, isEmpty);
      expect(keys.modifiers.any, isFalse);
      expect(s.debugInputLog.last, 'release-all');
    });
  });

  group('hardware keyboard', () {
    KeyDownEvent down(PhysicalKeyboardKey p, LogicalKeyboardKey l, [String? ch]) => KeyDownEvent(
      physicalKey: p,
      logicalKey: l,
      character: ch,
      timeStamp: Duration.zero,
    );
    KeyUpEvent up(PhysicalKeyboardKey p, LogicalKeyboardKey l) =>
        KeyUpEvent(physicalKey: p, logicalKey: l, timeStamp: Duration.zero);

    test('non-printable keys go through as keys', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      expect(
        keys.onHardwareKey(
          down(PhysicalKeyboardKey.escape, LogicalKeyboardKey.escape),
          imeAttached: true,
        ),
        KeyEventResult.handled,
      );
      expect(
        keys.onHardwareKey(
          up(PhysicalKeyboardKey.escape, LogicalKeyboardKey.escape),
          imeAttached: true,
        ),
        KeyEventResult.handled,
      );
      expect(s.debugInputLog, ['key ${hex(Hid.escape)} down', 'key ${hex(Hid.escape)} up']);
    });

    test('printable keys are left to the input method while it is attached', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      final a = down(PhysicalKeyboardKey.keyA, LogicalKeyboardKey.keyA, 'a');
      expect(keys.onHardwareKey(a, imeAttached: true), KeyEventResult.ignored);
      expect(s.debugInputLog, isEmpty);
      expect(keys.onHardwareKey(a, imeAttached: false), KeyEventResult.handled);
      expect(s.debugInputLog, hasLength(1));
    });

    test('events without a scan code fall back to the named key', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      // Key events injected by the system carry a platform-specific physical key.
      const injected = PhysicalKeyboardKey(0x1100000043);
      expect(
        keys.onHardwareKey(down(injected, LogicalKeyboardKey.backspace), imeAttached: true),
        KeyEventResult.handled,
      );
      expect(
        keys.onHardwareKey(up(injected, LogicalKeyboardKey.backspace), imeAttached: true),
        KeyEventResult.handled,
      );
      expect(s.debugInputLog, ['key ${hex(Hid.backspace)} down', 'key ${hex(Hid.backspace)} up']);
      // An unnamed key without a scan code is dropped rather than sent as nonsense.
      expect(
        keys.onHardwareKey(down(injected, LogicalKeyboardKey.audioVolumeUp), imeAttached: true),
        KeyEventResult.ignored,
      );
    });

    test('a key up without a matching down is not handled', () {
      final s = newSession();
      final keys = RemoteKeys(s);
      expect(
        keys.onHardwareKey(
          up(PhysicalKeyboardKey.keyA, LogicalKeyboardKey.keyA),
          imeAttached: false,
        ),
        KeyEventResult.ignored,
      );
      expect(s.debugInputLog, isEmpty);
    });
  });
}
