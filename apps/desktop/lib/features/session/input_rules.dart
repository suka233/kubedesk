import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../windowing/exit_fullscreen_key.dart';

/// Snapshot of the modifier keys that are held.
@immutable
class Modifiers {
  const Modifiers({
    this.ctrl = false,
    this.alt = false,
    this.meta = false,
    this.shift = false,
  });

  /// Reads the current state from the hardware keyboard.
  factory Modifiers.fromHardware() {
    final k = HardwareKeyboard.instance;
    return Modifiers(
      ctrl: k.isControlPressed,
      alt: k.isAltPressed,
      meta: k.isMetaPressed,
      shift: k.isShiftPressed,
    );
  }

  final bool ctrl;
  final bool alt;
  final bool meta;
  final bool shift;
}

/// What to do with one key event. See [planKey].
enum KeyAction {
  /// A shortcut of the application itself: do not send, let it bubble up.
  local,

  /// Send to the remote side now and mark the event handled.
  sendNow,

  /// A plain printable key: the local input method might want it, so let it
  /// through (event ignored) and decide shortly after whether it was a
  /// composition key or an ordinary key.
  deferToIme,

  /// The input method is composing: the key belongs to it. Do not send.
  imeOwned,
}

final _tabDigits = <PhysicalKeyboardKey>{
  PhysicalKeyboardKey.digit1,
  PhysicalKeyboardKey.digit2,
  PhysicalKeyboardKey.digit3,
  PhysicalKeyboardKey.digit4,
  PhysicalKeyboardKey.digit5,
  PhysicalKeyboardKey.digit6,
  PhysicalKeyboardKey.digit7,
  PhysicalKeyboardKey.digit8,
  PhysicalKeyboardKey.digit9,
};

bool supportsPointerLock(TargetPlatform platform) =>
    platform == TargetPlatform.windows || platform == TargetPlatform.macOS;

bool isPointerLockShortcut(KeyEvent event, TargetPlatform platform, Modifiers modifiers) =>
    supportsPointerLock(platform) &&
    event.physicalKey == PhysicalKeyboardKey.keyZ &&
    modifiers.ctrl &&
    modifiers.alt &&
    modifiers.shift &&
    !modifiers.meta;

/// Whether [event] is a shortcut of the application that must never be
/// forwarded to the remote side.
///
/// On macOS the shortcuts use the Command key (close/switch tab, quit, hide,
/// minimise, window switching); elsewhere they use Ctrl+Shift (close tab,
/// switch to tab 1..9, next tab). Ctrl+Alt+Shift+T moves focus to the session
/// toolbar on every platform, so the toolbar stays reachable from the keyboard
/// even though the picture captures Tab. The Esc that leaves full screen is
/// not forwarded either.
bool isLocalShortcut(
  KeyEvent event, {
  TargetPlatform? platform,
  Modifiers? modifiers,
}) {
  final m = modifiers ?? Modifiers.fromHardware();
  final p = platform ?? defaultTargetPlatform;
  final physical = event.physicalKey;
  final logical = event.logicalKey;

  if (ExitFullscreenKey.takes(event)) return true;
  if (m.ctrl && m.alt && m.shift && !m.meta && physical == PhysicalKeyboardKey.keyT) {
    return true;
  }

  final isTab = physical == PhysicalKeyboardKey.tab;
  final isDigit = _tabDigits.contains(physical);
  final isW = physical == PhysicalKeyboardKey.keyW || logical == LogicalKeyboardKey.keyW;

  if (p == TargetPlatform.macOS) {
    if (!m.meta) return false;
    return isW ||
        isDigit ||
        isTab ||
        physical == PhysicalKeyboardKey.keyQ ||
        physical == PhysicalKeyboardKey.keyH ||
        physical == PhysicalKeyboardKey.keyM;
  }
  if (m.ctrl && m.shift && !m.meta) return isW || isDigit || isTab;
  return false;
}

/// True for shift, control, alt, meta and the lock keys.
bool isModifierLogicalKey(LogicalKeyboardKey k) =>
    k == LogicalKeyboardKey.shiftLeft ||
    k == LogicalKeyboardKey.shiftRight ||
    k == LogicalKeyboardKey.controlLeft ||
    k == LogicalKeyboardKey.controlRight ||
    k == LogicalKeyboardKey.altLeft ||
    k == LogicalKeyboardKey.altRight ||
    k == LogicalKeyboardKey.metaLeft ||
    k == LogicalKeyboardKey.metaRight ||
    k == LogicalKeyboardKey.capsLock ||
    k == LogicalKeyboardKey.numLock ||
    k == LogicalKeyboardKey.scrollLock ||
    k == LogicalKeyboardKey.fn ||
    k == LogicalKeyboardKey.shift ||
    k == LogicalKeyboardKey.control ||
    k == LogicalKeyboardKey.alt ||
    k == LogicalKeyboardKey.meta;

/// True when [character] is something a user would see typed: not empty and
/// not a control character (Enter, Tab, Backspace, Escape, Delete ...).
bool isPrintableCharacter(String? character) {
  if (character == null || character.isEmpty) return false;
  final c = character.runes.first;
  return c >= 0x20 && c != 0x7f && !(c >= 0x80 && c <= 0x9f) && !(c >= 0xf700 && c <= 0xf8ff);
}

/// Decides how a key-down (or key-repeat) event is handled.
///
/// Rule for text entry: letters and symbols are sent as *keys* (HID usage), so
/// the remote side sees real key presses with correct up/down timing. The
/// local input method (IME) can still take a key, because the first key of a
/// composition cannot be told apart from an ordinary key beforehand:
///
///  * keys with Ctrl/Alt/Meta, non-printable keys and modifier keys are always
///    sent immediately;
///  * while the IME is composing, every non-modifier key belongs to it and
///    nothing is sent (committed text arrives later through `sendText`);
///  * a plain printable key is let through to the IME and held back for a
///    short decision window: if a composition starts inside the window the key
///    was an IME key and is dropped, otherwise it is sent as an ordinary key;
///  * without an attached IME connection plain printable keys are sent at once.
KeyAction planKey({
  required bool isLocal,
  required bool isModifier,
  required bool printable,
  required bool commandModifier,
  required bool composing,
  required bool imeAttached,
  required bool isRepeat,
  required bool alreadySent,
}) {
  if (isLocal) return KeyAction.local;
  if (isModifier) return KeyAction.sendNow;
  if (isRepeat && alreadySent) return KeyAction.sendNow;
  if (composing) return KeyAction.imeOwned;
  if (commandModifier || !printable) return KeyAction.sendNow;
  return imeAttached ? KeyAction.deferToIme : KeyAction.sendNow;
}

/// Whether a text commit from the input method should be forwarded with
/// `sendText`.
///
/// Text that the platform inserts for a plain key press (the same character we
/// already sent, or are about to send, as a key) must be dropped, otherwise the
/// character would appear twice on the remote side.
bool shouldSendCommittedText(
  String text,
  Iterable<String> recentKeyCharacters,
) {
  if (text.isEmpty) return false;
  return !recentKeyCharacters.contains(text);
}
