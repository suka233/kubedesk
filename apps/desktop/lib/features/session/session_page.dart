import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/app_view_memory.dart';
import '../../shell/settings_controller.dart';
import '../../shell/toolbar_memory.dart';
import '../../util/labels.dart';
import '../../windowing/window_chrome.dart';
import '../../windowing/window_controls.dart';
import '../annotation/annotation_bar.dart';
import '../annotation/annotation_live.dart';
import '../annotation/shared_ink.dart';
import '../camera/camera_live.dart';
import '../camera/camera_picker.dart';
import '../chat/chat_feed.dart';
import '../chat/chat_panel.dart';
import '../collaboration/collaboration_live.dart';
import '../collaboration/collaboration_notices.dart';
import '../collaboration/collaboration_takeover.dart';
import '../collaboration/participant_avatar.dart';
import '../collaboration/participant_style.dart';
import '../connect/connect_flow.dart';
import '../files/file_manager.dart';
import '../voice/voice_live.dart';
import 'app_view_cards.dart';
import 'app_view_text.dart';
import 'app_view_toolbar.dart';
import 'display_picture.dart';
import 'remote_video_view.dart';
import 'session_app_view.dart';
import 'session_assist.dart';
import 'session_badges.dart';
import 'session_clipboard.dart';
import 'session_control_switch.dart';
import 'session_displays.dart';
import 'session_elevation.dart';
import 'session_game_mode.dart';
import 'session_game_mode_overlays.dart';
import 'session_health.dart';
import 'session_input_hint.dart';
import 'session_input_state.dart';
import 'session_load_watch.dart';
import 'session_loading.dart';
import 'session_match_notices.dart';
import 'session_match_transition.dart';
import 'session_match_window.dart';
import 'session_notice.dart';
import 'session_panels.dart';
import 'session_pointer_lock.dart';
import 'session_state_overlay.dart';
import 'session_status.dart';
import 'session_streams.dart';
import 'session_toolbar.dart';
import 'session_view_state.dart';
import 'session_voice.dart';
import 'session_windows.dart';
import 'toolbar_dock.dart';
import 'video_geometry.dart';

/// Content of a session tab: the remote picture with its floating toolbar,
/// optional file and chat panels, and overlays for connection progress.
///
/// Presentation state (scale mode, panels, toolbar pin and place) lives in
/// [SessionViewState], so it survives moving the tab to another window.
class SessionPage extends StatefulWidget {
  const SessionPage({
    super.key,
    required this.session,
    this.voice,
    this.controlSwitch,
    this.camera,
    this.displayId,
    this.appView = false,
    this.appCatalogId,
    this.loadingKey,
    this.approvalSeen = false,
  });

  final RemoteSession session;
  final Key? loadingKey;
  final bool approvalSeen;

  /// Set for the window of a remote app: one application of the other computer
  /// on a screen of its own. Like a window for one display it shares the session
  /// with the session's own tab; its picture is the screen of the application,
  /// which the other computer may rebuild under a new ID, so it follows
  /// [SessionAppView] rather than a fixed display.
  final bool appView;
  final int? appCatalogId;

  /// Set for a window that shows only this display of the session, next to the
  /// session's own tab: it shares the session, and what it needs of the page
  /// (the picture, the toolbar, the connection overlays) and nothing else.
  final int? displayId;

  /// The camera interface to use; the running client's when null.
  final CameraClient? camera;

  /// The voice interface to use; the running client's when null.
  final VoiceClient? voice;

  /// The interface that swaps who controls whom; the running client's when null.
  final ControlSwitchAccess? controlSwitch;

  @override
  State<SessionPage> createState() => _SessionPageState();
}

class _SessionPageState extends State<SessionPage> with WidgetsBindingObserver {
  late SessionLive _live;

  /// Whether the picture has come yet, for the loading screen.
  late SessionLoadWatch _load;
  SessionAssistLive? _assist;
  SessionHealthLive? _health;
  ElevationLive? _elevation;
  SessionClipboard? _clipboard;
  VoiceLive? _voice;
  ControlSwitchLive? _switch;
  CameraLive? _camera;
  WindowsSessionsLive? _windows;
  AnnotationLive? _annotation;
  SharedInkLive? _sharedInk;
  CollaborationLive? _collab;
  bool _annotationWasOn = false;
  final FocusScopeNode _annotationScope = FocusScopeNode(debugLabel: 'annotation bar');
  Timer? _switchCloseTimer;
  bool _switchReadable = false;
  String? _roleNote;
  Timer? _roleNoteTimer;
  Set<SessionPermission> _lastGranted = const {};
  bool _wasWaitingRestart = false;
  String? _recordingPath;
  late SessionViewState _view;
  SessionDisplayViews? _views;
  bool _standaloneMain = false;
  SessionMatchWindow? _match;
  StreamSubscription<MatchWindowNotice>? _matchNotices;
  SessionAppView? _app;
  StreamSubscription<AppViewEvent>? _appEvents;
  Size? _area;
  bool _areaReportPending = false;
  late SessionChatFeed _chat;
  late InputBlockLive _inputBlock;
  InputNotice? _hint;
  DateTime? _lastHintAt;
  Timer? _hintTimer;

  // A short notice after the shown display changed.
  int? _lastDisplayId;
  String? _displayNote;
  Timer? _displayNoteTimer;

  // A preview of a chat message that arrived while the chat panel was closed.
  int _previewArrivals = 0;
  bool _previewVisible = false;
  Timer? _previewTimer;
  ValueListenable<bool>? _windowFocused;
  ValueListenable<bool>? _windowFullscreen;

  /// Whether the mouse of this session is locked to the picture.
  ValueListenable<bool>? _pointerLocked;
  final FocusNode _videoFocus = FocusNode(debugLabel: 'session picture');

  // The button that cancels turning window matching on. The keyboard is there
  // while it can be pressed: the picture takes no input then.
  final FocusNode _cancelFocus = FocusNode(debugLabel: 'cancel window matching');
  bool _matchCancelable = false;
  final FocusScopeNode _toolbarScope = FocusScopeNode(
    debugLabel: 'session toolbar',
  );

  // The toolbar comes out when the pointer rests on its handle (see
  // [ToolbarRevealZone]) and goes back a moment after the pointer left it.
  bool _overRevealZone = false;
  bool _revealed = false;
  bool _hoverToolbar = false;
  bool _menuOpen = false;
  bool _toolbarFocused = false;
  bool _forceReveal = false;
  bool _intro = true;
  bool _toolbarWasHidden = false;

  // The toolbar of a remote app's window: away unless asked for (see
  // [AppViewToolbarReveal]), and let out once for a person who never saw it.
  AppViewToolbarReveal? _appReveal;
  bool _appIntroChecked = false;
  Timer? _dwellTimer;
  Timer? _hideTimer;
  Timer? _introTimer;

