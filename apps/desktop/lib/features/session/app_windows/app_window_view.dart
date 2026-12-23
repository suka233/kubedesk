import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../shell/app_view_memory.dart';
import '../../../util/labels.dart' show linkPathShortLabel, nameOrId;
import '../../../windowing/remote_app_windows.dart';
import '../../../windowing/window_controls.dart';
import '../../../windowing/workspace.dart' show Workspace;
import '../app_shell/app_shortcut_button.dart';
import '../app_shell/app_target.dart';
import '../app_shell/remote_app_shell.dart';
import '../app_view_cards.dart';
import '../app_view_text.dart';
import '../native_cursor.dart';
import '../session_app_view.dart';
import '../session_assist.dart';
import '../session_health.dart';
import '../session_input_state.dart';
import '../session_state_overlay.dart';
import '../session_streams.dart';
import '../session_view_state.dart';
import 'app_file_target.dart';
import 'app_window_first_picture.dart';
import 'app_window_geometry.dart';
import 'app_window_island.dart';
import 'app_window_keys.dart';
import 'app_window_link_watch.dart';
import 'app_window_note.dart';
import 'app_window_opening_cover.dart';
import 'app_window_picture.dart';
import 'app_window_picture_wait.dart';
import 'app_window_plate.dart';
import 'app_window_press.dart';
import 'session_app_windows.dart';

/// What a window of a remote app asks of its native window: the keyboard and the
/// state are the window's own; what belongs to the tab of a session is not there.
class _AppWindowControls implements WindowControls {
  _AppWindowControls(this._windows, this._window);

  final SessionAppWindows _windows;
  final AppLocalWindow _window;
  final ValueNotifier<bool> focusedNotifier = ValueNotifier(false);
  final ValueNotifier<bool> fullscreenNotifier = ValueNotifier(false);

  @override
  int get viewId => _window.viewId ?? -1;
  @override
  ValueListenable<bool> get focused => focusedNotifier;
  @override
  ValueListenable<bool> get fullscreen => fullscreenNotifier;
  @override
  Future<void> setFullscreen(bool value) => _windows.setWindowState(
    _window,
    value ? RemoteAppWindowState.fullscreen : RemoteAppWindowState.normal,
  );
  @override
  void closeTab(String tabId) {}
  @override
  void openCameraTab(
    RemoteSession session, {
    required String title,
    required FutureOr<void> Function() onClose,
  }) {}
  @override
  Future<bool> openDisplayWindow(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
  }) async => false;
  @override
  Future<bool> openDisplayTab(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
    required bool activate,
  }) async => false;
  @override
  Future<bool> openAppViewWindow(
    RemoteSession session, {
    required String title,
    Uint8List? icon,
    int? catalogId,
    required FutureOr<void> Function() onClose,
  }) async => false;
  @override
  void showSessionTab(RemoteSession session) => Workspace.instance.showSessionTab(session);
}

/// The content of the native window that stands for one window of a remote app: its
/// picture, at the size it was drawn, with the corners of a window; the pointer and
/// the keyboard of this computer going to it; the island at its top, in every window; and,
/// in the window that has the keyboard, the reminders of the other computer.
class AppWindowView extends StatefulWidget {
  const AppWindowView({super.key, required this.windows, required this.window});

  final SessionAppWindows windows;
  final AppLocalWindow window;

  @override
  State<AppWindowView> createState() => _AppWindowViewState();
}

class _AppWindowViewState extends State<AppWindowView> implements AppPressHost {
  late final SessionLive _live;
  SessionAssistLive? _assist;
  SessionHealthLive? _health;
  late final InputBlockLive _inputBlock;
  late final SessionViewState _view;
  late final AppWindowKeys _keys;
  late final AppWindowPress _press;
  late final AppFileTarget _files;
  late final _AppWindowControls _controls;
  final AppWindowIslandController _island = AppWindowIslandController();
  final AppWindowPictureWait _pictureWait = AppWindowPictureWait();
  late final AppWindowFirstPicture _first;
  late final AppWindowLinkWatch _link;
  final FocusNode _focus = FocusNode(debugLabel: 'remote app window');
  final GlobalKey _surface = GlobalKey();
  final NativeCursorSync _cursor = NativeCursorSync();
  double _ratio = 1;
  int _held = 0;
  Offset _lastLocal = Offset.zero;
  bool _inside = false;
  bool _plateDown = false;
  bool _introChecked = false;
  bool _imeScheduled = false;
  StreamSubscription<void>? _stageFrames;

