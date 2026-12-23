import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_texture/kd_texture.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import '../../shell/routes.dart';
import '../../util/labels.dart';
import '../account/account_support.dart' show showToastOn;
import '../chat/chat_preview.dart';
import '../chat/chat_sheet.dart';
import '../collab/collab_labels.dart';
import '../collab/collab_notes.dart';
import '../collab/collab_pill.dart';
import '../collab/collab_sheet.dart';
import '../collab/follow_ui.dart';
import '../collab/session_collab.dart';
import '../collab/session_follow.dart';
import '../collab/session_ink.dart';
import '../connect/connect_flow.dart';
import '../remote_app/remote_app_controller.dart';
import '../remote_app/remote_app_text.dart';
import '../remote_app/remote_app_view.dart';
import '../remote_app/remote_apps_page.dart';
import '../workspace/workspace_bar.dart';
import '../workspace/workspace_controller.dart';
import '../workspace/workspace_messages.dart';
import '../workspace/workspace_screenshot.dart';
import '../workspace/workspace_switcher.dart';
import '../workspace/workspace_viewport.dart';
import '../workspace/workspace_zoom.dart';
import 'gesture_help.dart';
import 'keys_panel.dart';
import 'open_session.dart';
import 'open_session_widgets.dart';
import 'open_sessions.dart';
import 'remote_keys.dart';
import 'remote_picture.dart';
import 'remote_surface.dart';
import 'remote_text_input.dart';
import 'scroll_bar.dart';
import 'second_screen_input.dart';
import 'session_assist.dart';
import 'session_camera.dart';
import 'session_clipboard.dart';
import 'session_display_prefs.dart';
import 'session_elevation.dart';
import 'session_live.dart';
import 'session_overlays.dart';
import 'session_sheets.dart';
import 'session_toolbar.dart';
import 'session_voice.dart';
import 'session_windows.dart';
import 'touch_engine.dart';
import 'touch_mode_choices.dart';
import 'view_controller.dart';

/// The remote screen of one session with touch control.
///
/// The page draws what an [OpenSession] holds and adds what only a page has: the
/// system keyboard, the notes on the picture and the sheets. With [open] the
/// session goes on when the page is left; a page that was given only a [session]
/// ends it, after a confirmation.
class SessionPage extends StatefulWidget {
  const SessionPage({
    super.key,
    required this.session,
    this.open,
    this.voice,
    this.camera,
    this.secondScreen = false,
  });

  final RemoteSession session;

  /// The entry of [session] in the [OpenSessions].
  final OpenSession? open;
  final bool secondScreen;

  /// The camera interface to use; the running client's when null.
  final CameraClient? camera;

  /// The voice interface to use; the running client's when null.
  final VoiceClient? voice;

  @override
  State<SessionPage> createState() => _SessionPageState();
}

/// Tests where something else covers the place the gesture hint would be tapped
/// away from switch it off.
bool _coachOff = false;

/// Lets the gesture hint come up again on the next session pages (tests): it
/// still shows once for each touch mode with the preferences that were given.
@visibleForTesting
void resetSessionCoach() => _coachOff = false;

/// Does not show the gesture hint on the next session pages (tests).
@visibleForTesting
void skipSessionCoach() => _coachOff = true;

/// The page of whichever of the [OpenSessions] is the current one: switching changes the
/// session in place.
class OpenSessionPage extends StatefulWidget {
  const OpenSessionPage({super.key});

  @override
  State<OpenSessionPage> createState() => _OpenSessionPageState();
}

class _OpenSessionPageState extends State<OpenSessionPage> {
  final OpenSessions _sessions = OpenSessions.instance;
  late OpenSession _open = _sessions.current!;
  ModalRoute<void>? _route;

  @override
  void initState() {
    super.initState();
    _sessions.addListener(_follow);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _sessions.removeListener(_follow);
    super.dispose();
  }

  /// A page on its way out keeps what it shows.
  void _follow() {
    final current = _sessions.current;
    if (current == null || current == _open || !(_route?.isActive ?? false)) return;
    setState(() => _open = current);
  }

  @override
  Widget build(BuildContext context) =>
      SessionPage(key: ObjectKey(_open), session: _open.session, open: _open);
}

class _SessionPageState extends State<SessionPage> with WidgetsBindingObserver {
  late final OpenSession _open;
  SessionLive get _live => _open.live;
  ElevationLive? get _elevation => _open.elevation;
  VoiceLive? get _voice => _open.voice;
  CameraLive? get _camera => _open.camera;
  WindowsSessionsLive? get _windows => _open.windows;
  SessionCollab? get _collab => _open.collab;
  SessionFollow? get _follow => _open.follow;
  SessionInk? get _ink => _open.ink;
  RemoteViewController get _view => _open.view;
  SessionDisplayPrefs get _display => _open.display;
  TouchEngine get _engine => _open.engine;
  RemoteKeys get _keys => _open.keys;
  SessionClipboard? get _clip => _open.clip;
  ChatUnread get _unread => _open.unread;
  WorkspaceController? get _ws => _open.workspace;
  RemoteAppController? get _apps => _open.apps;

  /// How many of these pages there are: one may come before the last one has gone.
  static int _pages = 0;
  SecondScreenInput? _secondScreenInput;
  StreamSubscription<KdPencilHover>? _pencilHover;
  StreamSubscription<void>? _secondScreenGeometry;
  late final ValueNotifier<bool> _edgeSwipe;
  late final RemoteTextInput _ime;
  final FocusNode _focus = FocusNode(debugLabel: 'session keys');

  /// The list of apps and windows is on top of the page.
  bool _switcherOpen = false;

  /// The list of applications is on top of the page, or about to be.
  bool _choosingApp = false;
  bool _keyboardOpen = false;
  bool _sawKeyboardInset = false;

  /// The touch mode whose gesture hint is on screen; null when none is. Each
  /// mode's hint comes up once, the first time it is in use, and is not shown
  /// again by itself (the preferences remember it).
  TouchMode? _coach;

