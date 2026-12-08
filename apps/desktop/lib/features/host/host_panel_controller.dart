import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../windowing/workspace.dart';
import '../voice/voice_live.dart';
import 'host_admin_mode.dart';
import 'host_annotation.dart';
import 'host_app_view.dart';
import 'host_camera.dart';
import 'host_collaboration.dart';
import 'host_live.dart';
import 'host_match_window.dart';
import 'host_panel_page.dart';
import 'host_permission_editor.dart';
import 'host_session_widgets.dart';
import 'host_virtual_display.dart';
import 'host_voice.dart';
import 'host_voice_group.dart';

/// What the expanded panel shows below the session details.
enum HostPanelTab { permissions, chat }

/// Keeps one small always-on-top window open while somebody controls this
/// computer: who it is, for how long, what they may do, and a way to change
/// that or to cut them off. The window opens without taking the keyboard, so
/// what the other person is typing is not interrupted. It comes in two sizes:
/// a slim bar (the default) and an expanded panel with the permission
/// switches. Closing the window only hides it for the rest of the session;
/// the banner in the main window offers to bring it back.
class HostPanelController extends ChangeNotifier {
  HostPanelController({
    required this.client,
    required this.workspace,
    required this.l10n,
    this.topLeftFor,
  }) : editor = HostPermissionEditor(client);

  /// The controller of the running application, for the banner's "show" button.
  static HostPanelController? current;

  static const double width = 420;
  static const double collapsedHeight = 60;

  /// Height of the expanded panel; it includes the line with the traffic of
  /// the session under the line about how it was allowed.
  static const double expandedHeight = 532;

  /// Extra height of the row that picks a session when several are running.
  static const double selectorHeight = 40;

  /// Extra height of the notice about a missing system permission.
  static const double permissionNoticeHeight = 76;

  /// Extra height of the note that greyed-out items are outside the approval.
  static const double outsideNoteHeight = 44;

  /// Extra height of the note that a window was resized for a phone, on the
  /// expanded panel and (one line) on the slim bar.
  static const double workspaceNoteHeight = 48;
  static const double workspaceBarExtra = 24;

  /// Extra height of the note that the controller works in administrator mode,
  /// on the expanded panel and (one line) on the slim bar.
  static const double adminNoteHeight = 96;
  static const double adminBarExtra = 32;

  /// Height of the note that somebody sees the camera, one for each session
  /// whose camera is on: on the expanded panel (with the gap above it) and, as
  /// one line, on the slim bar. It is loud and never folded away.
  static const double cameraNoteHeight = 112;
  static const double cameraNoteGap = KdTokens.s12;
  static const double cameraBarExtra = 32;

  /// Height of the note that a controller works on a virtual display, one for
  /// each session that has one: on the expanded panel (with the gap above it)
  /// and, as one line, on the slim bar. It never folds away.
  static const double virtualDisplayNoteHeight = 104;
  static const double virtualDisplayNoteGap = KdTokens.s12;
  static const double virtualDisplayBarExtra = 32;

  /// The same for each session whose controller has the screen match its
  /// window.
  static const double matchWindowNoteHeight = 104;
  static const double matchWindowNoteGap = KdTokens.s12;
  static const double matchWindowBarExtra = 32;

  /// The same for each session whose controller uses one app of this computer in
  /// a window of its own.
  static const double appViewNoteHeight = 104;
  static const double appViewNoteGap = KdTokens.s12;
  static const double appViewBarExtra = 32;

  /// Height of the note that somebody draws on this screen, on the expanded panel
  /// (with the gap above it) and, as one line, on the slim bar.
  static const double annotationNoteHeight = 132;
  static const double annotationNoteGap = KdTokens.s12;
  static const double annotationBarExtra = 34;

  /// Height of the line that says who of several controllers has the mouse and
  /// how many there are, on the expanded panel (with the gap above it) and on
  /// the slim bar.
  static const double collaborationNoteHeight = 64;
  static const double collaborationNoteGap = KdTokens.s12;
  static const double collaborationBarExtra = 48;

  /// Height of the box that tells about the call of a controller, while there is
  /// something to tell: ringing, calling, in progress, how it ended (up to three
  /// lines), or the question about the microphone (a few lines and two buttons).
  static const double voiceNoteBase = 56;
  static const double voiceNoteEnd = 76;
  static const double voiceNoteGuide = 160;

  /// Space the box takes beyond its own height: below the slim bar, and between
  /// the details and what follows on the expanded panel.
  static const double voiceBarGap = 8;
  static const double voiceNoteGap = KdTokens.s12;

