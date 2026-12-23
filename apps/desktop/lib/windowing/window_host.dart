import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// What a native window is used for.
enum WindowKind {
  main,
  session,
  aux,
  remoteApp,
  remoteAppPopup,
  foreign;

  bool get isRemoteApp => this == remoteApp || this == remoteAppPopup;
}

/// The presentation state of a remote application's native top-level window.
enum RemoteAppWindowState { normal, minimized, maximized, fullscreen }

/// The buttons of a title bar that the interface draws.
enum TitleBarButton { minimize, maximize, close }

/// Where the title bar that the interface draws is, in physical pixels of the
/// view. The system uses it to move, maximize and snap the window.
@immutable
class TitleBarLayout {
  const TitleBarLayout({
    this.captions = const [],
    this.holes = const [],
    this.buttons = const {},
  });

  /// Areas that act as the caption of the window.
  final List<Rect> captions;

  /// Areas inside [captions] that take the pointer themselves.
  final List<Rect> holes;
  final Map<TitleBarButton, Rect> buttons;

  @override
  bool operator ==(Object other) =>
      other is TitleBarLayout &&
      listEquals(other.captions, captions) &&
      listEquals(other.holes, holes) &&
      mapEquals(other.buttons, buttons);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(captions), Object.hashAll(holes), Object.hashAll(buttons.values));
}

/// What the native layer supports on this system.
@immutable
class WindowCapabilities {
  const WindowCapabilities({
    this.platform = 'unknown',
    this.multiView = false,
    this.ghost = false,
    this.screenPositions = true,
    this.mainViewId = 0,
    this.chromeHeight = 40,
    this.leadingInset = 0,
  });

  /// `macos`, `windows`, `linux` or `unknown`.
  final String platform;

  /// Whether extra windows (extra Flutter views) can be created.
  final bool multiView;

  /// Whether a floating label can follow the pointer outside all windows.
  final bool ghost;

  /// Whether native coordinates can identify the window under a dragged tab.
  final bool screenPositions;
  final int mainViewId;

  /// Height of the strip, which is the title bar itself where it is integrated
  /// (macOS and Windows) and sits below the native caption on Linux.
  final double chromeHeight;

  /// Width reserved for native window buttons at the leading edge of the
  /// strip (macOS traffic lights); 0 elsewhere.
  final double leadingInset;

  bool get isMac => platform == 'macos';
  bool get isWindows => platform == 'windows';

  /// True when the strip is the title bar: inside a transparent native one on
  /// macOS, in place of the native one on Windows.
  bool get integratedChrome => isMac || isWindows;

  factory WindowCapabilities.fromMap(Map<Object?, Object?> m) => WindowCapabilities(
    platform: (m['platform'] as String?) ?? 'unknown',
    multiView: (m['multiView'] as bool?) ?? false,
    ghost: (m['ghost'] as bool?) ?? false,
    screenPositions: (m['screenPositions'] as bool?) ?? true,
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
        'remoteApp' => WindowKind.remoteApp,
        'remoteAppPopup' => WindowKind.remoteAppPopup,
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
    this.cornerRadiusPx = 0,
    this.ownerViewId,
    this.iconPng,
  });

  final WindowKind kind;

  /// Content size in physical pixels for remote app views, logical otherwise.
  final Size size;

  /// Top-left in physical screen pixels for remote app views, screen units
  /// otherwise. A null position centres a new top-level window.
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

  /// Remote app corner radius in physical pixels.
  final double cornerRadiusPx;

  /// The owning top-level view for a remote app popup.
  final int? ownerViewId;
  final Uint8List? iconPng;
}

/// Events coming from the native window layer.
sealed class WindowEvent {
  const WindowEvent();
}

class WindowFocusChanged extends WindowEvent {
  const WindowFocusChanged(this.viewId, this.focused, {this.remoteApp = false});
  final int viewId;
  final bool focused;
  final bool remoteApp;
}

/// The user asked to close a window (close button, Alt+F4, ...). The native
/// side does not close it; Dart decides and calls [WindowHost.closeWindow].
class WindowCloseRequested extends WindowEvent {
  const WindowCloseRequested(this.viewId, {this.remoteApp = false});
  final int viewId;
  final bool remoteApp;
}

class WindowClosed extends WindowEvent {
  const WindowClosed(this.viewId, {this.remoteApp = false});
  final int viewId;
  final bool remoteApp;
}

class WindowFullscreenChanged extends WindowEvent {
  const WindowFullscreenChanged(this.viewId, this.value);
  final int viewId;
  final bool value;
}

