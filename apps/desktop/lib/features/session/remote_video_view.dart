import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerHoverEvent, kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart'
    show KeyDownEvent, LogicalKeyboardKey, MissingPluginException, PlatformException;
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart' show NativeKubeDeskClient;
import 'package:kd_ui/kd_ui.dart';

import '../../windowing/window_controls.dart';
import '../../windowing/window_host.dart';
import '../annotation/annotation_live.dart';
import '../annotation/ink_authors.dart';
import '../annotation/ink_painters.dart';
import '../annotation/shared_ink.dart';
import '../collaboration/collaboration_live.dart';
import '../collaboration/collaboration_overlay.dart';
import '../collaboration/follow_live.dart';
import 'app_windows/app_file_target.dart';
import 'app_windows/app_window_keys.dart';
import 'display_layout.dart';
import 'display_picture.dart';
import 'native_cursor.dart';
import 'remote_keyboard.dart';
import 'remote_pointer.dart';
import 'session_displays.dart';
import 'session_input_state.dart';
import 'session_pointer_lock.dart';
import 'session_streams.dart';
import 'video_geometry.dart';

/// Thickness of the scrollbars of the original-size mode.
const double _scrollbarGutter = 14;

/// Shows the remote screen of [session] and forwards mouse, keyboard and
/// input-method text to it.
///
/// Pixels come from the native texture when the session has one, otherwise
/// from its frame stream. Input is live while the session is connected, not
/// blocked (view-only, or no control granted by the other side), the tab is
/// the visible one of its window, the window has focus and the picture owns
/// keyboard focus. Whenever one of these stops being true every key and mouse
/// button is released on the remote side.
///
/// Which pointer the user sees over the picture depends on the session.
///
/// With cursor follow negotiated, a live picture keeps the user's own pointer,
/// which follows the hand at once. It takes the shape of the other computer's
/// cursor where the platform allows (the system arrow otherwise), and the
/// remote cursor is drawn in the picture only where somebody else moved it,
/// until the user moves the pointer again. The system pointer is back whenever
/// the pointer leaves the picture or input is not live.
///
/// Without it, the platform pointer is hidden over the picture only when the
/// remote cursor can stand in for it: input is live and the remote cursor has
/// a known shape. Otherwise the user keeps a pointer they can see.
///
/// While annotation is on ([annotation]) the mouse draws instead of controlling:
/// nothing is forwarded, neither mouse nor keyboard, the pointer is a pen over
/// the picture, and a drag makes a mark that is drawn here at once. The marks
/// are laid onto the picture, so they stay where they were drawn when the
/// window is resized, the scale mode changes or another display is shown.
///
/// By default the picture is the session's own: the display it is switched to.
/// With [displayId] it shows that one display of the session, whichever display
/// the session is switched to, and the pointer moves go to that display. With
/// [tiled] it shows all the displays of the other computer side by side the way
/// they are arranged there, and the pointer goes to the display it is over.
class RemoteVideoView extends StatefulWidget {
  const RemoteVideoView({
    super.key,
    required this.session,
    required this.live,
    this.scaleMode = VideoScaleMode.fit,
    this.showRemoteCursor = true,
    this.swapMouseButtons = false,
    this.inputMethodMode = InputMethodMode.local,
    this.focusNode,
    this.inputBlock,
    this.inputWarning,
    this.onBlockedInput,
    this.annotation,
    this.sharedInk,
    this.collaboration,
    this.displayId,
    this.tiled = false,
    this.holdSize,
    this.heldPicture = false,
    this.remoteApp = false,
    this.appViewId = 0,
  });

  final RemoteSession session;
  final bool remoteApp;

  /// The application whose caret belongs to this picture. Legacy views use zero.
  final int appViewId;

  /// While set, the picture is laid out as if the display had this size, whatever
  /// size it reports: the window of a remote app holds the shape of the picture
  /// for as long as the other computer takes to follow a new size, so that the
  /// old picture is scaled, not stretched.
  final Size? holdSize;

  /// The picture is the last one of a display that is not the one the session is
  /// on any more, kept until the new one has its first (see [holdSize]). It is
  /// not live: the pointer is not forwarded, and the cursor of the other computer
  /// is not drawn on it, as neither belongs to what is shown.
  final bool heldPicture;

  /// Shows this display of the session instead of the session's own picture.
  final int? displayId;

  /// Shows all displays in one picture, always fitted into the window.
  final bool tiled;

  /// Live values of [session]; owned by the caller.
  final SessionLive live;
  final VideoScaleMode scaleMode;

  /// Show the remote cursor: drawn in the picture, and as the shape of the
  /// user's own pointer when cursor follow is on. Off, the user only ever has
  /// their own system pointer over the picture.
  final bool showRemoteCursor;

  /// Exchange the left and right buttons sent to the other computer.
  final bool swapMouseButtons;

  /// Whose input method composes the text. With the other computer's, this
  /// computer's is not connected to the picture and every key goes out as the
  /// physical key it is.
  final InputMethodMode inputMethodMode;
  final FocusNode? focusNode;

  /// Why input is not sent, when the page knows more than the view-only
  /// switch (for example what the other side granted). Without it the view
  /// only looks at the view-only switch.
  final ValueListenable<InputBlock>? inputBlock;

  /// Whether the other computer says it may not apply the input it gets. The
  /// input is sent all the same; [onBlockedInput] only hears of the attempt so
  /// the page can warn.
  final bool Function()? inputWarning;

  /// Called when the user tries to act on a picture that does not send input,
  /// or whose input the other computer may not apply ([inputWarning]).
  final ValueChanged<InputAttempt>? onBlockedInput;

  /// The whiteboard of the session; null where there is none. While it is on,
  /// the picture draws marks and sends no input.
  final AnnotationLive? annotation;

  /// What the other people drew on the shared whiteboard; null where there is
  /// none. It is drawn whether or not this viewer annotates.
  final SharedInkLive? sharedInk;

  /// The people in the session; null where there is none. While several are
  /// connected the picture shows their pointers and signals, and who operates
  /// the real cursor. A viewer who is not the one operating keeps their own
  /// pointer: what they move does not move the other computer's cursor.
  final CollaborationLive? collaboration;

  @override
  State<RemoteVideoView> createState() => _RemoteVideoViewState();
}

class _RemoteVideoViewState extends State<RemoteVideoView> with TickerProviderStateMixin {
  static int _nextImeOwner = 0;

  /// How fast the view catches up with the operator's cursor, in seconds: the
  /// time in which it closes all but a third of what is left of the way.
  static const double _followTau = 0.15;

  /// The part of the view, from each edge, in which the operator's cursor makes
  /// it move. The middle of the view, the rest, is left alone.
  static const double _followMargin = 0.15;

  /// How long the picture takes to come in after it followed the operator to
  /// another display.
  static const Duration _followFadeTime = Duration(milliseconds: 200);

  late FocusNode _focusNode;
  bool _ownsFocusNode = false;
  late RemoteKeyboard _keyboard;
  late ImeBridge _ime;
  late RemotePointer _pointer;
  AppFileTarget? _fileTarget;
  final ScrollController _h = ScrollController();
  final ScrollController _v = ScrollController();
  final GlobalKey _boxKey = GlobalKey();

