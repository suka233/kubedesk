import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// What a native window is used for.
enum WindowKind { main, session, aux, foreign }

/// What the native layer supports on this system.
@immutable
class WindowCapabilities {
  const WindowCapabilities({
    this.platform = 'unknown',
    this.multiView = false,
    this.ghost = false,
    this.mainViewId = 0,
    this.chromeHeight = 40,
    this.leadingInset = 0,
  });

  /// `macos`, `windows` or `unknown`.
  final String platform;

  /// Whether extra windows (extra Flutter views) can be created.
  final bool multiView;

  /// Whether a floating label can follow the pointer outside all windows.
  final bool ghost;
  final int mainViewId;

  /// Height of the strip drawn inside the native title area (macOS), or the
  /// height used for the strip below the native caption (Windows).
  final double chromeHeight;

  /// Width reserved for native window buttons at the leading edge of the
  /// strip (macOS traffic lights); 0 elsewhere.
  final double leadingInset;

  bool get isMac => platform == 'macos';
  bool get isWindows => platform == 'windows';

  /// True when the strip is drawn inside a transparent native title bar.
  bool get integratedChrome => isMac;

  factory WindowCapabilities.fromMap(Map<Object?, Object?> m) => WindowCapabilities(
    platform: (m['platform'] as String?) ?? 'unknown',
    multiView: (m['multiView'] as bool?) ?? false,
    ghost: (m['ghost'] as bool?) ?? false,
    mainViewId: (m['mainViewId'] as num?)?.toInt() ?? 0,
    chromeHeight: (m['chromeHeight'] as num?)?.toDouble() ?? 40,
    leadingInset: (m['leadingInset'] as num?)?.toDouble() ?? 0,
  );
}

/// One window on the screen as reported by [WindowHost.snapshot].
///
/// All rectangles are in "screen units": macOS points, or physical pixels on
/// Windows, with the origin at the top-left of the primary screen.
/// [scale] is screen units per Flutter logical pixel of that window.
@immutable
class ScreenWindow {
  const ScreenWindow({
    required this.viewId,
    required this.kind,
    required this.frame,
    required this.content,
    this.scale = 1,
    this.focused = false,
    this.fullscreen = false,
  });

  /// Flutter view id; -1 for windows of other applications.
  final int viewId;
  final WindowKind kind;

  /// Outer bounds including native decoration; used for hit testing.
  final Rect frame;

  /// Area covered by the Flutter view.
  final Rect content;
  final double scale;
  final bool focused;
  final bool fullscreen;

  /// A point in screen units expressed in this window's logical pixels.
  Offset toLocal(Offset screenPoint) => (screenPoint - content.topLeft) / scale;

  /// A logical offset inside this window as a screen point.
  Offset toScreen(Offset local) => content.topLeft + local * scale;

  factory ScreenWindow.fromMap(Map<Object?, Object?> m) {
    Rect rect(String px, String py, String pw, String ph) => Rect.fromLTWH(
      (m[px] as num).toDouble(),
      (m[py] as num).toDouble(),
      (m[pw] as num).toDouble(),
      (m[ph] as num).toDouble(),
    );
    final content = rect('x', 'y', 'width', 'height');
    final hasFrame = m['frameWidth'] != null;
    return ScreenWindow(
      viewId: (m['viewId'] as num).toInt(),
      kind: switch (m['kind']) {
        'main' => WindowKind.main,
        'session' => WindowKind.session,
        'aux' => WindowKind.aux,
        _ => WindowKind.foreign,
      },
      content: content,
      frame: hasFrame ? rect('frameX', 'frameY', 'frameWidth', 'frameHeight') : content,
      scale: (m['scale'] as num?)?.toDouble() ?? 1,
      focused: (m['focused'] as bool?) ?? false,
      fullscreen: (m['fullscreen'] as bool?) ?? false,
    );
  }
}

/// The pointer and every visible window, front to back.
@immutable
class ScreenSnapshot {
  const ScreenSnapshot({required this.pointer, required this.windows});

  final Offset pointer;
  final List<ScreenWindow> windows;

  ScreenWindow? byViewId(int viewId) {
    for (final w in windows) {
      if (w.viewId == viewId && w.kind != WindowKind.foreign) return w;
    }
    return null;
  }
}