/// A coalesced native move, resize, or change in backing scale.
class WindowGeometryChanged extends WindowEvent {
  const WindowGeometryChanged(this.viewId, {this.screenPositionPx, this.resize});
  final int viewId;
  final Offset? screenPositionPx;
  final ({Size contentSizePx, double scale})? resize;
}

/// The native runner has finished handling a remote app window drag.
class WindowDragEnded extends WindowEvent {
  const WindowDragEnded(this.viewId);
  final int viewId;
}

/// A native presentation state change, of a remote app window or of a window
/// whose title bar the interface draws.
class WindowStateChanged extends WindowEvent {
  const WindowStateChanged(this.viewId, this.state);
  final int viewId;
  final RemoteAppWindowState state;
}

/// The pointer came to, pressed or left a button of the title bar that the
/// interface draws. The system owns those buttons, so the view gets no pointer
/// events for them.
class TitleBarButtonChanged extends WindowEvent {
  const TitleBarButtonChanged(this.viewId, this.button, {this.pressed = false});
  final int viewId;

  /// The button under the pointer, or null.
  final TitleBarButton? button;
  final bool pressed;
}

/// Whether the native window is presented on the controller.
class WindowVisibilityChanged extends WindowEvent {
  const WindowVisibilityChanged(this.viewId, this.visible);
  final int viewId;
  final bool visible;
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

  /// [userInitiated] allows macOS to quit if the user is closing the last window.
  Future<void> closeWindow(int viewId, {bool userInitiated = false});
  Future<void> quitIfNoWindows();
  Future<void> focusWindow(int viewId);
  Future<void> setTitle(int viewId, String title);

  /// Gives the window the picture [png] as its icon (the one the task bar and the
  /// window switcher show), or its usual icon again where [png] is null. A system
  /// whose windows cannot have an icon of their own does nothing.
  Future<void> setIcon(int viewId, Uint8List? png);
  Future<void> setFullscreen(int viewId, bool value);
  Future<void> setMinSize(int viewId, Size size);

  /// Resizes the content area to [size] (logical pixels) from the window's
  /// top-left corner.
  Future<void> setContentSize(int viewId, Size size);

  /// Moves the window so its top-left corner is at [topLeft] (screen units).
  Future<void> moveWindow(int viewId, Offset topLeft);

  /// Starts a native window move that follows the pointer; call while the
  /// primary button is down.
  Future<void> startWindowDrag(int viewId);

  /// Zooms (maximises / restores) the window like a title bar double click.
  Future<void> zoomWindow(int viewId);

  /// Tells the system where the title bar that the interface draws is, and
  /// returns how the window stands. Only Windows needs it; null elsewhere.
  Future<({bool focused, bool maximized})?> setTitleBar(int viewId, TitleBarLayout layout);

  /// Does what a click on [button] of that title bar does.
  Future<void> pressTitleBarButton(int viewId, TitleBarButton button);

  /// Updates a remote app view using physical pixels.
  Future<void> updateRemoteAppWindow(int viewId, CreateWindowSpec spec);

  /// Moves a remote app view by [deltaPx] in physical pixels.

  /// Sets the native presentation state of a remote app window.
  Future<void> setRemoteAppWindowState(int viewId, RemoteAppWindowState state);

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
    final args = switch (call.arguments) {
      final Map<Object?, Object?> map => map,
      _ => const <Object?, Object?>{},
    };
    final id = args['viewId'] is int ? args['viewId'] as int : null;
    final remoteApp = args['remoteApp'] == true;
    double? finite(String key) {
      final value = args[key];
      return value is num && value.isFinite ? value.toDouble() : null;
    }

