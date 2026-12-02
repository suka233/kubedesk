import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'workspace.dart';

/// Keyboard shortcuts that act on tabs.
///
/// They are chosen so that a remote session keeps receiving ordinary
/// shortcuts: on macOS the Command key is used (Control combinations still
/// reach the remote, except Control+Tab which cycles tabs); elsewhere
/// Control+Shift is required.
///
/// | Action              | macOS               | Windows / Linux             |
/// | ------------------- | ------------------- | --------------------------- |
/// | Close tab           | Cmd+W               | Ctrl+Shift+W                |
/// | Tab 1..9 (9 = last) | Cmd+1..9            | Ctrl+Shift+1..9             |
/// | Next / previous tab | Ctrl+Tab, Ctrl+Shift+Tab, Cmd+Shift+] / [ | Ctrl+Shift+PageDown / PageUp |
class TabShortcuts {
  TabShortcuts(this.workspace);

  final Workspace workspace;

  void install() => HardwareKeyboard.instance.addHandler(_onKey);
  void uninstall() => HardwareKeyboard.instance.removeHandler(_onKey);

  /// True when [event] is one of the tab shortcuts. Session pages should not
  /// forward such key presses to the remote machine.
  static bool matches(KeyEvent event) => _action(event) != null;

  bool _onKey(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    final action = _action(event);
    if (action == null) return false;
    final window = workspace.focusedWindow;
    if (window == null || workspace.drag.active) return false;
    if (event is KeyDownEvent) action(workspace, window);
    return true;
  }

  static const _digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  static void Function(Workspace, WindowState)? _action(KeyEvent event) {
    final kb = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final shift = kb.isShiftPressed;

    final bool primary;
    if (mac) {
      primary = kb.isMetaPressed && !kb.isControlPressed && !kb.isAltPressed;
    } else {
      primary = kb.isControlPressed && shift && !kb.isAltPressed && !kb.isMetaPressed;
    }

    if (primary) {
      if (key == LogicalKeyboardKey.keyW && (!mac || !shift)) {
        return (ws, w) {
          final t = w.activeTab;
          if (t != null && !t.pinned) ws.closeTab(t.id);
        };
      }
      final n = _digits.indexOf(key);
      if (n >= 0 && (!mac || !shift)) {
        return (ws, w) {
          if (w.tabs.isEmpty) return;
          final i = n == 8 ? w.tabs.length - 1 : n;
          if (i < w.tabs.length) ws.activateTab(w.tabs[i].id);
        };
      }
      if (mac && shift) {
        if (event.physicalKey == PhysicalKeyboardKey.bracketRight) {
          return (ws, w) => _cycle(ws, w, 1);
        }
        if (event.physicalKey == PhysicalKeyboardKey.bracketLeft) {
          return (ws, w) => _cycle(ws, w, -1);
        }
      }
      if (!mac && key == LogicalKeyboardKey.pageDown) {
        return (ws, w) => _cycle(ws, w, 1);
      }
      if (!mac && key == LogicalKeyboardKey.pageUp) {
        return (ws, w) => _cycle(ws, w, -1);
      }
    }
    if (mac && kb.isControlPressed && !kb.isMetaPressed && !kb.isAltPressed) {
      if (key == LogicalKeyboardKey.tab) {
        return (ws, w) => _cycle(ws, w, shift ? -1 : 1);
      }
    }
    if (!mac && kb.isControlPressed && shift && key == LogicalKeyboardKey.tab) {
      return (ws, w) => _cycle(ws, w, -1);
    }
    return null;
  }

  static void _cycle(Workspace ws, WindowState w, int step) {
    if (w.tabs.length < 2) return;
    final current = w.indexOf(w.activeTab?.id ?? '');
    final next = (current + step) % w.tabs.length;
    ws.activateTab(w.tabs[next < 0 ? next + w.tabs.length : next].id);
  }
}
