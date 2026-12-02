import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../collaboration/participant_style.dart';
import '../session/session_assist.dart';
import '../session/session_streams.dart';
import 'ink.dart';
import 'shared_ink.dart';

/// The colours to choose from, as they are sent: 0xRRGGBBAA.
enum AnnotationColor {
  /// The colour this viewer has among the people in the session. It is only on
  /// offer where there are people to tell apart ([AnnotationLive.hasMine]); what
  /// it stands for is [AnnotationLive.rgbaOf].
  mine(0),
  red(0xFF3B30FF),
  yellow(0xFFCC00FF),
  green(0x34C759FF),
  blue(0x0A84FFFF),
  white(0xFFFFFFFF);

  const AnnotationColor(this.rgba);

  final int rgba;

  Color get color => Color(0xFF000000 | (rgba >> 8));
}

/// Why a viewer cannot clear the whole whiteboard.
enum ClearAllBlock {
  /// They can.
  none,

  /// Somebody else operates.
  other,

  /// The person at the controlled computer operates.
  local,

  /// Nobody operates, and others are connected.
  idle,
}

/// How thick a mark is, before it is made to suit the size of the display.
enum AnnotationThickness {
  thin(3),
  medium(6),
  thick(11);

  const AnnotationThickness(this.pixels);

  /// Width in pixels of a 1080-pixel-high display.
  final double pixels;
}

/// Why the user was taken out of annotation without asking for it.
enum AnnotationNoticeKind {
  /// The other side cleared the whiteboard.
  remoteCleared,

  /// The other side closed annotation for this connection.
  remoteClosed,

  /// This session may no longer annotate.
  revoked,

  /// Clearing the whole whiteboard is for whoever operates; this viewer is not.
  clearDenied,

  /// A mark could not be sent, so the other side may not see it.
  sendFailed,
}

/// The whiteboard of one session as the controller sees it: whether annotation
/// is on, the tool, colour and thickness chosen, the marks drawn so far, and why
/// annotation ended when the other side ended it.
///
/// It lives as long as the session, not as long as the page, so that moving the
/// tab to another window keeps the marks and the mode. The marks are drawn here
/// at once and sent in the order they are made; nothing waits for the other
/// side to send them back.
class AnnotationLive extends ChangeNotifier {
  AnnotationLive._(this.session, this.access, this._assistance, Duration Function()? clock)
    : board = InkBoard(clock: clock),
      _state = access.annotationState,
      _permitted = _assistance?.grantedPermissions.contains(SessionPermission.annotation) ?? true {
    _subs = [
      access.annotationChanges.listen(_onAccess),
      session.state.listen(_onSession),
      session.displays.listen(_onDisplays),
      session.activeDisplayChanges.listen(_onActiveDisplay),
      if (_assistance case final assistance?) assistance.permissionChanges.listen(_onGrants),
      // Who this viewer is among the people decides their own colour, and whether
      // they may clear the whole whiteboard.
      if (session.collaboration case final collaboration?)
        collaboration.changes.listen((_) => notifyListeners()),
      if (SharedInkLive.of(session) case final shared?) shared.cleared.listen(_onSharedClear),
    ];
  }

  static final Expando<AnnotationLive> _all = Expando('AnnotationLive');

  /// The whiteboard of [session], made on first use; null for a session that has
  /// no annotation interface. [clock] is for tests: what time the marks use to
  /// fade.
  static AnnotationLive? of(RemoteSession session, {Duration Function()? clock}) {
    final existing = _all[session];
    if (existing != null) return existing;
    final access = session.annotation;
    if (access == null) return null;
    return _all[session] = AnnotationLive._(session, access, assistanceOf(session), clock);
  }

  /// The whiteboard of [session] if one was made already.
  static AnnotationLive? existing(RemoteSession session) => _all[session];

  /// How long after a mark is finished it starts to fade, when fading is on.
  static const Duration fadeDelay = Duration(seconds: 3);

  /// How long the note about annotation having ended is shown.
  static const Duration noticeTime = Duration(seconds: 10);

  /// Longest time the reply to the user's own clear is waited for.
  static const Duration _replyTime = Duration(seconds: 3);

  /// Samples of one stroke that wait to be sent are sent together after this.
  static const Duration _batchTime = Duration(milliseconds: 16);

  final RemoteSession session;
  final SessionAnnotationAccess access;
  final SessionAssistance? _assistance;