  VideoLayout? _layout;
  TiledLayout? _tiles;
  Size _viewport = Size.zero;
  ValueListenable<bool>? _windowFocused;
  bool _tabActive = true;
  bool _pointerLive = false;
  bool _keyLive = false;
  bool _wantsFocus = true;
  bool _geometryScheduled = false;
  late int _viewId;
  final int _imeOwner = ++_nextImeOwner;
  int? _imeSuppressedView;
  final NativeCursorSync _native = NativeCursorSync();
  bool _pointerInside = false;
  late final _pointerLock = SessionPointerLock.of(widget.session);
  late final _lockSurface = PointerLockSurface(
    geometry: _pointerLockGeometry,
    prepare: _preparePointerLock,
  );
  bool _lockGeometryScheduled = false;

  bool get _pointerCaptured => _pointerLock.captures(_lockSurface);
  bool get _pointerLocked => _pointerCaptured && _pointerLock.locked.value;

  /// Where the pen is over the view while annotating, null while it is not over
  /// the picture.
  final ValueNotifier<Offset?> _pen = ValueNotifier(null);

  /// The pointer that draws the stroke that is under way.
  int? _drawingPointer;

  /// Where somebody else moved the other computer's cursor, in remote pixels,
  /// while cursor follow is live; null after the user moved the pointer.
  final ValueNotifier<Offset?> _externalAt = ValueNotifier(null);

