import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart' show NativeKubeDeskClient;

import 'input_rules.dart';

/// Keyboard and text input of one session.
///
/// Key events are sent with `sendKey(usbHidUsage, down)`. Text produced by the
/// local input method is sent with `sendText`. How the two are kept apart is
/// described on [planKey]; the short version: ordinary keys are sent as keys,
/// the first printable key is held back for [decisionWindow] so that an input
/// method that starts composing can claim it, and committed text is dropped
/// when it only repeats a key that was already sent. Game mode sends physical
/// key events immediately, including repeats.
class RemoteKeyboard {
  RemoteKeyboard({
    required this.session,
    this.decisionWindow = const Duration(milliseconds: 24),
    this.recentWindow = const Duration(milliseconds: 400),
    Modifiers Function()? modifiers,
    this.platform,
    Duration Function()? clock,
    this.onTogglePointerLock,
  }) : _modifiers = modifiers ?? Modifiers.fromHardware,
       _clock = clock ?? _stopwatchClock();

  final RemoteSession session;

  /// How long a plain printable key waits for the input method to claim it.
  final Duration decisionWindow;

  /// How long a sent character stays in the list used to drop duplicate text.
  final Duration recentWindow;
  final Modifiers Function() _modifiers;

  /// Platform whose shortcut conventions apply; defaults to the current one.
  final TargetPlatform? platform;
  final VoidCallback? onTogglePointerLock;
  final Duration Function() _clock;

  /// True while an input-method connection is attached to the picture.
  bool imeAttached = false;

  bool _composing = false;
  bool _pointerShortcutDown = false;
  bool get composing => _composing;

  final Set<int> _down = {};
  final Map<int, _Pending> _pending = {};
  final Set<int> _imeOwned = {};
  final List<(String, Duration)> _recent = [];

  static Duration Function() _stopwatchClock() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  /// Handles a key event of the focused picture.
  KeyEventResult handleKeyEvent(KeyEvent event) {
    final usage = event.physicalKey.usbHidUsage;
    final mods = _modifiers();
    final platform = this.platform ?? defaultTargetPlatform;
    if (event.physicalKey == PhysicalKeyboardKey.keyZ && onTogglePointerLock != null) {
      if (event is KeyDownEvent) {
        _pointerShortcutDown = isPointerLockShortcut(event, platform, mods);
        if (_pointerShortcutDown && !event.synthesized) onTogglePointerLock!();
      }
      if (_pointerShortcutDown) {
        if (event is KeyUpEvent) _pointerShortcutDown = false;
        return KeyEventResult.handled;
      }
    }
    if (event is KeyUpEvent) return _keyUp(usage);

    final local = isLocalShortcut(event, platform: platform, modifiers: mods);
    if (session.gameMode.value.enabled) {
      if (local) return KeyEventResult.ignored;
      _sendDown(usage, null);
      return KeyEventResult.handled;
    }

    final printable = isPrintableCharacter(event.character);
    // AltGr (Ctrl+Alt on Windows and Linux layouts) produces characters; it is
    // not a command modifier.
    final altGr = platform != TargetPlatform.macOS && mods.ctrl && mods.alt && !mods.meta;
    final command = (mods.ctrl || mods.alt || mods.meta) && !(altGr && printable);

    final action = planKey(
      isLocal: local,
      isModifier: isModifierLogicalKey(event.logicalKey),
      printable: printable,
      commandModifier: command,
      composing: _composing,
      imeAttached: imeAttached,
      isRepeat: event is KeyRepeatEvent,
      alreadySent: _down.contains(usage),
    );

    switch (action) {
      case KeyAction.local:
        return KeyEventResult.ignored;
      case KeyAction.sendNow:
        _sendDown(usage, event.character);
        return KeyEventResult.handled;
      case KeyAction.imeOwned:
        _imeOwned.add(usage);
        return KeyEventResult.ignored;
      case KeyAction.deferToIme:
        if (_pending.containsKey(usage) || _imeOwned.contains(usage)) {
          return KeyEventResult.ignored;
        }
        final pending = _Pending(usage, event.character!);
        pending.timer = Timer(decisionWindow, () => _resolveAsKey(usage));
        _pending[usage] = pending;
        return KeyEventResult.ignored;
    }
  }

  /// Called by the input-method connection with every editing update.
  void onComposingChanged(bool composing) {
    if (_composing == composing) return;
    _composing = composing;
    NativeKubeDeskClient.logViewerIme(composing ? 'event=compose_begin' : 'event=compose_end');
    if (composing) _claimPendingForIme();
  }

  /// Called with text the input method committed (composition finished or text
  /// inserted without composition).
  void onCommitted(String text, {bool fromComposition = false}) {
    if (text.isEmpty || session.gameMode.value.enabled) return;
    final diagnostic = 'event=commit utf16_length=${text.length} composed=$fromComposition';
    if (!fromComposition) {
      // A plain key can produce a second notification through the text channel.
      for (final p in _pending.values) {
        if (p.character == text) {
          _resolveAsKey(p.usage);
          NativeKubeDeskClient.logViewerIme('$diagnostic decision=send_key');
          return;
        }
      }
      final now = _clock();
      _recent.removeWhere((r) => now - r.$2 > recentWindow);
      if (!shouldSendCommittedText(text, _recent.map((r) => r.$1))) {
        NativeKubeDeskClient.logViewerIme('$diagnostic decision=key_already_sent');
        return;
      }
    }
    _claimPendingForIme();
    NativeKubeDeskClient.logViewerIme('$diagnostic decision=send_text');
    session.sendText(text);
  }