  // Dragging the handle or the toolbar along the top edge.
  final GlobalKey _toolbarBoxKey = GlobalKey();
  late final ToolbarDrag _handleDrag = ToolbarDrag(
    onStart: () => _beginToolbarDrag(kToolbarHandleSize.width),
    onUpdate: _dragToolbarBy,
    onEnd: _endToolbarDrag,
  );
  late final ToolbarDrag _gripDrag = ToolbarDrag(
    onStart: () => _beginToolbarDrag(_toolbarBoxKey.currentContext?.size?.width ?? 0),
    onUpdate: _dragToolbarBy,
    onEnd: _endToolbarDrag,
  );
  double _dockWidth = 0;
  double _dragSpan = 0;
  double? _dragPosition;
  SettingsController? _settings;
  ToolbarMemory? _toolbarMemory;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attach();
    _toolbarScope.addListener(_onToolbarFocus);
    // The toolbar of a remote app's window has its own way of coming out.
    _intro = !widget.appView;
    if (_intro) {
      _introTimer = Timer(_introTime, () {
        if (mounted) setState(() => _intro = false);
      });
    }
  }

  /// How long the toolbar is shown when the session opens, and again when it
  /// is given back after it was hidden.
  static const Duration _introTime = Duration(milliseconds: 3200);

  /// The page of a window for one display (or one application), not of the
  /// session's own tab.
  bool get _secondary => widget.displayId != null || widget.appView;

  void _attach() {
    _live = SessionLive(widget.session);
    _load = SessionLoadWatch(
      widget.session,
      _live,
      displayId: widget.displayId,
      approvalSeen: widget.approvalSeen,
      usePresentation: !widget.appView,
    );
    _view = SessionViewState.of(widget.session);
    _views = SessionDisplayViews.of(widget.session)?..addListener(_onViewChanged);
    if (!_secondary) {
      // Matching the window is the session's, so it outlives this page.
      _match = SessionMatchWindow.of(widget.session)?..addListener(_onMatchChanged);
      _matchNotices = _match?.notices.listen(_onMatchNotice);
    }
    // The remote app belongs to the session too: its window and the tab both
    // follow it, and tell the other computer where the keyboard is.
    _app = SessionAppView.of(widget.session, catalogId: widget.appCatalogId)
      ?..addListener(_onAppViewChanged);
    _appEvents = _app?.events.listen(_onAppViewEvent);
    _appIntroChecked = false;
    _appReveal = widget.appView ? (AppViewToolbarReveal()..addListener(_onAppRevealChanged)) : null;
    _toolbarWasHidden = _view.toolbarHidden;
    _chat = SessionChatFeed.of(widget.session);
    _view.addListener(_onViewChanged);
    _settings = SessionViewState.settingsOrNull?..addListener(_onSettingsChanged);
    _toolbarMemory = ToolbarMemory.instance?..addListener(_onSettingsChanged);
    _live.state.addListener(_onViewChanged);
    // The toolbar goes away while the mouse is locked.
    _pointerLocked = widget.appView
        ? null
        : (widget.session.pointerLocked..addListener(_onPointerLockChanged));
    // A window for one display notices when its display is gone.
    if (_secondary) _live.displays.addListener(_onViewChanged);
    _gotFrame = false;
    _live.frames.addListener(_onFirstFrame);
    final assistance = assistanceOf(widget.session);
    if (assistance != null) {
      final assist = _assist = SessionAssistLive(assistance);
      _lastGranted = assist.granted.value;
      _wasWaitingRestart = assist.state.value.waitingRestart;
      _recordingPath = assist.state.value.recordingPath;
      assist.state.addListener(_onAssistChanged);
      assist.granted.addListener(_onGrantedChanged);
    }
    // What the others drew is in every window of the session, like they are.
    _sharedInk = SharedInkLive.of(widget.session);
    // The people in the session: they and their pointers are in every window of it.
    _collab = CollaborationLive.of(widget.session)?..addListener(_onViewChanged);
    // Whether the picture goes where the operator goes; it was not told that the
    // tab is up.
    _collab?.follow
      ?..addListener(_onViewChanged)
      ..reevaluate();
    final health = widget.session.health;
    _health = health == null ? null : SessionHealthLive(health);
    _clipboard = SessionClipboard.of(widget.session);
    // The features of the session itself stay with its own tab.
    if (!_secondary) {
      _elevation = ElevationLive.of(widget.session);
      final voice = widget.voice ?? currentVoiceClient();
      _voice = voice == null
          ? null
          : (VoiceLive(voice.sessionVoice(widget.session.sessionId), collab: _collab)
              ..addListener(_onViewChanged));
      final controlSwitch = widget.controlSwitch ?? currentControlSwitch();
      _switch = controlSwitch == null
          ? null
          : (ControlSwitchLive(controlSwitch, widget.session.sessionId)
              ..addListener(_onSwitchChanged));
      _camera = CameraLive.forSession(widget.session, client: widget.camera);
      _windows = WindowsSessionsLive.of(widget.session)?..addListener(_onViewChanged);
      // The whiteboard belongs to the session, so it outlives this page.
      _annotation = AnnotationLive.of(widget.session)?..addListener(_onAnnotationChanged);
    }
    _annotationWasOn = _annotation?.active ?? false;
    if (_view.swapNotePending) {
      _view.swapNotePending = false;
      _roleNote = widget.session.peerName;
      _roleNoteTimer = Timer(const Duration(seconds: 8), () {
        if (mounted) setState(() => _roleNote = null);
      });
    }
    _inputBlock = InputBlockLive(_live, _assist, _health)..addListener(_onInputBlockChanged);
    _lastDisplayId = _live.currentDisplay?.id;
    _live.activeDisplay.addListener(_onDisplayChanged);
    _previewArrivals = _chat.arrivals;
    _chat.addListener(_onUnreadChanged);
  }

  void _detach() {
    if (_standaloneMain) {
      _views?.detachMain();
      _standaloneMain = false;
    }
    _views?.removeListener(_onViewChanged);
    _views = null;
    _match?.removeListener(_onMatchChanged);
    _match = null;
    unawaited(_matchNotices?.cancel());
    _matchNotices = null;
    _app?.removeListener(_onAppViewChanged);
    _app?.forgetFocus(this);
    _app = null;
    _appReveal?.dispose();
    _appReveal = null;
    unawaited(_appEvents?.cancel());
    _appEvents = null;
    _hintTimer?.cancel();
    _displayNoteTimer?.cancel();
    _previewTimer?.cancel();
    _live.activeDisplay.removeListener(_onDisplayChanged);
    _chat.removeListener(_onUnreadChanged);
    _inputBlock
      ..removeListener(_onInputBlockChanged)
      ..dispose();
    _health?.dispose();
    _health = null;
    _elevation?.dispose();
    _elevation = null;
    _clipboard = null;
    _voice
      ?..removeListener(_onViewChanged)
      ..dispose();
    _voice = null;
    _switch
      ?..removeListener(_onSwitchChanged)
      ..dispose();
    _switch = null;
    _windows
      ?..removeListener(_onViewChanged)
      ..dispose();
    _windows = null;
    // The camera belongs to the session, not to this page: its tab may be in
    // another window. So does the whiteboard.
    _camera = null;
    _annotation?.removeListener(_onAnnotationChanged);
    _annotation = null;
    _sharedInk = null;
    // Like the whiteboard it belongs to the session.
    _collab?.follow.removeListener(_onViewChanged);
    _collab?.removeListener(_onViewChanged);
    _collab = null;
    _switchCloseTimer?.cancel();
    _switchCloseTimer = null;
    _switchReadable = false;
    _roleNoteTimer?.cancel();
    _roleNoteTimer = null;
    _roleNote = null;
    _assist?.state.removeListener(_onAssistChanged);
    _assist?.granted.removeListener(_onGrantedChanged);
    _assist?.dispose();
    _assist = null;
    _view.removeListener(_onViewChanged);
    _settings?.removeListener(_onSettingsChanged);
    _settings = null;
    _toolbarMemory?.removeListener(_onSettingsChanged);
    _toolbarMemory = null;
    _live.state.removeListener(_onViewChanged);
    _pointerLocked?.removeListener(_onPointerLockChanged);
    _pointerLocked = null;
    _live.displays.removeListener(_onViewChanged);
    _live.frames.removeListener(_onFirstFrame);
    _load.dispose();
    _live.dispose();
  }

  @override
  void didUpdateWidget(SessionPage old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session ||
        old.displayId != widget.displayId ||
        old.appView != widget.appView ||
        old.appCatalogId != widget.appCatalogId) {
      _detach();
      _attach();
      _reportStandaloneDisplay();
      // What the page is for changed: where its picture is drawn is asked again.
      _scheduleAreaReport();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reportStandaloneDisplay();
    final focused = WindowScope.of(context).focused;
    if (!identical(focused, _windowFocused)) {
      _windowFocused?.removeListener(_onWindowFocus);
      _windowFocused = focused..addListener(_onWindowFocus);
    }
    final fullscreen = WindowScope.of(context).fullscreen;
    if (!identical(fullscreen, _windowFullscreen)) {
      _windowFullscreen?.removeListener(_onFullscreenChanged);
      _windowFullscreen = fullscreen..addListener(_onFullscreenChanged);
    }
    _reportFocus();
  }

  void _reportStandaloneDisplay() {
    // The workspace tracks views even while their tab contents are offstage.
    final visible = !_secondary && TabScope.maybeOf(context) == null;
    if (visible == _standaloneMain) return;
    _standaloneMain = visible;
    if (visible) {
      _views?.attachMain();
    } else {
      _views?.detachMain();
    }
    _collab?.follow.reevaluate();
  }

  @override
  void dispose() {
    _dwellTimer?.cancel();
    _hideTimer?.cancel();
    _introTimer?.cancel();
    _windowFocused?.removeListener(_onWindowFocus);
    _windowFullscreen?.removeListener(_onFullscreenChanged);
    WidgetsBinding.instance.removeObserver(this);
    _toolbarScope.removeListener(_onToolbarFocus);
    _detach();
    _videoFocus.dispose();
    _cancelFocus.dispose();
    _toolbarScope.dispose();
    _annotationScope.dispose();
    super.dispose();
  }

  /// The window went to or from full screen, maybe onto another monitor.
  void _onFullscreenChanged() {
    _onViewChanged();
    _scheduleAreaReport();
  }

  /// The window, or the screen it is on, changed in size or scaling.
  @override
  void didChangeMetrics() => _reportArea();

  /// Tells the matching where the picture is drawn once this frame is laid out,
  /// as it is not for building to change what others listen to.
  void _scheduleAreaReport() {
    if (_areaReportPending) return;
    _areaReportPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _areaReportPending = false;
      if (mounted) _reportArea();
    });
  }

  void _reportArea() {
    final area = _area;
    if (!mounted || area == null) return;
    final view = View.of(context);
    final where = MatchArea(
      size: area,
      pixelRatio: view.devicePixelRatio,
      screen: screenSizeOf(view),
    );
    _match?.updateArea(where);
    // The window of a remote app is as large as the screen it is asked for.
    if (widget.appView) _app?.updateArea(where);
  }

  /// What the remote app did that is not in its window: the other side ending it
  /// is told where the user is, and what could not be done is told in a toast.
  void _onAppViewEvent(AppViewEvent event) {
    if (!mounted) return;
    final l = context.l10n;
    final app = _app;
    if (event.kind == AppViewEventKind.ended) {
      // The window of the app says it itself; every other place says it once, in
      // the tab that is in front.
      if (widget.appView || !TabScope.isActive(context) || app == null) return;
      final who = app.participantOf(event.end?.byId);
      showKdToast(
        context,
        appViewEventText(l, event, who: who == null ? null : participantName(l, who)),
      );
      return;
    }
    if (event.kind == AppViewEventKind.opening || event.kind == AppViewEventKind.openFailed) {
      // The app opens as windows of its own, which have no card to say how it goes:
      // the tab it was asked in says it, once.
      if (widget.appView || !TabScope.isActive(context)) return;
      showKdToast(
        context,
        appViewEventText(l, event, device: _peerName),
        tone: event.kind == AppViewEventKind.openFailed ? KdTone.danger : KdTone.neutral,
      );
      return;
    }
    if (widget.appView) showKdToast(context, appViewEventText(l, event), tone: KdTone.danger);
  }

  void _onAppViewChanged() {
    _reportFocus();
    _introduceToolbar();
    // A toolbar the app is not there for is not left out for the next one.
    if (widget.appView && !(_app?.active ?? false)) _appReveal?.dismiss();
    if (mounted) setState(() {});
  }

  void _onAppRevealChanged() {
    if (mounted) setState(() {});
  }

  /// The first time a person has a remote app's window, its toolbar comes out for
  /// a moment, so that they know it is there; it is away from then on.
  void _introduceToolbar() {
    final app = _app;
    if (!widget.appView || _appIntroChecked || app == null || !app.active) return;
    _appIntroChecked = true;
    final memory = AppViewMemory.instance;
    if (memory == null || memory.toolbarIntroduced) return;
    memory.markToolbarIntroduced();
    _appReveal?.introduce();
  }

  /// Tells the session which display this window is at and whether it has the
  /// keyboard, so that the other computer sends keys to the right application.
  void _reportFocus() {
    final app = _app;
    if (app == null || !mounted) return;
    final focused = (_windowFocused?.value ?? true) && TabScope.isActive(context);
    final id = widget.appView
        ? app.display?.id
        : widget.displayId ?? _views?.mainDisplayId ?? _live.currentDisplay?.id;
    app.reportFocus(this, focused: focused, displayId: id);
  }

  /// Something about matching the window the user is to be told, without being
  /// interrupted: it says why the normal picture is shown.
  void _onMatchNotice(MatchWindowNotice notice) {
    final match = _match;
    if (mounted && match != null) showMatchWindowNotice(context, match, notice);
  }

  /// Matching the window changed. The keyboard goes to Cancel where the match
  /// can be cancelled (from the picture, which sends nothing then) and back to
  /// the picture when it cannot.
  void _onMatchChanged() {
    final cancelable = _match?.canCancel ?? false;
    if (cancelable != _matchCancelable) {
      _matchCancelable = cancelable;
      if (cancelable) {
        if (_videoFocus.hasFocus) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && (_match?.canCancel ?? false)) _cancelFocus.requestFocus();
          });
        }
      } else if (_cancelFocus.hasFocus) {
        _videoFocus.requestFocus();
      }
    }
    _onViewChanged();
  }

  void _onViewChanged() {
    if (_toolbarWasHidden && !_view.toolbarHidden) {
      _introTimer?.cancel();
      _intro = true;
      _introTimer = Timer(_introTime, () {
        if (mounted) setState(() => _intro = false);
      });
    }
    if (_view.toolbarHidden && !_toolbarWasHidden) {
      // The handle is gone, and with it the pointer's place on it.
      _dwellTimer?.cancel();
      _hideTimer?.cancel();
      _overRevealZone = false;
      _revealed = false;
    }
    _toolbarWasHidden = _view.toolbarHidden;
    if (mounted) setState(() {});
    _closeAfterSwitchIfDone();
  }

  /// Another session may have pinned, collapsed or moved the toolbar.
  void _onSettingsChanged() => _view.adoptToolbarSettings();

  /// Annotation went on or off, here or because the other side ended it.
  void _onAnnotationChanged() {
    final on = _annotation?.active ?? false;
    if (on && !_annotationWasOn) _hideHint();
    _annotationWasOn = on;
    if (mounted) setState(() {});
  }

  // Swapping who controls whom ---------------------------------------------------

  /// How long the "swapped" notice is readable before the window goes away.
  static const Duration _switchReadTime = Duration(milliseconds: 1600);

  void _onSwitchChanged() {
    if (!mounted) return;
    setState(() {});
    if ((_switch?.completed ?? false) && _switchCloseTimer == null) {
      _switchCloseTimer = Timer(_switchReadTime, () {
        _switchReadable = true;
        _closeAfterSwitchIfDone();
      });
    }
  }

  /// Once the other side has taken over, this session is closed by the core;
  /// its tab then goes away without the "ended" card in between.
  void _closeAfterSwitchIfDone() {
    if (!_switchReadable || !mounted || !_live.state.value.isClosed) return;
    _switchReadable = false;
    _closeTabAction(context)?.call();
  }

  /// Asks the other side to swap. How it goes shows in the notice under the
  /// toolbar; only a request that could not be sent is a toast.
  void _requestControlSwitch() {
    final controlSwitch = _switch;
    if (controlSwitch == null) return;
    unawaited(
      controlSwitch.request().catchError((Object error) {
        if (mounted) showKdToast(context, controlSwitchErrorText(context.l10n, error));
      }),
    );
  }

  void _onAssistChanged() {
    final waiting = _assist?.state.value.waitingRestart ?? false;
    if (_wasWaitingRestart && !waiting) {
      // The other computer is back, unless the session ended with the wait:
      // then the ended card still has to know a restart was in progress.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _live.state.value.isClosed) return;
        _view.restartRequested = false;
        _focusVideo();
      });
    }
    _wasWaitingRestart = waiting;
    // A new codec starts a new file: the recording goes on, under another name.
    final path = _assist?.state.value.recordingPath;
    if (!_secondary &&
        mounted &&
        _recordingPath != null &&
        path != null &&
        path != _recordingPath) {
      showKdToast(context, context.l10n.sessionCodecNewSegment);
    }
    _recordingPath = path;
    if (mounted) setState(() {});
  }

  /// The other side changed what it allows: say what is different.
  void _onGrantedChanged() {
    final assist = _assist;
    if (assist == null || !mounted) return;
    final now = assist.granted.value;
    final before = _lastGranted;
    _lastGranted = now;
    final off = before.difference(now);
    final on = now.difference(before);
    if (off.isEmpty && on.isEmpty) return;
    if (on.contains(SessionPermission.voice)) unawaited(_voice?.refresh());
    final l = context.l10n;
    String names(Set<SessionPermission> set) => [
      for (final p in SessionPermission.values)
        if (set.contains(p)) sessionPermissionLabel(l, p),
    ].join(l.sessionAssistListSeparator);
    showKdToast(
      context,
      [
        if (off.isNotEmpty) l.sessionAssistPermissionsOff(names(off)),
        if (on.isNotEmpty) l.sessionAssistPermissionsOn(names(on)),
      ].join('\n'),
    );
  }

  bool get _waitingRestart => _assist?.state.value.waitingRestart ?? false;

  // Input that goes nowhere ---------------------------------------------------

  /// The reason may change or disappear while a notice is up.
  void _onInputBlockChanged() {
    if (_hint == null) return;
    if (_inputBlock.notice != _hint) {
      _hideHint();
    } else if (mounted) {
      // The same reason with another cause: the text changes.
      setState(() {});
    }
  }

  void _hideHint() {
    _hintTimer?.cancel();
    if (_hint == null || !mounted) return;
    setState(() => _hint = null);
  }

  /// The user acted on a picture that does not send input, or whose input the
  /// other computer may not apply: tell them why. Entering the picture is told
  /// once per reason; clicks and keys again each time (but not more often than
  /// every couple of seconds). A link that is down has its own overlay, so it
  /// has no notice here.
  void _onBlockedInput(InputAttempt attempt) {
    final reason = _inputBlock.notice;
    if (reason == null || !mounted) return;
    final now = DateTime.now();
    final shown = '${reason.name}:${_inputBlock.issue?.name ?? ''}';
    if (attempt == InputAttempt.hover) {
      if (!_view.inputHintsShown.add(shown)) return;
    } else {
      _view.inputHintsShown.add(shown);
      final last = _lastHintAt;
      if (_hint == reason && last != null && now.difference(last) < const Duration(seconds: 2)) {
        _restartHintTimer();
        return;
      }
    }
    _lastHintAt = now;
    setState(() => _hint = reason);
    _restartHintTimer();
  }

  void _restartHintTimer() {
    _hintTimer?.cancel();
    _hintTimer = Timer(const Duration(seconds: 5), _hideHint);
  }

  /// Asks the other side for administrator permission. How it goes shows in the
  /// notice under the toolbar; only a request that could not be made is a toast.
  void _requestElevation() {
    final elevation = _elevation;
    if (elevation == null) return;
    unawaited(
      elevation.request().catchError((Object error) {
        if (mounted) toastAssistError(context, error);
      }),
    );
  }

  // The other computer's camera ----------------------------------------------

  String get _peerName => nameOrId(widget.session.peerName, widget.session.peerId);

  /// Lists the cameras of the other computer and asks for the one that is
  /// chosen; the picture then shows in a tab of its own. While a camera is
  /// already open the entry goes to its tab.
  Future<void> _viewCamera() async {
    final live = _camera;
    if (live == null) return;
    if (!live.inUse) {
      final device = await showCameraPicker(context, live: live, peerName: _peerName);
      if (device == null || !mounted) return;
      try {
        await live.open(device);
      } on Object {
        if (mounted) showKdToast(context, context.l10n.cameraRequestFailed);
        return;
      }
    }
    if (!mounted) return;
    WindowScope.of(context).openCameraTab(
      widget.session,
      title: context.l10n.cameraTabTitle(_peerName),
      onClose: live.close,
    );
  }

  /// The click that did nothing came from somebody who locked control: ask them.
  Future<void> _requestCollaborationControl() async {
    final ok = await _collab?.requestControl() ?? true;
    if (!ok && mounted) showKdToast(context, context.l10n.collabActionFailed);
  }

  void _enableInput() {
    _hideHint();
    unawaited(widget.session.setViewOnly(false));
    _focusVideo();
  }

  // Notices ---------------------------------------------------------------------

  /// The picture now shows another display: say which, for a moment.
  void _onDisplayChanged() {
    _reportFocus();
    if (_secondary) return;
    final display = _live.currentDisplay;
    if (display == null || display.id == _lastDisplayId) return;
    final first = _lastDisplayId == null;
    _lastDisplayId = display.id;
    final displays = _live.displays.value;
    // Matching the window moves the picture by itself; that is not said again.
    // Neither is following the operator, which says where it went in its own words.
    if (first || displays.length < 2 || !mounted || display.id == _match?.state.display?.id) {
      return;
    }
    if (_collab?.follow.switchedTo(display.id) ?? false) return;
    final l = context.l10n;
    final number = displays.indexWhere((d) => d.id == display.id) + 1;
    _displayNoteTimer?.cancel();
    setState(
      () => _displayNote = number > 0
          ? l.sessionDisplaySwitched(number, display.width, display.height)
          : null,
    );
    _displayNoteTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _displayNote = null);
    });
  }

  /// A message came in while the chat panel was closed: show it over the
  /// picture, so it is seen even when the window is not the one in front.
  void _onUnreadChanged() {
    // The chat is the session tab's.
    if (_secondary) return;
    if (_chat.unread == 0 || _view.chatOpen) {
      _previewTimer?.cancel();
      if (_previewVisible && mounted) setState(() => _previewVisible = false);
      return;
    }
    if (_chat.arrivals == _previewArrivals) return;
    _previewArrivals = _chat.arrivals;
    if (mounted) setState(() => _previewVisible = true);
    _armPreviewTimer();
  }

  /// The preview stays up for a few seconds once the user can see the window;
  /// while the window is in the background it waits for them.
  void _armPreviewTimer() {
    _previewTimer?.cancel();
    if (!_previewVisible || _windowFocused?.value == false) return;
    _previewTimer = Timer(const Duration(seconds: 7), () {
      if (mounted) setState(() => _previewVisible = false);
    });
  }

  void _onWindowFocus() {
    if (_windowFocused?.value ?? true) {
      _armPreviewTimer();
    } else {
      // The pointer may have left it with no word of it: not left out in a
      // window the person is not working in.
      _appReveal?.dismiss();
    }
    _reportFocus();
  }

  void _openChatFromPreview() {
    _previewTimer?.cancel();
    setState(() => _previewVisible = false);
    _view.chatOpen = true;
  }

  // Ended session --------------------------------------------------------------

  /// Connects to the same device again; on success the new tab takes the
  /// place of this one.
  Future<void> _reconnect(BuildContext context) async {
    final closeTab = _closeTabAction(context);
    final window = WindowScope.of(context).viewId;
    final opened = await ConnectFlow.run(
      context,
      ConnectRequest(peerId: widget.session.peerId),
      intoWindow: window,
    );
    if (opened != null) closeTab?.call();
  }

  bool _gotFrame = false;
  void _onFirstFrame() {
    if (_gotFrame) return;
    _gotFrame = true;
    _live.frames.removeListener(_onFirstFrame);
    if (mounted) setState(() {});
  }

  void _onToolbarFocus() {
    final has = _toolbarScope.hasFocus;
    _appReveal?.focusChanged(has);
    if (has == _toolbarFocused) return;
    setState(() {
      _toolbarFocused = has;
      if (!has) _forceReveal = false;
    });
  }

  // Toolbar visibility ------------------------------------------------------

  bool get _toolbarVisible {
    // The window of a remote app has a toolbar of its own, away by default.
    if (widget.appView) return _appReveal?.visible ?? false;
    // A locked mouse cannot use the toolbar, and the picture is all there is.
    if (_pointerLocked?.value ?? false) return false;
    return !_view.toolbarHidden &&
        ((_view.toolbarPinned && !_view.toolbarCollapsed) ||
            _revealed ||
            _hoverToolbar ||
            _menuOpen ||
            (_intro && !_view.toolbarCollapsed) ||
            _toolbarFocused ||
            _forceReveal ||
            _waitingRestart ||
            _dragPosition != null);
  }

  /// The mouse was locked to the picture or let go. Locking puts the toolbar
  /// and its handle away at once, wherever the pointer was.
  void _onPointerLockChanged() {
    if (_pointerLocked?.value ?? false) {
      _dwellTimer?.cancel();
      _hideTimer?.cancel();
      _overRevealZone = false;
      _revealed = false;
      _hoverToolbar = false;
      _forceReveal = false;
      _intro = false;
    }
    if (mounted) setState(() {});
  }

  /// The pointer came onto the area around the handle: the toolbar comes out
  /// once it has rested there.
  void _onRevealZoneEnter() {
    _overRevealZone = true;
    _hideTimer?.cancel();
    if (_revealed || _dragPosition != null) return;
    _dwellTimer?.cancel();
    _dwellTimer = Timer(kToolbarRevealDwell, () {
      if (mounted && _overRevealZone && _dragPosition == null) setState(() => _revealed = true);
    });
  }

  void _onRevealZoneExit() {
    _overRevealZone = false;
    _dwellTimer?.cancel();
    _scheduleHide();
  }

  void _onToolbarEnter() {
    _hideTimer?.cancel();
    setState(() => _hoverToolbar = true);
  }

  void _onToolbarExit() {
    setState(() => _hoverToolbar = false);
    _scheduleHide();
  }

  /// Tucks the toolbar away a moment after the pointer left it and its handle.
  void _scheduleHide() {
    if (!_revealed || _overRevealZone || _hoverToolbar || _dragPosition != null) return;
    _hideTimer?.cancel();
    _hideTimer = Timer(kToolbarHideDelay, () {
      if (mounted && !_overRevealZone && !_hoverToolbar) setState(() => _revealed = false);
    });
  }

  /// Puts the toolbar away behind its handle, at once and also where the
  /// pointer still is, and keeps it there for this device.
  void _collapseToolbar() {
    _dwellTimer?.cancel();
    _hideTimer?.cancel();
    setState(() {
      _revealed = false;
      _hoverToolbar = false;
      _forceReveal = false;
      _intro = false;
    });
    _view.toolbarCollapsed = true;
    _focusVideo();
  }

  /// A click on the handle: the toolbar comes out without waiting for the
  /// pointer to rest, and is not collapsed any more.
  void _expandToolbar() {
    _dwellTimer?.cancel();
    _hideTimer?.cancel();
    setState(() => _revealed = true);
    _view.toolbarCollapsed = false;
    _scheduleHide();
  }

  // Moving the toolbar -------------------------------------------------------

  /// A drag starts; [width] is the width of what is dragged. The toolbar and
  /// its handle follow the pointer one to one over the room left beside them.
  void _beginToolbarDrag(double width) {
    _dwellTimer?.cancel();
    _hideTimer?.cancel();
    setState(() {
      _dragSpan = math.max(0.0, _dockWidth - 2 * kToolbarEdgeGap - width);
      _dragPosition = _view.toolbarPosition;
    });
  }

  void _dragToolbarBy(double dx) {
    final at = _dragPosition;
    if (at == null || _dragSpan < 1) return;
    setState(() => _dragPosition = (at + dx / _dragSpan).clamp(0.0, 1.0));
  }

  void _endToolbarDrag() {
    final at = _dragPosition;
    if (at == null) return;
    setState(() => _dragPosition = null);
    _view.toolbarPosition = at;
    _scheduleHide();
  }

  KeyEventResult _onShortcut(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    if (event.physicalKey == PhysicalKeyboardKey.keyT &&
        k.isControlPressed &&
        k.isAltPressed &&
        k.isShiftPressed) {
      if (widget.appView) {
        // The toolbar of a remote app's window comes out, and the keyboard goes to it.
        _appReveal?.force();
      } else {
        _view.toolbarHidden = false;
        setState(() => _forceReveal = true);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _toolbarScope.requestFocus();
        _toolbarScope.nextFocus();
        // Nothing to give the keyboard to (the toolbar is not there): not kept out.
        if (!_toolbarScope.hasFocus) _appReveal?.focusChanged(false);
      });
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _focusVideo() {
    if (!mounted) return;
    (_match?.canCancel ?? false ? _cancelFocus : _videoFocus).requestFocus();
  }

  // Actions -----------------------------------------------------------------

  VoidCallback? _closeTabAction(BuildContext context) {
    final tab = TabScope.maybeOf(context)?.tab;
    if (tab == null) return null;
    final controls = WindowScope.of(context);
    return () => controls.closeTab(tab.id);
  }

  Future<void> _closeSession() => SessionMatchWindow.closeSession(widget.session);

  Future<void> _disconnect(BuildContext context) async {
    final closeTab = _closeTabAction(context);
    final active = widget.session.files.currentJobs.where((j) => j.isActive).length;
    if (active > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) {
          final l = context.l10n;
          return KdDialog(
            title: l.sessionDisconnectConfirmTitle,
            icon: Icons.power_settings_new_rounded,
            tone: KdTone.danger,
            maxWidth: 400,
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.l10n.actionCancel),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: context.kd.danger,
                  foregroundColor: context.kd.isDark ? const Color(0xFF2A0A12) : Colors.white,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.l10n.sessionDisconnect),
              ),
            ],
            child: Text(l.sessionDisconnectConfirmBody(active)),
          );
        },
      );
      if (ok != true) {
        _focusVideo();
        return;
      }
    }
    await _closeSession();
    closeTab?.call();
  }

  // Build -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onShortcut,
      child: ColoredBox(
        color: t.videoBackdrop,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The whole content of the tab is what the picture is matched to:
            // the toolbar floats over it, and the panels come and go.
            if (_area != constraints.biggest) {
              _area = constraints.biggest;
              if (!_secondary || widget.appView) _scheduleAreaReport();
            }
            final maxChat = math.max(
              SessionViewState.minPanelWidth,
              math.min(
                SessionViewState.maxPanelWidth,
                constraints.maxWidth * 0.5,
              ),
            );
            final maxFiles = math.max(
              SessionViewState.minPanelHeight,
              constraints.maxHeight * 0.6,
            );
            final chatWidth = _view.chatWidth
                .clamp(SessionViewState.minPanelWidth, maxChat)
                .toDouble();
            final filesHeight = _view.filesHeight
                .clamp(SessionViewState.minPanelHeight, maxFiles)
                .toDouble();
            final l = context.l10n;
            return Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      Expanded(child: _videoArea(context)),
                      if (_view.filesOpen && !_secondary) ...[
                        SessionSplitter(
                          axis: Axis.vertical,
                          onDelta: (d) => _view.filesHeight = (filesHeight - d).clamp(
                            SessionViewState.minPanelHeight,
                            maxFiles,
                          ),
                        ),
                        SizedBox(
                          height: filesHeight,
                          child: SessionPanelFrame(
                            title: l.sessionPanelFiles,
                            icon: Icons.folder_open_rounded,
                            onClose: () => _view.filesOpen = false,
                            child: FileManagerPanel(session: widget.session),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (_view.chatOpen && !_secondary) ...[
                  SessionSplitter(
                    axis: Axis.horizontal,
                    onDelta: (d) => _view.chatWidth = (chatWidth - d).clamp(
                      SessionViewState.minPanelWidth,
                      maxChat,
                    ),
                  ),
                  SizedBox(
                    width: chatWidth,
                    child: ListenableBuilder(
                      listenable: _chat,
                      builder: (context, _) => SessionPanelFrame(
                        title: _chat.grouped ? l.chatGroupTitle : l.sessionPanelChat,
                        titleWidget: _chat.grouped
                            ? ChatGroupHeaderRow(members: _chat.members, selfId: _chat.selfId)
                            : null,
                        icon: _chat.grouped
                            ? Icons.forum_outlined
                            : Icons.chat_bubble_outline_rounded,
                        onClose: () => _view.chatOpen = false,
                        child: ChatPanel(source: _chat),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  /// Whether each of the notices is up, in the order they are stacked.
  List<bool> get _noticesShown => [
    (_collab?.cardsShown ?? false) || _inUseShown,
    _windows?.noticeShown ?? false,
    _elevation?.noticeShown ?? false,
    _switch?.noticeShown ?? false,
    _voice?.noticeShownIn(group: _collab?.multi ?? false) ?? false,
    _annotation?.notice != null,
    _roleNote != null,
  ];

  /// The card about others who were using the computer already, for the whole desktop only.
  bool get _inUseShown => !_secondary && _live.connected && (_collab?.use.open ?? false);

  /// Room the notices under the toolbar take: a row each, and a card (with its
  /// countdown) for every request for control.
  double get _noticesHeight {
    final cards = (_collab?.requestCards.length ?? 0).clamp(0, 3);
    final others = _noticesShown.skip(1).where((shown) => shown).length;
    return cards * 88.0 + others * 56.0 + (_inUseShown ? 88.0 : 0);
  }

  Widget _notices(BuildContext context) {
    final name = nameOrId(widget.session.peerName, widget.session.peerId);
    return ListenableBuilder(
      listenable: Listenable.merge([
        _collab,
        _windows,
        _elevation,
        _switch,
        _voice,
        _annotation,
        _app,
      ]),
      builder: (context, _) {
        final shown = _noticesShown;
        // A notice that follows another keeps some air from it.
        double gap(int index) => shown.take(index).any((up) => up) ? KdTokens.s8 : 0;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_collab case final collab?)
              SessionNoticeSwitcher(
                child: _inUseShown
                    ? Padding(
                        padding: EdgeInsets.only(bottom: collab.cardsShown ? KdTokens.s8 : 0),
                        child: ComputerInUseCard(live: collab),
                      )
                    : null,
              ),
            // A request for control is waited for, so it comes before the rest.
            if (_collab case final collab?) ControlRequestCards(live: collab),
            if (_windows case final windows?)
              Padding(
                padding: EdgeInsets.only(top: gap(1)),
                child: WindowsSessionNotice(live: windows),
              ),
            if (_elevation case final elevation?)
              Padding(
                padding: EdgeInsets.only(top: gap(2)),
                child: ElevationNotice(live: elevation),
              ),
            if (_switch case final controlSwitch?)
              Padding(
                padding: EdgeInsets.only(top: gap(3)),
                child: ControlSwitchNotice(live: controlSwitch, peerName: name),
              ),
            if (_voice case final voice?)
              Padding(
                padding: EdgeInsets.only(top: gap(4)),
                child: VoiceNotice(
                  live: voice,
                  peerName: name,
                  onDone: _focusVideo,
                  collaboration: _collab,
                ),
              ),
            if (_annotation case final annotation?)
              Padding(
                padding: EdgeInsets.only(top: gap(5)),
                child: AnnotationNotice(live: annotation),
              ),
            Padding(
              padding: EdgeInsets.only(top: gap(6)),
              child: SessionNoticeSwitcher(
                child: _roleNote == null
                    ? null
                    : _RoleNote(
                        key: const ValueKey('session-switch-arrival'),
                        text: context.l10n.controlSwitchNowController(name),
                        onDismiss: () => setState(() => _roleNote = null),
                      ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// All displays of the session are shown in one picture.
  bool get _tiled => !_secondary && (_views?.tiled ?? false);

  /// The picture of the window of a remote app: the screen of the app once there
  /// is one, and until then (or after) a card that says how it goes.
  Widget _appPicture(BuildContext context) {
    final app = _app;
    final shown = app?.display;
    if (app == null || shown == null) {
      return app == null
          ? DisplayMessage(
              key: const ValueKey('session-display-gone'),
              icon: Icons.desktop_access_disabled_rounded,
              text: context.l10n.sessionDisplayGone,
              action: FilledButton(
                onPressed: _closeTabAction(context),
                child: Text(context.l10n.sessionDisplayGoneClose),
              ),
            )
          : AppViewStateCard(appView: app, peerName: _peerName, onClose: _closeAppWindow);
    }
    return RemoteVideoView(
      session: widget.session,
      remoteApp: true,
      appViewId: shown.appViewId,
      live: _live,
      // The screen has the shape of the window, so the picture fits it; while the
      // other computer follows a new size the old picture keeps its shape.
      scaleMode: VideoScaleMode.fit,
      holdSize: app.pictureHold,
      showRemoteCursor: _view.showRemoteCursor,
      swapMouseButtons: _view.swapMouseButtons,
      inputMethodMode: _view.inputMethodMode,
      focusNode: _videoFocus,
      inputBlock: _inputBlock,
      inputWarning: () => _inputBlock.warns,
      onBlockedInput: _onBlockedInput,
      sharedInk: _sharedInk,
      collaboration: _collab,
      displayId: shown.id,
    );
  }

  /// Closes the window of the remote app, and with it the app.
  void _closeAppWindow() => _closeTabAction(context)?.call();

  /// "End remote app": the other computer puts the app's windows back, and the
  /// window goes. Where that did not work the window stays, and a toast says why.
  Future<void> _endApp() async {
    final app = _app;
    if (app == null) {
      _closeAppWindow();
      return;
    }
    await app.endAndClose(WindowScope.of(context));
  }

  /// "Full desktop": the session's own tab shows the whole screen of the other
  /// computer, and comes to the front.
  void _showFullDesktop() {
    final app = _app;
    if (app == null) return;
    unawaited(app.showFullDesktop(WindowScope.of(context)));
  }

  /// The display of this window is not among the displays of the other computer
  /// any more.
  bool get _displayGone {
    if (widget.appView) return false;
    final id = widget.displayId;
    final displays = _live.displays.value;
    return id != null && displays.isNotEmpty && !displays.any((d) => d.id == id);
  }

  /// The handle that stands for the toolbar while it is tucked away, the area
  /// in which resting the pointer brings it out, and the toolbar itself. All of
  /// them sit along the top edge at the place the user dragged them to.
  Widget _toolbarLayer(BuildContext context, bool visible) {
    final showHandle = _live.connected && !_view.toolbarHidden && !(_pointerLocked?.value ?? false);
    final edge = WindowScope.of(context).fullscreen.value ? kStripRevealEdge : 0.0;
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          _dockWidth = constraints.maxWidth;
          final position = _dragPosition ?? _view.toolbarPosition;
          final span = math.max(
            0.0,
            constraints.maxWidth - 2 * kToolbarEdgeGap - kToolbarHandleSize.width,
          );
          final handleLeft = kToolbarEdgeGap + position * span;
          final middle = handleLeft + kToolbarHandleSize.width / 2;
          final zoneLeft = math.max(0.0, middle - kToolbarRevealSize.width / 2);
          final zoneRight = math.min(constraints.maxWidth, middle + kToolbarRevealSize.width / 2);
          return Stack(
            children: [
              // Keyed, so that the toolbar is the same widget whether or not the
              // handle is there: it is gone while the mouse is locked, and a
              // menu that was open may not be moved in the middle of a layout.
              if (showHandle) ...[
                Positioned(
                  key: const ValueKey('session-toolbar-handle-slot'),
                  top: 0,
                  left: handleLeft,
                  child: ToolbarHandle(
                    shown: !visible,
                    drag: _handleDrag,
                    onTap: _expandToolbar,
                    grabbing: _dragPosition != null,
                  ),
                ),
                // Over the handle, so that the handle's own region does not
                // hide the pointer from it. The very edge of a window in full
                // screen brings out the tab strip instead.
                Positioned(
                  key: const ValueKey('session-toolbar-zone-slot'),
                  top: edge,
                  left: zoneLeft,
                  child: ToolbarRevealZone(
                    width: zoneRight - zoneLeft,
                    topInset: edge,
                    onEnter: _onRevealZoneEnter,
                    onExit: _onRevealZoneExit,
                  ),
                ),
              ],
              // Toolbar and status chip.
              Positioned(
                key: const ValueKey('session-toolbar-slot'),
                top: 10,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: !visible,
                  child: ExcludeFocus(
                    excluding: !visible,
                    child: ExcludeSemantics(
                      excluding: !visible,
                      child: AnimatedSlide(
                        duration: KdTokens.medium,
                        curve: KdTokens.curve,
                        offset: visible ? Offset.zero : const Offset(0, -1.6),
                        child: AnimatedOpacity(
                          duration: KdTokens.medium,
                          opacity: visible ? 1 : 0,
                          child: Align(
                            alignment: Alignment(position * 2 - 1, -1),
                            child: MouseRegion(
                              onEnter: (_) => _onToolbarEnter(),
                              onExit: (_) => _onToolbarExit(),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: kToolbarEdgeGap),
                                child: FittedBox(
                                  key: _toolbarBoxKey,
                                  fit: BoxFit.scaleDown,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SessionToolbar(
                                        session: widget.session,
                                        live: _live,
                                        view: _view,
                                        assist: _assist,
                                        elevation: _elevation,
                                        onRequestElevation: _requestElevation,
                                        voice: _voice,
                                        controlSwitch: _switch,
                                        onRequestControlSwitch: _requestControlSwitch,
                                        camera: _camera,
                                        onViewCamera: () => unawaited(_viewCamera()),
                                        windows: _windows,
                                        annotation: _tiled ? null : _annotation,
                                        collaboration: _collab,
                                        secondary: _secondary,
                                        chat: _chat,
                                        scopeNode: _toolbarScope,
                                        drag: _gripDrag,
                                        onCollapse: _collapseToolbar,
                                        onDisconnect: () => unawaited(_disconnect(context)),
                                        onMenuOpenChanged: (open) =>
                                            setState(() => _menuOpen = open),
                                        onActionDone: _focusVideo,
                                      ),
                                      const SizedBox(height: 8),
                                      SessionStatChip(
                                        stats: _live.stats,
                                        tooltip: context.l10n.sessionInfoStatsOverlay,
                                        onTap: () => _view.statsOverlay = !_view.statsOverlay,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// The toolbar of a remote app's window, over the picture of the app and only
  /// while there is one.
  Widget _appToolbarLayer() {
    final app = _app;
    final reveal = _appReveal;
    if (app == null || reveal == null || !app.active) return const SizedBox.shrink();
    return AppViewToolbarLayer(
      reveal: reveal,
      session: widget.session,
      appView: app,
      stats: _live.stats,
      onFullDesktop: _showFullDesktop,
      onEnd: () => unawaited(_endApp()),
      onActionDone: _focusVideo,
      scopeNode: _toolbarScope,
    );
  }

  /// How far above the bottom edge the pill of paused following sits: over every
  /// notice that is up there, so that it covers none.
  double get _followPillBottom {
    final up = [
      _hint != null,
      _collab?.hint != null,
      _clipboard?.notice != null,
      _annotation?.active ?? false,
    ].where((shown) => shown).length;
    return 20 + 56.0 * up;
  }

  /// The performance window of game mode, while it is on and asked for.
  Widget _gamePerformance() => ListenableBuilder(
    listenable: Listenable.merge([_view, sessionGameMode(widget.session), _live.state]),
    builder: (context, _) =>
        _view.gameHud && widget.session.gameMode.value.enabled && _live.connected
        ? Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: GamePerformanceHud(stats: _live.stats),
          )
        : const SizedBox.shrink(),
  );

  Widget _videoArea(BuildContext context) {
    final visible = _toolbarVisible;
    final tiled = _tiled;
    return Stack(
      fit: StackFit.expand,
      children: [
        // No keyboard reaches the picture while the session waits for a restart.
        ExcludeFocus(
          excluding: _waitingRestart,
          child: widget.appView
              ? _appPicture(context)
              : _displayGone
              ? DisplayMessage(
                  key: const ValueKey('session-display-gone'),
                  icon: Icons.desktop_access_disabled_rounded,
                  text: context.l10n.sessionDisplayGone,
                  action: FilledButton(
                    onPressed: _closeTabAction(context),
                    child: Text(context.l10n.sessionDisplayGoneClose),
                  ),
                )
              : RemoteVideoView(
                  session: widget.session,
                  live: _live,
                  // The screen that matches the window has the window's shape. While
                  // the other computer catches up with a new one, what the picture
                  // has is stretched over the window, which is better than bars; and
                  // while the screen has no picture yet, the picture from before is
                  // kept in the shape it had.
                  scaleMode: (_match?.stretching ?? false)
                      ? VideoScaleMode.stretch
                      : (_match?.following ?? false)
                      ? VideoScaleMode.fit
                      : _view.scaleMode,
                  holdSize: _match?.holdSize,
                  heldPicture: _match?.blocksInput ?? false,
                  showRemoteCursor: _view.showRemoteCursor,
                  swapMouseButtons: _view.swapMouseButtons,
                  inputMethodMode: _view.inputMethodMode,
                  focusNode: _videoFocus,
                  inputBlock: _inputBlock,
                  inputWarning: () => _inputBlock.warns,
                  onBlockedInput: _onBlockedInput,
                  // The marks belong to one display.
                  annotation: tiled ? null : _annotation,
                  sharedInk: _sharedInk,
                  collaboration: _collab,
                  displayId: widget.displayId,
                  tiled: tiled,
                ),
        ),
        // A click outside a menu closes it, and is nothing else: it does not
        // reach the other computer, where it would press whatever is there.
        if (_menuOpen) const Positioned.fill(child: _MenuClickShield()),
        // The loading screen while there is no picture, and the "ended" card. A
        // session that closes because the other side took over has the notice
        // instead, and goes away by itself.
        ListenableBuilder(
          listenable: Listenable.merge([_live.state, _view, _switch, _load]),
          builder: (context, _) {
            if (_switch?.completed ?? false) return const SizedBox.shrink();
            if (_live.connected && (_displayGone || _load.displayFailed)) {
              return const SizedBox.shrink();
            }
            final hasPicture = _load.pictureReceived;
            return SessionStateOverlay(
              state: _live.state.value,
              peerName: nameOrId(widget.session.peerName, widget.session.peerId),
              hasPicture: hasPicture,
              loading: SessionLoadOptions(
                key: widget.loadingKey,
                reconnecting: _load.reconnecting,
                approvalSeen: _load.approvalSeen,
                onCancel: () => unawaited(_closeSession()),
              ),
              onCloseTab: _closeTabAction(context),
              onReconnect: _secondary ? null : () => unawaited(_reconnect(context)),
              restartRequested: _view.restartRequested,
            );
          },
        ),
        // The link is down: dim the picture and say that it recovers by itself.
        if (_health != null)
          ListenableBuilder(
            listenable: Listenable.merge([_health!.link, _live.state]),
            builder: (context, _) => _live.connected
                ? SessionLinkOverlay(
                    status: _health!.link.value,
                    peerName: nameOrId(widget.session.peerName, widget.session.peerId),
                    onCancel: () => unawaited(_closeSession()),
                  )
                : const SizedBox.shrink(),
          ),
        if (_waitingRestart && !_live.state.value.isClosed)
          SessionRestartOverlay(onCancel: () => unawaited(_closeSession())),
        // The screen of the other computer is being made, resized or put back
        // to match the window: the picture from before stays, darkened, under a
        // card that says what goes on. Nothing is sent to the other computer
        // through it.
        if (_match case final match? when !_secondary)
          Positioned.fill(
            child: MatchTransitionLayer(match: match, cancelFocus: _cancelFocus),
          ),
        // View only, privacy mode and recording badges; they make room for
        // the toolbar while it is shown.
        AnimatedPositioned(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          top: visible ? 64 : 12,
          left: 12,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The performance window of game mode, in the corner above the
              // badges; it takes no pointer events.
              if (!widget.appView) _gamePerformance(),
              SessionBadges(
                live: _live,
                assist: _assist,
                health: _health,
                elevation: _elevation,
                voice: _voice,
                // With several people the toolbar has the call, and the corner only
                // says it while the toolbar is tucked away. A call of two keeps both.
                voiceInToolbar: visible && (_collab?.multi ?? false),
              ),
            ],
          ),
        ),
        // Why a click or key did not reach the other computer.
        Positioned(
          left: 0,
          right: 0,
          bottom: 20,
          child: Center(
            child: AnimatedSwitcher(
              duration: KdTokens.medium,
              switchInCurve: KdTokens.curve,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.25),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: _hint == null || !_live.connected
                  ? const SizedBox.shrink(key: ValueKey('no-hint'))
                  : InputBlockedHint(
                      key: ValueKey('${_hint!.name}:${_inputBlock.issue?.name ?? ''}'),
                      reason: _hint!,
                      issue: _inputBlock.issue,
                      onEnableInput: _enableInput,
                    ),
            ),
          ),
        ),
        // Whose control it is, when a click went nowhere because of it.
        if (_collab case final collab?)
          Positioned(
            left: 0,
            right: 0,
            bottom: 20 + (_hint != null ? 56 : 0),
            child: Center(
              child: AnimatedSwitcher(
                duration: KdTokens.medium,
                switchInCurve: KdTokens.curve,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.25),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: collab.hint == null || !_live.connected
                    ? const SizedBox.shrink(key: ValueKey('no-collab-hint'))
                    : ControlBlockedHint(
                        key: ValueKey('collab-hint-${collab.hint!.key}'),
                        hint: collab.hint!,
                        onRequest: () => unawaited(_requestCollaborationControl()),
                        onTakeOver:
                            collab.hint!.locked && collab.state.canDisconnect(collab.hint!.operator)
                            ? () => unawaited(
                                confirmDisconnect(
                                  context,
                                  collab,
                                  collab.hint!.operator,
                                  takeOver: true,
                                ),
                              )
                            : null,
                      ),
              ),
            ),
          ),
        // Following the operator is paused, and following again would show the
        // viewer something else than they see: over the notices that come and go
        // at the bottom of the picture.
        if (_collab?.follow case final follow? when !_secondary)
          AnimatedPositioned(
            duration: KdTokens.medium,
            curve: KdTokens.curve,
            left: 0,
            right: 0,
            bottom: _followPillBottom,
            child: Center(
              child: AnimatedSwitcher(
                duration: KdTokens.medium,
                switchInCurve: KdTokens.curve,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.25),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: follow.offersResume && follow.operator != null && _live.connected
                    ? FollowPausedPill(
                        key: const ValueKey('follow-pill'),
                        operator: follow.operator!,
                        onResume: follow.resume,
                      )
                    : const SizedBox.shrink(key: ValueKey('no-follow-pill')),
              ),
            ),
          ),
        // What the other computer copied, as it lands on this one's clipboard.
        if (_clipboard case final clipboard?)
          Positioned(
            left: 12,
            right: 12,
            bottom: _hint != null || _collab?.hint != null || (_annotation?.active ?? false)
                ? 76
                : 20,
            child: Center(
              child: ListenableBuilder(
                listenable: clipboard,
                builder: (context, _) => AnimatedSwitcher(
                  duration: KdTokens.medium,
                  switchInCurve: KdTokens.curve,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.25),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: clipboard.notice == null || !_live.connected
                      ? const SizedBox.shrink(key: ValueKey('no-clipboard-note'))
                      : ClipboardReceivedNote(
                          key: const ValueKey('session-clipboard-note'),
                          notice: clipboard.notice!,
                        ),
                ),
              ),
            ),
          ),
        // The tools of annotation, while it is on.
        if (_annotation case final annotation?)
          Positioned(
            left: 12,
            right: 12,
            bottom: _view.statsOverlay ? 56 : 20,
            child: Center(
              child: ListenableBuilder(
                listenable: annotation,
                builder: (context, _) => AnimatedSwitcher(
                  duration: KdTokens.medium,
                  switchInCurve: KdTokens.curve,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.3),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: annotation.active && _live.connected
                      ? AnnotationBar(
                          key: const ValueKey('annotate-bar-shown'),
                          live: annotation,
                          scopeNode: _annotationScope,
                          onClose: _focusVideo,
                        )
                      : const SizedBox.shrink(key: ValueKey('no-annotate-bar')),
                ),
              ),
            ),
          ),
        // What the remote app has to say, in the corner where it hides the least of
        // it: the reminders of the other computer, the app's screen following a new
        // window size, and who came or went.
        if (widget.appView)
          Positioned(
            left: 16,
            right: 16,
            bottom: _hint != null ? 72 : 16,
            child: Align(
              alignment: Alignment.bottomRight,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (_collab case final collab?) CollaborationToasts(live: collab),
                  AppViewToasts(
                    notice: _app?.notice,
                    resizing: _app?.resizing ?? false,
                    onFullDesktop: () {
                      _app?.dismissNotice();
                      _showFullDesktop();
                    },
                    onDismiss: () {
                      _app?.dismissNotice();
                      _focusVideo();
                    },
                  ),
                ],
              ),
            ),
          ),
        // Which display is shown after switching.
        Positioned(
          // Below the toolbar and the statistics chip while they are shown, and
          // below the notices (administrator mode, swapping, a call) while they
          // are up.
          top: (visible ? 106 : 20) + _noticesHeight,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Center(
              child: AnimatedSwitcher(
                duration: KdTokens.medium,
                child: _displayNote == null
                    ? const SizedBox.shrink(key: ValueKey('no-display-note'))
                    : _FloatingNote(
                        key: const ValueKey('session-display-note'),
                        icon: Icons.desktop_windows_outlined,
                        text: _displayNote!,
                      ),
              ),
            ),
          ),
        ),
        // Somebody came or went, somebody did something to the whole computer.
        if (_collab case final collab? when !widget.appView)
          Positioned(
            top: (visible ? 106 : 20) + _noticesHeight + (_displayNote != null ? 44 : 0),
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(child: CollaborationToasts(live: collab)),
            ),
          ),
        // A chat message that came in while the panel was closed.
        Positioned(
          top: visible ? 64 : 12,
          right: 12,
          child: AnimatedSwitcher(
            duration: KdTokens.medium,
            child: _previewVisible && _chat.unread > 0 && !_view.chatOpen
                ? _ChatPreview(
                    key: const ValueKey('session-chat-preview'),
                    entry: _chat.latest,
                    grouped: _chat.grouped,
                    fallbackName: nameOrId(widget.session.peerName, widget.session.peerId),
                    onOpen: _openChatFromPreview,
                  )
                : const SizedBox.shrink(key: ValueKey('no-chat-preview')),
          ),
        ),
        // How a request for administrator permission, a swap of who controls
        // whom, a call or the arrival of a swap goes: under the toolbar, where
        // it also stays in sight while the toolbar is tucked away.
        Positioned(
          top: visible ? 98 : 16,
          left: 12,
          right: 12,
          child: Center(child: _notices(context)),
        ),
        if (_view.statsOverlay && _live.connected && !widget.appView)
          Positioned(
            left: 12,
            bottom: 12,
            child: SessionStatsOverlay(
              stats: _live.stats,
              sas: widget.session.sas,
            ),
          ),
        // Game mode: the suggestion to turn it on, how the locked mouse is let go,
        // and the tip on locking it. The toolbar layer comes after them, so that
        // it stays over them.
        if (!widget.appView) ...[
          if (!_secondary)
            Positioned(
              right: 16,
              bottom: _hint != null ? 88 : 16,
              child: GameModeSuggestion(
                session: widget.session,
                view: _view,
                active: _live.connected && TabScope.isActive(context),
                onDone: _focusVideo,
              ),
            ),
          Positioned(
            top: (visible ? 106 : 14) + _noticesHeight,
            left: 12,
            right: 12,
            child: IgnorePointer(
              child: Center(
                child: PointerLockNotice(
                  locked: widget.session.pointerLocked,
                  shortcut: widget.session.pointerLockShortcutLabel,
                  focused: _windowFocused,
                ),
              ),
            ),
          ),
          GameModeLockTip(session: widget.session, view: _view, focused: _windowFocused),
        ],
        widget.appView ? _appToolbarLayer() : _toolbarLayer(context, visible),
        // Which Windows session to look at, asked for before there is a picture.
        if (_windows case final windows? when windows.pickerShown)
          Positioned.fill(
            child: WindowsSessionPicker(
              live: windows,
              peerName: _peerName,
              onCancel: () => unawaited(_disconnect(context)),
            ),
          ),
      ],
    );
  }
}

/// Takes the pointer events that land on the picture while a menu is open, so
/// that the click that closes the menu does not also go to the other computer.
/// A click belongs to what is under the pointer when it goes down, so the picture
/// never sees the rest of it either, although the shield is gone by then.
class _MenuClickShield extends StatelessWidget {
  const _MenuClickShield();

  @override
  Widget build(BuildContext context) =>
      const Listener(key: ValueKey('menu-click-shield'), behavior: HitTestBehavior.opaque);
}

/// Says, for a few seconds, that this session was opened by swapping who
/// controls whom, so nobody wonders which side they are on now.
class _RoleNote extends StatelessWidget {
  const _RoleNote({super.key, required this.text, required this.onDismiss});

  final String text;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: SessionNoticeCard(
        tone: KdTone.success,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sync_alt_rounded, size: 18, color: t.success),
            const SizedBox(width: 10),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
            KdIconButton(
              key: const ValueKey('session-switch-arrival-dismiss'),
              icon: Icons.close_rounded,
              tooltip: l.actionClose,
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

/// Small pill over the picture with an icon and one line of text.
class _FloatingNote extends StatelessWidget {
  const _FloatingNote({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      liveRegion: true,
      label: text,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.outline),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: t.accent),
            const SizedBox(width: 8),
            Text(text, style: Theme.of(context).textTheme.labelLarge),
          ],
        ),
      ),
    );
  }
}

/// The newest unseen chat message, over the picture; a click opens the chat. It
/// says who wrote it, with their face and colour while several people are in the
/// chat. How many are waiting is on the chat button.
class _ChatPreview extends StatelessWidget {
  const _ChatPreview({
    super.key,
    required this.entry,
    required this.grouped,
    required this.fallbackName,
    required this.onOpen,
  });

  final ChatEntry? entry;

  /// Several people are in the chat, so the message says who wrote it.
  final bool grouped;

  /// Who the chat is with when the message does not say.
  final String fallbackName;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final sender = grouped ? entry?.sender : null;
    final name = sender == null ? fallbackName : participantName(l, sender);
    final body = entry?.text ?? '';
    final line = l.chatIncomingPreview(name, body);
    final style = sender == null ? null : ParticipantStyle.of(context, sender);
    return Semantics(
      button: true,
      liveRegion: true,
      label: '$line. ${l.chatIncomingOpen}',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.fromLTRB(10, 9, 14, 9),
            decoration: BoxDecoration(
              color: t.surfaceRaised.withValues(alpha: 0.97),
              borderRadius: BorderRadius.circular(KdTokens.rCard),
              border: Border.all(color: (style?.fill ?? t.accent).withValues(alpha: 0.55)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
                  blurRadius: 16,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (sender != null)
                  ParticipantAvatar(person: sender, size: 24, surface: t.surfaceRaised)
                else
                  Padding(
                    padding: const EdgeInsets.only(left: 2, top: 2),
                    child: Icon(Icons.chat_bubble_rounded, size: 16, color: t.accent),
                  ),
                const SizedBox(width: 8),
                Flexible(
                  child: sender == null
                      ? Text(
                          line,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyMedium,
                        )
                      : Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.labelMedium!.copyWith(
                                  color: t.textSecondary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                body,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyMedium,
                              ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