  /// The hint says how the touch gestures changed (once, ever).
  late final bool _coachChanged;
  bool _leaving = false;
  String? _hud;
  Timer? _hudTimer;
  late Set<SessionPermission> _lastGrants;

  RemoteSession get _session => widget.session;
  MobilePrefs get _prefs => MobilePrefs.instance;

  bool get _inWorkspace => _open.inWorkspace;
  TouchMode get _touchMode => _open.touchMode;
  bool get _hostBlocksInput => _open.hostBlocksInput;
  bool get _inputBlocked => _open.inputBlocked;

  /// The page shows an application of the other computer, or is about to.
  bool get _inApp => _open.inApp;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open =
        widget.open ??
        OpenSession(
          _session,
          voice: widget.voice,
          camera: widget.camera,
          secondScreen: widget.secondScreen,
        );
    if (_open.inBackground) _showHud(_open.name);
    _open
      ..attach(this)
      ..onClipboardNote = _onClipboardNote
      ..onTargetLost = _onTargetLost;
    _lastGrants = _live.grants?.value ?? const {};
    _ime = RemoteTextInput(
      keys: _keys,
      onClosed: () {
        if (mounted) setState(() => _keyboardOpen = false);
      },
    );
    if (widget.secondScreen) {
      final session = _session;
      final input = SecondScreenInput(
        view: _view,
        mouse: SessionMouseSink(session),
        platform: defaultTargetPlatform,
        canSend: () => _live.connected && !_inputBlocked && _secondScreenInputMatchesPicture,
        naturalScroll: () => _prefs.naturalScroll,
        moveCursor: _engine.syncCursor,
        pen: session is SecondScreenPenAccess ? session as SecondScreenPenAccess : null,
      );
      _secondScreenInput = input;
      _live.displays.addListener(_onSecondScreenGeometry);
      if (session case final SessionFrameGeometry geometry) {
        _secondScreenGeometry = geometry.framePresentationChanges.listen(
          (_) => _onSecondScreenGeometry(),
        );
      }
      if (defaultTargetPlatform == TargetPlatform.iOS && input.pen?.supportsPen == true) {
        _pencilHover = KdTexture.pencilHover.listen((event) {
          final box = _surfaceKey.currentContext?.findRenderObject();
          if (box is! RenderBox || !box.attached) return;
          input.penHover(
            box.globalToLocal(event.position),
            left: event.left,
            tilt: event.tilt,
            orientation: event.orientation,
          );
        });
      }
    }
    _coach = _coachDue(_touchMode) ? _touchMode : null;
    if (_coach != null) unawaited(_prefs.markCoachSeen(_coach!));
    _coachChanged = _coach == TouchMode.touchpad && !_prefs.gestureNoticeSeen;
    if (_coachChanged) unawaited(_prefs.markGestureNoticeSeen());