  void _claimPendingForIme() {
    for (final p in _pending.values) {
      p.timer?.cancel();
      _imeOwned.add(p.usage);
    }
    _pending.clear();
  }

  /// Sends any ordinary keys still waiting on the IME before game input begins.
  void flushPending() {
    for (final usage in _pending.keys.toList()) {
      _resolveAsKey(usage);
    }
  }

  /// Releases everything (focus lost, tab hidden, view-only, closing).
  void releaseAll() {
    for (final p in _pending.values) {
      p.timer?.cancel();
    }
    _pending.clear();
    _down.clear();
    _imeOwned.clear();
    _recent.clear();
    _composing = false;
    unawaited(session.releaseAllKeys());
  }

  void dispose() => releaseAll();

  KeyEventResult _keyUp(int usage) {
    final pending = _pending.remove(usage);
    if (pending != null) {
      pending.timer?.cancel();
      _sendDown(usage, pending.character);
      _sendUp(usage);
      return KeyEventResult.handled;
    }
    if (_down.contains(usage)) {
      _sendUp(usage);
      return KeyEventResult.handled;
    }
    _imeOwned.remove(usage);
    return KeyEventResult.ignored;
  }

  void _resolveAsKey(int usage) {
    final pending = _pending.remove(usage);
    if (pending == null) return;
    pending.timer?.cancel();
    _sendDown(usage, pending.character);
  }

  void _sendDown(int usage, String? character) {
    _down.add(usage);
    final printable = isPrintableCharacter(character);
    if (imeAttached && printable) {
      final now = _clock();
      _recent.removeWhere((r) => now - r.$2 > recentWindow);
      _recent.add((character!, now));
    }
    final translate = session.keyboardMode == KeyboardMode.translate;
    session.sendKey(
      usage,
      true,
      character: translate && printable ? character : null,
    );
  }

  void _sendUp(int usage) {
    _down.remove(usage);
    session.sendKey(usage, false);
  }
}

class _Pending {
  _Pending(this.usage, this.character);

  final int usage;
  final String character;
  Timer? timer;
}

/// Text-input connection that lets the operating system's input method compose
/// text for the remote side. It never shows anything itself; it only reports
/// composition state and committed text to a [RemoteKeyboard].
class ImeBridge with TextInputClient {
  ImeBridge({required this.keyboard});

  final RemoteKeyboard keyboard;
  TextInputConnection? _connection;
  int? _viewId;
  TextEditingValue _value = TextEditingValue.empty;
  int _committedLength = 0;

  bool get attached => _connection?.attached ?? false;
  bool get _windows => (keyboard.platform ?? defaultTargetPlatform) == TargetPlatform.windows;

  /// Connects to the platform text input.
  void attach({required int viewId}) {
    if (attached && _viewId == viewId) return;
    detach();
    _viewId = viewId;
    _connection =
        TextInput.attach(
            this,
            TextInputConfiguration(
              viewId: viewId,
              inputType: TextInputType.text,
              inputAction: TextInputAction.none,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
            ),
          )
          ..setEditingState(_value)
          ..show();
    keyboard.imeAttached = true;
    NativeKubeDeskClient.logViewerIme('event=attach view_id=$viewId');
  }

  void detach() {
    _connection?.close();
    connectionClosed();
  }

  @override
  void connectionClosed() {
    if (_connection == null) return;
    _connection = null;
    keyboard.imeAttached = false;
    keyboard.onComposingChanged(false);
    _value = TextEditingValue.empty;
    _committedLength = 0;
    NativeKubeDeskClient.logViewerIme('event=detach view_id=$_viewId');
    _viewId = null;
  }

  /// Tells the platform where the caret is so that the candidate window opens
  /// next to the remote cursor. [caret] is in the local space of the box whose
  /// size and transform to the window are given.
  void updateGeometry({
    required Size size,
    required Matrix4 transform,
    required Rect caret,
  }) {
    final c = _connection;
    if (c == null || !c.attached) return;
    c.setEditableSizeAndTransform(size, transform);
    c.setComposingRect(caret);
    if (!_windows) c.setCaretRect(caret);
  }

  @override
  TextEditingValue get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    if (!attached) return;
    final wasComposing = keyboard.composing;
    // Windows reports a collapsed composing range at WM_IME_STARTCOMPOSITION.
    final composing = value.isComposingRangeValid && (_windows || !value.composing.isCollapsed);
    _value = value;
    keyboard.onComposingChanged(composing);
    if (_windows) {
      // Windows appends to the model until the connection closes. Forward only
      // the new prefix outside the composing range. Clearing the whole model
      // here could race newer native updates, including the next composition.
      final committedEnd = composing ? value.composing.start : value.text.length;
      if (committedEnd > _committedLength) {
        final text = value.text.substring(_committedLength, committedEnd);
        _committedLength = committedEnd;
        keyboard.onCommitted(text, fromComposition: wasComposing);
      }
    } else if (!composing && value.text.isNotEmpty) {
      keyboard.onCommitted(value.text, fromComposition: wasComposing);
      _value = TextEditingValue.empty;
      _connection?.setEditingState(_value);
    }
  }

  @override
  void performAction(TextInputAction action) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}
}
