import 'package:flutter/services.dart';

/// USB HID usages (usage page 0x07) of the keys the phone can send, in the
/// form `RemoteSession.sendKey` expects.
abstract final class Hid {
  static int _u(PhysicalKeyboardKey k) => k.usbHidUsage;

  static final ctrl = _u(PhysicalKeyboardKey.controlLeft);
  static final shift = _u(PhysicalKeyboardKey.shiftLeft);
  static final alt = _u(PhysicalKeyboardKey.altLeft);
  static final meta = _u(PhysicalKeyboardKey.metaLeft);

  /// The key of the paste shortcut (with Ctrl or the Command key).
  static final keyV = _u(PhysicalKeyboardKey.keyV);

  static final escape = _u(PhysicalKeyboardKey.escape);
  static final tab = _u(PhysicalKeyboardKey.tab);
  static final enter = _u(PhysicalKeyboardKey.enter);
  static final backspace = _u(PhysicalKeyboardKey.backspace);
  static final delete = _u(PhysicalKeyboardKey.delete);
  static final insert = _u(PhysicalKeyboardKey.insert);
  static final space = _u(PhysicalKeyboardKey.space);
  static final home = _u(PhysicalKeyboardKey.home);
  static final end = _u(PhysicalKeyboardKey.end);
  static final pageUp = _u(PhysicalKeyboardKey.pageUp);
  static final pageDown = _u(PhysicalKeyboardKey.pageDown);
  static final arrowUp = _u(PhysicalKeyboardKey.arrowUp);
  static final arrowDown = _u(PhysicalKeyboardKey.arrowDown);
  static final arrowLeft = _u(PhysicalKeyboardKey.arrowLeft);
  static final arrowRight = _u(PhysicalKeyboardKey.arrowRight);

  /// `F1` .. `F12`.
  static final List<int> functionKeys = [
    for (final k in [
      PhysicalKeyboardKey.f1,
      PhysicalKeyboardKey.f2,
      PhysicalKeyboardKey.f3,
      PhysicalKeyboardKey.f4,
      PhysicalKeyboardKey.f5,
      PhysicalKeyboardKey.f6,
      PhysicalKeyboardKey.f7,
      PhysicalKeyboardKey.f8,
      PhysicalKeyboardKey.f9,
      PhysicalKeyboardKey.f10,
      PhysicalKeyboardKey.f11,
      PhysicalKeyboardKey.f12,
    ])
      _u(k),
  ];

  static final _letters = [
    PhysicalKeyboardKey.keyA,
    PhysicalKeyboardKey.keyB,
    PhysicalKeyboardKey.keyC,
    PhysicalKeyboardKey.keyD,
    PhysicalKeyboardKey.keyE,
    PhysicalKeyboardKey.keyF,
    PhysicalKeyboardKey.keyG,
    PhysicalKeyboardKey.keyH,
    PhysicalKeyboardKey.keyI,
    PhysicalKeyboardKey.keyJ,
    PhysicalKeyboardKey.keyK,
    PhysicalKeyboardKey.keyL,
    PhysicalKeyboardKey.keyM,
    PhysicalKeyboardKey.keyN,
    PhysicalKeyboardKey.keyO,
    PhysicalKeyboardKey.keyP,
    PhysicalKeyboardKey.keyQ,
    PhysicalKeyboardKey.keyR,
    PhysicalKeyboardKey.keyS,
    PhysicalKeyboardKey.keyT,
    PhysicalKeyboardKey.keyU,
    PhysicalKeyboardKey.keyV,
    PhysicalKeyboardKey.keyW,
    PhysicalKeyboardKey.keyX,
    PhysicalKeyboardKey.keyY,
    PhysicalKeyboardKey.keyZ,
  ];

  static final _digits = [
    PhysicalKeyboardKey.digit1,
    PhysicalKeyboardKey.digit2,
    PhysicalKeyboardKey.digit3,
    PhysicalKeyboardKey.digit4,
    PhysicalKeyboardKey.digit5,
    PhysicalKeyboardKey.digit6,
    PhysicalKeyboardKey.digit7,
    PhysicalKeyboardKey.digit8,
    PhysicalKeyboardKey.digit9,
    PhysicalKeyboardKey.digit0,
  ];

  static final _punctuation = <String, PhysicalKeyboardKey>{
    ' ': PhysicalKeyboardKey.space,
    '-': PhysicalKeyboardKey.minus,
    '=': PhysicalKeyboardKey.equal,
    '[': PhysicalKeyboardKey.bracketLeft,
    ']': PhysicalKeyboardKey.bracketRight,
    r'\': PhysicalKeyboardKey.backslash,
    ';': PhysicalKeyboardKey.semicolon,
    "'": PhysicalKeyboardKey.quote,
    '`': PhysicalKeyboardKey.backquote,
    ',': PhysicalKeyboardKey.comma,
    '.': PhysicalKeyboardKey.period,
    '/': PhysicalKeyboardKey.slash,
  };

  /// The key that types [character] on a US layout, ignoring Shift: letters
  /// (either case), digits and unshifted punctuation. Null for anything else
  /// (characters that need Shift to type, non-Latin text).
  static int? forCharacter(String character) {
    if (character.length != 1) return null;
    final c = character.codeUnitAt(0);
    if (c >= 0x61 && c <= 0x7a) return _u(_letters[c - 0x61]);
    if (c >= 0x41 && c <= 0x5a) return _u(_letters[c - 0x41]);
    if (c >= 0x31 && c <= 0x39) return _u(_digits[c - 0x31]);
    if (c == 0x30) return _u(_digits[9]);
    final p = _punctuation[character];
    return p == null ? null : _u(p);
  }

  static final _byLogical = <LogicalKeyboardKey, int>{
    LogicalKeyboardKey.escape: escape,
    LogicalKeyboardKey.tab: tab,
    LogicalKeyboardKey.enter: enter,
    LogicalKeyboardKey.numpadEnter: enter,
    LogicalKeyboardKey.backspace: backspace,
    LogicalKeyboardKey.delete: delete,
    LogicalKeyboardKey.insert: insert,
    LogicalKeyboardKey.home: home,
    LogicalKeyboardKey.end: end,
    LogicalKeyboardKey.pageUp: pageUp,
    LogicalKeyboardKey.pageDown: pageDown,
    LogicalKeyboardKey.arrowUp: arrowUp,
    LogicalKeyboardKey.arrowDown: arrowDown,
    LogicalKeyboardKey.arrowLeft: arrowLeft,
    LogicalKeyboardKey.arrowRight: arrowRight,
  };

  /// Whether [usage] is on the keyboard usage page (0x07), the only page the
  /// remote side understands. Key events synthesised by the system without a
  /// scan code carry a platform-specific value instead.
  static bool isKeyboardUsage(int usage) => usage >> 16 == 0x07;

  /// The key for a [KeyEvent]: its own HID usage, or, when the event has none
  /// (synthesised events), the usage of the matching named key. Null if
  /// neither exists.
  static int? forEvent(KeyEvent event) {
    final usage = event.physicalKey.usbHidUsage;
    if (isKeyboardUsage(usage)) return usage;
    return _byLogical[event.logicalKey];
  }
}
