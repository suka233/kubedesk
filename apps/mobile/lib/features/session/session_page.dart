import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_texture/kd_texture.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import '../../shell/routes.dart';
import '../../shell/settings_controller.dart';
import '../../util/labels.dart';
import '../chat/chat_preview.dart';
import '../chat/chat_sheet.dart';
import '../collab/collab_notes.dart';
import '../collab/collab_pill.dart';
import '../collab/collab_sheet.dart';
import '../collab/follow_ui.dart';
import '../collab/session_collab.dart';
import '../collab/session_follow.dart';
import '../collab/session_ink.dart';
import '../workspace/workspace_bar.dart';
import '../workspace/workspace_controller.dart';
import '../workspace/workspace_messages.dart';
import '../workspace/workspace_screenshot.dart';
import '../workspace/workspace_switcher.dart';
import '../workspace/workspace_viewport.dart';
import '../workspace/workspace_zoom.dart';
import 'gesture_help.dart';
import 'keys_panel.dart';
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
/// The page owns the picture geometry ([RemoteViewController]), the gesture
/// engine and the keyboard bridges, and wires them to the session. Leaving
/// the page (after a confirmation) ends the session.
class SessionPage extends StatefulWidget {
  const SessionPage({
    super.key,
    required this.session,
    this.voice,
    this.camera,
    this.secondScreen = false,
  });

  final RemoteSession session;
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

class _SessionPageState extends State<SessionPage> with WidgetsBindingObserver {
  late final SessionLive _live;

  /// The request for administrator permission; null when the session cannot have one.
  late final ElevationLive? _elevation;

  /// The voice call of the session; null when there is no voice interface.
  late final VoiceLive? _voice;

  /// The other computer's camera; null when there is no camera interface.
  late final CameraLive? _camera;

  /// The Windows sessions of the other computer; null when the session has none.
  late final WindowsSessionsLive? _windows;

  /// The other people on the computer; null when the session has no collaboration.
  /// It has nothing to show while this phone is the only controller.
  late final SessionCollab? _collab;

  /// Whether the picture follows whoever operates; null together with [_collab].
  late final SessionFollow? _follow;

  /// What the others drew on the computer; null when the session has no shared whiteboard.
  late final SessionInk? _ink;
  late final RemoteViewController _view;
  late final SessionDisplayPrefs _display;
  late final TouchEngine _engine;
  SecondScreenInput? _secondScreenInput;
  StreamSubscription<KdPencilHover>? _pencilHover;
  StreamSubscription<void>? _secondScreenGeometry;
  late final RemoteKeys _keys;

  /// The phone's own clipboard, where the app reads and writes it; null where the
  /// system takes care of it.
  late final SessionClipboard? _clip;
  late final RemoteTextInput _ime;
  late final ChatUnread _unread;
  final FocusNode _focus = FocusNode(debugLabel: 'session keys');

  /// The window workspace of the session; null when the other side offers none.
  WorkspaceController? _ws;
  SessionWorkspace? _wsBound;
  int? _wsInputId;

  /// The list of apps and windows is on top of the page.
  bool _switcherOpen = false;

  /// The note about the virtual display being unavailable was given already:
  /// once per session, also across a reconnect.
  bool _fallbackNoted = false;
  bool _keyboardOpen = false;
  bool _sawKeyboardInset = false;
  bool _keysOpen = false;
  bool _collapsed = false;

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

  /// The phone is in the window workspace.
  bool get _inWorkspace => _ws?.active ?? false;

  /// The saved touch mode, except in the window workspace, which always uses
  /// the touchpad gestures.
  TouchMode get _touchMode => _inWorkspace ? TouchMode.touchpad : _prefs.touchMode;