    _prefs.addListener(_onPrefs);
    _windows?.addListener(_rebuild);
    _display.addListener(_rebuild);
    _live.grants?.addListener(_onGrantsChanged);
    _live.assist?.addListener(_onInputBlock);
    _live.link?.addListener(_onInputBlock);
    _live.hostInput?.addListener(_rebuild);
    _live.viewOnly.addListener(_onInputBlock);
    _live.cursor.addListener(_scheduleInsets);
    _live.activeDisplay.addListener(_onDisplayChanged);
    _live.state.addListener(_onStateChanged);
    _view.addListener(_onViewChanged);
    _open.addListener(_onWorkspaceChanged);
    _apps
      ?..addListener(_onApps)
      ..onNotice = _onAppNotice;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tellAppEnd();
      _reopenApp();
    });
    _session.appViewInputDetails?.caret.addListener(_showCaret);
    if (_open.appsWanted) unawaited(_startWithApps());
    _edgeSwipe = Navigator.of(context).userGestureInProgressNotifier..addListener(_onEdgeSwipe);
    _pages++;
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // With fewer animations asked for, the picture does not glide after the operator.
    _follow?.reduceMotion = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hudTimer?.cancel();
    _touchNoteCooldown?.cancel();
    _prefs.removeListener(_onPrefs);
    _windows?.removeListener(_rebuild);
    _display.removeListener(_rebuild);
    _live.grants?.removeListener(_onGrantsChanged);
    _live.assist?.removeListener(_onInputBlock);
    _live.link?.removeListener(_onInputBlock);
    _live.hostInput?.removeListener(_rebuild);
    _live.viewOnly.removeListener(_onInputBlock);
    _live.cursor.removeListener(_scheduleInsets);
    _live.activeDisplay.removeListener(_onDisplayChanged);
    _live.state.removeListener(_onStateChanged);
    _view.removeListener(_onViewChanged);
    _open.removeListener(_onWorkspaceChanged);
    _edgeSwipe.removeListener(_onEdgeSwipe);
    _apps?.removeListener(_onApps);
    _session.appViewInputDetails?.caret.removeListener(_showCaret);
    _ime.hide();
    unawaited(_pencilHover?.cancel());
    unawaited(_secondScreenGeometry?.cancel());
    if (widget.secondScreen) _live.displays.removeListener(_onSecondScreenGeometry);
    _secondScreenInput?.dispose();
    _focus.dispose();
    if (--_pages == 0) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    if (widget.open == null) _open.close();
    _open.detach(this);
    super.dispose();
  }

  // Room for the cursor --------------------------------------------------------

  final GlobalKey _surfaceKey = GlobalKey(debugLabel: 'remote surface');
  final GlobalKey _controlsKey = GlobalKey(debugLabel: 'session controls');
  bool _insetsScheduled = false;
  Size? _insetsViewport;

  /// The toolbar and the keys panel lie over the bottom of the picture: the cursor
  /// has to stay out of them, and the picture has to be movable far enough to
  /// bring its bottom edge out from under them. They are measured after each
  /// layout.
  void _scheduleInsets() {
    if (_insetsScheduled) return;
    _insetsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _insetsScheduled = false;
      if (mounted) _syncInsets();
    });
  }

  void _syncInsets() {
    final surface = _surfaceKey.currentContext?.findRenderObject();
    final controls = _controlsKey.currentContext?.findRenderObject();
    var below = 0.0;
    if (!_open.collapsed &&
        surface is RenderBox &&
        controls is RenderBox &&
        surface.attached &&
        controls.attached &&
        surface.hasSize) {
      final top = controls.localToGlobal(Offset.zero).dy;
      final bottom = surface.localToGlobal(Offset.zero).dy + surface.size.height;
      // The picture of an application goes on under the keyboard.
      final most = surface.size.height * (_inApp ? 0.75 : 0.5);
      below = (bottom - top).clamp(0.0, most).toDouble();
    }
    final reach = cursorReach(_live.cursor.value, cursorDrawScale(_view));
    final before = (_view.covered, _view.reach, _insetsViewport);
    _view.setInsets(
      covered: EdgeInsets.only(bottom: below),
      reach: reach,
    );
    _insetsViewport = _view.viewport;
    if (before != (_view.covered, _view.reach, _insetsViewport)) {
      _engine.keepInView();
      _showCaret();
    }
  }

  // Live updates ------------------------------------------------------------

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onPrefs() {
    _coachForMode();
    if (mounted) setState(() {});
  }

  /// The hint of [mode] has not been shown yet.
  bool _coachDue(TouchMode mode) => !widget.secondScreen && !_coachOff && !_prefs.coachSeen(mode);

  /// Another touch mode was chosen: its hint comes up if it never did, and the
  /// hint of the old one, which says what the old gestures do, goes.
  void _coachForMode() {
    if (_coach == _touchMode) return;
    _coach = _coachDue(_touchMode) ? _touchMode : null;
    if (_coach != null) unawaited(_prefs.markCoachSeen(_coach!));
  }

  /// The finger turned out to swipe the page away: it does not operate the computer.
  void _onEdgeSwipe() {
    if (_edgeSwipe.value) _engine.cancelAll();
  }

  /// Runs while a note about blocked touches is fresh, so that a second touch
  /// right away does not stack another one.
  Timer? _touchNoteCooldown;

  /// A finger went down on a picture that sends nothing, or whose input the
  /// other computer may not apply: say why. The dimmed picture of a link that
  /// is down explains itself, and a restart has its own card.
  void _onTouchDown(PointerDownEvent event) {
    if (!_live.connected || _live.linkDown) return;
    if (_live.assistState.waitingRestart || !mounted) return;
    final issue = _live.inputIssue;
    if (!_inputBlocked && issue == null) return;
    if (_touchNoteCooldown?.isActive ?? false) return;
    _touchNoteCooldown = Timer(const Duration(seconds: 4), () {});
    final l = context.l10n;
    final message = !_live.allowsInput
        ? l.sessionTouchHostDenied
        : _live.viewOnly.value
        ? l.sessionTouchViewOnly
        : switch (issue) {
            HostInputIssue.secureDesktop => l.sessionTouchIssueSecure,
            HostInputIssue.accessibilityMissing => l.sessionTouchIssueAccess,
            HostInputIssue.elevatedWindow => l.sessionTouchIssueElevated,
            HostInputIssue.injectionFailed || null => l.sessionTouchIssueFailed,
          };
    _showHud(message, const Duration(seconds: 4));
  }

  /// Whether input goes out may have changed; the session has let go of what was held.
  void _onInputBlock() {
    _secondScreenInput?.cancelAll();
    if (_hostBlocksInput) {
      if (_keyboardOpen) _ime.hide();
      _keyboardOpen = false;
      _open.keysOpen = false;
    }
    if (mounted) setState(() {});
  }

  /// Tells the user what the other side just switched.
  void _onGrantsChanged() {
    final grants = _live.grants!.value;
    final message = permissionChangeMessage(context.l10n, _lastGrants, grants);
    _lastGrants = grants;
    _onInputBlock();
    if (message != null) _showHud(message, const Duration(seconds: 4));
  }

  void _onDisplayChanged() {
    _secondScreenInput?.cancelAll();
    if (mounted) setState(() {});
  }

  bool get _secondScreenInputMatchesPicture {
    final session = _session;
    if (session case final SessionFrameGeometry geometry) {
      final displayed = geometry.presentedFrameSize;
      final expected = _live.currentDisplay;
      return expected != null &&
          displayed != null &&
          secondScreenPictureMatches(
            displayed,
            Size(expected.width.toDouble(), expected.height.toDouble()),
          );
    }
    return true;
  }

  void _onSecondScreenGeometry() {
    if (!_secondScreenInputMatchesPicture) _secondScreenInput?.cancelAll();
    if (mounted) setState(() {});
  }

  /// The page shows only whether the picture is zoomed in or moved. The picture
  /// and the magnifier repaint by themselves, so that panning (also the picture
  /// walking on by itself at the edge) does not rebuild the whole page every
  /// frame.
  bool _zoomShown = false;

  void _onViewChanged() {
    if (_view.isAdjusted == _zoomShown) return;
    _zoomShown = _view.isAdjusted;
    if (mounted) setState(() {});
  }

  void _onStateChanged() {
    final state = _live.state.value;
    if (state.kind != SessionStateKind.connected) _secondScreenInput?.cancelAll();
    if (!state.isClosed) {
      // The scroll bar and the veil follow whether the session is connected.
      if (mounted) setState(() {});
      _reopenApp();
      return;
    }
    _ime.hide();
    if (state.closeReason == 'local' && !_leaving && !widget.secondScreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leave());
    }
    if (mounted) setState(() => _keyboardOpen = false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _clip?.onLifecycle(state);
    if (state == AppLifecycleState.resumed) {
      _tellAppEnd();
      return _reopenApp();
    }
    // Fingers and keys cannot be tracked while the app is in the background.
    _secondScreenInput?.cancelAll();
    _engine.cancelAll();
    _keys.releaseAll();
  }

  void _onClipboardNote(ClipboardNote note) {
    if (mounted) _showHud(clipboardNoteText(context.l10n, note), clipboardNoteDuration(note));
  }

  // Window workspace -------------------------------------------------------

  /// Space the toolbar keeps under the picture in the window workspace: its
  /// height and the gap below it.
  static const double _toolbarReserved = 64;

  void _onWorkspaceChanged() {
    if (!mounted) return;
    setState(() {});
    // While the list is open, whoever opened it says it together with the rest.
    if (_switcherOpen) return;
    if (_takeFallbackNote() case final note?) _showHud(note, const Duration(seconds: 5));
  }

  /// What to tell once per session: the other computer could not host the
  /// workspace on a virtual display and resizes the window itself. Null when
  /// that is not so, or was said already.
  String? _takeFallbackNote() {
    final target = _ws?.target;
    if (_open.fallbackNoted ||
        target == null ||
        target.captureMode != WorkspaceCaptureMode.virtualDisplayFallback) {
      return null;
    }
    _open.fallbackNoted = true;
    return context.l10n.wsVirtualFallback;
  }

  void _onTargetLost() {
    if (mounted) _showHud(context.l10n.wsTargetGone, const Duration(seconds: 4));
  }

  bool get _workspaceOffered => _ws?.usable ?? false;

  Future<void> _enterWorkspace() async {
    final ws = _ws;
    if (ws == null || ws.active) return;
    _dismissCoach();
    final status = await ws.enter();
    if (!mounted) return;
    if (status != WorkspaceStatus.success) {
      _showHud(context.l10n.wsEnterFailed, const Duration(seconds: 4));
      return;
    }
    await _openSwitcher();
  }

  Future<void> _leaveWorkspace() async {
    final ws = _ws;
    if (ws == null || !ws.active) return;
    await ws.leave();
    if (!mounted) return;
    _open.applyWorkspaceMode();
    setState(() {});
  }

  /// Opens the list of apps and windows; says what went wrong with the size of
  /// the window that was chosen, if anything.
  Future<void> _openSwitcher() async {
    final ws = _ws;
    if (ws == null) return;
    _switcherOpen = true;
    final WorkspaceResult? result;
    try {
      result = await showWorkspaceSwitcher(context, ws);
    } finally {
      _switcherOpen = false;
    }
    if (!mounted) return;
    final notes = [
      ?result == null ? null : workspaceSelectNote(context.l10n, result),
      ?_takeFallbackNote(),
    ];
    if (notes.isNotEmpty) _showHud(notes.join('\n'), const Duration(seconds: 5));
  }

  /// One step of zoom (or back to the original size) for the app in the
  /// window; a refusal is said on the picture, a success shows in the level.
  Future<void> _zoom(Future<WorkspaceResult> Function(WorkspaceController ws) step) async {
    final ws = _ws;
    if (ws == null) return;
    final result = await step(ws);
    if (!mounted) return;
    final note = workspaceFailureText(context.l10n, WorkspaceAction.zoom, result.status);
    if (note != null) _showHud(note, const Duration(seconds: 3));
  }

  Future<void> _screenshot() async {
    final ws = _ws;
    if (ws == null || ws.target == null) return;
    final destination = await pickScreenshotDestination(
      context,
      clipboardAvailable: ws.can(WorkspaceCapability.clipboard),
    );
    if (destination == null || !mounted) return;
    await deliverScreenshot(
      context,
      controller: ws,
      destination: destination,
      say: (message) {
        if (mounted) _showHud(message, const Duration(seconds: 3));
      },
    );
  }

  // One application -----------------------------------------------------------

  Future<void> _startWithApps() async {
    // The list says who uses the computer.
    _collab?.use.dismiss();
    _choosingApp = true;
    final supported = await _apps?.knowSupported() ?? false;
    if (!mounted) return;
    if (supported) return _openApps();
    _choosingApp = false;
    final l = context.l10n;
    _showHud(l.remoteAppUnsupported(l.remoteAppWhyUnsupported), const Duration(seconds: 5));
  }

  /// Opens the list of applications and does what was chosen there.
  Future<void> _openApps() async {
    final apps = _apps;
    if (apps == null) return;
    _dismissCoach();
    _collab?.dismissUse();
    _choosingApp = true;
    final chosen = await showRemoteApps(context, apps, collab: _collab);
    _choosingApp = false;
    if (chosen == null) return _reopenApp();
    try {
      await chosen.run();
    } on Object catch (e) {
      final failed = chosen.failed;
      if (!mounted || failed == null) return;
      _showHud(failed(remoteAppReason(context.l10n, e)), const Duration(seconds: 5));
    }
  }

  Future<void> _leaveApp() async {
    try {
      await _apps!.leave();
    } on Object catch (e) {
      if (!mounted) return;
      final l = context.l10n;
      _showHud(l.remoteAppLeaveFailed(remoteAppReason(l, e)), const Duration(seconds: 4));
    }
  }

  void _onApps() {
    _rebuild();
    _tellAppEnd();
    _reopenApp();
  }

  /// The application that was here when the connection was lost comes back by itself, unless
  /// one is being chosen. It waits until somebody looks at the page.
  void _reopenApp() {
    if (_seen && _live.connected && !_choosingApp) unawaited(_apps?.reopen(_collab));
  }

  /// The page is there and the phone is not away from it.
  bool get _seen {
    final phone = WidgetsBinding.instance.lifecycleState;
    return mounted && (phone == null || phone == AppLifecycleState.resumed);
  }

  void _onAppNotice(AppViewNotice notice) {
    if (mounted) _showHud(remoteAppNotice(context.l10n, notice), const Duration(seconds: 4));
  }

  /// Says how an application went away, also after a time in which nobody could see it. An
  /// ended session says enough itself.
  void _tellAppEnd() {
    if (!_seen) return;
    final end = _apps?.takeEnd();
    if (end == null || _open.ended) return;
    final l = context.l10n;
    final by = _collab?.person(end.takenOverBy);
    final who = by == null ? null : participantName(l, by);
    _showHud(remoteAppEnded(l, end, who: who), const Duration(seconds: 5));
  }

  /// While the keyboard lies over the picture of an application, the picture moves so that the
  /// place text goes to stays in sight.
  void _showCaret() {
    final caret = _session.appViewInputDetails?.caret.value;
    if (caret == null || !_keyboardOpen || !_inApp) return;
    if (caret.displayId != _live.currentDisplay?.id) return;
    _view.ensureVisible(caret.rect.center, margin: 32);
  }

  // Actions -----------------------------------------------------------------

  /// Pops the page. `pop` rather than `maybePop`: the page's own back
  /// handler asks for confirmation, which is not wanted here.
  void _leave() {
    if (!mounted || _leaving) return;
    _leaving = true;
    Navigator.of(context).pop();
    _closeSession();
  }

  void _closeSession() {
    if (widget.open == null) {
      _open.close();
    } else {
      OpenSessions.instance.close(_open);
    }
  }

  /// The page was left with the session in it: it goes on, unless it had ended.
  void _onLeft() {
    if (_leaving) return;
    if (_open.ended) return _closeSession();
    if (_prefs.keptNoteSeen) return;
    unawaited(_prefs.markKeptNoteSeen());
    showToastOn(ScaffoldMessenger.maybeOf(context), context.l10n.openSessionKept(_open.name));
  }

  // Other sessions -----------------------------------------------------------

  Future<void> _openSessionSwitcher() async {
    _dismissCoach();
    if (await showSessionSwitcher(context, current: _open)) _leave();
  }

  /// Between the last two sessions there is no need for the list.
  void _toPreviousSession() {
    final previous = OpenSessions.instance.previous;
    if (previous == null) {
      unawaited(_openSessionSwitcher());
      return;
    }
    if (_prefs.haptics) unawaited(HapticFeedback.mediumImpact());
    unawaited(AppRoutes.showSession(context, previous));
  }

  Future<void> _askDisconnect() async {
    if (_leaving) return;
    if (await confirmDisconnect(context, _session.peerName)) _leave();
  }

  Future<void> _pickMode() async {
    final next = await pickTouchMode(
      context,
      _prefs.touchMode,
      enterWorkspace: _workspaceOffered && !_inWorkspace && !_inApp
          ? () => unawaited(_enterWorkspace())
          : null,
    );
    if (next == null || !mounted || next == _prefs.touchMode) return;
    unawaited(_prefs.setTouchMode(next));
    _showHud(touchModeTitle(context.l10n, next));
  }

  void _toggleKeyboard() {
    if (_hostBlocksInput) return;
    setState(() {
      _keyboardOpen = !_keyboardOpen;
      _sawKeyboardInset = false;
    });
    if (_keyboardOpen) {
      _ime.show();
    } else {
      _ime.hide();
    }
  }

  void _showHud(String message, [Duration duration = const Duration(milliseconds: 1600)]) {
    _hudTimer?.cancel();
    setState(() => _hud = message);
    _hudTimer = Timer(duration, () {
      if (mounted) setState(() => _hud = null);
    });
  }

  /// Sends a power action of the other computer. A restart with reconnect
  /// keeps the session; its waiting overlay comes from the assistance state.
  Future<void> _runPower(
    RemotePowerAction action, {
    required bool reconnect,
    CollaborationPowerConfirmation? confirmation,
  }) async {
    final assistance = _live.assistance;
    if (assistance == null) return;
    final l = context.l10n;
    try {
      // With several people on the computer the action runs on the number the person was
      // told, which the computer checks once more (a restart that comes back included); when
      // that number changed, the person is asked again, and may choose otherwise about
      // reconnecting.
      final collab = _collab;
      if (confirmation != null && collab != null) {
        final reconnects = await runConfirmedPower(
          context,
          collab: collab,
          action: action,
          reconnect: reconnect,
          confirmation: confirmation,
          peerName: _session.peerName,
        );
        if (reconnects == null) return;
        reconnect = reconnects;
      } else {
        await assistance.power(action, reconnect: reconnect);
      }
    } on Object catch (e) {
      if (mounted && !_leaving) _showHud(assistErrorText(l, e), const Duration(seconds: 3));
      return;
    }
    if (!mounted || (action == RemotePowerAction.restart && reconnect)) return;
    _showHud(switch (action) {
      RemotePowerAction.lock => l.sessionAssistLockSent,
      RemotePowerAction.logout => l.sessionAssistLogoutSent,
      RemotePowerAction.restart => l.sessionAssistRestartSent,
    });
  }

  /// Asks the other side for administrator permission. How it goes shows at the
  /// top of the picture; only a request that could not be made is said here.
  Future<void> _requestElevation() async {
    final elevation = _elevation;
    if (elevation == null) return;
    final l = context.l10n;
    try {
      await elevation.request();
    } on Object catch (e) {
      if (mounted) _showHud(assistErrorText(l, e), const Duration(seconds: 3));
    }
  }

  /// Places a voice call. How it goes shows at the top of the picture; the
  /// microphone question comes there too.
  Future<void> _startVoice() async {
    final voice = _voice;
    if (voice == null) return;
    await runVoiceAction(context, voice.start);
  }

  /// This phone may join a call: voice works with this computer and the session may use it,
  /// and the Windows session that is shown has voice.
  bool _canJoinVoice() {
    final voice = _voice;
    if (voice == null || !voice.available || !_live.allows(SessionPermission.voice)) return false;
    return _windows?.voiceBlockedReason(context.l10n) == null;
  }

  /// Opens the page of the other computer's camera; the picture shows there, and
  /// going back closes the camera and returns here.
  Future<void> _viewCamera() async {
    final camera = _camera;
    if (camera == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CameraPage(live: camera, session: _session),
      ),
    );
  }

  void _dismissCoach() {
    if (_coach != null) setState(() => _coach = null);
  }

  Future<void> _openOptions() async {
    _dismissCoach();
    await showSessionOptions(
      context,
      session: _session,
      live: _live,
      view: _view,
      display: _display,
      unread: _unread,
      actions: SessionActions(
        openFiles: () => unawaited(AppRoutes.openFiles(context, _session)),
        openChat: () => unawaited(showChatSheet(context, _session, unread: _unread)),
        showHelp: () => unawaited(showGestureHelp(context, first: _touchMode)),
        ctrlAltDel: () async {
          await _keys.ctrlAltDel();
          if (mounted) _showHud(context.l10n.sessionCtrlAltDelSent);
        },
        disconnect: () => unawaited(_askDisconnect()),
        switchSession: widget.open == null ? null : () => unawaited(_openSessionSwitcher()),
        power: _live.assistance == null ? null : _runPower,
        collab: _collab,
        follow: _follow,
        elevation: _elevation,
        requestElevation: () => unawaited(_requestElevation()),
        voice: _voice,
        startVoice: () => unawaited(_startVoice()),
        camera: _camera,
        viewCamera: () => unawaited(_viewCamera()),
        windows: _windows,
        switchWindows: _windows?.openPicker,
        clipboard: _clip,
        enterWorkspace: _workspaceOffered && !_inWorkspace && !_inApp
            ? () => unawaited(_enterWorkspace())
            : null,
        leaveWorkspace: _inWorkspace ? () => unawaited(_leaveWorkspace()) : null,
      ),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_live.connected || _inputBlocked) return KeyEventResult.ignored;
    return _keys.onHardwareKey(event, imeAttached: _ime.attached);
  }

  /// The on-screen keyboard can be dismissed with the system back gesture
  /// without telling the app; the shrinking inset reveals it.
  void _syncKeyboardInset(double inset) {
    if (inset > 0) {
      _sawKeyboardInset = true;
    } else if (_keyboardOpen && _sawKeyboardInset) {
      _sawKeyboardInset = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_keyboardOpen) return;
        _ime.hide();
        setState(() => _keyboardOpen = false);
      });
    }
  }

  // Build -------------------------------------------------------------------

  /// The picture fills the page; in the window workspace it gets what is left
  /// under the bar and above the toolbar, and that area is what the other
  /// computer is told about. An application gets everything above the toolbar.
  Widget _surface({required bool inWorkspace, required Widget child}) {
    final ws = _ws;
    if (!inWorkspace || ws == null) {
      final apps = _apps;
      if (apps == null || !apps.supported) return child;
      return RemoteAppViewport(
        shown: _inApp,
        controls: _open.collapsed ? 0 : _toolbarReserved,
        keyboard: math.max(
          0,
          MediaQuery.viewInsetsOf(context).bottom - MediaQuery.viewPaddingOf(context).bottom,
        ),
        onSize: apps.viewportChanged,
        child: child,
      );
    }
    return Padding(
      padding: EdgeInsets.only(
        top: WorkspaceBar.reserved,
        bottom: _open.collapsed ? 0 : _toolbarReserved,
      ),
      child: WorkspaceViewport(controller: ws, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    _syncKeyboardInset(MediaQuery.viewInsetsOf(context).bottom);
    final closed = _live.state.value.isClosed;
    final ended = closed && _live.state.value.closeReason != 'local';
    final ws = _ws;
    final clip = _clip;
    final collab = _collab;
    final managed = widget.open != null;
    final inWorkspace = ws != null && ws.active;
    // While one is still being opened, back leaves the page and it goes on.
    final inApp = _apps?.active ?? false;
    // Until the other computer is back, nothing on it can be left.
    final waiting = _open.restoring || _live.assistState.waitingRestart;
    final target = inWorkspace ? ws.target : null;
    final zoom = inWorkspace ? ws.zoomState : null;
    // Scrolling is done with a bar at the right edge (in both touch modes), while
    // the phone can send anything.
    final showBar = _live.connected && !_inputBlocked && !closed && _apps?.opening == null;
    _scheduleInsets();
    return PopScope(
      canPop: closed || (managed && (waiting || (!inWorkspace && !inApp))),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          if (managed) _onLeft();
          return;
        }
        // Back first leaves the window workspace or the application, then asks about
        // disconnecting a session that ends with its page.
        unawaited(
          waiting
              ? _askDisconnect()
              : _inWorkspace
              ? _leaveWorkspace()
              : inApp
              ? _leaveApp()
              : _askDisconnect(),
        );
      },
      child: Scaffold(
        backgroundColor: t.videoBackdrop,
        resizeToAvoidBottomInset: true,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: SafeArea(
            minimum: EdgeInsets.zero,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _surface(
                  inWorkspace: inWorkspace,
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: _onTouchDown,
                    child: RemoteSurface(
                      key: _surfaceKey,
                      session: _session,
                      live: _live,
                      view: _view,
                      engine: _engine,
                      secondScreenInput: _secondScreenInput,
                      showRemoteCursor: _display.showRemoteCursor,
                      collab: _collab,
                      follow: _follow,
                      ink: _ink,
                      windowSize: target == null
                          ? null
                          : Size(target.width.toDouble(), target.height.toDouble()),
                    ),
                  ),
                ),
                if (_apps?.opening case final app?) RemoteAppOpening(app: app),
                if (_live.connected && _live.linkDown) LinkDownOverlay(status: _live.link!.value),
                if (_live.connected && _session.latestFrame == null && _session.textureId == null)
                  const _WaitingForPicture(),
                if (inWorkspace && !closed)
                  Positioned(
                    left: KdTokens.s8,
                    right: KdTokens.s8,
                    top: KdTokens.s4,
                    child: WorkspaceBar(
                      controller: ws,
                      onSwitch: () => unawaited(_openSwitcher()),
                      onScreenshot: () => unawaited(_screenshot()),
                      onLeave: () => unawaited(_leaveWorkspace()),
                    ),
                  ),
                if (zoom != null && !closed)
                  Positioned.fill(
                    child: Padding(
                      padding: EdgeInsets.only(
                        top: WorkspaceBar.reserved,
                        bottom: _open.collapsed ? 0 : _toolbarReserved,
                        right: KdTokens.s8 + (showBar ? kScrollBarWidth : 0),
                      ),
                      // Small enough to leave the picture alone; shrinks when a
                      // keyboard leaves hardly any room.
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: WorkspaceZoomControl(
                            level: zoom.level,
                            enabled: ws!.inputAllowed(),
                            onZoomIn: () => unawaited(_zoom((c) => c.zoomIn())),
                            onZoomOut: () => unawaited(_zoom((c) => c.zoomOut())),
                            onRestore: () => unawaited(_zoom((c) => c.zoomRestore())),
                          ),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: KdTokens.s8 + (inWorkspace ? WorkspaceBar.reserved : 0),
                  child: _TopStatus(
                    hud: _hud,
                    viewOnly: _live.viewOnly.value,
                    hostViewOnly: !_live.allowsInput,
                    hostInputTrouble: _live.allowsInput && _live.inputIssue != null,
                    privacy: _live.assistState.privacyEnabled,
                    recording:
                        _live.assistState.recordingPath != null ||
                        _live.assistState.recordingRequired,
                    elevation: _elevation,
                    voice: _voice,
                    windows: _windows,
                    collab: _collab,
                    onOpenCollab: collab == null
                        ? null
                        : () => unawaited(
                            showCollabSheet(
                              context,
                              collab,
                              voice: _voice,
                              follow: _follow,
                              canJoinVoice: _canJoinVoice,
                              onJoinVoice: () => unawaited(_startVoice()),
                            ),
                          ),
                    canJoinVoice: _canJoinVoice,
                    onJoinVoice: () => unawaited(_startVoice()),
                    unread: _unread,
                    onOpenChat: () => unawaited(showChatSheet(context, _session, unread: _unread)),
                    peerName: nameOrId(_session.peerName, _session.peerId),
                  ),
                ),
                Positioned.fill(
                  child: Column(
                    children: [
                      // The scroll bar lies along the right edge, above the controls.
                      Expanded(
                        child: Stack(
                          children: [
                            if (showBar)
                              Positioned.fill(
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    top: inWorkspace ? WorkspaceBar.reserved : KdTokens.s8,
                                    bottom: KdTokens.s4,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: RemoteScrollBar(controller: _engine.scrollBar),
                                  ),
                                ),
                              ),
                            // While following the operator is paused and resuming would change
                            // what is shown, a capsule above the toolbar offers to resume.
                            if (_follow case final follow?)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: KdTokens.s4,
                                child: Center(
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: KdTokens.s16 + (showBar ? kScrollBarWidth : 0),
                                    ),
                                    child: FollowPausedPill(follow: follow),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        key: _controlsKey,
                        padding: const EdgeInsets.fromLTRB(
                          KdTokens.s8,
                          0,
                          KdTokens.s8,
                          KdTokens.s8,
                        ),
                        child: _Controls(
                          keys: _keys,
                          keysOpen: _open.keysOpen,
                          compactKeys:
                              _keyboardOpen ||
                              MediaQuery.orientationOf(context) == Orientation.landscape,
                          toolbar: ListenableBuilder(
                            listenable: Listenable.merge([_unread, _prefs, ?clip]),
                            builder: (context, _) => SessionToolbar(
                              mode: _touchMode,
                              keyboardOpen: _keyboardOpen,
                              keysOpen: _open.keysOpen,
                              zoomed: _view.isAdjusted,
                              collapsed: _open.collapsed,
                              moreBadge: _unread.unread,
                              inputEnabled: !_hostBlocksInput,
                              onOpenWindows: inWorkspace ? () => unawaited(_openSwitcher()) : null,
                              onOpenApps: !inWorkspace && (_apps?.supported ?? false)
                                  ? () => unawaited(_openApps())
                                  : null,
                              appShown: _inApp,
                              onSendClipboard: clip == null
                                  ? null
                                  : () => unawaited(clip.sendNow()),
                              clipboardReady: clip?.blocked == null,
                              clipboardBusy: clip?.busy ?? false,
                              scrollStick: _engine.scrollStick,
                              scrollStickEnabled: !_inputBlocked,
                              onScrollStickHint: () => _showHud(
                                context.l10n.sessionStickHint,
                                const Duration(seconds: 3),
                              ),
                              onSwitchSession: managed
                                  ? () => unawaited(_openSessionSwitcher())
                                  : null,
                              onPreviousSession: managed ? _toPreviousSession : null,
                              onPickMode: () => unawaited(_pickMode()),
                              onToggleKeyboard: _toggleKeyboard,
                              onToggleKeys: () => setState(() => _open.keysOpen = !_open.keysOpen),
                              onResetZoom: _view.reset,
                              onMore: _openOptions,
                              onCollapsedChanged: (v) => setState(() {
                                _open.collapsed = v;
                                if (v) _open.keysOpen = false;
                              }),
                            ),
                          ),
                          onCtrlAltDel: () => _showHud(context.l10n.sessionCtrlAltDelSent),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_coach case final coach? when !closed)
                  Positioned(
                    left: KdTokens.s16,
                    // The card keeps clear of the scroll bar it may be telling about.
                    right: KdTokens.s16 + (showBar ? kScrollBarWidth : 0),
                    bottom: 88,
                    child: CoachCard(
                      mode: coach,
                      changed: _coachChanged,
                      onMore: () {
                        _dismissCoach();
                        unawaited(showGestureHelp(context, first: coach));
                      },
                      onDismiss: _dismissCoach,
                    ),
                  ),
                if (_live.assistState.waitingRestart && !closed)
                  RestartWaitOverlay(onCancel: _leave)
                else if (_open.restoring)
                  RestoringOverlay(onCancel: _leave),
                // Which Windows session to look at: the first choice, or switching.
                if (_windows case final windows? when windows.pickerShown && !closed)
                  Positioned.fill(
                    child: WindowsSessionPicker(
                      live: windows,
                      peerName: nameOrId(_session.peerName, _session.peerId),
                      onCancel: windows.choosing && windows.current == null
                          ? () => unawaited(_askDisconnect())
                          : windows.closePicker,
                    ),
                  ),
                if (ended)
                  EndedOverlay(
                    reason: _live.state.value.closeReason,
                    closedBy: _live.state.value.closedBy,
                    peerName: nameOrId(_session.peerName, _session.peerId),
                    onBack: _leave,
                    onReconnect: _open.request == null
                        ? null
                        : () => unawaited(ConnectFlow.again(context, _open)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Keys panel above the toolbar, both kept narrow enough for landscape.
class _Controls extends StatelessWidget {
  const _Controls({
    required this.keys,
    required this.keysOpen,
    required this.compactKeys,
    required this.toolbar,
    required this.onCtrlAltDel,
  });

  final RemoteKeys keys;
  final bool keysOpen;
  final bool compactKeys;
  final Widget toolbar;
  final VoidCallback onCtrlAltDel;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (keysOpen)
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s8),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: KeysPanel(keys: keys, compact: compactKeys, onCtrlAltDel: onCtrlAltDel),
            ),
          ),
        ),
      toolbar,
    ],
  );
}

/// Mode hint and status badges at the top of the picture.
class _TopStatus extends StatelessWidget {
  const _TopStatus({
    required this.hud,
    required this.viewOnly,
    required this.hostViewOnly,
    required this.hostInputTrouble,
    required this.privacy,
    required this.recording,
    this.elevation,
    this.voice,
    this.windows,
    this.collab,
    this.onOpenCollab,
    this.canJoinVoice,
    this.onJoinVoice,
    this.unread,
    this.onOpenChat,
    this.peerName = '',
  });

  final String? hud;
  final bool viewOnly;

  /// The other side allows no input.
  final bool hostViewOnly;

  /// Input is allowed and sent, but the other computer says it may not apply it.
  final bool hostInputTrouble;
  final bool privacy;
  final bool recording;

  /// The request for administrator permission, told below the badges.
  final ElevationLive? elevation;

  /// The voice call, told below the notices. Unlike the rest of this column it
  /// takes taps: Answer, Mute, Hang up.
  final VoiceLive? voice;

  /// Which Windows session is shown, and whether its picture is paused.
  final WindowsSessionsLive? windows;

  /// The other people on the computer: the bar with their avatars, and the notes
  /// about them. Both take taps.
  final SessionCollab? collab;
  final VoidCallback? onOpenCollab;

  /// Whether this phone may join a call the others are in, and how it does.
  final bool Function()? canJoinVoice;
  final VoidCallback? onJoinVoice;

  /// The latest chat message while the chat is closed: a note that opens the chat.
  final ChatUnread? unread;
  final VoidCallback? onOpenChat;
  final String peerName;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([?elevation, ?windows, ?collab]),
      builder: (context, _) => _build(context, l),
    );
  }

  /// The parts that only show something do not take taps.

  Widget _build(BuildContext context, AppLocalizations l) {
    final elevation = this.elevation;
    final voice = this.voice;
    final collab = this.collab;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
      child: Column(
        children: [
          if (collab != null && onOpenCollab != null) ...[
            CollabPill(collab: collab, onOpen: onOpenCollab!),
            CollabNotes(collab: collab),
            if (collab.multi) const SizedBox(height: KdTokens.s8),
          ],
          if (unread != null && onOpenChat != null)
            ChatPreviewBanner(unread: unread!, peerName: peerName, onOpen: onOpenChat!),
          IgnorePointer(
            child: Column(
              children: [
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: KdTokens.s8,
                  runSpacing: KdTokens.s4,
                  children: [
                    if (windows != null && windows!.supported && windows!.current != null)
                      WindowsSessionPill(live: windows!),
                    if (hostViewOnly)
                      KdStatusPill(
                        label: l.sessionAssistViewOnlyByHost,
                        tone: KdTone.warning,
                        icon: Icons.lock_outline_rounded,
                      )
                    else if (viewOnly)
                      KdStatusPill(
                        label: l.sessionViewOnlyBadge,
                        tone: KdTone.warning,
                        icon: Icons.visibility_outlined,
                      ),
                    if (hostInputTrouble)
                      KdStatusPill(
                        label: l.sessionHostInputBadge,
                        tone: KdTone.warning,
                        icon: Icons.mouse_outlined,
                      ),
                    if (privacy)
                      KdStatusPill(
                        label: l.sessionAssistPrivacyBadge,
                        tone: KdTone.accent,
                        icon: Icons.shield_rounded,
                      ),
                    if (recording)
                      KdStatusPill(label: l.sessionAssistRecording, tone: KdTone.danger),
                    if (elevation?.administrator ?? false)
                      KdStatusPill(
                        key: const ValueKey('session-elevation-badge'),
                        label: l.sessionElevateBadge,
                        tone: KdTone.warning,
                        icon: Icons.admin_panel_settings_rounded,
                      ),
                  ],
                ),
                if (windows != null) WindowsSessionNotice(live: windows!),
                if (elevation != null) ElevationNotice(live: elevation),
                AnimatedSwitcher(
                  duration: KdTokens.medium,
                  child: hud == null
                      ? const SizedBox(key: ValueKey('none'))
                      : Padding(
                          key: ValueKey(hud),
                          padding: const EdgeInsets.only(top: KdTokens.s8),
                          child: _HudChip(label: hud!),
                        ),
                ),
              ],
            ),
          ),
          if (voice != null)
            VoiceNotice(
              live: voice,
              peerName: peerName,
              collab: collab,
              canJoin: canJoinVoice,
              onJoin: onJoinVoice,
            ),
        ],
      ),
    );
  }
}

class _HudChip extends StatelessWidget {
  const _HudChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: t.surfaceRaised.withValues(alpha: 0.94),
        // A stadium for one line; a note of several lines keeps its corners.
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: t.outline),
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.labelLarge!.copyWith(color: t.textPrimary),
      ),
    );
  }
}

class _WaitingForPicture extends StatelessWidget {
  const _WaitingForPicture();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return IgnorePointer(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(height: KdTokens.s12),
            Text(
              context.l10n.sessionWaitingPicture,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