  /// Where the island sits where there is nowhere to remember it.
  AppIslandDock _dockHere = AppIslandDock.center;

  // What the window says of asking for one more window of the app.
  AppWindowNoteContent? _note;
  Timer? _noteTimer;
  int _asking = 0;

  SessionAppWindows get _windows => widget.windows;
  AppLocalWindow get _window => widget.window;
  SessionAppView get _app => _windows.appView;
  RemoteSession get _session => _windows.session;

  @override
  void initState() {
    super.initState();
    _live = SessionLive(_session);
    final assistance = assistanceOf(_session);
    _assist = assistance == null ? null : SessionAssistLive(assistance);
    final health = _session.health;
    _health = health == null ? null : SessionHealthLive(health);
    _inputBlock = InputBlockLive(_live, _assist, _health);
    _link = AppWindowLinkWatch(state: _live.state, stats: _live.stats, link: _health?.link)
      ..addListener(_rebuild);
    _view = SessionViewState.of(_session);
    _keys = AppWindowKeys(_session);
    _press = AppWindowPress(this);
    _files = AppFileTarget(_session, () {
      _press.handoff();
      _held &= ~kPrimaryButton;
    }, _fileDropPoint);
    _files.api?.carets.addListener(_scheduleIme);
    _controls = _AppWindowControls(_windows, _window);
    _window.addListener(_onWindowChanged);
    _windows.addListener(_rebuild);
    _pictureWait.addListener(_rebuild);
    _watchPicture();
    _first = AppWindowFirstPicture(session: _session, stats: _live.stats)
      ..follow(_stream, stageWindowId: _stageInput)
      ..addListener(_rebuild);
    _live.stats.addListener(_onStats);
    if (_session case final AppViewStagePresentation stage) {
      _stageFrames = stage.appStageFrameChanges.listen((_) => _onStats());
    }
    _app.addListener(_onAppChanged);
    AppViewMemory.instance?.addListener(_rebuild);
    _inputBlock.addListener(_syncLive);
    _live.state.addListener(_syncLive);
    _live.cursor.addListener(_syncCursor);
    _focus.addListener(_syncLive);
    _syncControls();
    // The island is not there to be shown to before the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _introduceIsland();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _files.update(
      view: View.of(context).viewId,
      display: _stream,
      live: _inputAllowed,
      windowId: _stageInput,
    );
  }

  @override
  void dispose() {
    _window.removeListener(_onWindowChanged);
    _windows.removeListener(_rebuild);
    _live.stats.removeListener(_onStats);
    unawaited(_stageFrames?.cancel());
    _pictureWait
      ..removeListener(_rebuild)
      ..dispose();
    _first
      ..removeListener(_rebuild)
      ..dispose();
    _noteTimer?.cancel();
    _app.removeListener(_onAppChanged);
    AppViewMemory.instance?.removeListener(_rebuild);
    _inputBlock
      ..removeListener(_syncLive)
      ..dispose();
    _live.state.removeListener(_syncLive);
    _live.cursor.removeListener(_syncCursor);
    _focus.removeListener(_syncLive);
    _link
      ..removeListener(_rebuild)
      ..dispose();
    _press.cancel();
    _files.api?.carets.removeListener(_scheduleIme);
    _files.dispose();
    _keys.dispose();
    _cursor.release();
    _health?.dispose();
    _assist?.dispose();
    _live.dispose();
    _focus.dispose();
    _controls.focusedNotifier.dispose();
    _controls.fullscreenNotifier.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _syncControls() {
    _controls.focusedNotifier.value = _window.focused;
    _controls.fullscreenNotifier.value = _window.state == RemoteAppWindowState.fullscreen;
  }

  void _onWindowChanged() {
    _syncControls();
    if (_press.dragging && !_window.nativeDragging) {
      _press.nativeDragEnded();
      _held &= ~kPrimaryButton;
    }
    if (!_window.focused) {
      _press.cancel();
      _held = 0;
    } else if (!_window.closing && !_focus.hasFocus && !_island.menuOpen) {
      // (Not while the menu of the island has the keyboard: this runs all the time.)
      _focus.requestFocus();
    }
    _watchPicture();
    _first.follow(_stream, stageWindowId: _stageInput);
    _syncLive();
    _introduceIsland();
    _rebuild();
  }

  /// The window may have a size the picture it shows is not of yet.
  void _watchPicture() {
    if (_stream == null || _window.paused) {
      _pictureWait.noPicture();
    } else {
      _pictureWait.sizeIs(
        appWindowSizePx(_window.info),
        pictureSize: _window.info.stageCrop?.size ?? _window.info.captureRect.size,
      );
    }
  }

  void _onStats() {
    final stream = _stream;
    final session = _session;
    if (stream != null && _window.info.stageCrop != null && session is AppViewStagePresentation) {
      final stage = session as AppViewStagePresentation;
      final frame = stage.appStageFrame(stream);
      if (frame?.generation == _window.info.layoutGeneration) {
        _pictureWait.sampled(frame?.crops[_window.id]?.size);
      }
    } else {
      _pictureWait.sampled(stream == null ? null : _live.stats.value.displayFrameSizes[stream]);
    }
  }

  void _onAppChanged() {
    _introduceIsland();
    _rebuild();
  }

  /// The first time a person has a remote app, the island comes out for a moment so that
  /// they know it is there.
  void _introduceIsland() {
    if (_introChecked || !_window.focused || !_app.active) return;
    _introChecked = true;
    final memory = AppViewMemory.instance;
    if (memory == null || memory.toolbarIntroduced) return;
    memory.markToolbarIntroduced();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _island.peek();
    });
  }

  // Whether input is live ----------------------------------------------------

  int? get _stream => _window.info.streamId;
  int? get _stageInput => _window.info.stageCrop == null ? null : _window.id;

  bool get _connected => _live.connected;

  bool get _inputAllowed =>
      _connected &&
      !_window.closing &&
      _inputBlock.value == InputBlock.none &&
      _stream != null &&
      !_window.paused;

  bool get _viewOnly => _inputBlock.value == InputBlock.viewOnly;

  void _syncLive() {
    if (!mounted) return;
    final live = _inputAllowed && _window.focused && !_window.activating && _focus.hasFocus;
    _keys.update(
      live: live,
      mode: _view.inputMethodMode,
      viewId: View.of(context).viewId,
    );
    _files.update(
      view: View.of(context).viewId,
      display: _stream,
      live: _inputAllowed,
      windowId: _stageInput,
    );
    if (live) _scheduleIme();
    _syncCursor();
    if (!_inputAllowed) {
      _press.cancel();
      _held = 0;
    }
    _rebuild();
  }

  void _scheduleIme() {
    if (_imeScheduled) return;
    _imeScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _imeScheduled = false;
      if (!mounted) return;
      final box = _surface.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final remote = _files.api?.carets.value[_app.appViewId ?? 0];
      final rect =
          remote != null &&
              remote.displayId == _stream &&
              (_stageInput == null ||
                  remote.windowId == _window.id ||
                  _window.children.any((child) => child.windowId == remote.windowId))
          ? remote.rect
          : null;
      _keys.place(
        size: box.size,
        transform: box.getTransformTo(null),
        caret: rect == null
            ? AppWindowKeys.caretAt(_lastLocal, box.size)
            : AppWindowKeys.fitCaret(
                Rect.fromLTWH(
                  rect.left / _ratio,
                  rect.top / _ratio,
                  rect.width / _ratio,
                  rect.height / _ratio,
                ),
                Offset.zero & box.size,
              ),
      );
    });
    binding.ensureVisualUpdate();
  }

  /// The pointer takes the shape of the other computer's cursor while it is over the
  /// window, where the two computers agreed to it.
  void _syncCursor() {
    final c = _live.cursor.value;
    final shape = c.shape;
    if (_session.cursorFollow &&
        _inside &&
        _inputAllowed &&
        _window.focused &&
        c.visible &&
        shape != null) {
      final scale = _window.info.pixelsPerPoint;
      _cursor.show(shape, c.hotspot, scale > 0 ? scale : 1);
    } else {
      _cursor.release();
    }
  }

  // The pointer -------------------------------------------------------------

  /// How much the picture is stretched to fill the window just now (one, one but while the
  /// user has just changed the size, and the other computer has not caught up).
  Offset get _stretch {
    final box = _surface.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return const Offset(1, 1);
    return windowStretchOf(box.size, _window.info, _ratio);
  }

  /// [local] as it would be where the picture is not stretched: the other computer's
  /// pointer is where it is in the picture, not in the view.
  Offset _unstretch(Offset local) {
    final stretch = _stretch;
    return Offset(local.dx / stretch.dx, local.dy / stretch.dy);
  }

  (int, int) _point(Offset local) => hostPoint(_unstretch(local), _ratio);

  (int, int)? _fileDropPoint(Offset viewPoint) {
    final box = _surface.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final local = box.globalToLocal(viewPoint);
    return (Offset.zero & box.size).contains(local) ? _point(local) : null;
  }

  /// The plate over the badge that the other computer's system draws on the window: its
  /// pointer is not the window's. A press there is a press on the title bar (it drags the
  /// window, two of them maximize it), and nothing of it, nor of a move or a wheel, goes to
  /// the other computer, where it would be on the badge.
  Rect? get _plate => AppWindowPlateLayout.of(_window.info, _ratio, stretch: _stretch)?.plate;

  bool _onPlate(Offset local) => _plate?.contains(local) ?? false;

  Offset _at(Offset local) {
    final (x, y) = _point(local);
    return Offset(x.toDouble(), y.toDouble());
  }

  MouseButton _mapped(MouseButton button) {
    if (!_view.swapMouseButtons) return button;
    return switch (button) {
      MouseButton.left => MouseButton.right,
      MouseButton.right => MouseButton.left,
      _ => button,
    };
  }

  @override
  Future<bool> probe(Offset at) => _windows.probeDrag(_window, at.dx.round(), at.dy.round());

  @override
  void sendButton(Offset at, {required bool down}) {
    final stream = _stream;
    if (stream == null || !_inputAllowed) return;
    _windows.sender.button(
      stream,
      at.dx.round(),
      at.dy.round(),
      _mapped(MouseButton.left),
      down: down,
      windowId: _stageInput,
    );
  }

  @override
  void sendMove(Offset at) {
    final stream = _stream;
    if (stream == null || !_inputAllowed) return;
    _windows.sender.move(stream, at.dx.round(), at.dy.round(), windowId: _stageInput);
  }

  @override
  void startNativeDrag() => _windows.startNativeDrag(_window);

  @override
  void toggleMaximized() => _windows.toggleMaximized(_window);

  static const _buttonBits = <int, MouseButton>{
    kPrimaryButton: MouseButton.left,
    kSecondaryButton: MouseButton.right,
    kMiddleMouseButton: MouseButton.middle,
    kBackMouseButton: MouseButton.back,
    kForwardMouseButton: MouseButton.forward,
  };

  int _maskOf(PointerEvent e) {
    if (e.kind == PointerDeviceKind.touch || e.kind == PointerDeviceKind.stylus) {
      return e is PointerUpEvent || e is PointerCancelEvent ? 0 : kPrimaryButton;
    }
    // A press that reports no button is the main one.
    return e is PointerDownEvent && e.buttons == 0 ? kPrimaryButton : e.buttons;
  }

  void _onPointer(PointerEvent e) {
    if (_files.pointer(e)) return;
    _lastLocal = e.localPosition;
    if (e is PointerDownEvent) _wantKeyboard();
    switch (e) {
      case PointerDownEvent() || PointerMoveEvent() || PointerUpEvent():
        _buttons(e);
      case PointerHoverEvent():
        if (!_onPlate(e.localPosition)) _press.hover(_at(e.localPosition));
      case PointerCancelEvent():
        _press.cancel();
        _held = 0;
      case PointerScrollEvent():
        _wheel(e.localPosition, e.scrollDelta.dx, e.scrollDelta.dy);
      case PointerPanZoomUpdateEvent():
        _wheel(e.localPosition, -e.panDelta.dx, -e.panDelta.dy);
      default:
        break;
    }
    if (_keys.live) _scheduleIme();
  }

  void _wantKeyboard() {
    if (!_focus.hasFocus) _focus.requestFocus();
  }

  /// A press, a move with a button down, or a release: the buttons that changed go to
  /// the other computer (the main one by what [AppWindowPress] decides), the move
  /// after them.
  void _buttons(PointerEvent e) {
    final mask = _maskOf(e);
    final changed = mask ^ _held;
    final at = _at(e.localPosition);
    final onPlate = _onPlate(e.localPosition);
    _held = mask;
    for (final entry in _buttonBits.entries) {
      if (changed & entry.key == 0) continue;
      final down = mask & entry.key != 0;
      if (entry.key == kPrimaryButton) {
        if (down) {
          _plateDown = onPlate;
          if (onPlate) {
            _press.down(at, nativeTitle: true, maybeTitle: false, viewOnly: true);
          } else if (_view.swapMouseButtons) {
            if (_inputAllowed) sendButton(at, down: true);
          } else {
            final info = _window.info;
            final points = _unstretch(e.localPosition) * (_ratio / info.pixelsPerPoint);
            final titleBar = info.titleBar;
            final overButton = info.windowButtons?.contains(points) ?? false;
            _press.down(
              at,
              nativeTitle: !overButton && (titleBar?.contains(points) ?? false),
              maybeTitle: !overButton && titleBar == null && mayBeTitleBar(info, at.dy.round()),
              viewOnly: _viewOnly,
            );
          }
        } else if (_view.swapMouseButtons && !_plateDown) {
          if (_inputAllowed) sendButton(at, down: false);
        } else {
          _plateDown = false;
          _press.up(at);
        }
      } else if (_inputAllowed && !onPlate) {
        final stream = _stream;
        if (stream != null) {
          _windows.sender.button(
            stream,
            at.dx.round(),
            at.dy.round(),
            _mapped(entry.value),
            down: down,
            windowId: _stageInput,
          );
        }
      }
    }
    if (changed == 0 || e is PointerMoveEvent) _press.move(at);
  }

  void _wheel(Offset local, double dx, double dy) {
    final stream = _stream;
    if (stream == null || !_inputAllowed || _onPlate(local)) return;
    final (x, y) = _point(local);
    _windows.sender.wheel(stream, x, y, dx * _ratio, dy * _ratio, windowId: _stageInput);
  }

  // The keyboard ------------------------------------------------------------

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final keys = HardwareKeyboard.instance;
      if (event.physicalKey == PhysicalKeyboardKey.keyT &&
          keys.isControlPressed &&
          keys.isAltPressed &&
          keys.isShiftPressed) {
        _island.openMenu();
        return KeyEventResult.handled;
      }
    }
    return _keys.handle(event);
  }

  void _focusPicture() {
    if (mounted) _focus.requestFocus();
  }

  // The island ----------------------------------------------------------------

  /// The key the island's place is remembered under for this app on this device: the app's
  /// identifier where the other computer gave one (see [AppViewLaunch.memoryKey]).
  String? get _memoryKey => _app.launch?.memoryKey;

  AppIslandDock get _dock {
    final key = _memoryKey;
    final remembered = key == null
        ? null
        : AppViewMemory.instance?.islandDock(_session.peerId, key);
    return remembered ?? _dockHere;
  }

  void _dockChanged(AppIslandDock dock) {
    _dockHere = dock;
    final key = _memoryKey;
    if (key != null) AppViewMemory.instance?.rememberIslandDock(_session.peerId, key, dock);
    _rebuild();
  }

  /// Closes every window of the app on this computer, as closing each of them does: the
  /// app goes on running over there, and ends here with the last of them.
  void _closeAll() {
    for (final window in _windows.windows.toList()) {
      unawaited(_windows.closeLocal(window));
    }
  }

  /// More windows of the app, from the menu of the island: the other computer brings them,
  /// and each comes up as a window of its own. A request that takes a moment says it is under
  /// way, and one that did not work says why, here where the person asked.
  Future<void> _askForWindow(Future<void> Function() ask) async {
    _asking++;
    if (_note == null) {
      _noteTimer?.cancel();
      _noteTimer = Timer(kAppWindowNoteDelay, () => _setNote(const AppWindowNoteContent.busy()));
    }
    String? failure;
    var failed = false;
    try {
      await ask();
    } on Object catch (error) {
      failed = true;
      failure = error is KdError ? error.code : null;
    }
    _asking--;
    if (!mounted) return;
    _noteTimer?.cancel();
    if (!failed) {
      if (_asking == 0) _setNote(null);
      return;
    }
    final l = context.l10n;
    _setNote(AppWindowNoteContent.failed(l.appWindowOpenFailed(appViewReasonText(l, failure))));
    _noteTimer = Timer(kAppWindowNoteTime, () => _setNote(null));
  }

  void _setNote(AppWindowNoteContent? note) {
    if (mounted) setState(() => _note = note);
  }

  /// Where the left-docked island begins: past the plate over the sharing badge, or past
  /// where the badge would be if the window has no plate.
  double _clearLeft(AppWindowPlateLayout? plate) {
    if (plate != null) return plate.plate.right + 8;
    final k = _window.info.pixelsPerPoint / _ratio;
    return (kAppBadgeExtent.right + kAppBadgeMargin) * k + 8;
  }

  /// The window has no picture yet, and there is none to wait for where it is paused.
  bool get _awaitingPicture => !_first.shown && !_window.paused;

  void _refreshPicture() {
    _first.retry();
    _windows.refreshPicture(_window);
  }

  /// What stands over the window until its first picture has come (or says why it did not).
  Widget _openingCover(BuildContext context) {
    final l = context.l10n;
    final failure = _first.failure;
    final name = _app.appName ?? _window.info.title;
    final title = _window.info.title.trim();
    return Positioned.fill(
      child: AppWindowOpeningCover(
        appName: name,
        appIcon: _window.icon ?? _app.launch?.icon,
        windowTitle: title.toLowerCase() == name.trim().toLowerCase() ? null : title,
        pictureShown: !_awaitingPicture,
        failure: failure == null ? null : appWindowFailureText(l, failure),
        onRetry: _refreshPicture,
      ),
    );
  }

  Widget _islandOf(BuildContext context, AppWindowPlateLayout? plate, Offset stretch) {
    final l = context.l10n;
    final launch = _app.launch;
    final device = nameOrId(_session.peerName, _session.peerId);
    final target = launch == null ? null : AppTarget.of(_session, launch.app, deviceName: device);
    final shortcuts = target != null && target.canLink && RemoteAppShell.instance != null
        ? AppShortcutSubmenu(target: target, tokens: KdTokens.dark)
        : null;
    final fullscreen = _window.state == RemoteAppWindowState.fullscreen;
    final keyMapping = _app.keyMapping;
    final memory = AppViewMemory.instance;
    return ValueListenableBuilder<SessionStats>(
      valueListenable: _live.stats,
      builder: (context, stats, _) => AppWindowIsland(
        controller: _island,
        presence: _window.presence,
        framesPerSecond: _window.framesPerSecond,
        picture: _first.failure != null
            ? AppIslandPicture.failed
            : _awaitingPicture
            ? AppIslandPicture.waiting
            : AppIslandPicture.ready,
        // The size is being changed, or the picture is not of the window's size: stretched to
        // it (the view is larger or smaller than the picture), or the old one, until the new
        // one comes.
        sizing: _window.sizing || stretch != const Offset(1, 1) || _pictureWait.waiting,
        paused: _window.paused,
        link: _link.value,
        maximized: _window.maximized,
        style: memory?.islandStyle ?? AppIslandStyle.capsule,
        hoverExpand: memory?.islandHoverExpand ?? true,
        dock: _dock,
        clearLeft: _clearLeft(plate),
        appName: _app.appName ?? _window.info.title,
        deviceName: device,
        connectionDetail: [
          linkPathShortLabel(l, stats.path, route: stats.directRoute),
          l.sessionUnitMs(stats.rttMs),
        ].join(' · '),
        canQuit: _windows.canQuitApplication,
        keyMapping: keyMapping?.enabled,
        fullscreen: fullscreen,
        quality: _session.quality,
        extraMenuItems: [?shortcuts],
        otherWindows: _app.otherWindows,
        canOpenNewWindow: _app.canOpenNewWindow,
        onOpenWindow: (windowId) => unawaited(_askForWindow(() => _app.openWindow(windowId))),
        onOpenNewWindow: () => unawaited(_askForWindow(_app.openNewWindow)),
        onDragStart: () => _windows.startNativeDrag(_window),
        onMinimize: () => unawaited(_windows.minimize(_window)),
        onToggleMaximize: () => _windows.toggleMaximized(_window),
        onClose: () => unawaited(_windows.closeLocal(_window)),
        onQuit: () => unawaited(_windows.quitApplication()),
        onCloseAll: _windows.windows.length > 1 ? _closeAll : null,
        onRefresh: _refreshPicture,
        onFullDesktop: () => unawaited(_app.showFullDesktop(_controls)),
        onToggleFullscreen: () => unawaited(_controls.setFullscreen(!fullscreen)),
        onKeyMappingChanged: (on) => unawaited(_app.setKeyMapping(on)),
        onQualityChanged: (preset) => unawaited(_session.setQuality(preset).whenComplete(_rebuild)),
        onStyleChanged: memory?.setIslandStyle,
        onDockChanged: _dockChanged,
        onActionDone: _focusPicture,
      ),
    );
  }

  // Build -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    _ratio = MediaQuery.devicePixelRatioOf(context);
    final info = _window.info;
    final stream = info.streamId;
    final t = context.kd;
    final first = _windows.focusedWindow == _window;
    final radius = _window.maximized ? 0.0 : appWindowCornerPx(info) / _ratio;
    return WindowScope(
      controls: _controls,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Material(
          type: MaterialType.transparency,
          // The picture fills the window; while the size was just changed, and the other
          // computer has not laid the window out at it yet, it is stretched to.
          child: LayoutBuilder(
            builder: (context, box) {
              final stretch = windowStretchOf(box.biggest, info, _ratio);
              final plate = AppWindowPlateLayout.of(info, _ratio, stretch: stretch);
              final picture = ColoredBox(
                color: t.surface,
                child: stream == null
                    ? const SizedBox.expand()
                    : info.stageCrop != null
                    ? AppStageWindowPicture(
                        session: _session,
                        window: info,
                        pixelRatio: _ratio,
                        cornerPx: _window.maximized ? 0 : appWindowCornerPx(info),
                      )
                    : AppWindowPicture(
                        session: _session,
                        streamId: stream,
                        picturePx: info.captureRect.size,
                        region: windowRegionInPicture(info),
                        pixelRatio: _ratio,
                        cornerPx: _window.maximized ? 0 : appWindowCornerPx(info),
                        stretch: stretch,
                        showFailure: !_first.shown,
                      ),
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  Focus(
                    focusNode: _focus,
                    autofocus: true,
                    onKeyEvent: _onKey,
                    child: Listener(
                      key: _surface,
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: _onPointer,
                      onPointerMove: _onPointer,
                      onPointerUp: _onPointer,
                      onPointerHover: _onPointer,
                      onPointerCancel: _onPointer,
                      onPointerSignal: _onPointer,
                      onPointerPanZoomUpdate: _onPointer,
                      child: MouseRegion(
                        onEnter: (_) {
                          _inside = true;
                          _syncCursor();
                        },
                        onExit: (_) {
                          _inside = false;
                          _syncCursor();
                        },
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            picture,
                            if (_window.paused) _PausedCover(title: info.title),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // The patch over the badge that the other computer's system puts on top
                  // of the window's own buttons.
                  if (plate != null && stream != null)
                    AppWindowBadgeCover(
                      layout: plate,
                      session: _session,
                      streamId: stream,
                      picturePx: info.captureRect.size,
                      region: windowRegionInPicture(info),
                      pixelRatio: _ratio,
                    ),
                  _openingCover(context),
                  if (!_connected)
                    Positioned.fill(
                      child: SessionStateOverlay(
                        state: _live.state.value,
                        peerName: _session.peerName,
                        hasPicture: true,
                      ),
                    ),
                  ListenableBuilder(
                    listenable: _files,
                    builder: (context, _) => _files.hint(context),
                  ),
                  // Over all of it, so that the window can be moved and closed where the
                  // connection is cut. What goes on in it is not the other computer's.
                  _islandOf(context, plate, stretch),
                  if (first)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 16,
                      child: Align(
                        alignment: Alignment.bottomRight,
                        child: AppViewToasts(
                          notice: _app.notice,
                          resizing: false,
                          onFullDesktop: () {
                            _app.dismissNotice();
                            unawaited(_app.showFullDesktop(_controls));
                          },
                          onDismiss: () {
                            _app.dismissNotice();
                            _focusPicture();
                          },
                        ),
                      ),
                    ),
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 16,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: AnimatedSwitcher(
                        duration: KdTokens.fast,
                        child: _note == null
                            ? const SizedBox.shrink(key: ValueKey('app-window-no-note'))
                            : AppWindowNote(
                                key: ValueKey('app-window-note-${_note!.busy}'),
                                content: _note!,
                              ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// What stands in the place of a window's picture while the other computer has
/// stopped sending it, as it keeps a limited number of windows running: calm, and it
/// says how to get the window back.
class _PausedCover extends StatelessWidget {
  const _PausedCover({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    return Semantics(
      container: true,
      label: l.appWindowPaused,
      child: ColoredBox(
        key: const ValueKey('app-window-paused'),
        color: t.surface.withValues(alpha: 0.92),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(KdTokens.s24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (title.isNotEmpty) ...[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.labelMedium!.copyWith(color: t.textTertiary),
                  ),
                  const SizedBox(height: KdTokens.s12),
                ],
                Icon(Icons.pause_circle_outline_rounded, size: 28, color: t.textTertiary),
                const SizedBox(height: KdTokens.s8),
                Text(
                  l.appWindowPaused,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall!.copyWith(color: t.textSecondary),
                ),
                const SizedBox(height: KdTokens.s4),
                Text(
                  l.appWindowPausedHint,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The content of the native window of a menu or a drop-down list that reaches out of
/// its window: the part of the window's picture the menu is. Its pointer is the
/// window's, at the menu's place in it; it never has the keyboard.
class AppPopupView extends StatefulWidget {
  const AppPopupView({super.key, required this.windows, required this.popup});

  final SessionAppWindows windows;
  final AppLocalPopup popup;

  @override
  State<AppPopupView> createState() => _AppPopupViewState();
}

class _AppPopupViewState extends State<AppPopupView> {
  double _ratio = 1;
  int _held = 0;

  SessionAppWindows get _windows => widget.windows;
  AppLocalPopup get _popup => widget.popup;

  @override
  void initState() {
    super.initState();
    _popup.addListener(_rebuild);
  }

  @override
  void dispose() {
    _popup.removeListener(_rebuild);
    if (_held != 0) _release();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  int? get _stageInput => _popup.parent.stageCrop == null ? null : _popup.parent.windowId;

  AppLocalWindow? get _owner => _windows.windowById(_popup.parent.windowId);

  /// The menu's place in the window it belongs to.
  Offset get _origin => _popup.parent.contentRectOf(_popup.info).topLeft;

  bool get _allowed => _windows.session.currentState.kind == SessionStateKind.connected;

  void _release() {
    final stream = _popup.parent.streamId;
    if (stream == null) return;
    for (final entry in _bits.entries) {
      if (_held & entry.key != 0) {
        _windows.sender.button(
          stream,
          _origin.dx.round(),
          _origin.dy.round(),
          entry.value,
          down: false,
          windowId: _stageInput,
        );
      }
    }
    _held = 0;
  }

  static const _bits = <int, MouseButton>{
    kPrimaryButton: MouseButton.left,
    kSecondaryButton: MouseButton.right,
    kMiddleMouseButton: MouseButton.middle,
    kBackMouseButton: MouseButton.back,
    kForwardMouseButton: MouseButton.forward,
  };

  void _onPointer(PointerEvent e) {
    final stream = _popup.parent.streamId;
    if (stream == null || !_allowed || _owner == null) return;
    final (x, y) = hostPoint(e.localPosition, _ratio, origin: _origin);
    switch (e) {
      case PointerDownEvent() || PointerMoveEvent() || PointerUpEvent():
        final mask = e is PointerUpEvent && e.buttons == 0
            ? 0
            : (e.buttons == 0 ? kPrimaryButton : e.buttons);
        final changed = mask ^ _held;
        _held = mask;
        for (final entry in _bits.entries) {
          if (changed & entry.key != 0) {
            _windows.sender.button(
              stream,
              x,
              y,
              entry.value,
              down: mask & entry.key != 0,
              windowId: _stageInput,
            );
          }
        }
        if (changed == 0) _windows.sender.move(stream, x, y, windowId: _stageInput);
      case PointerHoverEvent():
        _windows.sender.move(stream, x, y, windowId: _stageInput);
      case PointerScrollEvent():
        _windows.sender.wheel(
          stream,
          x,
          y,
          e.scrollDelta.dx * _ratio,
          e.scrollDelta.dy * _ratio,
          windowId: _stageInput,
        );
      case PointerCancelEvent():
        _release();
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    _ratio = MediaQuery.devicePixelRatioOf(context);
    final parent = _popup.parent;
    final stream = parent.streamId;
    final region = popupRegionInPicture(parent, _popup.info);
    final radius = appPopupCornerPx(parent);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius / _ratio),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointer,
        onPointerMove: _onPointer,
        onPointerUp: _onPointer,
        onPointerHover: _onPointer,
        onPointerCancel: _onPointer,
        onPointerSignal: _onPointer,
        child: stream == null
            ? const SizedBox.expand()
            : _popup.info.stageCrop != null
            ? AppStageWindowPicture(
                session: _windows.session,
                window: _popup.info,
                pixelRatio: _ratio,
                cornerPx: radius,
              )
            : AppWindowPicture(
                session: _windows.session,
                streamId: stream,
                picturePx: parent.captureRect.size,
                region: region,
                pixelRatio: _ratio,
                cornerPx: radius,
                showFailure: false,
              ),
      ),
    );
  }
}
