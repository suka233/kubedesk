import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart' show NativeKubeDeskClient;

import '../../shell/match_window_memory.dart';
import '../collaboration/collaboration_live.dart';
import '../collaboration/participant_style.dart';
import 'session_displays.dart';

/// Pauses after the last change of the window before the other computer is
/// asked for a new size.
const Duration kMatchWindowDebounce = Duration(milliseconds: 400);

/// The smallest picture that is asked for. A window smaller than this keeps
/// this size and the picture is letterboxed in it.
const Size kMatchWindowMinSize = Size(320, 180);

/// Scaling from which the automatic HiDPI choice is on.
const double kMatchWindowHiDpiScale = 1.75;

/// How long the picture is stretched over the window while the other computer
/// catches up with a new size, counted from the last change of the window. A
/// picture that is not there by then is shown in its own shape again.
const Duration kMatchStretchLimit = Duration(seconds: 3);

/// Time allowed to open a match before asking the host to restore.
const Duration kMatchOpeningLimit = Duration(seconds: 30);

const Duration _matchChangeLimit = Duration(seconds: 15);

/// Where the picture is drawn: its area, and the screen it is drawn on.
@immutable
class MatchArea {
  const MatchArea({required this.size, required this.pixelRatio, required this.screen});

  /// The content area of the session in logical pixels, without the tab strip
  /// (the floating toolbar does not take room from it).
  final Size size;

  /// Physical pixels per logical pixel of the screen the window is on.
  final double pixelRatio;

  /// Resolution of that screen in physical pixels.
  final Size screen;

  @override
  bool operator ==(Object other) =>
      other is MatchArea &&
      other.size == size &&
      other.pixelRatio == pixelRatio &&
      other.screen == screen;

  @override
  int get hashCode => Object.hash(size, pixelRatio, screen);
}