  /// Height of the one line that tells the voice call of several controllers on
  /// the slim bar, with the gap below it, and of the same with the question about
  /// the microphone under it; on the expanded panel the box lists the people and
  /// takes [HostVoiceGroupZone.heightOf] with the gap above it.
  static const double voiceGroupBarExtra = HostVoiceGroupBar.height + 8;
  static const double voiceGroupBarGuidedExtra = HostVoiceGroupBar.guidedHeight + 8;
  static const double voiceGroupGap = KdTokens.s12;

  /// The height of the note for [live], in the state it is in.
  static double voiceNoteHeight(VoiceLive live) => live.guide != null
      ? voiceNoteGuide
      : live.end != null
      ? voiceNoteEnd
      : voiceNoteBase;

  final KubeDeskClient client;
  final Workspace workspace;
  final AppLocalizations Function() l10n;

  /// Where to put a new window (screen units); null picks the top-right
  /// corner of the screen.
  final Offset? Function(Size size)? topLeftFor;
  final HostPermissionEditor editor;

  /// Chat, unread counts and controller activity, shared with the home page.
  HostLive get live => HostLive.of(client);

  StreamSubscription<List<HostSessionInfo>>? _subscription;
  StreamSubscription<SystemPermissionStatus>? _permissionSubscription;
  StreamSubscription<ElevationState>? _elevationSubscription;
  double _voiceExtraApplied = 0;
  double _voiceGroupApplied = 0;
  int _camerasApplied = 0;
  bool _collaborationApplied = false;
  bool _administrator = false;
  SystemPermissionStatus _permissions = const SystemPermissionStatus(applicable: false);
  List<HostSessionInfo> _sessions = const [];
  bool _collapsed = true;
  HostPanelTab _tab = HostPanelTab.permissions;
  bool _dismissed = false;
  bool _opening = false;
  bool _closingByUs = false;
  int? _viewId;
  String? _selected;

  /// View id of the window, or null while there is none.
  int? get viewId => _viewId;

  List<HostSessionInfo> get sessions => _sessions;

  /// This computer runs in administrator mode, which the panel says and offers
  /// to end.
  bool get administrator => _administrator;

  /// The interface that ends administrator mode; null where there is none.
  WindowsElevationAccess? get elevation => hostElevationOf(client);

  /// The calls of the controllers; null where the client has no voice.
  HostVoice? get voice => HostVoice.of(client);

  /// The cameras of this computer that people see; null where the client has no
  /// camera.
  HostCamera? get camera => HostCamera.of(client);

  /// Who controls this computer from where; null where the client has none.
  HostCollaboration? get collaboration => HostCollaboration.of(client);

  /// The desktop with several controllers that the line about them tells; null
  /// while at most one controller is connected.
  HostCollaborationDesktop? get sharedDesktop => collaboration?.firstShared;

  /// The sessions whose camera is on: the panel tells about each of them, on
  /// the bar and on the expanded panel alike.
  List<HostSessionInfo> get cameraSessions => camera?.activeAmong(_sessions) ?? const [];

  /// The sessions whose controller works on a virtual display of this computer:
  /// the panel tells about each of them, on the bar and on the expanded panel
  /// alike.
  List<HostSessionInfo> get virtualDisplaySessions => virtualDisplaySessionsAmong(_sessions);

  /// The sessions whose controller has the screen of this computer match its
  /// window: told about on the bar and on the expanded panel alike, too.
  List<HostSessionInfo> get matchWindowSessions => matchWindowSessionsAmong(_sessions);

  /// The sessions whose controller uses one app of this computer in a window of
  /// its own: told about on the bar and on the expanded panel alike, too.
  List<HostSessionInfo> get appViewSessions => appViewSessionsAmong(_sessions);

  /// The whiteboard actions of this computer; null where there are none.
  HostAnnotationAccess? get annotation => client.hostAnnotation;

  /// The sessions whose controller has marks on this screen.
  List<HostSessionInfo> get annotatingSessions =>
      annotation == null ? const [] : annotatingAmong(_sessions);

  /// Which desktops tell their voice call in a box of its own, with the people
  /// in it, in place of the one-to-one notes.
  HostVoiceZones get voiceZones => HostVoiceZones.of(collaboration, voice);

  /// The desktop whose voice call the window lists; null while none has the box.
  HostCollaborationDesktop? get voiceDesktop => voiceZones.first;