  /// Where the other computer's pointer is, for the cursor of a new picture;
  /// null in a window (the position is that of the display) and before it said.
  Offset? get _remotePointer {
    if (_inWorkspace) return null;
    final p = _live.cursor.value.position;
    return p == Offset.zero ? null : p;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _live = SessionLive(_session);
    _elevation = ElevationLive.of(_session);
    final camera = widget.camera ?? currentCameraClient();
    _camera = camera == null ? null : CameraLive(camera.sessionCamera(_session.sessionId));
    _windows = WindowsSessionsLive.of(_session)?..addListener(_onWindowsChanged);
    _lastGrants = _live.grants?.value ?? const {};
    // The settings only give this session its starting display choices.
    final defaults = SettingsController.instance.value;
    _view = RemoteViewController(
      initialScale: widget.secondScreen ? DisplayScale.fit : defaults.defaultScale,
    );
    _display = SessionDisplayPrefs(defaults)..addListener(_onDisplayPrefs);
    _clip = _session.clipboard.appManaged
        ? SessionClipboard(
            _session.clipboard,
            peerId: _session.peerId,
            prefs: _prefs,
            mayStart: () => _live.connected && _live.allowsClipboard,
            writeAllowed: () => _live.connected && _live.allows(SessionPermission.clipboardWrite),
            onNote: _onClipboardNote,
          )
        : null;
    _keys = RemoteKeys(_session, beforePaste: _clip?.beforePaste);
    _unread = ChatUnread.session(_session);
    _ime = RemoteTextInput(
      keys: _keys,
      onClosed: () {
        if (mounted) setState(() => _keyboardOpen = false);
      },
    );
    _engine = TouchEngine(
      view: _view,
      sink: SwappingMouseSink(SessionMouseSink(_session), () => _display.swapMouseButtons),
      mode: _touchMode,
      speed: _prefs.pointerSpeed,
      naturalScroll: _prefs.naturalScroll,
      initialCursor: _remotePointer,
      onHaptic: _onHaptic,
    )..viewOnly = _inputBlocked;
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
    _collab = SessionCollab.of(_session)
      ?..addListener(_onCollab)
      ..onBlocked = _onCollabBlocked;
    final voice = widget.voice ?? currentVoiceClient();
    _voice = voice == null
        ? null
        : VoiceLive(voice.sessionVoice(_session.sessionId), collab: _collab);
    _follow = _collab == null
        ? null
        : SessionFollow(
            collab: _collab,
            session: _session,
            live: _live,
            view: _view,
            engine: _engine,
            followsHere: () => !_inWorkspace,
          );
    _ink = SessionInk.of(
      _session,
      collab: _collab,
      shownDisplay: () => _live.currentDisplay?.id,
      canSee: () => !_inWorkspace,
    );
    _syncPointer();
    _coach = _coachDue(_touchMode) ? _touchMode : null;
    if (_coach != null) unawaited(_prefs.markCoachSeen(_coach!));
    _coachChanged = _coach == TouchMode.touchpad && !_prefs.gestureNoticeSeen;
    if (_coachChanged) unawaited(_prefs.markGestureNoticeSeen());

    _prefs.addListener(_onPrefs);
    _live.grants?.addListener(_onGrantsChanged);
    _live.assist?.addListener(_onAssistChanged);
    _live.link?.addListener(_applyInputBlock);
    _live.hostInput?.addListener(_onHostInput);
    _live.viewOnly.addListener(_onViewOnly);
    _live.cursor.addListener(_onRemoteCursor);
    _live.activeDisplay.addListener(_onDisplayChanged);
    _live.state.addListener(_onStateChanged);
    _view.addListener(_onViewChanged);
    _bindWorkspace();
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
    _ink?.dispose();
    _follow?.dispose();
    _collab
      ?..removeListener(_onCollab)
      ..dispose();
    _prefs.removeListener(_onPrefs);
    _live.grants?.removeListener(_onGrantsChanged);
    _live.assist?.removeListener(_onAssistChanged);
    _live.link?.removeListener(_applyInputBlock);
    _live.hostInput?.removeListener(_onHostInput);
    _live.viewOnly.removeListener(_onViewOnly);
    _live.cursor.removeListener(_onRemoteCursor);
    _live.activeDisplay.removeListener(_onDisplayChanged);
    _live.state.removeListener(_onStateChanged);
    _view.removeListener(_onViewChanged);
    _ws?.dispose();
    _display.dispose();
    _ime.hide();
    unawaited(_pencilHover?.cancel());
    unawaited(_secondScreenGeometry?.cancel());
    if (widget.secondScreen) _live.displays.removeListener(_onSecondScreenGeometry);
    _secondScreenInput?.dispose();
    _engine.dispose();
    _keys.dispose();
    _clip?.dispose();
    _unread.dispose();
    _elevation?.dispose();
    _voice?.dispose();
    _camera?.dispose();
    _windows
      ?..removeListener(_onWindowsChanged)
      ..dispose();
    _live.dispose();
    _view.dispose();
    _focus.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    if (!_leaving) _closeSession();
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
    if (!_collapsed &&
        surface is RenderBox &&
        controls is RenderBox &&
        surface.attached &&
        controls.attached &&
        surface.hasSize) {
      final top = controls.localToGlobal(Offset.zero).dy;
      final bottom = surface.localToGlobal(Offset.zero).dy + surface.size.height;
      below = (bottom - top).clamp(0.0, surface.size.height / 2).toDouble();
    }
    final reach = cursorReach(_live.cursor.value, cursorDrawScale(_view));
    final before = (_view.covered, _view.reach, _insetsViewport);
    _view.setInsets(
      covered: EdgeInsets.only(bottom: below),
      reach: reach,
    );
    _insetsViewport = _view.viewport;
    if (before != (_view.covered, _view.reach, _insetsViewport)) _engine.keepInView();
  }

