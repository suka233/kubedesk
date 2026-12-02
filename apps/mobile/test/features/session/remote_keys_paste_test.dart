import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/hid_keys.dart';
import 'package:kubedesk_mobile/features/session/modifier_state.dart';
import 'package:kubedesk_mobile/features/session/remote_keys.dart';

MockRemoteSession _session() => MockRemoteSession(
  options: const MockOptions.test(platform: DevicePlatform.android),
  sessionId: 's1',
  peerId: 'office-pc',
  peerName: 'Office PC',
);

String _hex(int usage) => '0x${usage.toRadixString(16)}';

List<String> _keysSent(MockRemoteSession s) =>
    s.debugInputLog.where((l) => l.startsWith('key') || l.startsWith('text')).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final v = Hid.keyV;

  group('paste shortcut from the special keys', () {
    test('Ctrl and V wait for the hook, and go out after it', () async {
      final s = _session();
      final gate = Completer<void>();
      var hooks = 0;
      final keys = RemoteKeys(
        s,
        beforePaste: () {
          hooks++;
          return gate.future;
        },
      );
      keys.modifiers.toggle(Modifier.ctrl);
      keys.type('v');
      // Ctrl is down on the other side; the V waits for the clipboard.
      expect(hooks, 1);
      expect(_keysSent(s), ['key ${_hex(Hid.ctrl)} down']);
      gate.complete();
      await pumpEventQueue();
      expect(_keysSent(s), [
        'key ${_hex(Hid.ctrl)} down',
        'key ${_hex(v)} down',
        'key ${_hex(v)} up',
        'key ${_hex(Hid.ctrl)} up',
      ]);
      expect(s.debugKeysDown, isEmpty);
    });

    test('the Command key counts too, Shift on top of it as well', () async {
      final s = _session();
      var hooks = 0;
      final keys = RemoteKeys(
        s,
        beforePaste: () async {
          hooks++;
        },
      );
      keys.modifiers.toggle(Modifier.meta);
      keys.type('v');
      await pumpEventQueue();
      expect(hooks, 1);
      keys.modifiers
        ..toggle(Modifier.ctrl)
        ..toggle(Modifier.shift);
      keys.type('V');
      await pumpEventQueue();
      expect(hooks, 2);
    });

    test('what is typed while it waits keeps its place', () async {
      final s = _session();
      final gate = Completer<void>();
      final keys = RemoteKeys(s, beforePaste: () => gate.future);
      keys.modifiers.lock(Modifier.ctrl);
      keys
        ..type('v')
        ..type('a');
      expect(_keysSent(s), ['key ${_hex(Hid.ctrl)} down']);
      gate.complete();
      await pumpEventQueue();
      final log = _keysSent(s);
      expect(
        log.indexOf('key ${_hex(v)} down'),
        lessThan(log.indexOf('key ${_hex(Hid.forCharacter('a')!)} down')),
      );
      expect(log.where((l) => l == 'key ${_hex(v)} down'), hasLength(1));
    });

    test('a modifier let go while it waits is released after the V', () async {
      final s = _session();
      final gate = Completer<void>();
      final keys = RemoteKeys(s, beforePaste: () => gate.future);
      keys.modifiers.lock(Modifier.ctrl);
      keys.type('v');
      keys.modifiers.toggle(Modifier.ctrl);
      gate.complete();
      await pumpEventQueue();
      expect(_keysSent(s).first, 'key ${_hex(Hid.ctrl)} down');
      expect(_keysSent(s).last, 'key ${_hex(Hid.ctrl)} up');
      expect(_keysSent(s), contains('key ${_hex(v)} down'));
      expect(s.debugKeysDown, isEmpty);
    });

    test('a hook that fails or is slow does not hold the paste back for good', () async {
      final s = _session();
      final keys = RemoteKeys(s, beforePaste: () => Future<void>.error(StateError('no')));
      keys.modifiers.toggle(Modifier.ctrl);
      keys.type('v');
      await pumpEventQueue();
      expect(_keysSent(s), contains('key ${_hex(v)} down'));
    });

    test('other keys and V alone go out at once', () {
      final s = _session();
      var hooks = 0;
      final keys = RemoteKeys(
        s,
        beforePaste: () async {
          hooks++;
        },
      );
      keys.type('v');
      expect(s.debugInputLog, ['text v']);
      keys.modifiers.toggle(Modifier.ctrl);
      keys.type('c');
      expect(_keysSent(s), contains('key ${_hex(Hid.forCharacter('c')!)} up'));
      keys.modifiers.toggle(Modifier.alt);
      keys.type('v');
      expect(hooks, 0);
    });

    test('without a hook nothing waits', () {
      final s = _session();
      final keys = RemoteKeys(s);
      keys.modifiers.toggle(Modifier.ctrl);
      keys.type('v');
      expect(_keysSent(s), hasLength(4));
    });

    test('letting go of everything drops a paste that was waiting', () async {
      final s = _session();
      final gate = Completer<void>();
      final keys = RemoteKeys(s, beforePaste: () => gate.future);
      keys.modifiers.toggle(Modifier.ctrl);
      keys.type('v');
      keys.releaseAll();
      gate.complete();
      await pumpEventQueue();
      expect(_keysSent(s), isNot(contains('key ${_hex(v)} down')));
      expect(s.debugKeysDown, isEmpty);
    });
  });

  group('paste shortcut from a hardware keyboard', () {
    KeyDownEvent down(PhysicalKeyboardKey p, LogicalKeyboardKey l, [String? ch]) =>
        KeyDownEvent(physicalKey: p, logicalKey: l, character: ch, timeStamp: Duration.zero);
    KeyRepeatEvent repeat(PhysicalKeyboardKey p, LogicalKeyboardKey l, [String? ch]) =>
        KeyRepeatEvent(physicalKey: p, logicalKey: l, character: ch, timeStamp: Duration.zero);
    KeyUpEvent up(PhysicalKeyboardKey p, LogicalKeyboardKey l) =>
        KeyUpEvent(physicalKey: p, logicalKey: l, timeStamp: Duration.zero);

    test('Ctrl+V waits for the hook; the key-up keeps its order', () async {
      final s = _session();
      final gate = Completer<void>();
      var hooks = 0;
      final keys = RemoteKeys(
        s,
        beforePaste: () {
          hooks++;
          return gate.future;
        },
      );
      final ctrl = down(PhysicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlLeft);
      HardwareKeyboard.instance.handleKeyEvent(ctrl);
      expect(keys.onHardwareKey(ctrl, imeAttached: false), KeyEventResult.handled);
      final vDown = down(PhysicalKeyboardKey.keyV, LogicalKeyboardKey.keyV, 'v');
      HardwareKeyboard.instance.handleKeyEvent(vDown);
      expect(keys.onHardwareKey(vDown, imeAttached: false), KeyEventResult.handled);
      final vUp = up(PhysicalKeyboardKey.keyV, LogicalKeyboardKey.keyV);
      HardwareKeyboard.instance.handleKeyEvent(vUp);
      expect(keys.onHardwareKey(vUp, imeAttached: false), KeyEventResult.handled);
      final ctrlUp = up(PhysicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlLeft);
      HardwareKeyboard.instance.handleKeyEvent(ctrlUp);
      expect(keys.onHardwareKey(ctrlUp, imeAttached: false), KeyEventResult.handled);

      expect(hooks, 1);
      expect(_keysSent(s), ['key ${_hex(Hid.ctrl)} down']);
      gate.complete();
      await pumpEventQueue();
      expect(_keysSent(s), [
        'key ${_hex(Hid.ctrl)} down',
        'key ${_hex(v)} down',
        'key ${_hex(v)} up',
        'key ${_hex(Hid.ctrl)} up',
      ]);
    });

    test('holding V does not ask again with every repeat', () async {
      final s = _session();
      var hooks = 0;
      final keys = RemoteKeys(
        s,
        beforePaste: () async {
          hooks++;
        },
      );
      final ctrl = down(PhysicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlLeft);
      HardwareKeyboard.instance.handleKeyEvent(ctrl);
      keys.onHardwareKey(ctrl, imeAttached: false);
      final vDown = down(PhysicalKeyboardKey.keyV, LogicalKeyboardKey.keyV, 'v');
      HardwareKeyboard.instance.handleKeyEvent(vDown);
      keys.onHardwareKey(vDown, imeAttached: false);
      for (var i = 0; i < 3; i++) {
        keys.onHardwareKey(
          repeat(PhysicalKeyboardKey.keyV, LogicalKeyboardKey.keyV, 'v'),
          imeAttached: false,
        );
      }
      await pumpEventQueue();
      expect(hooks, 1);
      for (final e in [
        up(PhysicalKeyboardKey.keyV, LogicalKeyboardKey.keyV),
        up(PhysicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlLeft),
      ]) {
        HardwareKeyboard.instance.handleKeyEvent(e);
      }
    });

    test('V without Ctrl or Command goes out at once', () {
      final s = _session();
      var hooks = 0;
      final keys = RemoteKeys(
        s,
        beforePaste: () async {
          hooks++;
        },
      );
      keys.onHardwareKey(
        down(PhysicalKeyboardKey.keyV, LogicalKeyboardKey.keyV, 'v'),
        imeAttached: false,
      );
      expect(hooks, 0);
      expect(_keysSent(s), hasLength(1));
    });
  });
}
