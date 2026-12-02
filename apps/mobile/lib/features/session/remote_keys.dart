import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:kd_bridge/kd_bridge.dart';

import 'hid_keys.dart';
import 'modifier_state.dart';

/// Keyboard input of one session from the phone: key taps, held keys, text
/// from the input method and the sticky modifiers.
///
/// Characters are sent as text (`sendText`) so the input method's result
/// arrives unchanged; while a modifier is latched they are sent as key
/// presses instead, so that Ctrl+C, Alt+Tab and the like work.
class RemoteKeys {
  RemoteKeys(this.session, {this.beforePaste}) {
    modifiers = ModifierState(
      press: (usage) => _send(() => session.sendKey(usage, true)),
      release: (usage) => _send(() => session.sendKey(usage, false)),
    );
  }

  final RemoteSession session;
  late final ModifierState modifiers;

  /// Runs before a paste shortcut (Ctrl or Command with V) is sent, so that the
  /// other computer pastes what the phone has copied. The shortcut waits for it,
  /// and so does everything typed after it; it goes out whether this succeeds or not.
  final Future<void> Function()? beforePaste;

  final Set<int> _held = {};
  bool _disposed = false;

  /// What is still waiting for [beforePaste]. Null while keys go out at once.
  Future<void>? _gate;

  /// Bumped when everything is let go of; waiting keys are then dropped.
  int _epoch = 0;

  /// Sends [action] now, or after what is waiting for the paste hook, so that keys
  /// reach the other side in the order they were pressed. A [paste] waits for the hook.
  void _send(void Function() action, {bool paste = false}) {
    final pending = _gate;
    final hook = paste ? beforePaste : null;
    if (pending == null && hook == null) {
      action();
      return;
    }
    final epoch = _epoch;
    late final Future<void> next;
    next =
        (() async {
          if (pending != null) await pending;
          if (hook != null) {
            try {
              await hook();
            } on Object {
              // The shortcut is sent all the same.
            }
          }
          if (!_disposed && epoch == _epoch) action();
        })().whenComplete(() {
          if (identical(_gate, next)) _gate = null;
        });
    _gate = next;
  }

  bool _pastes(int usage) =>
      usage == Hid.keyV && (modifiers.isOn(Modifier.ctrl) || modifiers.isOn(Modifier.meta));

  /// Presses and releases [usage]; one-shot modifiers end afterwards.
  void tap(int usage, {String? character}) {
    _send(() {
      session
        ..sendKey(usage, true, character: _translated(character))
        ..sendKey(usage, false);
      modifiers.keyUsed();
    }, paste: _pastes(usage));
  }

  /// Key-down for a key that stays held until [up] (repeat buttons).
  void down(int usage) {
    _held.add(usage);
    _send(() => session.sendKey(usage, true));
  }

  void up(int usage) {
    if (_held.remove(usage)) _send(() => session.sendKey(usage, false));
    modifiers.keyUsed();
  }

  /// Text committed by the input method.
  void type(String text) {
    if (text.isEmpty) return;
    if (!modifiers.needsKeys) {
      _send(() => session.sendText(text));
      return;
    }
    // Held modifiers: send each character as a key where it has one on the
    // US layout; the rest (and non-Latin text) goes through as text.
    for (final rune in text.runes) {
      final ch = String.fromCharCode(rune);
      final usage = Hid.forCharacter(ch);
      if (usage != null) {
        tap(usage, character: ch);
      } else {
        _send(() {
          session.sendText(ch);
          modifiers.keyUsed();
        });
      }
    }
  }

  /// Enter, Tab and Backspace coming out of the input method's text.
  void typeSpecial(String character) {
    switch (character) {
      case '\n':
        tap(Hid.enter);
      case '\t':
        tap(Hid.tab);
    }
  }

  final Set<int> _hardware = {};

  /// A key of a connected hardware keyboard. Printable keys are left to the
  /// input method while one is attached (its text arrives through
  /// [RemoteTextInput]); everything else is sent as a key.
  KeyEventResult onHardwareKey(KeyEvent event, {required bool imeAttached}) {
    final usage = Hid.forEvent(event);
    if (usage == null) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      if (!_hardware.remove(usage)) return KeyEventResult.ignored;
      _send(() => session.sendKey(usage, false));
      return KeyEventResult.handled;
    }
    final ch = event.character;
    final printable =
        ch != null && ch.isNotEmpty && ch.codeUnitAt(0) >= 0x20 && ch.codeUnitAt(0) != 0x7f;
    final chord =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (printable && imeAttached && !chord) return KeyEventResult.ignored;
    _hardware.add(usage);
    final paste =
        event is KeyDownEvent &&
        usage == Hid.keyV &&
        (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed);
    _send(
      () => session.sendKey(usage, true, character: printable ? _translated(ch) : null),
      paste: paste,
    );
    return KeyEventResult.handled;
  }

  Future<void> ctrlAltDel() => session.sendCtrlAltDel();

  /// Lets go of everything held on the remote side.
  void releaseAll() {
    _epoch++;
    _held.clear();
    _hardware.clear();
    modifiers.clear();
    unawaited(session.releaseAllKeys());
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    releaseAll();
    modifiers.dispose();
  }

  String? _translated(String? character) =>
      session.keyboardMode == KeyboardMode.translate ? character : null;
}
