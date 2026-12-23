import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../shell/mobile_prefs.dart';
import '../../shell/settings_controller.dart';
import '../../util/labels.dart';
import '../chat/chat_unread.dart';
import '../collab/session_collab.dart';
import '../collab/session_follow.dart';
import '../collab/session_ink.dart';
import '../remote_app/remote_app_controller.dart';
import '../workspace/workspace_controller.dart';
import 'remote_keys.dart';
import 'session_camera.dart';
import 'session_clipboard.dart';
import 'session_display_prefs.dart';
import 'session_elevation.dart';
import 'session_live.dart';
import 'session_voice.dart';
import 'session_windows.dart';
import 'touch_engine.dart';
import 'view_controller.dart';

/// Everything that belongs to one [RemoteSession] for as long as it is connected, whether or
/// not its page is on screen: its live values, the zoom of the picture, the touch engine and
/// the keys, the choices made in the toolbar and in the options.
///
/// The page [attach]es itself while it shows the session. Without a page the session is in the
/// background: nothing is held down, no picture and sound come in, the phone's clipboard is
/// not its business and its voice call has ended. Files that are on their way go on.
///
/// Listeners hear when the window workspace changes.
class OpenSession extends ChangeNotifier {
  /// [voice] and [camera] are the interfaces to use; the running client's when null.
  OpenSession(
    this.session, {
    this.request,
    VoiceClient? voice,
    CameraClient? camera,
    bool secondScreen = false,
  }) {
    live = SessionLive(session);
    elevation = ElevationLive.of(session);
    final cameras = camera ?? currentCameraClient();
    this.camera = cameras == null ? null : CameraLive(cameras.sessionCamera(session.sessionId));
    windows = WindowsSessionsLive.of(session);
    // The settings only give this session its starting display choices.
    final defaults = SettingsController.instance.value;
    view = RemoteViewController(
      initialScale: secondScreen ? DisplayScale.fit : defaults.defaultScale,
    );
    display = SessionDisplayPrefs(defaults);
    clip = session.clipboard.appManaged
        ? SessionClipboard(
            session.clipboard,
            peerId: session.peerId,
            prefs: _prefs,
            mayStart: () => live.connected && live.allowsClipboard,
            writeAllowed: () => live.connected && live.allows(SessionPermission.clipboardWrite),
            onNote: (note) => onClipboardNote?.call(note),
          )
        : null;
    keys = RemoteKeys(session, beforePaste: clip?.beforePaste);
    unread = ChatUnread.session(session);
    engine = TouchEngine(
      view: view,
      sink: SwappingMouseSink(SessionMouseSink(session), () => display.swapMouseButtons),
      mode: touchMode,
      speed: _prefs.pointerSpeed,
      naturalScroll: _prefs.naturalScroll,
      initialCursor: _remotePointer,
      onHaptic: _onHaptic,
    )..viewOnly = inputBlocked;
    final appView = secondScreen ? null : session.appViewAccess;
    apps = appView == null ? null : RemoteAppController(appView, peerId: session.peerId);
    collab = SessionCollab.of(session)
      ?..addListener(syncPointer)
      ..onBlocked = _onCollabBlocked;
    final voices = voice ?? currentVoiceClient();
    this.voice = voices == null
        ? null
        : VoiceLive(voices.sessionVoice(session.sessionId), collab: collab);
    follow = collab == null
        ? null
        : SessionFollow(
            collab: collab!,
            session: session,
            live: live,
            view: view,
            engine: engine,
            followsHere: () => !inWorkspace && !inApp,
          );
    ink = SessionInk.of(
      session,
      collab: collab,
      shownDisplay: () => live.currentDisplay?.id,
      canSee: () => !inWorkspace && !inApp,
    );
    syncPointer();

    _prefs.addListener(_onPrefs);
    live.grants?.addListener(_onGrantsChanged);
    live.assist?.addListener(_applyInputBlock);
    live.link?.addListener(_applyInputBlock);
    live.viewOnly.addListener(_applyInputBlock);
    live.cursor.addListener(_onRemoteCursor);
    live.activeDisplay.addListener(_onDisplayChanged);
    live.state.addListener(_onStateChanged);
    _bindWorkspace();
  }

  final RemoteSession session;

  /// How to connect to the same device again; null when there is no way to, as with a
  /// one-time link.
  final ConnectRequest? request;
  late final SessionLive live;

  /// The request for administrator permission; null when the session cannot have one.
  late final ElevationLive? elevation;

  /// The voice call of the session; null when there is no voice interface.
  late final VoiceLive? voice;