    switch (call.method) {
      case 'windowFocusChanged' when id != null && args['focused'] is bool:
        _events.add(WindowFocusChanged(id, args['focused'] as bool, remoteApp: remoteApp));
      case 'windowCloseRequested' when id != null:
        _events.add(WindowCloseRequested(id, remoteApp: remoteApp));
      case 'windowClosed' when id != null:
        _events.add(WindowClosed(id, remoteApp: remoteApp));
      case 'fullscreenChanged' when id != null && args['value'] is bool:
        _events.add(WindowFullscreenChanged(id, args['value'] as bool));
      case 'windowGeometryChanged' when id != null:
        final x = finite('x');
        final y = finite('y');
        final width = finite('width');
        final height = finite('height');
        final scale = finite('scale');
        final position = x != null && y != null ? Offset(x, y) : null;
        final resize =
            width != null && width > 0 && height != null && height > 0 && scale != null && scale > 0
            ? (contentSizePx: Size(width, height), scale: scale)
            : null;
        if (position != null || resize != null) {
          _events.add(WindowGeometryChanged(id, screenPositionPx: position, resize: resize));
        }
      case 'windowDragEnded' when id != null:
        _events.add(WindowDragEnded(id));
      case 'windowStateChanged' when id != null:
        final state = switch (args['state']) {
          'normal' => RemoteAppWindowState.normal,
          'minimized' => RemoteAppWindowState.minimized,
          'maximized' => RemoteAppWindowState.maximized,
          'fullscreen' => RemoteAppWindowState.fullscreen,
          _ => null,
        };
        if (state != null) _events.add(WindowStateChanged(id, state));
      case 'titleBarButtonChanged' when id != null:
        _events.add(
          TitleBarButtonChanged(
            id,
            TitleBarButton.values.asNameMap()[args['button']],
            pressed: args['pressed'] == true,
          ),
        );
      case 'windowVisibilityChanged' when id != null && args['visible'] is bool:
        _events.add(WindowVisibilityChanged(id, args['visible'] as bool));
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
      ..._windowArgs(s),
      'minWidth': s.minSize.width,
      'minHeight': s.minSize.height,
      'alwaysOnTop': s.alwaysOnTop,
      'resizable': s.resizable,
      'minimizable': s.minimizable,
      'activate': s.activate,
    });
    return (m!['viewId'] as num).toInt();
  }

  Map<String, Object?> _windowArgs(CreateWindowSpec s) => {
    'kind': s.kind.name,
    'width': s.size.width,
    'height': s.size.height,
    'x': ?s.topLeft?.dx,
    'y': ?s.topLeft?.dy,
    'title': s.title,
    if (s.kind.isRemoteApp) ...{
      'cornerRadiusPx': s.cornerRadiusPx,
      'ownerViewId': ?s.ownerViewId,
      'png': s.iconPng,
    },
  };

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // No native window layer (tests, unsupported platform).
    }
  }

  @override
  Future<void> closeWindow(int viewId, {bool userInitiated = false}) async {
    final binding = WidgetsBinding.instance;
    if (binding.framesEnabled && binding.platformDispatcher.views.any((v) => v.viewId == viewId)) {
      // The caller removed the view's content. Let it dispose its text input
      // connection while the platform can still address the Flutter view.
      await binding.endOfFrame;
    }
    await _call('closeWindow', {'viewId': viewId, if (userInitiated) 'userInitiated': true});
  }

  @override
  Future<void> quitIfNoWindows() => _call('quitIfNoWindows', {});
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
  Future<({bool focused, bool maximized})?> setTitleBar(int viewId, TitleBarLayout layout) async {
    Int32List flat(Iterable<Rect> rects) => Int32List.fromList([
      for (final r in rects)
        for (final edge in [r.left, r.top, r.right, r.bottom]) edge.round(),
    ]);
    final state = await _channel.invokeMapMethod<String, Object?>('setTitleBar', {
      'viewId': viewId,
      'captions': flat(layout.captions),
      'holes': flat(layout.holes),
      for (final entry in layout.buttons.entries) entry.key.name: flat([entry.value]),
    });
    return state == null
        ? null
        : (focused: state['focused'] == true, maximized: state['maximized'] == true);
  }

  @override
  Future<void> pressTitleBarButton(int viewId, TitleBarButton button) =>
      _call('pressTitleBarButton', {'viewId': viewId, 'button': button.name});
  @override
  Future<void> updateRemoteAppWindow(int viewId, CreateWindowSpec spec) => _channel
      .invokeMethod<void>('updateRemoteAppWindow', {'viewId': viewId, ..._windowArgs(spec)});
  @override
  Future<void> setRemoteAppWindowState(int viewId, RemoteAppWindowState state) => _channel
      .invokeMethod<void>('setRemoteAppWindowState', {'viewId': viewId, 'state': state.name});
  @override
  Future<void> showGhost(String title) => _call('showGhost', {'title': title});
  @override
  Future<void> hideGhost() => _call('hideGhost');
  @override
  Future<void> setAppearance(String appearance) => _call('setAppearance', {'value': appearance});
  @override
  Future<void> quit() => _call('quit');

  /// Native window visibility and system input idle time for automatic updates.
  Future<({bool visible, bool mainOpen, bool hasTray, Duration idle})> updatePresence() async {
    final state = (await _channel.invokeMapMethod<String, Object?>('updatePresence'))!;
    return (
      visible: state['visible'] as bool,
      mainOpen: state['mainOpen'] as bool,
      hasTray: state['hasTray'] as bool,
      idle: Duration(milliseconds: state['idleMillis'] as int),
    );
  }

  /// Signals that a replacement app reached its first usable frame.
  Future<void> acknowledgeUpdateLaunch() => _call('updateLaunchReady');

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
