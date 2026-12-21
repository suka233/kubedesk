import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

import 'hid_keys.dart';
import 'remote_keys.dart';

/// Connection to the on-screen keyboard (and any input method) that feeds a
/// session. It shows no field of its own; it only turns what the input
/// method commits into remote input.
///
/// The input method sees an editable buffer that always holds [sentinel].
/// Text typed after it is sent and the buffer is reset; a shortened buffer
/// means Backspace was pressed. This way Backspace works although the buffer
/// has no real content, and text that is still being composed (pinyin, kana)
/// is held back until the input method commits it.
class RemoteTextInput with TextInputClient {
  RemoteTextInput({required this.keys, this.onClosed});

  final RemoteKeys keys;

  /// Called when the system closes the connection (for example the back
  /// button hid the keyboard).
  final VoidCallback? onClosed;

  /// Two spaces: enough for repeated Backspace presses between resets.
  static const sentinel = '  ';

  static const _resetValue = TextEditingValue(
    text: sentinel,
    selection: TextSelection.collapsed(offset: sentinel.length),
  );

  TextInputConnection? _connection;

  bool get attached => _connection?.attached ?? false;

  /// Opens the connection if needed and shows the on-screen keyboard.
  void show() {
    final existing = _connection;
    if (existing != null && existing.attached) {
      existing.show();
      return;
    }
    _connection = TextInput.attach(
      this,
      TextInputConfiguration(
        inputType: TextInputType.multiline,
        inputAction: TextInputAction.newline,
        autocorrect: false,
        // Flutter marks Android fields with suggestions disabled as visible
        // passwords. That makes some IMEs send raw letters instead of pinyin.
        enableSuggestions: defaultTargetPlatform == TargetPlatform.android,
        enableIMEPersonalizedLearning: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
      ),
    )..show();
    _connection!.setEditingState(_resetValue);
  }

  /// Closes the connection and hides the keyboard.
  void hide() {
    _connection?.close();
    _connection = null;
  }

  @override
  TextEditingValue? get currentTextEditingValue => _resetValue;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    // Composition in progress: wait for the commit.
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    final text = value.text;
    if (text == sentinel) return;

    var common = 0;
    while (common < text.length && common < sentinel.length && text[common] == sentinel[common]) {
      common++;
    }
    final deleted = sentinel.length - common;
    for (var i = 0; i < deleted; i++) {
      keys.tap(Hid.backspace);
    }
    _type(text.substring(common));
    _connection?.setEditingState(_resetValue);
  }

  /// Sends [text], turning line breaks and tabs into Enter and Tab keys.
  void _type(String text) {
    final chunk = StringBuffer();
    void flush() {
      if (chunk.isEmpty) return;
      keys.type(chunk.toString());
      chunk.clear();
    }

    for (final rune in text.runes) {
      final ch = String.fromCharCode(rune);
      if (ch == '\n' || ch == '\t') {
        flush();
        keys.typeSpecial(ch);
      } else {
        chunk.write(ch);
      }
    }
    flush();
  }

  @override
  void performAction(TextInputAction action) {
    // Newline arrives as text; the other actions (Go, Send, Done) are the
    // keyboard's Enter key.
    if (action != TextInputAction.newline && action != TextInputAction.none) {
      keys.tap(Hid.enter);
    }
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _connection = null;
    onClosed?.call();
  }
}