  /// The other computer's camera; null when there is no camera interface.
  late final CameraLive? camera;

  /// The Windows sessions of the other computer; null when the session has none.
  late final WindowsSessionsLive? windows;

  /// The other people on the computer; null when the session has no collaboration.
  /// It has nothing to show while this phone is the only controller.
  late final SessionCollab? collab;

  /// Whether the picture follows whoever operates; null together with [collab].
  late final SessionFollow? follow;

  /// What the others drew on the computer; null when the session has no shared whiteboard.
  late final SessionInk? ink;
  late final RemoteViewController view;
  late final SessionDisplayPrefs display;
  late final TouchEngine engine;
  late final RemoteKeys keys;

  /// The phone's own clipboard, where the app reads and writes it; null where the
  /// system takes care of it.
  late final SessionClipboard? clip;
  late final ChatUnread unread;

  /// One application in place of the desktop; null when the session cannot show any. It stays
  /// open while the session is in the background.
  late final RemoteAppController? apps;

  /// Whether its page starts with the list of applications; said each time the session is shown.
  bool appsWanted = false;

  /// The window workspace of the session; null when the other side offers none.
  WorkspaceController? workspace;
  SessionWorkspace? _boundWorkspace;
  int? _windowId;

  /// The keys panel is open, and the toolbar is folded away.
  bool keysOpen = false;
  bool collapsed = false;

  /// The note about the virtual display being unavailable was given already:
  /// once per session, also across a reconnect.
  bool fallbackNoted = false;

  /// What the page on screen does about these; nobody is told without one.
  void Function(ClipboardNote note)? onClipboardNote;
  VoidCallback? onTargetLost;

  Object? _page;
  bool _background = false;
  bool _closing = false;

  MobilePrefs get _prefs => MobilePrefs.instance;

  String get name => nameOrId(session.peerName, session.peerId);

  /// It was on screen before and is not now.
  bool get inBackground => _background;

  /// The connection is over; what is left is to say so.
  bool get ended => live.state.value.isClosed;

  /// The connection was lost and is being opened again by itself.
  bool get restoring => !ended && !live.connected && !live.assistState.waitingRestart;

  /// The phone is in the window workspace.
  bool get inWorkspace => workspace?.active ?? false;

  /// The session shows an application of the other computer, or is about to.
  bool get inApp => apps?.shown ?? false;

  /// The saved touch mode, except in the window workspace, which always uses
  /// the touchpad gestures.
  TouchMode get touchMode => inWorkspace ? TouchMode.touchpad : _prefs.touchMode;

  /// Where the other computer's pointer is, for the cursor of a new picture;
  /// null in a window (the position is that of the display) and before it said.
  Offset? get _remotePointer {
    if (inWorkspace) return null;
    final p = live.cursor.value.position;
    return p == Offset.zero ? null : p;
  }

  /// The other side allows no input, or is restarting. (A computer that says
  /// it cannot apply input does not count: touches are sent all the same, and
  /// the user is only told.)
  bool get hostBlocksInput => !live.allowsInput || live.assistState.waitingRestart;

  /// Nothing may be sent: view only was chosen here, the host blocks it, or
  /// nothing gets through right now.
  bool get inputBlocked => live.viewOnly.value || hostBlocksInput || live.linkDown;

  // The page ----------------------------------------------------------------

  /// [page] shows the session now. A page that comes back can be there before the old one has
  /// gone, so the latest one counts.
  void attach(Object page) {
    _page = page;
    if (!_background) return;
    _background = false;
    _tellBackground();
    clip?.active = true;
  }

  /// [page] has gone: the session goes on in the background unless another page took over.
  void detach(Object page) {
    if (_page != page) return;
    _page = null;
    onClipboardNote = null;
    onTargetLost = null;
    apps?.onNotice = null;
    if (_closing) return dispose();
    engine.cancelAll();
    keys.releaseAll();
    clip?.active = false;
    final voice = this.voice;
    if (voice != null && (voice.ringingOut || voice.talking)) {
      unawaited(voice.hangUp().catchError((Object _) {}));
    }
    _background = true;
    _tellBackground();
  }

  void _tellBackground() {
    if (ended) return;
    unawaited(
      session.setBackground(_background).catchError((Object error) {
        debugPrint('Could not move the remote session to or from the background: $error');
      }),
    );
  }

  /// Ends the session. What belongs to it goes together with its page.
  void close() {
    if (_closing) return;
    _closing = true;
    unawaited(
      session.close().catchError((Object error) {
        debugPrint('Could not close the remote session: $error');
      }),
    );
    if (_page == null) dispose();
  }