/// Parameters for [WindowHost.createWindow].
@immutable
class CreateWindowSpec {
  const CreateWindowSpec({
    required this.kind,
    required this.size,
    this.topLeft,
    this.title = '',
    this.minSize = Size.zero,
    this.alwaysOnTop = false,
    this.resizable = true,
    this.minimizable = false,
    this.activate = true,
  });

  final WindowKind kind;

  /// Content size in logical pixels.
  final Size size;

  /// Screen position of the window's top-left corner; centred when null.
  final Offset? topLeft;
  final String title;
  final Size minSize;
  final bool alwaysOnTop;
  final bool resizable;

  /// Whether the title bar allows minimizing the window.
  final bool minimizable;

  /// Whether the new window takes keyboard focus and brings the application
  /// forward. A notice that must not interrupt what the user (or somebody
  /// controlling this computer) is typing sets it to false.
  final bool activate;
}

/// Events coming from the native window layer.
sealed class WindowEvent {
  const WindowEvent();
}

class WindowFocusChanged extends WindowEvent {
  const WindowFocusChanged(this.viewId, this.focused);
  final int viewId;
  final bool focused;
}

/// The user asked to close a window (close button, Alt+F4, ...). The native
/// side does not close it; Dart decides and calls [WindowHost.closeWindow].
class WindowCloseRequested extends WindowEvent {
  const WindowCloseRequested(this.viewId);
  final int viewId;
}

class WindowClosed extends WindowEvent {
  const WindowClosed(this.viewId);
  final int viewId;
}

class WindowFullscreenChanged extends WindowEvent {
  const WindowFullscreenChanged(this.viewId, this.value);
  final int viewId;
  final bool value;
}

/// The system asked the application to quit (for example Cmd+Q).
class QuitRequested extends WindowEvent {
  const QuitRequested();
}

/// Window services provided by the platform runner.
abstract class WindowHost {
  Future<WindowCapabilities> capabilities();

  /// Creates a window hosting a new Flutter view and returns the view id.
  Future<int> createWindow(CreateWindowSpec spec);
  Future<void> closeWindow(int viewId);
  Future<void> focusWindow(int viewId);
  Future<void> setTitle(int viewId, String title);

  /// Gives the window the picture [png] as its icon (the one the task bar and the
  /// window switcher show), or its usual icon again where [png] is null. A system
  /// whose windows cannot have an icon of their own does nothing.
  Future<void> setIcon(int viewId, Uint8List? png);
  Future<void> setFullscreen(int viewId, bool value);
  Future<void> setMinSize(int viewId, Size size);

  /// Resizes the content area to [size] (logical pixels), keeping the
  /// window's top-left corner where it is.
  Future<void> setContentSize(int viewId, Size size);

  /// Moves the window so its top-left corner is at [topLeft] (screen units).
  Future<void> moveWindow(int viewId, Offset topLeft);

  /// Starts a native window move that follows the pointer; call while the
  /// primary button is down.
  Future<void> startWindowDrag(int viewId);

  /// Zooms (maximises / restores) the window like a title bar double click.
  Future<void> zoomWindow(int viewId);
  Future<ScreenSnapshot> snapshot();

  /// Shows a small floating label with [title] that follows the pointer.
  Future<void> showGhost(String title);
  Future<void> hideGhost();

  /// Sets the look of the native window decoration: `system`, `light` or
  /// `dark`.
  Future<void> setAppearance(String appearance);

  /// Terminates the application without asking again.
  Future<void> quit();
  Stream<WindowEvent> get events;
}

/// [WindowHost] backed by the `kubedesk/windows` platform channel.
class NativeWindowHost implements WindowHost {
  NativeWindowHost() {
    _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('kubedesk/windows');
  final _events = StreamController<WindowEvent>.broadcast();

  /// Changes the Windows input context while [owner] controls [viewId].
  static Future<bool> setImeSuppressed(int viewId, int owner, bool suppressed) async =>
      await _channel.invokeMethod<bool>('setImeSuppressed', {
        'viewId': viewId,
        'owner': owner,
        'suppressed': suppressed,
      }) ??
      false;

  Future<dynamic> _onCall(MethodCall call) async {
    final args = (call.arguments as Map<Object?, Object?>?) ?? const {};
    int id() => (args['viewId'] as num).toInt();
    switch (call.method) {
      case 'windowFocusChanged':
        _events.add(WindowFocusChanged(id(), args['focused'] as bool));
      case 'windowCloseRequested':
        _events.add(WindowCloseRequested(id()));
      case 'windowClosed':
        _events.add(WindowClosed(id()));
      case 'fullscreenChanged':
        _events.add(WindowFullscreenChanged(id(), args['value'] as bool));
      case 'quitRequested':
        _events.add(const QuitRequested());
    }
    return null;
  }

  @override
  Stream<WindowEvent> get events => _events.stream;

  @override
  Future<WindowCapabilities> capabilities() async {
    // The native handler may be registered a moment after Dart starts.
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        final m = await _channel.invokeMapMethod<Object?, Object?>(
          'capabilities',
        );
        return m == null ? const WindowCapabilities() : WindowCapabilities.fromMap(m);
      } on MissingPluginException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    return const WindowCapabilities();
  }