  /// The marks drawn on the display that is shown.
  final InkBoard board;

  late final List<StreamSubscription<Object?>> _subs;
  AnnotationState _state;
  bool _permitted;
  bool _ended = false;
  bool _active = false;

  AnnotationTool _tool = AnnotationTool.pen;

  /// What the user picked; null until they do, when the colour is their own.
  AnnotationColor? _color;
  AnnotationThickness _thickness = AnnotationThickness.medium;
  bool _fade = false;

  AnnotationNoticeKind? _notice;
  int _noticeSerial = 0;

  // Sending ---------------------------------------------------------------------

  Future<void> _tail = Future.value();
  final List<AnnotationPoint> _pending = [];
  Timer? _batch;

  /// Whatever was queued before the last reset is dropped when its turn comes.
  int _epoch = 0;
  bool _broken = false;
  bool _inkSent = false;

  /// The last sample of the stroke under way, so that one is not sent twice.
  Offset? _last;

  /// When the user cleared or closed: the change of revision that the other
  /// side's reply brings soon after is not news.
  DateTime? _ownResetAt;

  // What the page asks ------------------------------------------------------------

  /// The session can annotate and this connection is still allowed to: the
  /// button is there. It stays while the other side is not ready for a moment.
  bool get offered => !_ended && _state.supported && !_state.closed && _permitted;

  /// Marks can be drawn right now.
  bool get usable => offered && _state.available && _connected && currentDisplay != null;

  /// Annotation is on: the mouse draws instead of controlling.
  bool get active => _active;

  AnnotationTool get tool => _tool;

  /// The colour the marks are drawn in: the one chosen, or, until one is, this
  /// viewer's own.
  AnnotationColor get color {
    final chosen = _color;
    if (chosen != null && (chosen != AnnotationColor.mine || hasMine)) return chosen;
    return hasMine ? AnnotationColor.mine : AnnotationColor.red;
  }

  /// The position of this viewer's colour among the people, when they have one.
  int? get _myColorIndex => session.collaboration?.state.myColorIndex;

  /// This viewer has a colour of their own to draw in.
  bool get hasMine => _myColorIndex != null;

  /// What [color] is as it is sent: 0xRRGGBBAA.
  int rgbaOf(AnnotationColor color) =>
      color == AnnotationColor.mine ? participantInkRgba(_myColorIndex ?? 0) : color.rgba;

  /// What [color] looks like.
  Color colorOf(AnnotationColor color) => Color(0xFF000000 | (rgbaOf(color) >> 8));

  /// The colour the marks are drawn in.
  Color get colorValue => colorOf(color);

  /// The other side shows everybody's marks to everybody, so there is a
  /// difference between clearing one's own and clearing all of them.
  bool get shared => session.sharedAnnotations?.supported ?? false;

  /// Why this viewer may not clear the whole whiteboard, or [ClearAllBlock.none].
  /// The computer decides in the end; this only says it beforehand.
  ClearAllBlock get clearAllBlock {
    final people = session.collaboration?.state;
    if (!shared || people == null || !people.supported || people.selfId == null) {
      return ClearAllBlock.none;
    }
    if (people.iHold || _takesControlFirst(people)) return ClearAllBlock.none;
    if (people.localOperating) return ClearAllBlock.local;
    return people.holder == null ? ClearAllBlock.idle : ClearAllBlock.other;
  }

  /// Whoever has control while this viewer may not clear everything.
  CollaborationParticipant? get clearAllHolder => session.collaboration?.state.holder;

  /// Nobody else is there and nobody operates: taking control costs nobody
  /// anything, so clearing everything does that first.
  bool _takesControlFirst(CollaborationState people) =>
      !people.multi && people.holder == null && people.mode == CollaborationMode.idle;
  AnnotationThickness get thickness => _thickness;

  /// Marks fade by themselves a few seconds after they are drawn.
  bool get fade => _fade;

  /// Why annotation ended without the user asking, until it is dismissed.
  AnnotationNoticeKind? get notice => _notice;

  /// Changes with every note, also one of the same kind as the last, so that
  /// whatever shows it for a while can start counting again.
  int get noticeSerial => _noticeSerial;

  /// A stroke is being drawn.
  bool get drawing => board.drawing;

  RemoteDisplay? get currentDisplay =>
      pickCurrentDisplay(session.currentDisplays, session.activeDisplayId);

  bool get _connected => session.currentState.kind == SessionStateKind.connected;