  /// The voice box of the window: the desktop it lists, and the collaboration its
  /// buttons, including the one that joins this computer to the call, go
  /// through. Null while no desktop has the box.
  ({HostCollaboration collaboration, HostCollaborationDesktop desktop})? get voiceGroup {
    final collaboration = this.collaboration;
    final desktop = voiceDesktop;
    if (collaboration == null || desktop == null) return null;
    return (collaboration: collaboration, desktop: desktop);
  }

  /// The call of [info]'s controller, or null while it cannot be called from
  /// here (the other side or this session does not allow voice, or the voice box
  /// of its desktop has the button to join).
  VoiceLive? voiceOf(HostSessionInfo info) {
    final hub = voice;
    if (hub == null || !hub.callable(info) || voiceZones.covers(info.sessionId)) return null;
    return hub.liveOf(info.sessionId);
  }

  /// The call that the slim bar tells about: the first session whose call has
  /// something to show; null when none has.
  ({VoiceLive live, HostSessionInfo info})? get barVoice {
    final hub = voice;
    if (hub == null) return null;
    final zones = voiceZones;
    for (final s in _sessions) {
      final live = hub.liveOf(s.sessionId);
      if (zones.noteShown(live, s.sessionId)) return (live: live, info: s);
    }
    return null;
  }

  /// The call that the expanded panel tells about: that of the selected session.
  ({VoiceLive live, HostSessionInfo info})? get panelVoice {
    final hub = voice;
    final selected = selectedSession;
    if (hub == null || selected == null) return null;
    final live = hub.liveOf(selected.sessionId);
    return voiceZones.noteShown(live, selected.sessionId) ? (live: live, info: selected) : null;
  }

  double get _voiceExtra {
    final shown = _collapsed ? barVoice : panelVoice;
    if (shown == null) return 0;
    return voiceNoteHeight(shown.live) + (_collapsed ? voiceBarGap : voiceNoteGap);
  }

  /// What the voice box adds to the window: one line on the slim bar, the list of
  /// people on the expanded panel.
  double get _voiceGroupExtra {
    final desktop = voiceDesktop;
    if (desktop == null) return 0;
    final guided = collaboration?.guideOf(desktop.id) != null;
    if (_collapsed) return guided ? voiceGroupBarGuidedExtra : voiceGroupBarExtra;
    return voiceGroupGap +
        HostVoiceGroupZone.heightOf(desktop, maxRows: HostVoiceGroupZone.panelRows, guided: guided);
  }

  /// The slim bar is shown instead of the full panel.
  bool get collapsed => _collapsed;

  /// What the expanded panel shows below the session details.
  HostPanelTab get tab => _tab;

  /// The user closed the window while sessions were running.
  bool get dismissed => _dismissed;

  /// The session the expanded panel shows.
  HostSessionInfo? get selectedSession {
    for (final s in _sessions) {
      if (s.sessionId == _selected) return s;
    }
    return _sessions.isEmpty ? null : _sessions.first;
  }

  /// The operating-system permission that is missing and keeps the other side
  /// from seeing or using this computer; null when nothing is missing. Screen
  /// recording comes first: without it there is nothing to look at.
  SystemPermission? get missingPermission {
    if (_permissions.allGranted) return null;
    return _permissions.screenRecording
        ? SystemPermission.accessibility
        : SystemPermission.screenRecording;
  }

  Size get size => Size(
    width,
    _collapsed
        ? collapsedHeight +
              (barAdjustment != null ? workspaceBarExtra : 0) +
              (_administrator ? adminBarExtra : 0) +
              cameraSessions.length * cameraBarExtra +
              virtualDisplaySessions.length * virtualDisplayBarExtra +
              matchWindowSessions.length * matchWindowBarExtra +
              appViewSessions.length * appViewBarExtra +
              (annotatingSessions.isNotEmpty ? annotationBarExtra : 0) +
              (sharedDesktop != null ? collaborationBarExtra : 0) +
              _voiceGroupExtra +
              _voiceExtra
        : expandedHeight +
              (_administrator ? adminNoteHeight : 0) +
              cameraSessions.length * cameraNoteHeight +
              virtualDisplaySessions.length * virtualDisplayNoteHeight +
              matchWindowSessions.length * matchWindowNoteHeight +
              appViewSessions.length * appViewNoteHeight +
              (annotatingSessions.isNotEmpty ? annotationNoteHeight : 0) +
              (sharedDesktop != null ? collaborationNoteHeight : 0) +
              _voiceGroupExtra +
              _voiceExtra +
              (_sessions.length > 1 ? selectorHeight : 0) +
              (missingPermission != null ? permissionNoticeHeight : 0) +
              (_showsOutsideNote ? outsideNoteHeight : 0) +
              (selectedSession?.workspaceAdjustment != null ? workspaceNoteHeight : 0),
  );