/// The size to ask the other computer for so that its screen is as large as
/// [area] in physical pixels: even, at least [kMatchWindowMinSize], and at most
/// the resolution of the screen the window is on, which is also the limit that
/// is sent along. Null while there is no area to speak of.
MatchWindowSize? matchWindowSizeFor(MatchArea area, MatchHiDpi hiDpi) {
  final ratio = area.pixelRatio;
  if (area.size.isEmpty || ratio <= 0) return null;
  // A product like 1456.0000000001 or 1455.9999999 is the whole pixel.
  int even(double pixels) => (pixels + 0.001).floor() ~/ 2 * 2;
  final width = area.size.width * ratio;
  final height = area.size.height * ratio;
  final maxWidth = area.screen.isEmpty ? width.ceil() : area.screen.width.floor();
  final maxHeight = area.screen.isEmpty ? height.ceil() : area.screen.height.floor();
  return MatchWindowSize(
    width: even(math.min(math.max(width, kMatchWindowMinSize.width), maxWidth.toDouble())),
    height: even(math.min(math.max(height, kMatchWindowMinSize.height), maxHeight.toDouble())),
    hiDpi: switch (hiDpi) {
      MatchHiDpi.on => true,
      MatchHiDpi.off => false,
      MatchHiDpi.auto => ratio >= kMatchWindowHiDpiScale,
    },
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
}

/// The resolution in physical pixels of the screen [view] is on; empty while
/// the engine cannot say.
///
/// Windows names the screen a window is on by its handle, and the engine keeps
/// a list of screens of its own, so the window can be on one that is not
/// listed (the engine logs that it did not find the monitor). Asking the view
/// for its display then fails with a null check. A change of the list is
/// reported as a change of metrics, which is when the page asks again.
Size screenSizeOf(FlutterView view) {
  try {
    return view.display.size;
  } on Error {
    return Size.zero;
  }
}

bool _sameSize(MatchWindowSize a, MatchWindowSize b) =>
    a.width == b.width &&
    a.height == b.height &&
    a.hiDpi == b.hiDpi &&
    a.maxWidth == b.maxWidth &&
    a.maxHeight == b.maxHeight;

/// Whether a picture of [width] x [height] pixels has the shape of [display],
/// so that it fills the screen's place without bars or distortion that can be
/// seen. The same shape in another number of pixels (a HiDPI screen) counts.
bool _hasShapeOf(int width, int height, MatchedDisplay display) {
  if (width <= 0 || height <= 0 || display.width <= 0 || display.height <= 0) return false;
  final picture = width / height;
  final screen = display.width / display.height;
  return (picture - screen).abs() <= screen * 0.005;
}

/// What the other computer says while somebody else has the matching.
const String kMatchWindowOccupied = 'virtual_display_occupied';

/// What it says to the one whose matching another participant took over.
const String kMatchWindowTakenOver = 'virtual_display_taken_over';

/// The host confirmed a local restoration through its recovery controls.
const String kMatchWindowHostRestored = 'match_window_host_restored';

/// The current window matching operation.
enum MatchWindowPhase { closed, opening, matched, adjusting, canceling, closing }

/// What the user is told about matching the window, for the page to say.
enum MatchWindowNoticeKind {
  /// Switching it on failed; the normal picture is shown.
  startFailed,

  /// It was wanted (chosen last time) but somebody else has it. The normal
  /// picture is shown, and it is the user who decides whether to take it over.
  occupied,

  /// The new size was not taken; the screen keeps its last size.
  resizeFailed,

  /// The host restored the desktop using its local controls.
  hostRestored,

  /// The other computer ended it (its person, a revoked permission).
  hostEnded,

  /// Another participant took it over; the normal picture is shown.
  takenOver,

  /// Taking it over did not work.
  takeOverFailed,
}

@immutable
class MatchWindowNotice {
  const MatchWindowNotice(this.kind, [this.code, this.participantId]);

  final MatchWindowNoticeKind kind;

  /// The error code behind it, where there is one.
  final String? code;

  /// Who holds the matching ([MatchWindowNoticeKind.occupied]) or took it
  /// over ([MatchWindowNoticeKind.takenOver]), where the other computer said.
  final int? participantId;
}

/// Why the screen that matches the window is not following the window.
enum MatchPause {
  /// The tab shows all displays in one picture, the screen among them.
  tiled,

  /// The tab shows another display.
  elsewhere,
}

/// Matching the other computer's screen to the window of one session.
///
/// Like [SessionViewState], one is kept per session, so it survives moving the
/// tab to another window. It holds the choice (on or off, HiDPI), asks the
/// other computer for the size the window needs and follows the window as it
/// changes: whatever changes the area (resizing, full screen, another monitor)
/// starts the same pause, and the other computer is asked once it ended.
///
/// The screen only follows the window that shows it by itself. While the tab
/// shows it among others (tiled) or shows another display, the screen keeps the
/// size it has, however the window changes, and no request is made; when it is
/// shown by itself again the window is looked at once more.
class SessionMatchWindow extends ChangeNotifier {
  SessionMatchWindow._(this.session, this.access, this._views) {
    _choice = MatchWindowMemory.instance?.of(session.peerId) ?? const MatchWindowChoice();
    _wanted = _choice.on || state.enabled;
    _wasActive = state.enabled;
    _phase = state.enabled ? MatchWindowPhase.matched : MatchWindowPhase.closed;
    _wasFollowing = following;
    access.matchWindowChanges.listen(_onState);
    _views.addListener(_onViews);
    session.frames?.listen((_) => _checkFrame());
    final presentation = session;
    if (presentation is SessionFramePresentation) {
      (presentation as SessionFramePresentation).framePresentationChanges.listen((_) {
        _checkFrame();
      });
    }
    session.state.listen((next) {
      if (next.isClosed) _sessionEnded();
      if (next.kind == SessionStateKind.connected) {
        if (_disconnected) {
          _disconnected = false;
          _wanted = _choice.on;
        }
        _maybeStart();
      }
    });
  }

  static final Expando<SessionMatchWindow> _all = Expando('SessionMatchWindow');
  static final _locallyClosing = Expando<bool>();

  /// The matching of [session], or null where the session has no such thing.
  static SessionMatchWindow? of(RemoteSession session) {
    final access = session.displayAccess?.matchWindow;
    final views = SessionDisplayViews.of(session);
    if (access == null || views == null) return null;
    return _all[session] ??= SessionMatchWindow._(session, access, views);
  }

  /// Suppresses matching notices as soon as a local session close begins.
  static void beginSessionClose(RemoteSession session) {
    _locallyClosing[session] = true;
  }

  /// Closes [session] locally, suppressing notices before the native call.
  static Future<void> closeSession(RemoteSession session) {
    beginSessionClose(session);
    return session.close();
  }

  final RemoteSession session;
  final MatchWindowAccess access;
  final SessionDisplayViews _views;

  late MatchWindowChoice _choice;
  late MatchWindowPhase _phase;
  late bool _wanted;
  late bool _wasActive;
  late bool _wasFollowing;
  int? _lastTakeover;
  bool _disconnected = false;
  bool _takingOver = false;
  int _generation = 0;
  MatchArea? _area;
  MatchWindowSize? _requested;
  MatchWindowSize? _target;
  MatchedDisplay? _result;
  bool _answered = false;
  bool _restoringMatch = false;
  Image? _previousFrame;
  Size? _before;
  Timer? _timer;
  Timer? _deadline;
  Timer? _stretchTimer;
  bool _stretchGaveUp = false;
  bool _stretching = false;
  final _notices = StreamController<MatchWindowNotice>.broadcast();

  /// The operation currently visible to the viewer.
  MatchWindowPhase get phase => _phase;

  /// The opening request can be canceled even while it waits for a picture.
  bool get canCancel => phase == MatchWindowPhase.opening;

  /// The requested physical pixel size while opening or adjusting.
  MatchWindowSize? get target => _target;

  /// Pointer and keyboard input are discarded until the new picture is ready.
  bool get blocksInput => switch (phase) {
    MatchWindowPhase.opening ||
    MatchWindowPhase.adjusting ||
    MatchWindowPhase.canceling ||
    MatchWindowPhase.closing => true,
    _ => false,
  };

  bool get _ending => phase == MatchWindowPhase.canceling || phase == MatchWindowPhase.closing;

  /// The negotiated availability and current host display.
  MatchWindowState get state => access.matchWindowState;

  /// The host reports an active match.
  bool get active => state.enabled;

  /// The opening command has yet to complete.
  bool get starting => opening && !_answered && !_takingOver;

  /// The switch shows the requested state throughout the transition.
  bool get switchedOn =>
      (opening && !_takingOver) ||
      phase == MatchWindowPhase.matched ||
      phase == MatchWindowPhase.adjusting;

  /// Whether the host can only send the matched display during a match.
  bool get showsOnlyScreen => (active || opening) && !state.multiDisplay;

  /// The matched display follows the window that shows it by itself.
  bool get following => active && _views.showsMatch;

  MatchPause? get pause => !active || following
      ? null
      : _views.tiled
      ? MatchPause.tiled
      : MatchPause.elsewhere;

  /// Creating the display or waiting for its first visible picture.
  bool get opening => phase == MatchWindowPhase.opening;

  /// Geometry of the previous main picture while opening or restoring.
  Size? get holdSize => opening || _ending ? _before : null;

  bool get stretching => _stretching;
  bool get takingOver => _takingOver;
  bool get occupied => !active && state.unavailableCode == kMatchWindowOccupied;

  /// The person on the roster with [id], where known.
  CollaborationParticipant? participantOf(int? id) {
    final person = CollaborationLive.of(session)?.state.byId(id);
    return person?.kind == CollaborationParticipantKind.local ? null : person;
  }

  CollaborationParticipant? get occupant => participantOf(state.occupantParticipantId);
  bool get canTakeOver => !(CollaborationLive.of(session)?.restricted ?? false);
  MatchHiDpi get hiDpi => _choice.hiDpi;

  /// Filters notices at delivery, including those already queued when closing began.
  Stream<MatchWindowNotice> get notices =>
      _notices.stream.where((_) => _locallyClosing[session] != true);

  MatchWindowSize? get _size => _area == null ? null : matchWindowSizeFor(_area!, hiDpi);

  /// Records the latest window geometry even while another size is in flight.
  void updateArea(MatchArea area) {
    if (_area == area) return;
    _area = area;
    if (phase == MatchWindowPhase.closed) {
      _maybeStart();
    } else if (following && !_ending) {
      _restartStretchLimit();
      if (phase == MatchWindowPhase.matched) _wait();
    }
    _reviewStretch();
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(kMatchWindowDebounce, () {
      _timer = null;
      unawaited(_resize());
      _reviewStretch();
    });
  }

  void _restartStretchLimit() {
    _stretchGaveUp = false;
    _stretchTimer?.cancel();
  }

  void _onViews() {
    final now = following;
    if (now == _wasFollowing) return;
    _wasFollowing = now;
    if (now && phase == MatchWindowPhase.matched) {
      _wait();
    } else {
      _timer?.cancel();
    }
    _reviewStretch();
  }

  /// Changes the switch. Switching it off during opening cancels the request.
  Future<void> setOn(bool on) async {
    if (_disconnected || session.currentState.isClosed || _ending) return;
    if (!on && canCancel) return cancel();
    if (on == switchedOn) return;
    _wanted = on;
    _choice = MatchWindowChoice(on: on, hiDpi: hiDpi);
    _remember();
    if (on) {
      await _start();
    } else if (active || phase == MatchWindowPhase.adjusting) {
      await _end(canceling: false);
    }
  }

  /// Cancels an opening match and restores the previous desktop.
  Future<void> cancel() async {
    if (!canCancel) return;
    _wanted = false;
    _choice = MatchWindowChoice(on: false, hiDpi: hiDpi);
    _remember();
    await _end(canceling: true);
  }

  /// Applies HiDPI immediately when matched, or after the pending picture arrives.
  Future<void> setHiDpi(MatchHiDpi value) async {
    if (value == hiDpi) return;
    _choice = MatchWindowChoice(on: _choice.on, hiDpi: value);
    _remember();
    _restartStretchLimit();
    _changed();
    if (phase == MatchWindowPhase.matched) {
      _timer?.cancel();
      await _resize();
    }
  }

  /// Starts a match by taking it over from another participant.
  Future<void> takeOver() => _start(takeover: true);

  void _remember() => MatchWindowMemory.instance?.remember(session.peerId, _choice);

  void _maybeStart() {
    final current = state;
    if (_disconnected ||
        !_wanted ||
        active ||
        phase != MatchWindowPhase.closed ||
        !current.supported ||
        _size == null ||
        session.currentState.isClosed) {
      return;
    }
    if (current.unavailableCode == kMatchWindowOccupied) {
      _wanted = false;
      _notices.add(
        MatchWindowNotice(
          MatchWindowNoticeKind.occupied,
          kMatchWindowOccupied,
          current.occupantParticipantId,
        ),
      );
    } else if (current.available) {
      unawaited(_start());
    }
  }

  Future<void> _start({bool takeover = false}) async {
    final size = _size;
    if (size == null ||
        phase != MatchWindowPhase.closed ||
        active ||
        _disconnected ||
        session.currentState.isClosed) {
      return;
    }
    _takingOver = takeover;
    await _applySize(
      MatchWindowPhase.opening,
      size,
      takeover ? access.takeOverMatchWindow : access.startMatchWindow,
    );
  }

  Future<void> _resize() async {
    final size = _size;
    final asked = _requested;
    if (phase != MatchWindowPhase.matched ||
        !_wanted ||
        !following ||
        size == null ||
        (asked != null && _sameSize(size, asked))) {
      return;
    }
    await _applySize(MatchWindowPhase.adjusting, size, access.resizeMatchWindow);
  }

  Future<void> _applySize(
    MatchWindowPhase next,
    MatchWindowSize size,
    Future<MatchedDisplay> Function(MatchWindowSize) send,
  ) async {
    final generation = _begin(next, size);
    final takeover = _takingOver;
    if (next == MatchWindowPhase.adjusting) {
      _deadline = Timer(_matchChangeLimit, () {
        if (!_current(generation)) return;
        NativeKubeDeskClient.logAppView(
          'event=window_match_resize_timeout session_id=${session.sessionId} '
          'width=${size.width} height=${size.height}',
        );
        _settleResizeTimeout(size);
      });
    } else if (next == MatchWindowPhase.opening && !takeover) {
      _deadline = Timer(kMatchOpeningLimit, () {
        if (!_current(generation)) return;
        _noticeFailure(next, 'timeout');
        _wanted = false;
        unawaited(_end(canceling: true));
      });
    }
    try {
      final display = await send(size);
      if (!_current(generation)) {
        // A successful start can arrive after an already completed cancel.
        if (next == MatchWindowPhase.opening &&
            !_wanted &&
            !_disconnected &&
            !session.currentState.isClosed &&
            !switchedOn) {
          await _end(canceling: true);
        }
        return;
      }
      _result = display;
      _requested = size;
      _answered = true;
      if (takeover) {
        _wanted = true;
        _choice = MatchWindowChoice(on: true, hiDpi: hiDpi);
        _remember();
      }
      _checkFrame();
      if (_current(generation) && blocksInput) _changed();
    } on Object catch (error) {
      if (!_current(generation)) return;
      final code = _codeOf(error);
      if (code == 'closed') {
        _sessionEnded();
        return;
      }
      if (state.failureCode == kMatchWindowHostRestored) {
        _hostEnded(state);
        return;
      }
      if (code == 'timeout' && next == MatchWindowPhase.adjusting) {
        _settleResizeTimeout(size);
        return;
      }
      _noticeFailure(next, code);
      if (code == 'timeout') {
        _wanted = false;
        await _end(canceling: next == MatchWindowPhase.opening);
        return;
      }
      if (next == MatchWindowPhase.adjusting && active) {
        _requested = size;
        _settle(MatchWindowPhase.matched);
        if (_size case final latest? when !_sameSize(latest, size)) unawaited(_resize());
      } else {
        _wanted = false;
        _settle(MatchWindowPhase.closed);
      }
    }
  }

  void _settleResizeTimeout(MatchWindowSize size) {
    _generation++;
    _requested = size;
    _settle(MatchWindowPhase.matched);
  }

  void _noticeFailure(MatchWindowPhase request, String? code) {
    final notice = switch ((request, code)) {
      (MatchWindowPhase.adjusting, _) => MatchWindowNotice(
        MatchWindowNoticeKind.resizeFailed,
        code,
      ),
      (_, kMatchWindowOccupied) when !_takingOver => MatchWindowNotice(
        MatchWindowNoticeKind.occupied,
        code,
        state.occupantParticipantId,
      ),
      _ => MatchWindowNotice(
        _takingOver ? MatchWindowNoticeKind.takeOverFailed : MatchWindowNoticeKind.startFailed,
        code,
      ),
    };
    _notices.add(notice);
  }

  Future<void> _end({required bool canceling}) async {
    final restoredMatch = active || _wasActive || _restoringMatch;
    final generation = _begin(canceling ? MatchWindowPhase.canceling : MatchWindowPhase.closing);
    _restoringMatch = restoredMatch;
    _deadline = Timer(_matchChangeLimit, () {
      if (!_current(generation)) return;
      _generation++;
      _settle(MatchWindowPhase.closed);
    });
    try {
      try {
        await access.endMatchWindow();
      } on KdError catch (error) {
        if (error.code != 'timeout' || !_current(generation)) rethrow;
        await access.endMatchWindow();
      }
    } on Object catch (error) {
      if (!_current(generation)) return;
      final code = _codeOf(error);
      if (code == 'closed') {
        _sessionEnded();
        return;
      }
      if (code == 'timeout') return;
      if (active && code != 'virtual_display_not_found') {
        _settle(MatchWindowPhase.matched);
        return;
      }
    }
    if (!_current(generation)) return;
    if (!active && _views.access.subscribedDisplayIds.isEmpty) {
      await _views.restoreMainSubscription();
    }
    if (!_current(generation)) return;
    _answered = true;
    _checkFrame();
  }

  int _begin(MatchWindowPhase next, [MatchWindowSize? size]) {
    final generation = ++_generation;
    _timer?.cancel();
    _deadline?.cancel();
    if (!blocksInput || _before == null) {
      final shown = _views.mainDisplayId;
      final display = session.currentDisplays.where((display) => display.id == shown).firstOrNull;
      _before = display == null ? null : Size(display.width.toDouble(), display.height.toDouble());
    }
    _previousFrame = session.latestFrame;
    _target = size;
    _result = null;
    _answered = false;
    _phase = next;
    _views.setMatchTransition(true);
    _changed();
    return generation;
  }

  bool _current(int generation) =>
      generation == _generation && !_disconnected && !session.currentState.isClosed;

  void _settle(MatchWindowPhase next) {
    _deadline?.cancel();
    _timer?.cancel();
    _target = null;
    _result = null;
    _before = null;
    _previousFrame = null;
    _takingOver = false;
    _restoringMatch = false;
    if (next == MatchWindowPhase.closed) _requested = null;
    _phase = next;
    _views.setMatchTransition(false);
    _changed();
  }

  void _sessionEnded() {
    if (_disconnected) return;
    _disconnected = true;
    _wanted = false;
    _generation++;
    _settle(MatchWindowPhase.closed);
  }

  void _onState(MatchWindowState next) {
    if (session.currentState.isClosed || _disconnected) return;
    final ended = _wasActive && !next.enabled;
    _wasActive = next.enabled;
    final takenOver = next.takenOverByParticipantId;
    final takeoverNotice = next.failureCode == kMatchWindowTakenOver && takenOver != _lastTakeover;
    _lastTakeover = takenOver;
    if (!_ending &&
        (takeoverNotice ||
            next.failureCode == kMatchWindowHostRestored && blocksInput ||
            ended && phase == MatchWindowPhase.matched)) {
      _hostEnded(next);
      return;
    }
    _checkFrame();
    _changed();
    _maybeStart();
  }

  void _hostEnded(MatchWindowState next) {
    _wanted = false;
    _generation++;
    _settle(MatchWindowPhase.closed);
    final code = next.failureCode;
    final by = next.takenOverByParticipantId;
    // A native host can send a selection update before confirming the takeover.
    if (by == null && code == null && session is SessionFramePresentation) return;
    _notices.add(
      MatchWindowNotice(
        switch (code) {
          kMatchWindowTakenOver => MatchWindowNoticeKind.takenOver,
          kMatchWindowHostRestored => MatchWindowNoticeKind.hostRestored,
          _ when by != null => MatchWindowNoticeKind.takenOver,
          _ => MatchWindowNoticeKind.hostEnded,
        },
        code,
        by,
      ),
    );
  }

  void _checkFrame() {
    if (!blocksInput || !_answered || session.currentState.isClosed || !_frameReady()) {
      _reviewStretch();
      return;
    }
    if (_ending) {
      _settle(MatchWindowPhase.closed);
      return;
    }
    _settle(MatchWindowPhase.matched);
    unawaited(_resize());
  }

  bool _frameReady() {
    if (_ending ? active : state.display?.id != _result?.id) return false;
    final source = session;
    if (source is SessionFramePresentation) {
      // The command reply attests to a submission for this generation. The
      // first presentation event may come from the display's separate texture.
      final presentation = source as SessionFramePresentation;
      return presentation.hasPresentedFrame() != false ||
          (!_ending &&
              _result != null &&
              presentation.hasPresentedFrame(displayId: _result!.id) == true) ||
          source is SessionAssistance &&
              !(source as SessionAssistance).grantedPermissions.contains(SessionPermission.view);
    }
    if (session.textureId != null || session.frames == null) return true;
    final frame = session.latestFrame;
    if (_ending && !_restoringMatch && !active) return true;
    if (frame == null || identical(frame, _previousFrame)) return false;
    if (!_ending) {
      final display = _result;
      return display != null && _hasShapeOf(frame.width, frame.height, display);
    }
    final display = SessionDisplayViews.normalDisplays(
      session.currentDisplays,
    ).where((display) => display.id == session.activeDisplayId).firstOrNull;
    return display != null &&
        _hasShapeOf(
          frame.width,
          frame.height,
          MatchedDisplay(
            id: display.id,
            width: display.width,
            height: display.height,
            hiDpi: display.scale == 2,
          ),
        );
  }

  void _changed() {
    _updateStretch();
    notifyListeners();
  }

  void _reviewStretch() {
    final previous = _stretching;
    _updateStretch();
    if (previous != _stretching) notifyListeners();
  }

  void _updateStretch() {
    final display = state.display;
    final want = _size;
    _stretching =
        !_stretchGaveUp &&
        _wanted &&
        following &&
        !opening &&
        !_ending &&
        display != null &&
        want != null &&
        !(_requested != null &&
            _sameSize(want, _requested!) &&
            phase == MatchWindowPhase.matched) &&
        !(display.width == want.width &&
            display.height == want.height &&
            (session.latestFrame == null ||
                _hasShapeOf(session.latestFrame!.width, session.latestFrame!.height, display)));
    if (!_stretching) {
      _stretchTimer?.cancel();
    } else if (!(_stretchTimer?.isActive ?? false)) {
      _stretchTimer = Timer(kMatchStretchLimit, () {
        _stretchGaveUp = true;
        _reviewStretch();
      });
    }
  }

  static String? _codeOf(Object error) => error is KdError ? error.code : null;
}