  /// What a stroke of the chosen tool looks like on [display]: thicker on a
  /// larger display, so that it reads the same at any resolution.
  AnnotationStyle styleFor(RemoteDisplay display) {
    final scale = math.max(1.0, math.min(display.width, display.height) / 1080);
    final factor = switch (_tool) {
      AnnotationTool.highlighter => 3.0,
      AnnotationTool.eraser => 4.0,
      _ => 1.0,
    };
    return AnnotationStyle(
      tool: _tool,
      rgba: rgbaOf(color),
      widthPx: (_thickness.pixels * factor * scale).clamp(1.0, 128.0),
      fadeAfter: _fade ? fadeDelay : Duration.zero,
    );
  }

  // Choices -----------------------------------------------------------------------

  void setTool(AnnotationTool tool) => _choose(() => _tool = tool, _tool != tool);
  void setColor(AnnotationColor value) => _choose(() => _color = value, color != value);
  void setThickness(AnnotationThickness value) =>
      _choose(() => _thickness = value, _thickness != value);
  void setFade(bool value) => _choose(() => _fade = value, _fade != value);

  void _choose(VoidCallback apply, bool changed) {
    if (!changed) return;
    apply();
    notifyListeners();
  }

  // Entering and leaving ----------------------------------------------------------

  /// Turns annotation on. Nothing happens where marks cannot be drawn.
  void enter() {
    if (_active || !usable) return;
    _active = true;
    _clearNotice();
    notifyListeners();
  }

  /// Turns annotation off the way the user asks for it: the marks are taken
  /// away, here and on the other side.
  void exit() {
    if (!_active) return;
    final sent = _inkSent;
    _reset(null);
    if (sent && _state.available) unawaited(_sendReset(access.closeAnnotations));
  }

  void toggle() => _active ? exit() : enter();

  /// Clears the whiteboard, here and on the other side, and stays in annotation.
  /// Where it is shared, that is everybody's marks.
  Future<void> clear() {
    if (clearAllBlock != ClearAllBlock.none) return Future.value();
    _stopGesture();
    board.clear();
    _inkSent = false;
    notifyListeners();
    // Also when nothing here was drawn: other people's marks are on it too.
    if (!_state.available) return Future.value();
    return _sendReset(() async {
      final people = session.collaboration?.state;
      if (shared && people != null && people.supported && _takesControlFirst(people)) {
        await session.collaboration!.requestControl();
      }
      await access.clearAnnotations();
    });
  }

  /// Clears only the marks this viewer made, here and on the other side; what
  /// other people drew stays.
  Future<void> clearMine() {
    _stopGesture();
    board.clear();
    _inkSent = false;
    notifyListeners();
    if (!_state.available) return Future.value();
    return _sendReset(session.clearMyAnnotations);
  }

  Future<void> _sendReset(Future<void> Function() call) async {
    _ownResetAt = DateTime.now();
    try {
      // Behind whatever is still on its way, so that it arrives in order.
      await _tail;
      await call();
    } on Object catch (error) {
      _ownResetAt = null;
      _report(error);
    }
  }

  void dismissNotice() {
    if (_notice == null) return;
    _clearNotice();
    notifyListeners();
  }

  void _clearNotice() => _notice = null;

  // Drawing -----------------------------------------------------------------------

  /// Starts a stroke at [point], a fraction of the shown display. False where
  /// nothing can be drawn.
  bool beginStroke(Offset point) {
    final display = currentDisplay;
    if (!_active || !usable || board.drawing || display == null) return false;
    final style = styleFor(display);
    board.begin(display, style, point);
    _last = point;
    _broken = false;
    _inkSent = true;
    _send(
      () => access.startAnnotation(
        displayId: display.id,
        style: style,
        point: AnnotationPoint(point.dx, point.dy),
      ),
    );
    return true;
  }

  /// Adds a sample to the stroke.
  void extendStroke(Offset point) {
    if (!board.drawing || point == _last || !board.extend(point)) return;
    _last = point;
    final live = board.live;
    final sample = AnnotationPoint(point.dx, point.dy);
    // A shape only needs to be told where it ends now.
    if (live != null && live.isShape) _pending.clear();
    _pending.add(sample);
    _batch ??= Timer(_batchTime, _flush);
  }

  /// Ends the stroke; what is waiting to be sent goes first.
  void endStroke() {
    if (!board.drawing) return;
    board.end();
    _flush();
    _send(access.endAnnotation);
  }