  /// Development aid (macOS, only when the process runs with KUBEDESK_E2E=1):
  /// posts a mouse event of [type] (`down`, `drag`, `up`, `move`) at the screen
  /// position [at] into the event queue of window [viewId], and makes
  /// [snapshot] report that position as the pointer. `release` clears the
  /// override.
  Future<void> debugMouse(String type, int viewId, Offset at) => _call(
    'debugMouse',
    {'type': type, 'viewId': viewId, 'x': at.dx, 'y': at.dy},
  );

  @override
  Future<int> createWindow(CreateWindowSpec s) async {
    final m = await _channel.invokeMapMethod<Object?, Object?>('createWindow', {
      'kind': s.kind.name,
      'width': s.size.width,
      'height': s.size.height,
      'minWidth': s.minSize.width,
      'minHeight': s.minSize.height,
      'x': ?s.topLeft?.dx,
      'y': ?s.topLeft?.dy,
      'title': s.title,
      'alwaysOnTop': s.alwaysOnTop,
      'resizable': s.resizable,
      'minimizable': s.minimizable,
      'activate': s.activate,
    });
    return (m!['viewId'] as num).toInt();
  }

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // No native window layer (tests, unsupported platform).
    }
  }

  @override
  Future<void> closeWindow(int viewId) => _call('closeWindow', {'viewId': viewId});
  @override
  Future<void> focusWindow(int viewId) => _call('focusWindow', {'viewId': viewId});
  @override
  Future<void> setTitle(int viewId, String title) =>
      _call('setTitle', {'viewId': viewId, 'title': title});
  @override
  Future<void> setIcon(int viewId, Uint8List? png) =>
      _call('setIcon', {'viewId': viewId, 'png': png});
  @override
  Future<void> setFullscreen(int viewId, bool value) =>
      _call('setFullscreen', {'viewId': viewId, 'value': value});
  @override
  Future<void> setMinSize(int viewId, Size size) => _call('setMinSize', {
    'viewId': viewId,
    'width': size.width,
    'height': size.height,
  });
  @override
  Future<void> setContentSize(int viewId, Size size) => _call('setContentSize', {
    'viewId': viewId,
    'width': size.width,
    'height': size.height,
  });
  @override
  Future<void> moveWindow(int viewId, Offset topLeft) =>
      _call('moveWindow', {'viewId': viewId, 'x': topLeft.dx, 'y': topLeft.dy});
  @override
  Future<void> startWindowDrag(int viewId) => _call('startWindowDrag', {'viewId': viewId});
  @override
  Future<void> zoomWindow(int viewId) => _call('zoomWindow', {'viewId': viewId});
  @override
  Future<void> showGhost(String title) => _call('showGhost', {'title': title});
  @override
  Future<void> hideGhost() => _call('hideGhost');
  @override
  Future<void> setAppearance(String appearance) => _call('setAppearance', {'value': appearance});
  @override
  Future<void> quit() => _call('quit');

  @override
  Future<ScreenSnapshot> snapshot() async {
    final m = await _channel.invokeMapMethod<Object?, Object?>('snapshot');
    final p = m!['pointer']! as Map<Object?, Object?>;
    final list = (m['windows']! as List<Object?>)
        .map((e) => ScreenWindow.fromMap(e! as Map<Object?, Object?>))
        .toList();
    return ScreenSnapshot(
      pointer: Offset((p['x']! as num).toDouble(), (p['y']! as num).toDouble()),
      windows: list,
    );
  }
}