  // Live updates ------------------------------------------------------------

  void _onPrefs() {
    engine
      ..mode = touchMode
      ..speed = _prefs.pointerSpeed
      ..naturalScroll = _prefs.naturalScroll;
  }

  /// While somebody else holds the mouse the finger moves the phone's own pointer,
  /// which the others see; the other computer's cursor stays with its holder. Not
  /// in a window, where the other side's positions mean nothing, and not while
  /// nothing can be sent.
  void syncPointer() {
    engine.independentPointer = (collab?.pointsOnly ?? false) && !inputBlocked && !inWorkspace;
  }

  /// A click was held back: a light tap on the finger says so.
  void _onCollabBlocked() {
    if (_prefs.haptics) unawaited(HapticFeedback.lightImpact());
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

  void _applyInputBlock() {
    final blocked = inputBlocked;
    engine
      ..cancelAll()
      ..viewOnly = blocked;
    syncPointer();
    if (blocked) keys.releaseAll();
  }

  void _onGrantsChanged() {
    clip?.autoStart();
    _applyInputBlock();
  }

  /// The cursor is the phone's own. The other computer only tells where its
  /// pointer is when somebody else moved it (a dialog popped up, a person at
  /// that computer reached for the mouse), or while this phone can only watch.
  /// In a window the position is that of the display and means nothing.
  void _onRemoteCursor() {
    if (inWorkspace) return;
    final c = live.cursor.value;
    // A hidden pointer (it hides while somebody types) takes the cursor with it
    // until a finger moves it again.
    if (!c.visible) engine.remoteCursorHidden();
    final external = c.movedExternally || inputBlocked;
    // A report of the shape alone carries no position yet.
    if (c.position == Offset.zero && !external) return;
    engine.syncCursor(c.position, external: external);
  }

  void _onDisplayChanged() {
    engine
      ..cancelAll()
      ..resetCursor();
  }

  void _onStateChanged() {
    if (ended) {
      engine.cancelAll();
      clip?.end();
      return;
    }
    // A reconnect brings a new workspace: the old one is gone with its window.
    _bindWorkspace();
    if (live.connected) clip?.autoStart();
  }

  // Window workspace --------------------------------------------------------

  /// Follows the workspace the session offers now. After a reconnect it is a
  /// new one, and the window of the old one has been restored by the other side.
  void _bindWorkspace() {
    final offered = session.workspace;
    if (identical(offered, _boundWorkspace)) return;
    final wasIn = inWorkspace;
    workspace?.dispose();
    workspace = null;
    _boundWorkspace = offered;
    _windowId = null;
    if (offered != null) {
      workspace =
          WorkspaceController(
              workspace: offered,
              inputAllowed: () => live.allowsInput && !live.viewOnly.value,
              clipboardAllowed: () => live.allows(SessionPermission.clipboardWrite),
              permissions: Listenable.merge([?live.grants, live.viewOnly]),
            )
            ..onTargetLost = (() => onTargetLost?.call())
            ..addListener(_onWorkspaceChanged);
    }
    if (wasIn) applyWorkspaceMode();
  }

  /// The mode and the picture follow whether the phone is in the workspace.
  void applyWorkspaceMode() {
    engine
      ..mode = touchMode
      ..resetCursor(_remotePointer);
    syncPointer();
    view.reset();
  }

  void _onWorkspaceChanged() {
    final id = workspace?.target?.inputId;
    if (id != _windowId) {
      // Another window (or none): every touch and the zoom start afresh.
      _windowId = id;
      engine
        ..cancelAll()
        ..resetCursor();
      view.reset();
    }
    engine.mode = touchMode;
    syncPointer();
    notifyListeners();
  }

  @override
  void dispose() {
    ink?.dispose();
    follow?.dispose();
    collab
      ?..removeListener(syncPointer)
      ..dispose();
    _prefs.removeListener(_onPrefs);
    live.grants?.removeListener(_onGrantsChanged);
    live.assist?.removeListener(_applyInputBlock);
    live.link?.removeListener(_applyInputBlock);
    live.viewOnly.removeListener(_applyInputBlock);
    live.cursor.removeListener(_onRemoteCursor);
    live.activeDisplay.removeListener(_onDisplayChanged);
    live.state.removeListener(_onStateChanged);
    workspace?.dispose();
    apps?.dispose();
    display.dispose();
    engine.dispose();
    keys.dispose();
    clip?.dispose();
    unread.dispose();
    elevation?.dispose();
    voice?.dispose();
    camera?.dispose();
    windows?.dispose();
    live.dispose();
    view.dispose();
    super.dispose();
  }
}