  /// The window that a phone controller resized, as the slim bar tells it: of
  /// the first session that has one; null when no session did.
  HostWorkspaceAdjustment? get barAdjustment {
    for (final s in _sessions) {
      if (s.workspaceAdjustment != null) return s.workspaceAdjustment;
    }
    return null;
  }

  /// The note about greyed-out items sits under the permission switches, so it
  /// is there while those show for a session that has some.
  bool get _showsOutsideNote {
    final selected = selectedSession;
    return !_collapsed &&
        _tab == HostPanelTab.permissions &&
        selected != null &&
        hostHasUnapprovedPermissions(selected);
  }

  /// Whether the chat with controllers is available at all.
  bool get chatSupported => live.chatSupported;

  void start() {
    HostLive.of(client);
    current = this;
    _subscription ??= client.hostSessions.listen(_onSessions);
    _permissionSubscription ??= client.systemPermissions.listen(_onPermissions);
    unawaited(client.checkSystemPermissions().then(_onPermissions, onError: (Object _) {}));
    if (elevation case final access?) {
      _administrator = access.hostElevationState.administrator;
      _elevationSubscription ??= access.hostElevationChanges.listen(_onElevation);
    }
    voice?.addListener(_onVoice);
    camera?.addListener(_onCamera);
    collaboration?.addListener(_onCollaboration);
    _onSessions(client.currentHostSessions);
  }

  /// The window is not the size the panel asks for now.
  bool get _sizeStale =>
      (sharedDesktop != null) != _collaborationApplied ||
      _voiceExtra != _voiceExtraApplied ||
      _voiceGroupExtra != _voiceGroupApplied;

  /// People joined or left, or control changed hands, or somebody joined the voice
  /// call: the line about them comes and goes with the second controller, the
  /// voice box with the call and the people in it, and the window grows with them.
  void _onCollaboration() {
    if (_sizeStale) _fit();
    notifyListeners();
  }

  /// A camera turned on or off: the window grows or shrinks with the notes, and
  /// comes back if it was closed, because the notice that the camera is on must
  /// be where the person here can see it.
  void _onCamera() {
    final count = cameraSessions.length;
    if (count != _camerasApplied) _fit();
    if (_dismissed && count > 0 && _sessions.isNotEmpty) unawaited(show());
    notifyListeners();
  }

  /// A call changed: the window grows or shrinks with what it tells, and comes
  /// back if it was closed while a call needs its buttons.
  void _onVoice() {
    if (_sizeStale) _fit();
    final live = _sessions.isEmpty ? null : voice?.firstBusy(_sessions);
    if (_dismissed && live != null && (live.ringingIn || live.talking)) unawaited(show());
    notifyListeners();
  }

  void _onElevation(ElevationState state) {
    if (_administrator == state.administrator) return;
    final before = size;
    _administrator = state.administrator;
    notifyListeners();
    if (before != size) _fit();
  }

  /// Opens the system settings page for the permission that is missing.
  Future<void> openMissingPermissionSettings() async {
    final missing = missingPermission;
    if (missing != null) await client.openSystemSettings(missing);
  }

  void _onPermissions(SystemPermissionStatus status) {
    final before = missingPermission;
    _permissions = status;
    if (before != missingPermission) _fit();
    notifyListeners();
  }

  void select(String sessionId) {
    if (_selected == sessionId) return;
    final before = size;
    _selected = sessionId;
    notifyListeners();
    if (before != size) _fit();
  }

  void toggleCollapsed() {
    _collapsed = !_collapsed;
    notifyListeners();
    _fit();
  }

  void setTab(HostPanelTab tab) {
    if (_tab == tab) return;
    final before = size;
    _tab = tab;
    notifyListeners();
    if (before != size) _fit();
  }

  /// Opens the expanded panel on the chat. With [sessionId] that controller is
  /// the one selected, as the permissions tab will show it.
  void openChat([String? sessionId]) {
    final id = sessionId ?? selectedSession?.sessionId;
    if (id == null) return;
    _selected = id;
    _tab = HostPanelTab.chat;
    _collapsed = false;
    notifyListeners();
    _fit();
  }

