import 'package:flutter/foundation.dart';

import 'hid_keys.dart';

/// The modifier keys a phone cannot hold down while typing.
enum Modifier {
  ctrl,
  alt,
  shift,
  meta;

  int get usage => switch (this) {
    Modifier.ctrl => Hid.ctrl,
    Modifier.alt => Hid.alt,
    Modifier.shift => Hid.shift,
    Modifier.meta => Hid.meta,
  };
}

/// How a modifier is latched on the special-keys bar.
enum ModifierLatch {
  off,

  /// Held for the next key only.
  once,

  /// Held until it is tapped again.
  locked,
}

/// Sticky modifier keys for the on-screen keyboard.
///
/// A latched modifier is pressed on the remote side right away (so the next
/// mouse click, too, sees it) and released after the next ordinary key, or
/// when it is switched off.
class ModifierState extends ChangeNotifier {
  ModifierState({required this.press, required this.release});

  /// Sends the key-down / key-up of a modifier to the remote side.
  final void Function(int usage) press;
  final void Function(int usage) release;

  final Map<Modifier, ModifierLatch> _latch = {
    for (final k in Modifier.values) k: ModifierLatch.off,
  };

  ModifierLatch of(Modifier key) => _latch[key]!;

  bool isOn(Modifier key) => _latch[key] != ModifierLatch.off;

  /// Any modifier held.
  bool get any => _latch.values.any((l) => l != ModifierLatch.off);

  /// Whether typed characters have to be sent as key presses so that the
  /// remote side combines them with the held modifiers (Shift alone changes
  /// case, which the text already carries, but it is sent as a key too so the
  /// combination stays consistent).
  bool get needsKeys => any;

  /// Tap: off -> once -> off.
  void toggle(Modifier key) {
    switch (of(key)) {
      case ModifierLatch.off:
        _set(key, ModifierLatch.once);
      case ModifierLatch.once || ModifierLatch.locked:
        _set(key, ModifierLatch.off);
    }
  }

  /// Long press or double tap: off/once -> locked, locked -> off.
  void lock(Modifier key) {
    _set(key, of(key) == ModifierLatch.locked ? ModifierLatch.off : ModifierLatch.locked);
  }

  /// Called after an ordinary key was sent: one-shot modifiers are released.
  void keyUsed() {
    for (final k in Modifier.values) {
      if (of(k) == ModifierLatch.once) _set(k, ModifierLatch.off);
    }
  }

  /// Releases every modifier (session end, focus loss, view-only).
  void clear() {
    for (final k in Modifier.values) {
      if (isOn(k)) _set(k, ModifierLatch.off);
    }
  }

  void _set(Modifier key, ModifierLatch next) {
    final was = of(key);
    if (was == next) return;
    _latch[key] = next;
    if (was == ModifierLatch.off) press(key.usage);
    if (next == ModifierLatch.off) release(key.usage);
    notifyListeners();
  }
}