  void _stopGesture() {
    _epoch++;
    _batch?.cancel();
    _batch = null;
    _pending.clear();
  }

  void _flush() {
    _batch?.cancel();
    _batch = null;
    if (_pending.isEmpty) return;
    final points = List<AnnotationPoint>.of(_pending);
    _pending.clear();
    _send(() async {
      for (var i = 0; i < points.length; i += 64) {
        await access.addAnnotationPoints(points.sublist(i, math.min(i + 64, points.length)));
      }
    });
  }

  /// Queues a call so that all of them reach the other side in the order they
  /// were made. A call that fails ends what was queued for that stroke.
  void _send(Future<void> Function() call) {
    final epoch = _epoch;
    _tail = _tail.then((_) async {
      if (epoch != _epoch || _broken) return;
      try {
        await call();
      } on Object catch (error) {
        _broken = true;
        _report(error);
      }
    });
  }

  /// A call was refused. The other side changing what it allows is told by its
  /// state; anything else means the marks are not reaching it.
  void _report(Object error) {
    if (_ended) return;
    if (error is KdError && error.code == 'control_required') {
      _tell(AnnotationNoticeKind.clearDenied);
      return;
    }
    if (error is KdError &&
        (error.code == KdErrorCode.permissionDenied || error.code == 'unsupported')) {
      return;
    }
    if (_active) _tell(AnnotationNoticeKind.sendFailed);
  }

  // What the session reports ----------------------------------------------------

  void _onAccess(AnnotationState next) {
    final before = _state;
    _state = next;
    final told = _active || board.hasInk;
    if (next.closed && !before.closed) {
      _reset(told ? AnnotationNoticeKind.remoteClosed : null);
    } else if (next.revision != before.revision) {
      // A new revision means the whiteboard over there is not the one the marks
      // were drawn on: they go. The user is told, unless the clear was theirs.
      final at = _ownResetAt;
      final own = at != null && DateTime.now().difference(at) < _replyTime;
      _ownResetAt = null;
      if (told && !own && !shared) {
        _reset(AnnotationNoticeKind.remoteCleared);
      } else {
        // Where the whiteboard is shared, whoever cleared it is named in a note
        // over the picture and the viewer stays in annotation.
        _stopGesture();
        board.clear();
        _inkSent = false;
      }
    }
    notifyListeners();
  }

  /// Somebody cleared the whole shared whiteboard: what this viewer drew is gone
  /// from it as well.
  void _onSharedClear(SharedInkClear clear) {
    if (!clear.all || clear.participantId == session.collaboration?.state.selfId) return;
    _stopGesture();
    board.clear();
    _inkSent = false;
    notifyListeners();
  }

  void _onGrants(Set<SessionPermission> granted) {
    final now = granted.contains(SessionPermission.annotation);
    final lost = _permitted && !now;
    _permitted = now;
    // The change of revision that comes with it may have been seen first, and
    // told something less exact.
    if (lost) {
      final told = _active || board.hasInk || _notice != null;
      _reset(told ? AnnotationNoticeKind.revoked : null);
    }
    notifyListeners();
  }

  void _onSession(SessionState state) {
    if (state.kind == SessionStateKind.connected) return;
    // Nothing of the marks survives a link that is gone or being made again.
    _reset(null);
    _clearNotice();
    if (state.kind == SessionStateKind.closed) {
      _ended = true;
      for (final sub in _subs) {
        unawaited(sub.cancel());
      }
      _batch?.cancel();
    }
    notifyListeners();
  }

  void _onDisplays(List<RemoteDisplay> displays) {
    final before = board.live;
    board.retainDisplays(displays);
    if (before != null && board.live == null) _stopGesture();
  }

  void _onActiveDisplay(int? id) {
    // A stroke does not follow the user to another display.
    if (board.drawing) endStroke();
  }

  /// Leaves annotation: the marks go, nothing more is sent for them. With a
  /// [kind] the user is told why.
  void _reset(AnnotationNoticeKind? kind) {
    _stopGesture();
    board.clear();
    _inkSent = false;
    _active = false;
    if (kind != null) _tell(kind);
    notifyListeners();
  }

  void _tell(AnnotationNoticeKind kind) {
    _notice = kind;
    _noticeSerial++;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _batch?.cancel();
    board.dispose();
    super.dispose();
  }
}
