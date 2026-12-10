import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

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

/// How long the picture from before the matching is kept while the screen that
/// matches the window has none of its own. Past it the picture of the screen is
/// shown as it is, whatever it has.
const Duration kMatchOpeningLimit = Duration(seconds: 30);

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

/// What the user is told about matching the window, for the page to say.
enum MatchWindowNoticeKind {
  /// Switching it on failed; the normal picture is shown.
  startFailed,

  /// It was wanted (chosen last time) but somebody else has it. The normal
  /// picture is shown, and it is the user who decides whether to take it over.
  occupied,

  /// The new size was not taken; the screen keeps its last size.
  resizeFailed,

  /// Switching it off failed.
  endFailed,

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
    _on = _choice.on;
    _wasActive = access.matchWindowState.enabled;
    _wasPaused = pause != null;
    access.matchWindowChanges.listen(_onState);
    _views.addListener(_onViews);
    session.frames?.listen((_) => _onFrame());
    session.state.listen((state) {
      if (state.isClosed) {
        _timer?.cancel();
        _stretchTimer?.cancel();
        _openingTimer?.cancel();
      }
    });
  }

  static final Expando<SessionMatchWindow> _all = Expando('SessionMatchWindow');

  /// The matching of [session], or null where the session has no such thing.
  /// Whether the other computer can do it is [MatchWindowState.supported].
  static SessionMatchWindow? of(RemoteSession session) {
    final access = session.displayAccess?.matchWindow;
    final views = SessionDisplayViews.of(session);
    if (access == null || views == null) return null;
    return _all[session] ??= SessionMatchWindow._(session, access, views);
  }

  final RemoteSession session;
  final MatchWindowAccess access;
  final SessionDisplayViews _views;

  late MatchWindowChoice _choice;
  bool _on = false;
  bool _wasActive = false;
  bool _busy = false;
  bool _starting = false;
  bool _takingOver = false;
  bool _again = false;
  bool _wasPaused = false;
  MatchArea? _area;
  MatchWindowSize? _requested;
  Timer? _timer;
  final _notices = StreamController<MatchWindowNotice>.broadcast();

  // The picture while the other computer catches up; see [opening] and
  // [stretching]. They are worked out whenever listeners are told, never by the
  // getters, which the page asks while it builds.
  bool _awaitingFirst = false;
  bool _opening = false;
  bool _stretching = false;
  bool _stretchGaveUp = false;
  bool _computing = false;
  Size? _before;
  Timer? _openingTimer;
  Timer? _stretchTimer;

  /// What the other computer says now: whether it can do it, and the screen.
  MatchWindowState get state => access.matchWindowState;

  /// The screen of the other computer that matches the window is up.
  bool get active => state.enabled;

  /// Switching it on is under way.
  bool get starting => _starting;

  /// The switch shows on while it is on or coming on.
  bool get switchedOn => active || starting;

  /// While it is on, the other computer shows nothing but its screen: it cannot
  /// send several displays at once, or its app is too old to do that for a
  /// match.
  bool get showsOnlyScreen => switchedOn && !state.multiDisplay;

  /// The screen is up and the tab shows it by itself, so it takes the size of
  /// the window as it changes.
  bool get following => active && _views.showsMatch;

  /// Why the screen that is up does not follow the window; null while it does.
  MatchPause? get pause => !active || following
      ? null
      : _views.tiled
      ? MatchPause.tiled
      : MatchPause.elsewhere;

  /// Switching it on (or taking it over) is under way, or it is on and the screen
  /// has no picture of its own yet. The other computer needs seconds to make the
  /// screen, move the windows and start sending it: the picture from before is
  /// kept meanwhile, and the user is told what is going on. It ends with the
  /// first picture of the screen; where frames do not pass through here (a native
  /// texture) that cannot be seen, and it ends when the other computer has
  /// answered. [kMatchOpeningLimit] is the longest it lasts.
  bool get opening => _opening;

  /// The size of the display whose picture is kept while the tab shows the new
  /// screen but [opening]; null when the tab does not (it still shows that
  /// display itself, or something else).
  Size? get holdSize => _opening && following ? _before : null;

  /// The window has a shape that the screen does not have yet, and the picture
  /// of the screen is not there in the new shape: the page stretches what it has
  /// over the whole window, as a black bar is worse than a little distortion. It
  /// ends when the picture comes, or [kMatchStretchLimit] after the last change
  /// of the window.
  bool get stretching => _stretching;

  /// Taking the matching over from somebody else is under way. The other side
  /// first puts its windows back and then opens the new screen, which can take
  /// a few seconds.
  bool get takingOver => _takingOver;

  /// Somebody else has the matching, so it cannot be switched on.
  bool get occupied => !active && state.unavailableCode == kMatchWindowOccupied;

  /// The person on the roster with [id]; null where the other computer did not
  /// say who, or the roster does not know them.
  CollaborationParticipant? participantOf(int? id) {
    final person = CollaborationLive.of(session)?.state.byId(id);
    return person?.kind == CollaborationParticipantKind.local ? null : person;
  }

  /// Whoever has the matching now, if the roster knows them.
  CollaborationParticipant? get occupant => participantOf(state.occupantParticipantId);

  /// Whether this viewer may take the matching over: it is for whoever
  /// operates, or for the only person connected. The other computer decides in
  /// the end.
  bool get canTakeOver => !(CollaborationLive.of(session)?.restricted ?? false);

  MatchHiDpi get hiDpi => _choice.hiDpi;

  /// Things to tell the user: a failure, or the other side ending it.
  Stream<MatchWindowNotice> get notices => _notices.stream;

  /// The page tells where the picture is drawn, each time that changes. It is
  /// the one input all changes share: the pause starts again with each.
  void updateArea(MatchArea area) {
    if (_area == area) return;
    _area = area;
    if (!active) {
      _maybeStart();
    } else if (following) {
      _wait();
    }
    _review();
  }

  /// Starts the pause again; the other computer is asked when it is over.
  void _wait() {
    _timer?.cancel();
    _timer = Timer(kMatchWindowDebounce, () {
      unawaited(_resize());
      _review();
    });
    _restartStretchLimit();
  }

  /// The window changed: the picture is stretched for at most [kMatchStretchLimit]
  /// from now (the limit starts with the stretching, which is looked at next).
  void _restartStretchLimit() {
    _stretchGaveUp = false;
    _stretchTimer?.cancel();
  }

  /// The tab shows the screen by itself again, or no longer does. Nothing is
  /// asked while it does not: what the window did meanwhile is looked at when it
  /// does, after the same pause, and asked for if the size is not the one it has.
  void _onViews() {
    final paused = pause != null;
    if (paused == _wasPaused) return;
    _wasPaused = paused;
    if (paused) {
      _timer?.cancel();
    } else if (active) {
      _wait();
    }
    _review();
  }

  /// The switch of the menu.
  Future<void> setOn(bool on) async {
    if (_busy || on == switchedOn) return;
    _choice = MatchWindowChoice(on: on, hiDpi: _choice.hiDpi);
    _remember();
    _on = on;
    if (on) {
      await _start();
      return;
    }
    _timer?.cancel();
    if (!active) return;
    _busy = true;
    _awaitingFirst = false;
    notifyListeners();
    try {
      await access.endMatchWindow();
    } on Object catch (error) {
      _notices.add(MatchWindowNotice(MatchWindowNoticeKind.endFailed, _codeOf(error)));
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// The HiDPI option of the menu. While it is on, the other computer rebuilds
  /// its screen at once: this is a click, not a window being dragged.
  Future<void> setHiDpi(MatchHiDpi value) async {
    if (value == _choice.hiDpi) return;
    _choice = MatchWindowChoice(on: _choice.on, hiDpi: value);
    _remember();
    notifyListeners();
    if (active) {
      _timer?.cancel();
      _restartStretchLimit();
      await _resize();
    }
  }

  /// Takes the matching over from the participant who has it: theirs ends and
  /// one for this window starts. Only the user asks for this, never the app by
  /// itself. From then on it is as if the user had switched it on.
  Future<void> takeOver() async {
    final area = _area;
    final size = area == null ? null : matchWindowSizeFor(area, _choice.hiDpi);
    if (size == null || _busy || active || session.currentState.isClosed) return;
    _busy = _takingOver = true;
    _beginOpening();
    notifyListeners();
    try {
      await access.takeOverMatchWindow(size);
      _requested = size;
      _on = true;
      _choice = MatchWindowChoice(on: true, hiDpi: _choice.hiDpi);
      _remember();
    } on Object catch (error) {
      _awaitingFirst = false;
      _notices.add(MatchWindowNotice(MatchWindowNoticeKind.takeOverFailed, _codeOf(error)));
    } finally {
      _busy = _takingOver = false;
      notifyListeners();
    }
    if (_again) _afterRequest();
  }

  void _remember() => MatchWindowMemory.instance?.remember(session.peerId, _choice);

  /// Starts when it is wanted (chosen last time, or just now), the other
  /// computer can do it and the window has an area. Where somebody else has
  /// it, that is told once and nothing is taken from them.
  void _maybeStart() {
    final s = state;
    if (!_on || active || _busy || !s.supported || _area == null) return;
    if (s.unavailableCode == kMatchWindowOccupied) {
      _on = false;
      _notices.add(
        MatchWindowNotice(
          MatchWindowNoticeKind.occupied,
          kMatchWindowOccupied,
          s.occupantParticipantId,
        ),
      );
    } else if (s.available) {
      unawaited(_start());
    }
  }

  Future<void> _start() async {
    final size = _area == null ? null : matchWindowSizeFor(_area!, _choice.hiDpi);
    if (size == null || _busy || session.currentState.isClosed) return;
    _busy = _starting = true;
    _beginOpening();
    notifyListeners();
    try {
      await access.startMatchWindow(size);
      _requested = size;
    } on Object catch (error) {
      // The normal picture stays. What was chosen is not forgotten: the next
      // session tries again.
      _on = false;
      _awaitingFirst = false;
      final code = _codeOf(error);
      _notices.add(
        code == kMatchWindowOccupied
            ? MatchWindowNotice(MatchWindowNoticeKind.occupied, code, state.occupantParticipantId)
            : MatchWindowNotice(MatchWindowNoticeKind.startFailed, code),
      );
    } finally {
      _busy = _starting = false;
      notifyListeners();
    }
    if (_again) _afterRequest();
  }

  /// Asks for the size the area has now, unless that is what was asked for. The
  /// size the other computer made of it can differ (it may have had to pick
  /// another mode); that is shown as it is and not asked for again.
  Future<void> _resize() async {
    if (!_on || !following || session.currentState.isClosed) return;
    if (_busy) {
      _again = true;
      return;
    }
    final size = _area == null ? null : matchWindowSizeFor(_area!, _choice.hiDpi);
    final requested = _requested;
    if (size == null || (requested != null && _sameSize(size, requested))) return;
    _busy = true;
    try {
      await access.resizeMatchWindow(size);
      _requested = size;
    } on Object catch (error) {
      if (access.matchWindowState.enabled) {
        _notices.add(MatchWindowNotice(MatchWindowNoticeKind.resizeFailed, _codeOf(error)));
      } else {
        // The screen is gone: it ended without us.
        _onState(access.matchWindowState);
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
    if (_again) _afterRequest();
  }

  /// A change came in while a request was out: look at the area again.
  void _afterRequest() {
    _again = false;
    unawaited(_resize());
  }

  void _onState(MatchWindowState next) {
    final ended = _wasActive && !next.enabled;
    _wasActive = next.enabled;
    _wasPaused = pause != null;
    if (ended) {
      _timer?.cancel();
      _stretchTimer?.cancel();
      _stretchGaveUp = false;
      _awaitingFirst = false;
      _requested = null;
      // Ended by the user's own switch it is not news; so is a session that
      // is over. Otherwise the other side did it, and the user is told once.
      if (_on && !session.currentState.isClosed) {
        _on = false;
        final by = next.takenOverByParticipantId;
        _notices.add(
          by != null || next.failureCode == kMatchWindowTakenOver
              ? MatchWindowNotice(MatchWindowNoticeKind.takenOver, next.failureCode, by)
              : MatchWindowNotice(MatchWindowNoticeKind.hostEnded, next.failureCode),
        );
      }
    }
    notifyListeners();
    _maybeStart();
  }

  /// The tab keeps what it shows until the screen that is about to match the
  /// window has a picture. Called when a request for the screen goes out.
  void _beginOpening() {
    _awaitingFirst = true;
    final shown = _views.mainDisplayId;
    final display = session.currentDisplays.where((d) => d.id == shown).firstOrNull;
    _before = display == null ? null : Size(display.width.toDouble(), display.height.toDouble());
    _openingTimer?.cancel();
    _openingTimer = Timer(kMatchOpeningLimit, () {
      _awaitingFirst = false;
      _review();
    });
  }

  /// Frames of the session come through here (not as a native texture): the
  /// picture of the screen may have arrived.
  void _onFrame() {
    if (_opening || _stretching) _review();
  }

  /// Tells the listeners if what the picture waits for has changed.
  void _review() {
    if (_computing) return;
    final opening = _opening;
    final stretching = _stretching;
    _work();
    if (opening != _opening || stretching != _stretching) super.notifyListeners();
  }

  /// Everything that is told is worked out first, so that a listener that asks
  /// gets the answer for now.
  @override
  void notifyListeners() {
    if (!_computing) _work();
    super.notifyListeners();
  }

  void _work() {
    _computing = true;
    try {
      if (session.currentState.isClosed) {
        _awaitingFirst = false;
        _opening = _stretching = false;
        return;
      }
      if (_awaitingFirst && _arrived()) {
        _awaitingFirst = false;
        _openingTimer?.cancel();
      }
      _opening = _awaitingFirst;
      _stretching = !_opening && _stretches();
      // Nothing waits for these once there is nothing to wait for.
      if (!_opening) _openingTimer?.cancel();
      if (!_stretching) {
        _stretchTimer?.cancel();
      } else if (!(_stretchTimer?.isActive ?? false)) {
        _stretchTimer = Timer(kMatchStretchLimit, () {
          _stretchGaveUp = true;
          _review();
        });
      }
    } finally {
      _computing = false;
    }
  }

  /// Whether frames pass through here, so that it can be seen what size the
  /// picture has. A native texture shows nothing of that.
  bool get _seesFrames => session.textureId == null && session.frames != null;

  /// The picture the page draws has the shape of [display].
  bool _pictureFits(MatchedDisplay display) {
    final frame = session.latestFrame;
    return frame != null && _hasShapeOf(frame.width, frame.height, display);
  }

  /// The screen has its first picture, or the other computer answered (it is
  /// done, or it failed) where that cannot be seen.
  bool _arrived() {
    final display = state.display;
    if (display != null && _seesFrames) return _pictureFits(display);
    return !_busy;
  }

  /// The window is not the shape of the screen yet, or the picture is not.
  bool _stretches() {
    final display = state.display;
    final want = _area == null ? null : matchWindowSizeFor(_area!, _choice.hiDpi);
    if (!_on || !following || _stretchGaveUp || display == null || want == null) return false;
    final asked = _requested;
    // What the other computer made of the request is what it is, also where it
    // is not what was asked for.
    final settled =
        !_busy && !(_timer?.isActive ?? false) && asked != null && _sameSize(want, asked);
    final sized = settled || (display.width == want.width && display.height == want.height);
    return !(sized && (!_seesFrames || _pictureFits(display)));
  }

  static String? _codeOf(Object error) => error is KdError ? error.code : null;
}