  // Live updates ------------------------------------------------------------

  void _onWindowsChanged() {
    if (mounted) setState(() {});
  }

  void _onPrefs() {
    _engine
      ..mode = _touchMode
      ..speed = _prefs.pointerSpeed
      ..naturalScroll = _prefs.naturalScroll;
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

  /// The other side allows no input, or is restarting. (A computer that says
  /// it cannot apply input does not count: touches are sent all the same, and
  /// the user is only told.)
  bool get _hostBlocksInput => !_live.allowsInput || _live.assistState.waitingRestart;

  /// Nothing may be sent: view only was chosen here, the host blocks it, or
  /// nothing gets through right now.
  bool get _inputBlocked => _live.viewOnly.value || _hostBlocksInput || _live.linkDown;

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

  /// Only the badge and the next touch note change; nothing is held back.
  void _onHostInput() {
    if (mounted) setState(() {});
  }

  void _onViewOnly() => _applyInputBlock();

  /// Who operates the other computer changed: the cursor on this phone is its own
  /// pointer while somebody else does.
  void _onCollab() => _syncPointer();

  /// While somebody else holds the mouse the finger moves the phone's own pointer,
  /// which the others see; the other computer's cursor stays with its holder. Not
  /// in a window, where the other side's positions mean nothing, and not while
  /// nothing can be sent.
  void _syncPointer() {
    _engine.independentPointer = (_collab?.pointsOnly ?? false) && !_inputBlocked && !_inWorkspace;
  }

  /// A click was held back: a light tap on the finger says so.
  void _onCollabBlocked() {
    if (_prefs.haptics) unawaited(HapticFeedback.lightImpact());
  }

  void _applyInputBlock() {
    final blocked = _inputBlocked;
    _secondScreenInput?.cancelAll();
    _engine
      ..cancelAll()
      ..viewOnly = blocked;
    _syncPointer();
    if (blocked) _keys.releaseAll();
    if (_hostBlocksInput) {
      if (_keyboardOpen) _ime.hide();
      _keyboardOpen = false;
      _keysOpen = false;
    }
    if (mounted) setState(() {});
  }

  /// Tells the user what the other side just switched and keeps the input
  /// state in line with it.
  void _onGrantsChanged() {
    final grants = _live.grants!.value;
    final message = permissionChangeMessage(context.l10n, _lastGrants, grants);
    _lastGrants = grants;
    _clip?.autoStart();
    _applyInputBlock();
    if (message != null) _showHud(message, const Duration(seconds: 4));
  }

  void _onAssistChanged() => _applyInputBlock();

  /// The cursor is the phone's own. The other computer only tells where its
  /// pointer is when somebody else moved it (a dialog popped up, a person at
  /// that computer reached for the mouse), or while this phone can only watch.
  /// In a window the position is that of the display and means nothing.
  void _onRemoteCursor() {
    // The cursor may be another size now, and needs room for it.
    _scheduleInsets();
    if (_inWorkspace) return;
    final c = _live.cursor.value;
    // A hidden pointer (it hides while somebody types) takes the cursor with it
    // until a finger moves it again.
    if (!c.visible) _engine.remoteCursorHidden();
    final external = c.movedExternally || _inputBlocked;
    // A report of the shape alone carries no position yet.
    if (c.position == Offset.zero && !external) return;
    _engine.syncCursor(c.position, external: external);
  }

  void _onDisplayChanged() {
    _secondScreenInput?.cancelAll();
    _engine
      ..cancelAll()
      ..resetCursor();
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

  void _onDisplayPrefs() {
    // A press that started under the old mapping ends under it (the sink
    // remembers); nothing else is held back.
    if (mounted) setState(() {});
  }

  void _onStateChanged() {
    // A reconnect brings a new workspace: the old one is gone with its window.
    if (!_live.state.value.isClosed) _bindWorkspace();
    final state = _live.state.value;
    if (state.kind != SessionStateKind.connected) _secondScreenInput?.cancelAll();
    if (state.kind == SessionStateKind.connected) _clip?.autoStart();
    if (!state.isClosed) {
      // The scroll bar and the veil follow whether the session is connected.
      if (mounted) setState(() {});
      return;
    }
    _engine.cancelAll();
    _ime.hide();
    _clip?.end();
    if (state.closeReason == 'local' && !_leaving && !widget.secondScreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leave());
    }
    if (mounted) setState(() => _keyboardOpen = false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _clip?.onLifecycle(state);
    if (state == AppLifecycleState.resumed) return;
    // Fingers and keys cannot be tracked while the app is in the background.
    _secondScreenInput?.cancelAll();
    _engine.cancelAll();
    _keys.releaseAll();
  }

  void _onClipboardNote(ClipboardNote note) {
    if (mounted) _showHud(clipboardNoteText(context.l10n, note), clipboardNoteDuration(note));
  }

  void _onHaptic(TouchHaptic h) {
    if (!_prefs.haptics) return;
    unawaited(switch (h) {
      TouchHaptic.longPress => HapticFeedback.mediumImpact(),
      TouchHaptic.rightClick => HapticFeedback.lightImpact(),
      TouchHaptic.tap => HapticFeedback.selectionClick(),
      TouchHaptic.doubleTap => HapticFeedback.lightImpact(),
      TouchHaptic.scrollLine => HapticFeedback.selectionClick(),
    });
  }

  // Window workspace -------------------------------------------------------

  /// Space the toolbar keeps under the picture in the window workspace: its
  /// height and the gap below it.
  static const double _toolbarReserved = 64;

  /// Follows the workspace the session offers now. After a reconnect it is a
  /// new one, and the window of the old one has been restored by the other side.
  void _bindWorkspace() {
    final workspace = _session.workspace;
    if (identical(workspace, _wsBound)) return;
    final wasIn = _inWorkspace;
    _ws?.dispose();
    _ws = null;
    _wsBound = workspace;
    _wsInputId = null;
    if (workspace != null) {
      _ws =
          WorkspaceController(
              workspace: workspace,
              inputAllowed: () => _live.allowsInput && !_live.viewOnly.value,
              clipboardAllowed: () => _live.allows(SessionPermission.clipboardWrite),
              permissions: Listenable.merge([?_live.grants, _live.viewOnly]),
            )
            ..onTargetLost = _onTargetLost
            ..addListener(_onWorkspaceChanged);
    }
    if (wasIn) _applyWorkspaceMode();
  }

  /// The mode and the picture follow whether the phone is in the workspace.
  void _applyWorkspaceMode() {
    _engine
      ..mode = _touchMode
      ..resetCursor(_remotePointer);
    _syncPointer();
    _view.reset();
    if (mounted) setState(() {});
  }

  void _onWorkspaceChanged() {
    final id = _ws?.target?.inputId;
    if (id != _wsInputId) {
      // Another window (or none): every touch and the zoom start afresh.
      _wsInputId = id;
      _engine
        ..cancelAll()
        ..resetCursor();
      _view.reset();
    }
    _engine.mode = _touchMode;
    _syncPointer();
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
    if (_fallbackNoted ||
        target == null ||
        target.captureMode != WorkspaceCaptureMode.virtualDisplayFallback) {
      return null;
    }
    _fallbackNoted = true;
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
    if (mounted) _applyWorkspaceMode();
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
    unawaited(
      _session.close().catchError((Object error) {
        debugPrint('Could not close the remote session: $error');
      }),
    );
  }

  Future<void> _askDisconnect() async {
    if (_leaving) return;
    if (await confirmDisconnect(context, _session.peerName)) _leave();
  }

  Future<void> _pickMode() async {
    final next = await pickTouchMode(
      context,
      _prefs.touchMode,
      enterWorkspace: _workspaceOffered && !_inWorkspace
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
        enterWorkspace: _workspaceOffered && !_inWorkspace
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
  /// computer is told about.
  Widget _surface({required bool inWorkspace, required Widget child}) {
    final ws = _ws;
    if (!inWorkspace || ws == null) return child;
    return Padding(
      padding: EdgeInsets.only(
        top: WorkspaceBar.reserved,
        bottom: _collapsed ? 0 : _toolbarReserved,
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
    final inWorkspace = ws != null && ws.active;
    final target = inWorkspace ? ws.target : null;
    final zoom = inWorkspace ? ws.zoomState : null;
    // Scrolling is done with a bar at the right edge (in both touch modes), while
    // the phone can send anything.
    final showBar = _live.connected && !_inputBlocked && !closed;
    _scheduleInsets();
    return PopScope(
      canPop: closed,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Back first leaves the window workspace, then asks about disconnecting.
        unawaited(_inWorkspace ? _leaveWorkspace() : _askDisconnect());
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
                if (_live.connected && _live.linkDown) LinkDownOverlay(status: _live.link!.value),
                if (!_live.connected && !closed) const _ConnectingVeil(),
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
                        bottom: _collapsed ? 0 : _toolbarReserved,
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
                    onOpenCollab: _collab == null
                        ? null
                        : () => unawaited(
                            showCollabSheet(
                              context,
                              _collab,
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
                          keysOpen: _keysOpen,
                          compactKeys:
                              _keyboardOpen ||
                              MediaQuery.orientationOf(context) == Orientation.landscape,
                          toolbar: ListenableBuilder(
                            listenable: Listenable.merge([_unread, _prefs, ?clip]),
                            builder: (context, _) => SessionToolbar(
                              mode: _touchMode,
                              keyboardOpen: _keyboardOpen,
                              keysOpen: _keysOpen,
                              zoomed: _view.isAdjusted,
                              collapsed: _collapsed,
                              moreBadge: _unread.unread,
                              inputEnabled: !_hostBlocksInput,
                              onOpenWindows: inWorkspace ? () => unawaited(_openSwitcher()) : null,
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
                              onPickMode: () => unawaited(_pickMode()),
                              onToggleKeyboard: _toggleKeyboard,
                              onToggleKeys: () => setState(() => _keysOpen = !_keysOpen),
                              onResetZoom: _view.reset,
                              onMore: _openOptions,
                              onCollapsedChanged: (v) => setState(() {
                                _collapsed = v;
                                if (v) _keysOpen = false;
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
                  RestartWaitOverlay(onCancel: _leave),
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
                    peerName: nameOrId(_session.peerName, _session.peerId),
                    onBack: _leave,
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

class _ConnectingVeil extends StatelessWidget {
  const _ConnectingVeil();

  @override
  Widget build(BuildContext context) => const ColoredBox(
    color: Color(0x99000000),
    child: Center(child: CircularProgressIndicator()),
  );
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