  /// Brings the window back after it was closed.
  Future<void> show() async {
    _dismissed = false;
    notifyListeners();
    if (_sessions.isEmpty) return;
    final id = _viewId;
    if (id != null) {
      await workspace.host.focusWindow(id);
    } else {
      await _open();
    }
  }

  void _onSessions(List<HostSessionInfo> sessions) {
    final multiBefore = _sessions.length > 1;
    final sizeBefore = size;
    final virtualBefore =
        virtualDisplaySessions.length + matchWindowSessions.length + appViewSessions.length;
    _sessions = sessions;
    // The notice that a virtual display is in use must be where the person here
    // can see it, so the window comes back if it was closed.
    if (_dismissed &&
        sessions.isNotEmpty &&
        virtualDisplaySessions.length + matchWindowSessions.length + appViewSessions.length >
            virtualBefore) {
      unawaited(show());
    }
    if (sessions.isEmpty) {
      _dismissed = false;
      _selected = null;
      _closeWindow();
    } else {
      if (!sessions.any((s) => s.sessionId == _selected)) _selected = sessions.first.sessionId;
      if (_viewId == null) {
        if (!_dismissed) unawaited(_open());
      } else if (multiBefore != sessions.length > 1 || sizeBefore != size) {
        _fit();
      }
    }
    notifyListeners();
  }

  Future<void> _open() async {
    if (_opening || _viewId != null) return;
    _opening = true;
    try {
      final target = size;
      _voiceExtraApplied = _voiceExtra;
      _voiceGroupApplied = _voiceGroupExtra;
      _camerasApplied = cameraSessions.length;
      _collaborationApplied = sharedDesktop != null;
      final id = await workspace.openAuxWindow(
        title: l10n().hostPanelWindowTitle,
        size: target,
        alwaysOnTop: true,
        minimizable: true,
        activate: false,
        topLeft: _placement(target),
        builder: (_) => HostPanelPage(controller: this),
        onClosed: _onWindowClosed,
      );
      _viewId = id;
      // The same content size on every platform, whatever the frame adds.
      await workspace.host.setContentSize(id, size);
    } on Object catch (error) {
      // No window can be shown here; the banner in the main window still
      // tells that somebody is in control.
      debugPrint('The control window could not be opened: $error');
    } finally {
      _opening = false;
    }
    // The sessions may have ended while the window was being created.
    if (_sessions.isEmpty) _closeWindow();
  }

  void _onWindowClosed() {
    _viewId = null;
    if (!_closingByUs && _sessions.isNotEmpty) _dismissed = true;
    notifyListeners();
  }

  void _closeWindow() {
    final id = _viewId;
    if (id == null) return;
    _closingByUs = true;
    workspace.closeAuxWindow(id);
    _closingByUs = false;
    _viewId = null;
  }

  void _fit() {
    _voiceExtraApplied = _voiceExtra;
    _voiceGroupApplied = _voiceGroupExtra;
    _camerasApplied = cameraSessions.length;
    _collaborationApplied = sharedDesktop != null;
    final id = _viewId;
    if (id != null) unawaited(workspace.host.setContentSize(id, size));
  }

  Offset? _placement(Size logical) {
    if (topLeftFor != null) return topLeftFor!(logical);
    try {
      return _cornerFor(logical);
    } on Object {
      // Without display metrics the window is simply centred.
      return null;
    }
  }

  /// Top-right corner of the (first) display, in screen units (points on
  /// macOS, physical pixels on Windows).
  Offset? _cornerFor(Size logical) {
    final displays = ui.PlatformDispatcher.instance.displays;
    if (displays.isEmpty) return null;
    final display = displays.first;
    final ratio = display.devicePixelRatio;
    if (ratio <= 0 || display.size.isEmpty) return null;
    final windows = workspace.capabilities.isWindows;
    final unit = windows ? ratio : 1.0;
    final screenWidth = windows ? display.size.width : display.size.width / ratio;
    // The title bar and frame of the window sit outside its content.
    const margin = 24.0;
    const top = 56.0;
    return Offset(screenWidth - (logical.width + margin) * unit, top * unit);
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    unawaited(_permissionSubscription?.cancel());
    unawaited(_elevationSubscription?.cancel());
    voice?.removeListener(_onVoice);
    camera?.removeListener(_onCamera);
    collaboration?.removeListener(_onCollaboration);
    _subscription = null;
    _permissionSubscription = null;
    _elevationSubscription = null;
    _sessions = const [];
    _closeWindow();
    editor.dispose();
    if (identical(current, this)) current = null;
    super.dispose();
  }
}