  // Following the operator: the picture coming in after a switch of display, the
  // glide of the zoomed-in view, and what tells our moves from the viewer's.
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: _followFadeTime,
    value: 1,
  );
  late final Ticker _followTicker = createTicker(_onFollowTick);
  Duration? _followLast;
  bool _followMoving = false;
  bool _followReportPending = false;
  bool _reducedMotion = false;
  int? _shownBefore;

  /// Where the user's pointer last put the remote cursor.
  Offset? _lastSent;
  Timer? _edgeTimer;
  Offset _edgeDirection = Offset.zero;
  Offset _lastLocal = Offset.zero;

  SessionLive get _data => widget.live;

  SessionDisplayAccess? get _access => widget.session.displayAccess;

  /// All displays are shown in one picture.
  bool get _tiledMode => widget.tiled && _access != null;

  VideoScaleMode get _mode => _tiledMode ? VideoScaleMode.fit : widget.scaleMode;

  RemoteDisplay? _displayById(int? id) {
    for (final d in _data.displays.value) {
      if (d.id == id) return d;
    }
    return null;
  }

  /// The display this picture is about; with several on screen, the one the
  /// remote cursor is on.
  RemoteDisplay? get _shownDisplay {
    if (_tiledMode) {
      return _displayById(_data.cursor.value.displayId) ?? _data.displays.value.firstOrNull;
    }
    final id = widget.displayId;
    return id == null
        ? _displayById(SessionDisplayViews.of(widget.session)?.mainDisplayId) ??
              _data.currentDisplay
        : _displayById(id);
  }

  /// Everything that decides whether input is live and so which pointer and
  /// cursor the user sees.
  Listenable get _inputChanges => Listenable.merge([
    _data.state,
    _data.viewOnly,
    widget.inputBlock,
    widget.annotation,
    widget.collaboration,
    _pointerLock.locked,
  ]);

  /// Several people are connected and this viewer is not the one operating.
  bool get _spectating => widget.collaboration?.spectating ?? false;

  /// The picture sends no input, so the pointer of this viewer is told to the
  /// others in a message of its own, and a click is a signal.
  bool get _spectatorSends =>
      (widget.collaboration?.multi ?? false) &&
      _data.connected &&
      _tabActive &&
      !_annotating &&
      (_block == InputBlock.viewOnly || _block == InputBlock.hostDenied);

  /// Annotation is on: the mouse draws, and nothing is sent.
  bool get _annotating => widget.annotation?.active ?? false;

  @override
  void initState() {
    super.initState();
    _bindFocusNode();
    _createInput();
    if (widget.remoteApp) {
      final files = _fileTarget = AppFileTarget(widget.session, _pointer.handoff, _fileDropPoint);
      files.api?.carets.addListener(_scheduleImeGeometry);
    }
    _data.state.addListener(_syncLive);
    _data.viewOnly.addListener(_syncLive);
    widget.inputBlock?.addListener(_syncLive);
    widget.annotation?.addListener(_syncLive);
    widget.collaboration?.addListener(_onCollaboration);
    widget.collaboration?.follow.targetChanges.addListener(_onFollowTarget);
    _data.cursor.addListener(_onCursor);
    _data.displays.addListener(_onDisplayChange);
    _data.activeDisplay.addListener(_onDisplayChange);
    widget.session.gameMode.addListener(_onGameModeChanged);
    _pointerLock.locked.addListener(_onPointerLockChanged);
    _shownBefore = _shownDisplay?.id;
    _h.addListener(_scheduleImeGeometry);
    _v.addListener(_scheduleImeGeometry);
    _h.addListener(_onScrolled);
    _v.addListener(_onScrolled);
  }

  void _bindFocusNode() {
    _ownsFocusNode = widget.focusNode == null;
    _focusNode = widget.focusNode ?? FocusNode(debugLabel: 'remote picture');
    _focusNode.addListener(_onFocusChange);
  }

  void _createInput() {
    _keyboard = RemoteKeyboard(
      session: widget.session,
      onTogglePointerLock: () {
        unawaited(_pointerCaptured ? widget.session.unlockPointer() : widget.session.lockPointer());
      },
    );
    _ime = ImeBridge(keyboard: _keyboard);
    _pointer = RemotePointer(
      session: widget.session,
      layout: () => _layout,
      scrollOffset: () => Offset(_h.hasClients ? _h.offset : 0, _v.hasClients ? _v.offset : 0),
      acceptsPosition: _acceptsPosition,
      swapButtons: () => widget.swapMouseButtons,
      isLocked: () => _pointerCaptured,
      onMoveSent: _onMoveSent,
      sendMove: _routeMove,
    );
  }

  /// Sends the pointer to the display it is over: the one this picture shows,
  /// or, in the tiled picture, the one under the pointer.
  void _routeMove(Offset remote) {
    final access = _access;
    if (access != null) {
      if (_tiledMode) {
        final hit = _tiles?.route(remote);
        if (hit != null) {
          access.sendMouseMoveToDisplay(hit.display.id, hit.position.dx, hit.position.dy);
        }
        return;
      }
      if (widget.displayId case final id?) {
        access.sendMouseMoveToDisplay(id, remote.dx, remote.dy);
        return;
      }
    }
    widget.session.sendMouseMove(remote.dx, remote.dy);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewId = View.of(context).viewId;
    _reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final focused = WindowScope.of(context).focused;
    if (!identical(focused, _windowFocused)) {
      _windowFocused?.removeListener(_syncLive);
      _windowFocused = focused..addListener(_syncLive);
    }
    _tabActive = TabScope.isActive(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncLive());
  }

  @override
  void didUpdateWidget(RemoteVideoView old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      _focusNode.removeListener(_onFocusChange);
      if (_ownsFocusNode) _focusNode.dispose();
      _bindFocusNode();
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncLive());
    }
    if (old.inputBlock != widget.inputBlock) {
      old.inputBlock?.removeListener(_syncLive);
      widget.inputBlock?.addListener(_syncLive);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncLive());
    }
    if (old.annotation != widget.annotation) {
      old.annotation?.removeListener(_syncLive);
      widget.annotation?.addListener(_syncLive);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncLive());
    }
    if (old.collaboration != widget.collaboration) {
      old.collaboration?.removeListener(_onCollaboration);
      old.collaboration?.follow.targetChanges.removeListener(_onFollowTarget);
      widget.collaboration?.addListener(_onCollaboration);
      widget.collaboration?.follow.targetChanges.addListener(_onFollowTarget);
      WidgetsBinding.instance.addPostFrameCallback((_) => _onCollaboration());
    }
    if (old.showRemoteCursor != widget.showRemoteCursor) _syncNativeCursor();
    if (old.heldPicture != widget.heldPicture) {
      if (widget.heldPicture) _pointer.releaseButtons();
      _schedulePointerLockGeometry();
      _syncNativeCursor();
    }
    if (old.inputMethodMode != widget.inputMethodMode) {
      // Whatever the old input method had under way ends with it.
      _syncIme();
      _keyboard.releaseAll();
    }
    if (old.displayId != widget.displayId || old.tiled != widget.tiled) {
      _pointer.forgetPosition();
      _onDisplayChange();
    }
    if (old.appViewId != widget.appViewId) _scheduleImeGeometry();
    if (old.scaleMode != widget.scaleMode || old.tiled != widget.tiled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _followMoving = true;
        try {
          if (_h.hasClients) _h.jumpTo(0);
          if (_v.hasClients) _v.jumpTo(0);
        } finally {
          _followMoving = false;
        }
        // The operator's cursor is where the view is put, in the new mode too.
        if (mounted) _onFollowTarget();
      });
    }
  }

  @override
  void dispose() {
    _data.state.removeListener(_syncLive);
    _data.viewOnly.removeListener(_syncLive);
    widget.inputBlock?.removeListener(_syncLive);
    widget.annotation?.removeListener(_syncLive);
    widget.collaboration?.removeListener(_onCollaboration);
    widget.collaboration?.follow.targetChanges.removeListener(_onFollowTarget);
    _data.cursor.removeListener(_onCursor);
    _data.displays.removeListener(_onDisplayChange);
    _data.activeDisplay.removeListener(_onDisplayChange);
    widget.session.gameMode.removeListener(_onGameModeChanged);
    _pointerLock.locked.removeListener(_onPointerLockChanged);
    _pointerLock.hide(_lockSurface);
    _windowFocused?.removeListener(_syncLive);
    _focusNode.removeListener(_onFocusChange);
    _edgeTimer?.cancel();
    _native.release();
    _externalAt.dispose();
    _pen.dispose();
    _pointer.dispose();
    _fileTarget?.api?.carets.removeListener(_scheduleImeGeometry);
    _fileTarget?.dispose();
    _ime.detach();
    _syncWindowsIme(null);
    _keyboard.dispose();
    if (_ownsFocusNode) _focusNode.dispose();
    _followTicker.dispose();
    _fade.dispose();
    _h.dispose();
    _v.dispose();
    super.dispose();
  }

  // Focus and liveness ------------------------------------------------------

  /// Why input is not sent right now ([InputBlock.none] when it is).
  InputBlock get _block =>
      widget.inputBlock?.value ?? (_data.viewOnly.value ? InputBlock.viewOnly : InputBlock.none);

  bool get _inputAllowed => _data.connected && _block == InputBlock.none && _tabActive;

  /// An attempt to act is worth a notice: nothing is sent, or the other
  /// computer may not apply what is.
  bool get _noticeable => _block != InputBlock.none || (widget.inputWarning?.call() ?? false);

  void _onFocusChange() {
    if (_focusNode.hasFocus) {
      _wantsFocus = true;
    } else if ((_windowFocused?.value ?? true) && _tabActive) {
      // The user moved focus somewhere else on purpose.
      _wantsFocus = false;
    }
    _syncLive();
  }

  void _onDisplayChange() {
    // A position on the display that was shown means nothing on the new one.
    _externalAt.value = null;
    _pen.value = null;
    _syncNativeCursor();
    _schedulePointerLockGeometry();
    final shown = _shownDisplay?.id;
    final changed = shown != _shownBefore;
    _shownBefore = shown;
    // The picture followed the operator to another display: it comes in, and
    // the zoomed-in view starts out at the cursor, not where it was on the other.
    final followed =
        changed &&
        shown != null &&
        widget.displayId == null &&
        !_tiledMode &&
        (_follow?.switchedTo(shown) ?? false);
    if (followed && !_reducedMotion) unawaited(_fade.forward(from: 0));
    if (mounted) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (followed) {
        final goal = _followGoal(recenter: true);
        if (goal != null) _moveViewport(goal);
      }
      _onFollowTarget();
    });
  }

  // Following the operator ----------------------------------------------------

  FollowLive? get _follow => widget.collaboration?.follow;

  /// Where the zoomed-in view has to be so that the operator's cursor lies in the
  /// middle of it, away from the edges; the offset it has now when the cursor
  /// already does. Null when the view does not follow: it is not zoomed in, it
  /// is not this tab's own picture, the cursor is on another display, or nobody
  /// is followed.
  ///
  /// With [recenter] the cursor is put in the very middle, not just inside.
  Offset? _followGoal({bool recenter = false}) {
    final target = _follow?.target;
    final l = _layout;
    final display = _shownDisplay;
    if (target == null || l == null || l.picture.isEmpty || display == null) return null;
    if (_mode != VideoScaleMode.original || _tiledMode || widget.displayId != null) return null;
    if (display.id != target.displayId) return null;
    final at = l.toCanvas(
      Offset(
        target.x * math.max(0, display.width - 1),
        target.y * math.max(0, display.height - 1),
      ),
    );
    final scroll = _scroll;
    double axis(double p, double from, double view, double extent) {
      if (extent <= 0) return from;
      final near = view * _followMargin;
      if (p >= from + near && p <= from + view - near) return from;
      final want = recenter
          ? p - view / 2
          : p < from + near
          ? p - near
          : p - (view - near);
      return want.clamp(0.0, extent);
    }

    return Offset(
      axis(at.dx, scroll.dx, _viewport.width, l.canvas.width - _viewport.width),
      axis(at.dy, scroll.dy, _viewport.height, l.canvas.height - _viewport.height),
    );
  }

  /// The operator's cursor moved, or who is followed changed.
  void _onFollowTarget() {
    if (!mounted) return;
    _scheduleFollowReport();
    if (_reducedMotion) {
      // No glide: when the cursor leaves the middle the view goes to it once,
      // and then stays until it leaves the middle again.
      final goal = _followGoal(recenter: true);
      if (goal != null && (goal - _scroll).distance >= 0.5) _moveViewport(goal);
      return;
    }
    final goal = _followGoal();
    if (goal == null || (goal - _scroll).distance < 0.5) return;
    if (!_followTicker.isActive) {
      _followLast = null;
      unawaited(_followTicker.start());
    }
  }

  void _onFollowTick(Duration elapsed) {
    final last = _followLast ?? elapsed;
    _followLast = elapsed;
    final goal = _followGoal();
    if (goal == null) {
      _followTicker.stop();
      return;
    }
    final from = _scroll;
    // By the time that passed, not by the frame: the same on any refresh rate.
    final seconds = (elapsed - last).inMicroseconds / Duration.microsecondsPerSecond;
    var next = from + (goal - from) * (1 - math.exp(-seconds / _followTau));
    if ((goal - next).distance < 0.5) {
      next = goal;
      _followTicker.stop();
    }
    _moveViewport(next);
  }

  /// Puts the view at [offset]. What the viewer does to the view is what pauses
  /// following; this is not that.
  void _moveViewport(Offset offset) {
    _followMoving = true;
    try {
      if (_h.hasClients) {
        _h.jumpTo(offset.dx.clamp(_h.position.minScrollExtent, _h.position.maxScrollExtent));
      }
      if (_v.hasClients) {
        _v.jumpTo(offset.dy.clamp(_v.position.minScrollExtent, _v.position.maxScrollExtent));
      }
    } finally {
      _followMoving = false;
    }
  }

  /// The view was moved by something other than following: the viewer dragged
  /// a scrollbar, or rested the pointer at an edge.
  void _onScrolled() {
    _schedulePointerLockGeometry();
    if (_followMoving) return;
    _follow?.pause();
    _scheduleFollowReport();
  }

  /// The zoomed-in view does not show the operator's cursor.
  bool _followCursorHidden() {
    final point = _follow?.cursor;
    final l = _layout;
    final display = _shownDisplay;
    if (point == null || l == null || display == null || display.id != point.displayId) {
      return false;
    }
    if (_mode != VideoScaleMode.original || _tiledMode || widget.displayId != null) return false;
    final at =
        l.toCanvas(
          Offset(
            point.x * math.max(0, display.width - 1),
            point.y * math.max(0, display.height - 1),
          ),
        ) -
        _scroll;
    return !(Offset.zero & _viewport).contains(at);
  }

  /// Tells following whether the cursor is out of sight, which decides whether
  /// resuming is worth offering. Only needed while it is paused.
  void _scheduleFollowReport() {
    final follow = _follow;
    if (_followReportPending || follow == null || !follow.paused) return;
    _followReportPending = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _followReportPending = false;
      if (mounted) _follow?.reportCursorHidden(_followCursorHidden());
    });
    binding.ensureVisualUpdate();
  }

  // Cursor follow -----------------------------------------------------------

  /// The host and this viewer agreed that moves made here are not echoed back.
  bool get _follows => widget.session.cursorFollow;

  /// Input is live on a cursor-follow session: the user's own pointer stands
  /// in for the remote cursor, which is drawn only where somebody else moved it.
  bool get _followActive => _follows && _pointerLive && !_pointerLocked;

  /// Gives the user's pointer the shape of the remote cursor, or the system
  /// pointer back. It is the remote shape only while the pointer is over the
  /// picture, input is live and the cursor is visible with a known shape.
  void _syncNativeCursor() {
    final c = _data.cursor.value;
    final shape = c.shape;
    if (_followActive &&
        !_spectating &&
        !widget.heldPicture &&
        _pointerInside &&
        widget.showRemoteCursor &&
        c.visible &&
        shape != null) {
      final scale = _shownDisplay?.scale ?? 1.0;
      _native.show(shape, c.hotspot, scale > 0 ? scale : 1.0);
    } else {
      _native.release();
    }
  }

  void _onCursor() {
    final c = _data.cursor.value;
    if (_follows && !_pointerLocked) {
      if (!c.visible) {
        _externalAt.value = null;
      } else if (c.movedExternally && _onShownDisplay(c)) {
        _externalAt.value = c.position;
        // The cursor is no longer where the last move put it.
        _pointer.forgetPosition();
      }
    }
    _syncNativeCursor();
    _scheduleImeGeometry();
  }

  bool _onShownDisplay(RemoteCursor c) {
    if (_tiledMode) return true;
    final shown = _shownDisplay?.id;
    return c.displayId == null || shown == null || c.displayId == shown;
  }

  /// [local], a position in the pixels of display [displayId], in the units of
  /// the picture.
  Offset _toPicture(Offset local, int? displayId) {
    if (!_tiledMode) return local;
    for (final tile in _tiles?.tiles ?? const <DisplayTile>[]) {
      if (tile.display.id == displayId) {
        return tile.rect.topLeft + local / tile.pixelsPerUnit;
      }
    }
    return local;
  }

  /// Who operates changed, or somebody came or went: which pointer the user
  /// sees depends on it.
  void _onCollaboration() {
    if (!mounted) return;
    _syncPointerLock();
    _syncNativeCursor();
    setState(() {});
  }

  /// The user's pointer moved the remote cursor: what was drawn where somebody
  /// else had put it is gone. A viewer who is not operating moves nothing there,
  /// so the cursor of whoever does stays where it is drawn.
  void _onMoveSent(Offset remote) {
    _lastSent = remote;
    if (!_spectating) _externalAt.value = null;
    _scheduleImeGeometry();
  }

  /// The remote position the input method window belongs at.
  Offset get _caretAnchor {
    final c = _data.cursor.value;
    final reported = _toPicture(c.position, c.displayId);
    if (!_follows) return reported;
    final external = _externalAt.value;
    return (external == null ? null : _toPicture(external, c.displayId)) ?? _lastSent ?? reported;
  }

  void _syncLive() {
    if (!mounted) return;
    final windowFocused = _windowFocused?.value ?? true;
    // While the mouse draws it sends nothing: not the pointer, not the keys.
    final pointerLive = _inputAllowed && windowFocused && !_annotating;
    // A stroke does not go on when annotation ends, or the window is left.
    if (_drawingPointer != null && (!_annotating || !windowFocused || !_tabActive)) {
      widget.annotation?.endStroke();
      _drawingPointer = null;
    }
    if (!_annotating) _pen.value = null;
    if (pointerLive && _wantsFocus && !_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
    final keyLive = pointerLive && _focusNode.hasFocus;
    final lostKeys = _keyLive && !keyLive;
    var changed = false;
    if (pointerLive != _pointerLive) {
      _pointerLive = pointerLive;
      if (!pointerLive) _pointer.releaseButtons();
      // A remote cursor drawn from an earlier stretch of live input is stale.
      _externalAt.value = null;
      changed = true;
    }
    if (keyLive != _keyLive) {
      _keyLive = keyLive;
      changed = true;
    }
    _syncIme();
    if (lostKeys && _pointerCaptured) {
      _pointer.releaseButtons();
      unawaited(widget.session.unlockPointer());
    }
    _syncPointerLock();
    _fileTarget?.update(
      view: _viewId,
      display: widget.displayId,
      live: _inputAllowed && !_annotating,
    );
    if (lostKeys) _keyboard.releaseAll();
    _syncNativeCursor();
    if (changed) setState(() {});
  }

  /// Chooses whose input method receives the keys of the focused picture.
  void _syncIme() {
    if (_keyLive &&
        !widget.session.gameMode.value.enabled &&
        widget.inputMethodMode == InputMethodMode.local) {
      _syncWindowsIme(null);
      _ime.attach(viewId: _viewId);
      _updateImeGeometry();
      _scheduleImeGeometry();
    } else {
      _ime.detach();
      _syncWindowsIme(_keyLive && defaultTargetPlatform == TargetPlatform.windows ? _viewId : null);
    }
  }

  void _onGameModeChanged() {
    if (widget.session.gameMode.value.enabled) {
      _keyboard.flushPending();
      _pointer.flushPending();
    }
    _syncIme();
    _syncPointerLock();
  }

  void _onPointerLockChanged() {
    _externalAt.value = null;
    _pointer.forgetPosition();
    _syncNativeCursor();
  }

  void _preparePointerLock() {
    _lastSent = null;
    _updateEdgeScroll(null);
    _focusNode.requestFocus();
  }

  void _syncPointerLock() {
    if (widget.session.canLockPointer && _pointerLockGeometry() != null) {
      _pointerLock.show(_lockSurface);
      _pointerLock.refresh(_lockSurface);
    } else {
      _pointerLock.hide(_lockSurface);
    }
  }

  void _schedulePointerLockGeometry() {
    if (_lockGeometryScheduled || !widget.session.canLockPointer) return;
    _lockGeometryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _lockGeometryScheduled = false;
      if (mounted) _syncPointerLock();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  PointerLockGeometry? _pointerLockGeometry() {
    if (!_inputAllowed ||
        _windowFocused?.value == false ||
        _annotating ||
        _spectating ||
        widget.heldPicture ||
        widget.remoteApp) {
      return null;
    }
    final layout = _layout;
    final box = _boxKey.currentContext?.findRenderObject();
    if (layout == null || box is! RenderBox || !box.attached || !box.hasSize) return null;
    // The native route sends to the first subscribed physical display.
    final displayId = _access?.subscribedDisplayIds.firstOrNull ?? _data.currentDisplay?.id;
    final display = _displayById(displayId);
    if (display == null ||
        display.isVirtual ||
        (display.kind != null && display.kind != RemoteDisplayKind.physical)) {
      return null;
    }
    var picture = layout.picture;
    if (_tiledMode) {
      final tile = _tiles?.tiles.where((tile) => tile.display.id == displayId).firstOrNull;
      if (tile == null) return null;
      picture = Rect.fromPoints(
        layout.toCanvas(tile.rect.topLeft),
        layout.toCanvas(tile.rect.bottomRight),
      );
    } else if (_shownDisplay?.id != displayId) {
      return null;
    }
    final viewport = Rect.fromLTWH(
      0,
      0,
      box.size.width - (layout.canvas.height > box.size.height + 0.5 ? _scrollbarGutter : 0),
      box.size.height - (layout.canvas.width > box.size.width + 0.5 ? _scrollbarGutter : 0),
    );
    final visible = picture.shift(-_scroll).intersect(viewport);
    if (visible.isEmpty) return null;
    final bounds = Rect.fromPoints(
      box.localToGlobal(visible.topLeft),
      box.localToGlobal(visible.bottomRight),
    );
    return bounds.isFinite ? (viewId: _viewId, bounds: bounds) : null;
  }

  void _syncWindowsIme(int? viewId) {
    final previous = _imeSuppressedView;
    if (previous == viewId) return;
    _imeSuppressedView = viewId;
    if (previous != null) unawaited(_setImeSuppressed(previous, false));
    if (viewId != null) unawaited(_setImeSuppressed(viewId, true));
  }

  Future<void> _setImeSuppressed(int viewId, bool suppressed) async {
    final diagnostic = 'event=system_ime view_id=$viewId suppressed=$suppressed';
    try {
      final applied = await NativeWindowHost.setImeSuppressed(viewId, _imeOwner, suppressed);
      NativeKubeDeskClient.logViewerIme('$diagnostic applied=$applied');
    } on PlatformException catch (error) {
      NativeKubeDeskClient.logViewerIme('$diagnostic error=${error.code}');
    } on MissingPluginException {
      NativeKubeDeskClient.logViewerIme('$diagnostic error=missing_channel');
    }
  }

  // Input -------------------------------------------------------------------

  bool _acceptsPosition(Offset viewportPosition) {
    final l = _layout;
    if (l == null) return false;
    final overflowX = l.canvas.width > _viewport.width + 0.5;
    final overflowY = l.canvas.height > _viewport.height + 0.5;
    if (overflowY && viewportPosition.dx > _viewport.width - _scrollbarGutter) {
      return false;
    }
    if (overflowX && viewportPosition.dy > _viewport.height - _scrollbarGutter) {
      return false;
    }
    return true;
  }

  (int, int)? _fileDropPoint(Offset viewPoint) {
    final layout = _layout;
    final display = _shownDisplay;
    final box = _boxKey.currentContext?.findRenderObject();
    if (layout == null || display == null || box is! RenderBox || !box.attached) return null;
    final at = box.globalToLocal(viewPoint) + _scroll;
    if (!layout.hits(at)) return null;
    return (
      ((at.dx - layout.picture.left) * display.width / layout.picture.width).floor(),
      ((at.dy - layout.picture.top) * display.height / layout.picture.height).floor(),
    );
  }

  void _onPointer(PointerEvent e) {
    if (_pointerCaptured) {
      if (_pointerLive) _pointer.handle(e);
      return;
    }
    if (_fileTarget?.pointer(e) ?? false) return;
    if (e is PointerDownEvent && !_focusNode.hasFocus) {
      _wantsFocus = true;
      _focusNode.requestFocus();
    }
    if (_annotating) {
      _annotate(e);
    } else if (_pointerLive) {
      if (!widget.heldPicture) _pointer.handle(e);
    } else if (_spectatorSends) {
      _spectate(e);
    }
    if (!_annotating && e is PointerDownEvent && _data.connected && _noticeable) {
      final l = _layout;
      final scroll = Offset(_h.hasClients ? _h.offset : 0, _v.hasClients ? _v.offset : 0);
      if (l != null && l.hits(e.localPosition + scroll)) {
        widget.onBlockedInput?.call(InputAttempt.press);
      }
    }
    if (e is PointerMoveEvent || e is PointerHoverEvent) {
      _lastLocal = e.localPosition;
      _updateEdgeScroll(e.localPosition);
    } else if (e is PointerUpEvent || e is PointerCancelEvent) {
      _updateEdgeScroll(null);
    }
  }

  // Pointing without input -------------------------------------------------

  /// [local], a position over this view, as a point of the display under it;
  /// null off the picture.
  CollaborationPoint? _collaborationPointAt(Offset local) {
    final l = _layout;
    if (l == null || l.picture.isEmpty || !l.hits(local + _scroll)) return null;
    final remote = l.toRemote(local + _scroll);
    if (_tiledMode) {
      final hit = _tiles?.route(remote);
      if (hit == null) return null;
      final d = hit.display;
      return CollaborationPoint(
        displayId: d.id,
        x: (hit.position.dx / math.max(1, d.width)).clamp(0.0, 1.0),
        y: (hit.position.dy / math.max(1, d.height)).clamp(0.0, 1.0),
      );
    }
    final d = _shownDisplay;
    if (d == null) return null;
    return CollaborationPoint(
      displayId: d.id,
      x: (remote.dx / math.max(1, d.width)).clamp(0.0, 1.0),
      y: (remote.dy / math.max(1, d.height)).clamp(0.0, 1.0),
    );
  }

  /// A picture that sends no input still lets the viewer point: where the pointer
  /// is goes to the others, and a click makes a ripple on their pictures too.
  void _spectate(PointerEvent e) {
    final live = widget.collaboration;
    if (live == null) return;
    if (e is! PointerHoverEvent && e is! PointerMoveEvent && e is! PointerDownEvent) return;
    final at = _collaborationPointAt(e.localPosition);
    if (at == null) {
      live.hidePointer();
    } else if (e is PointerDownEvent) {
      live.signal(at);
    } else {
      live.sendPointer(at);
    }
  }

  // Annotation -------------------------------------------------------------

  Offset get _scroll => Offset(_h.hasClients ? _h.offset : 0, _v.hasClients ? _v.offset : 0);

  /// [local], a position over this view, as a fraction of the remote display:
  /// the numbers a mark is made of. The position is held to the display.
  Offset? _fractionAt(Offset local) {
    final l = _layout;
    if (l == null || l.picture.isEmpty) return null;
    final remote = l.toRemote(local + _scroll);
    return Offset(
      remote.dx / math.max(1, l.remote.width - 1),
      remote.dy / math.max(1, l.remote.height - 1),
    );
  }

  void _annotate(PointerEvent e) {
    final live = widget.annotation;
    final l = _layout;
    if (live == null || l == null) return;
    final over = l.hits(e.localPosition + _scroll) && _acceptsPosition(e.localPosition);
    if (e is PointerHoverEvent || e is PointerMoveEvent || e is PointerDownEvent) {
      _pen.value = over && live.usable ? e.localPosition : null;
    }
    switch (e) {
      case PointerDownEvent():
        final primary = e.buttons & kPrimaryButton != 0;
        if (_drawingPointer != null || !primary || !over) return;
        final at = _fractionAt(e.localPosition);
        if (at != null && live.beginStroke(at)) _drawingPointer = e.pointer;
      case PointerMoveEvent() when e.pointer == _drawingPointer:
        _extendStroke(e.localPosition);
      case PointerUpEvent() when e.pointer == _drawingPointer:
        _extendStroke(e.localPosition);
        _drawingPointer = null;
        live.endStroke();
      case PointerCancelEvent() when e.pointer == _drawingPointer:
        _drawingPointer = null;
        live.endStroke();
      default:
        break;
    }
  }

  void _extendStroke(Offset local) {
    final at = _fractionAt(local);
    if (at != null) widget.annotation?.extendStroke(at);
  }

  /// In original-size mode a pointer at the edge of the viewport scrolls the
  /// view, so every part of a large remote screen can be reached.
  void _updateEdgeScroll(Offset? local) {
    final l = _layout;
    var dir = Offset.zero;
    if (local != null && l != null && _mode == VideoScaleMode.original) {
      const zone = 8.0;
      final overflowX = l.canvas.width > _viewport.width + 0.5;
      final overflowY = l.canvas.height > _viewport.height + 0.5;
      if (overflowX) {
        if (local.dx < zone) dir += const Offset(-1, 0);
        if (local.dx > _viewport.width - zone) dir += const Offset(1, 0);
      }
      if (overflowY) {
        if (local.dy < zone) dir += const Offset(0, -1);
        if (local.dy > _viewport.height - zone) dir += const Offset(0, 1);
      }
    }
    _edgeDirection = dir;
    if (dir == Offset.zero) {
      _edgeTimer?.cancel();
      _edgeTimer = null;
    } else {
      _edgeTimer ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _edgeTick(),
      );
    }
  }

  void _edgeTick() {
    const step = 14.0;
    void scroll(ScrollController c, double delta) {
      if (!c.hasClients || delta == 0) return;
      final p = c.position;
      c.jumpTo((p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent));
    }

    scroll(_h, _edgeDirection.dx * step);
    scroll(_v, _edgeDirection.dy * step);
    if (_pointerLive) _pointer.reposition(_lastLocal);
    if (_drawingPointer != null) _extendStroke(_lastLocal);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // Escape is the way out of annotation, from the picture as from the bar.
    if (_annotating && event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
      widget.annotation?.exit();
      return KeyEventResult.handled;
    }
    // Typing into a picture that sends nothing, or that the other computer
    // may not apply: say so.
    if (event is KeyDownEvent &&
        _data.connected &&
        _noticeable &&
        (event.character?.isNotEmpty ?? false)) {
      widget.onBlockedInput?.call(InputAttempt.key);
    }
    // Without live input the key goes on to whatever else wants it.
    if (!_keyLive) return KeyEventResult.ignored;
    return _keyboard.handleKeyEvent(event);
  }

  void _scheduleImeGeometry() {
    if (_geometryScheduled || !_ime.attached) return;
    _geometryScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _geometryScheduled = false;
      if (mounted) _updateImeGeometry();
    });
    binding.ensureVisualUpdate();
  }

  void _updateImeGeometry() {
    if (!_ime.attached) return;
    final box = _boxKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final scroll = Offset(_h.hasClients ? _h.offset : 0, _v.hasClients ? _v.offset : 0);
    final viewport = Offset.zero & box.size;
    final layout = _layout;
    final visible = layout?.picture.shift(-scroll).intersect(viewport) ?? viewport;
    if (visible.isEmpty) return;
    final anchor = layout == null ? visible.topLeft : layout.toCanvas(_caretAnchor) - scroll;
    final width = math.min(2.0, visible.width);
    final height = math.min(visible.height, (18.0 * (layout?.meanScale ?? 1.0)).clamp(14.0, 36.0));
    final remote = _fileTarget?.api?.carets.value[widget.appViewId];
    final display = _shownDisplay;
    final candidate =
        remote != null &&
            layout != null &&
            display != null &&
            remote.displayId == display.id &&
            display.width > 0 &&
            display.height > 0
        ? AppWindowKeys.fitCaret(
            Rect.fromLTWH(
              layout.picture.left -
                  scroll.dx +
                  remote.rect.left * layout.picture.width / display.width,
              layout.picture.top -
                  scroll.dy +
                  remote.rect.top * layout.picture.height / display.height,
              remote.rect.width * layout.picture.width / display.width,
              remote.rect.height * layout.picture.height / display.height,
            ),
            visible,
          )
        : Rect.fromLTWH(
            anchor.dx.clamp(visible.left, visible.right - width),
            anchor.dy.clamp(visible.top, visible.bottom - height),
            width,
            height,
          );
    _ime.updateGeometry(
      size: box.size,
      transform: box.getTransformTo(null),
      caret: candidate,
    );
  }

  // Build -------------------------------------------------------------------

  Size? _remoteSize() {
    final hold = widget.holdSize;
    if (hold != null && !hold.isEmpty && !_tiledMode) return hold;
    if (_tiledMode) {
      final size = _tiles?.size;
      return size == null || size.isEmpty ? null : size;
    }
    final d = _shownDisplay;
    if (d != null) return Size(d.width.toDouble(), d.height.toDouble());
    final f = widget.session.latestFrame;
    if (f != null) return Size(f.width.toDouble(), f.height.toDouble());
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Focus(
      focusNode: _focusNode,
      onKeyEvent: _onKey,
      child: LayoutBuilder(
        builder: (context, constraints) {
          _viewport = constraints.biggest;
          _tiles = _tiledMode
              ? TiledLayout.of(
                  SessionDisplayViews.of(widget.session)?.tileDisplays(_data.displays.value) ??
                      _data.displays.value,
                )
              : null;
          final remote = _remoteSize();
          final layout = remote == null || remote.isEmpty || _viewport.isEmpty
              ? null
              : VideoLayout.compute(
                  remote: remote,
                  viewport: _viewport,
                  mode: _mode,
                );
          _layout = layout;
          _scheduleImeGeometry();
          _schedulePointerLockGeometry();
          _scheduleFollowReport();
          return Listener(
            key: _boxKey,
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPointer,
            onPointerMove: _onPointer,
            onPointerHover: _onPointer,
            onPointerUp: _onPointer,
            onPointerCancel: _onPointer,
            onPointerSignal: _onPointer,
            onPointerPanZoomStart: _onPointer,
            onPointerPanZoomUpdate: _onPointer,
            onPointerPanZoomEnd: _onPointer,
            child: ColoredBox(
              color: t.videoBackdrop,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (layout == null)
                    const SizedBox.expand()
                  else
                    FadeTransition(
                      opacity: _fade,
                      child: _mode == VideoScaleMode.original
                          ? _buildScrollable(layout)
                          : _buildPicture(layout),
                    ),
                  if (layout != null && widget.annotation != null) _buildPen(layout),
                  if (_fileTarget case final files?)
                    ListenableBuilder(
                      listenable: files,
                      builder: (context, _) => files.hint(context),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildScrollable(VideoLayout layout) {
    const never = NeverScrollableScrollPhysics();
    return Scrollbar(
      controller: _v,
      thumbVisibility: true,
      child: Scrollbar(
        controller: _h,
        thumbVisibility: true,
        notificationPredicate: (n) => n.depth == 1,
        child: SingleChildScrollView(
          controller: _v,
          physics: never,
          child: SingleChildScrollView(
            controller: _h,
            scrollDirection: Axis.horizontal,
            physics: never,
            child: SizedBox.fromSize(
              size: layout.canvas,
              child: _buildPicture(layout),
            ),
          ),
        ),
      ),
    );
  }

  /// The pen that stands in for the pointer while annotating, in the size of the
  /// mark it makes on this picture.
  Widget _buildPen(VideoLayout layout) {
    final live = widget.annotation!;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final display = live.currentDisplay;
        if (!live.active || !live.usable || display == null) return const SizedBox.shrink();
        return PenCursor(
          position: _pen,
          tool: live.tool,
          color: live.colorValue,
          diameter: live.styleFor(display).widthPx * layout.meanScale,
        );
      },
    );
  }

  Widget _buildPicture(VideoLayout layout) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_tiledMode) ..._buildTiles(layout) else ..._buildSingle(layout),
        Positioned.fromRect(
          rect: layout.picture,
          child: ListenableBuilder(
            listenable: Listenable.merge([_data.cursor, _inputChanges]),
            builder: (context, _) {
              // The remote cursor is drawn in the picture, so the platform
              // pointer is hidden while it can stand in for it: the pointer is
              // forwarded and the remote cursor is visible with a known shape.
              // In every other case (view-only, no control granted, window
              // without focus, a cursor the other side never described) the
              // user keeps a pointer they can see, instead of a picture that
              // seems to have swallowed it.
              final c = _data.cursor.value;
              // With cursor follow the user's pointer is never hidden: it is
              // the system arrow, or the remote shape set natively. With the
              // remote cursor switched off nothing stands in for it.
              final hideLocal =
                  !_follows &&
                  widget.showRemoteCursor &&
                  !widget.heldPicture &&
                  _pointerLive &&
                  c.visible &&
                  c.shape != null;
              // Annotating, the pen is drawn in place of the pointer.
              final pen = _annotating && (widget.annotation?.usable ?? false);
              // Not operating, a viewer's pointer moves nothing on the other
              // computer; hiding it would look as if the picture had frozen.
              return MouseRegion(
                cursor: _pointerLocked || pen || (hideLocal && !_spectating)
                    ? SystemMouseCursors.none
                    : SystemMouseCursors.basic,
                onEnter: (_) {
                  _pointerInside = true;
                  _syncNativeCursor();
                  if (_data.connected && _noticeable) {
                    widget.onBlockedInput?.call(InputAttempt.hover);
                  }
                },
                onExit: (_) {
                  _pointerInside = false;
                  _pen.value = null;
                  _syncNativeCursor();
                  if (_spectatorSends) widget.collaboration?.hidePointer();
                },
                child: const SizedBox.expand(),
              );
            },
          ),
        ),
      ],
    );
  }

  /// The cursor of the other computer over the picture of [layout]. With
  /// [displayId] only a cursor that is on that display is drawn.
  Widget _buildCursor(VideoLayout layout, {int? displayId}) => Positioned.fill(
    child: IgnorePointer(
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: _inputChanges,
          builder: (context, _) => _pointerLocked
              ? const SizedBox.shrink()
              : CustomPaint(
                  painter: _CursorPainter(
                    layout: layout,
                    cursor: _data.cursor,
                    color: context.kd.accent,
                    // While the pointer is forwarded and the remote cursor has
                    // no known shape, the user's own pointer stands in for it.
                    // With cursor follow it stands in for it always, so the
                    // cursor drawn is one that somebody else moved.
                    drawFallback: _follows || !_pointerLive || _spectating,
                    external: _followActive ? _externalAt : null,
                    displayId: displayId,
                  ),
                ),
        ),
      ),
    ),
  );

  /// The marks the other people drew, under this viewer's own.
  List<Widget> _buildSharedInk(VideoLayout layout, {required int? displayId}) {
    final shared = widget.sharedInk;
    if (shared == null) return const [];
    return [
      Positioned.fill(
        child: InkLayer(
          key: const ValueKey('shared-ink'),
          board: shared.board,
          layout: layout,
          displayId: displayId,
        ),
      ),
    ];
  }

  /// The names of the people who are drawing, over all the marks.
  List<Widget> _buildInkAuthors(VideoLayout layout, {required int? displayId}) {
    final shared = widget.sharedInk;
    if (shared == null) return const [];
    return [
      Positioned.fill(
        child: InkAuthorTags(live: shared, layout: layout, displayId: displayId),
      ),
    ];
  }

  /// What the other people add to a picture: their pointers, their signals, and
  /// whose the real cursor is.
  List<Widget> _buildCollaboration(
    VideoLayout layout, {
    required int? displayId,
    bool edgeHints = true,
  }) {
    final live = widget.collaboration;
    if (live == null) return const [];
    return [
      Positioned.fill(
        child: RemotePointersLayer(
          live: live,
          layout: layout,
          displayId: displayId,
          displays: _data.displays.value,
          edgeHints: edgeHints,
        ),
      ),
      Positioned.fill(
        child: SignalRipples(live: live, layout: layout, displayId: displayId),
      ),
      if (widget.showRemoteCursor)
        CollaborationCursorTag(
          live: live,
          layout: layout,
          cursor: _data.cursor,
          external: _followActive ? _externalAt : null,
          displayId: displayId,
        ),
    ];
  }

  /// The picture of one display: the session's own, or [RemoteVideoView.displayId].
  List<Widget> _buildSingle(VideoLayout layout) {
    final own = widget.displayId;
    final access = _access;
    final texture = widget.session.textureId;
    // A session that can carry several displays says which one a cursor is on.
    final shown = access == null ? null : _shownDisplay?.id;
    final useDisplayTexture = SessionDisplayViews.of(widget.session)?.usesDesktopDisplayTexture;
    final displayTexture = own ?? (useDisplayTexture == true ? shown : null);
    return [
      if (displayTexture != null && access != null)
        Positioned.fromRect(
          rect: layout.picture,
          child: DisplayPicture(
            session: widget.session,
            displayId: displayTexture,
            showFailure: own != null,
            keepLastFrameOnFailure: widget.remoteApp,
            fallbackTextureId: own == null ? texture : null,
          ),
        )
      else if (texture != null)
        Positioned.fromRect(
          rect: layout.picture,
          child: Texture(textureId: texture),
        )
      else
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _FramePainter(
                session: widget.session,
                layout: layout,
                repaint: _data.frames,
              ),
            ),
          ),
        ),
      // The session's own picture says when its display fails; a display of its
      // own does that itself.
      if (own == null && shown != null)
        Positioned.fromRect(
          rect: layout.picture,
          child: DisplayFailureLayer(session: widget.session, displayId: shown),
        ),
      // The marks of annotation, drawn here, on the picture they belong to.
      ..._buildSharedInk(layout, displayId: _shownDisplay?.id),
      if (widget.annotation case final annotation?)
        Positioned.fill(
          child: InkLayer(
            board: annotation.board,
            layout: layout,
            displayId: _shownDisplay?.id,
          ),
        ),
      ..._buildInkAuthors(layout, displayId: _shownDisplay?.id),
      if (widget.showRemoteCursor && !widget.heldPicture) _buildCursor(layout, displayId: shown),
      ..._buildCollaboration(layout, displayId: _shownDisplay?.id),
    ];
  }

  /// Every display in its place, a thin seam between them.
  List<Widget> _buildTiles(VideoLayout layout) {
    final tiles = _tiles;
    if (tiles == null) return const [];
    final t = context.kd;
    return [
      for (final tile in tiles.tiles)
        () {
          final rect = Rect.fromLTWH(
            layout.picture.left + tile.rect.left * layout.scaleX,
            layout.picture.top + tile.rect.top * layout.scaleY,
            tile.rect.width * layout.scaleX,
            tile.rect.height * layout.scaleY,
          ).deflate(1);
          final display = tile.display;
          final own = VideoLayout.compute(
            remote: Size(display.width.toDouble(), display.height.toDouble()),
            viewport: rect.size,
            mode: VideoScaleMode.stretch,
          );
          return Positioned.fromRect(
            key: ValueKey('tile-${display.id}'),
            rect: rect,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DisplayPicture(session: widget.session, displayId: display.id),
                ..._buildSharedInk(own, displayId: display.id),
                ..._buildInkAuthors(own, displayId: display.id),
                if (widget.showRemoteCursor) _buildCursor(own, displayId: display.id),
                ..._buildCollaboration(own, displayId: display.id, edgeHints: false),
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: t.outlineStrong.withValues(alpha: 0.6)),
                    ),
                  ),
                ),
              ],
            ),
          );
        }(),
    ];
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter({
    required this.session,
    required this.layout,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final RemoteSession session;
  final VideoLayout layout;

  @override
  void paint(Canvas canvas, Size size) {
    final image = session.latestFrame;
    if (image == null) return;
    final dst = layout.picture;
    final src = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    final scaled = (dst.width - src.width).abs() > 0.5 || (dst.height - src.height).abs() > 0.5;
    final paint = Paint()
      ..isAntiAlias = false
      ..filterQuality = scaled ? FilterQuality.medium : FilterQuality.none;
    canvas.drawImageRect(image, src, dst, paint);
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      old.layout.picture != layout.picture || old.layout.remote != layout.remote;
}

class _CursorPainter extends CustomPainter {
  _CursorPainter({
    required this.layout,
    required this.cursor,
    required this.color,
    required this.drawFallback,
    this.external,
    this.displayId,
  }) : super(repaint: external == null ? cursor : Listenable.merge([cursor, external]));

  final VideoLayout layout;
  final ValueListenable<RemoteCursor> cursor;
  final Color color;

  /// Draw a default arrow when the remote cursor has no known shape.
  final bool drawFallback;

  /// With cursor follow: where somebody else moved the cursor. The cursor is
  /// drawn there, and not at all while this is null. Without it the cursor is
  /// drawn where the other computer last reported it.
  final ValueListenable<Offset?>? external;

  /// The display this picture shows; a cursor that is on another one is not
  /// drawn. Null draws it whatever display it reports.
  final int? displayId;

  @override
  void paint(Canvas canvas, Size size) {
    final c = cursor.value;
    if (!c.visible || layout.picture.isEmpty) return;
    if (displayId != null && c.displayId != null && c.displayId != displayId) return;
    final where = external == null ? c.position : external!.value;
    if (where == null) return;
    final at = layout.toCanvas(where);
    final scale = math.max(layout.meanScale, 0.75);
    final shape = c.shape;
    if (shape != null) {
      final dst = Rect.fromLTWH(
        at.dx - c.hotspot.dx * scale,
        at.dy - c.hotspot.dy * scale,
        shape.width * scale,
        shape.height * scale,
      );
      canvas.drawImageRect(
        shape,
        Rect.fromLTWH(0, 0, shape.width.toDouble(), shape.height.toDouble()),
        dst,
        Paint()..filterQuality = FilterQuality.medium,
      );
      return;
    }
    if (!drawFallback) return;
    // Default arrow, hotspot at its tip.
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 17)
      ..lineTo(4.2, 13.2)
      ..lineTo(7, 19.5)
      ..lineTo(9.6, 18.4)
      ..lineTo(6.8, 12.2)
      ..lineTo(12, 12.2)
      ..close();
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..scale(scale)
      ..drawPath(path, Paint()..color = const Color(0xFFFFFFFF))
      ..drawPath(
        path,
        Paint()
          ..color = const Color(0xFF111111)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..strokeJoin = StrokeJoin.round,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_CursorPainter old) =>
      old.layout.picture != layout.picture ||
      old.layout.remote != layout.remote ||
      old.drawFallback != drawFallback ||
      old.displayId != displayId ||
      (old.external == null) != (external == null);
}
