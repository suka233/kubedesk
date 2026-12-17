import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart' show secondScreenMetrics;

import '../../l10n/l10n.dart';
import '../../shell/kd_app.dart';
import '../../shell/settings_controller.dart';
import '../../windowing/window_host.dart';
import '../../windowing/workspace.dart';
import '../nearby/cast_hub.dart';
import '../nearby/cast_sender_panel.dart';
import '../nearby/kvm/kvm_hub.dart';
import '../nearby/kvm/kvm_indicator.dart';
import '../nearby/kvm/kvm_invite_page.dart';
import '../session/session_view_state.dart';
import 'agent_confirmation_page.dart';
import 'camera_request_page.dart';
import 'cast_offer_page.dart';
import 'control_switch_request_page.dart';
import 'elevation_request_page.dart';
import 'host_admin_mode.dart';
import 'host_camera.dart';
import 'host_end_notices.dart';
import 'host_panel_controller.dart';
import 'host_rejection_notices.dart';
import 'host_session_widgets.dart';
import 'host_voice.dart';
import 'incoming_call_page.dart';
import 'incoming_request_page.dart';

/// Listens for connection requests, agent confirmations, requests for
/// administrator access, requests to swap who controls whom, requests to look at
/// the camera and incoming voice calls, and shows each one in its own small
/// top-most window. A question
/// nobody answers (window closed, timer expired) is refused. A confirmation the
/// core resolved by itself (timeout, session ended, agent access switched off,
/// the controller took the request back) has its window closed without an
/// answer.
///
/// An agreed swap does not end with its window: the new session the core hands
/// over opens as a tab of the main window, with nothing connected again.
///
/// While somebody controls this computer it also keeps the small control
/// window open (see [HostPanelController]); [sessionPanel] turns that off.
class HostCoordinator {
  HostCoordinator({
    required this.client,
    required this.workspace,
    this.casts,
    this.kvm,
    this.secondScreens,
    this.windowSize = const Size(440, 660),
    this.elevationWindowSize = const Size(440, 640),
    this.controlSwitchWindowSize = const Size(440, 640),
    this.castOfferWindowSize = const Size(440, 620),
    this.callWindowSize = const Size(420, 380),
    this.cameraWindowSize = const Size(440, 640),
    this.sessionPanel = true,
  });

  final KubeDeskClient client;
  final Workspace workspace;
  final CastApi? casts;
  final KvmApi? kvm;
  final SecondScreenApi? secondScreens;
  final Size windowSize;

  /// Height added to the confirmation window for the scam warning.
  static const double scamWarningExtraHeight = 170;

  /// Size of the window that asks about administrator access.
  final Size elevationWindowSize;

  /// Size of the window that asks about swapping who controls whom.
  final Size controlSwitchWindowSize;

  /// Size of the window that asks about a device that wants to cast, and the height added
  /// for the note about a device never seen before and for the note that allowing ends the cast
  /// that shows now.
  final Size castOfferWindowSize;
  static const double castOfferFirstContactExtraHeight = 76;
  static const double castOfferReplacesExtraHeight = 76;

  /// Size of the window that rings for a voice call.
  final Size callWindowSize;

  /// Size of the window that asks about looking at the camera.
  final Size cameraWindowSize;
  final bool sessionPanel;

  /// The window that shows who controls this computer; null until [start] or
  /// when [sessionPanel] is off.
  HostPanelController? panel;

  /// The small window that says this computer casts, while it does; null until [start], when
  /// [sessionPanel] is off or where there is no casting.
  CastSenderPanel? castPanel;

  /// The small window that says where the keyboard and mouse are, while input is shared; null
  /// until [start], when [sessionPanel] is off or where there is no sharing.
  KvmIndicator? kvmIndicator;

  /// Size of the window that asks about an invitation to share keyboard and mouse.
  static const Size kvmInviteWindowSize = Size(440, 640);

  StreamSubscription<IncomingRequest>? _subscription;
  StreamSubscription<IncomingCast?>? _castSubscription;
  StreamSubscription<List<SecondScreenSession>>? _secondScreenSubscription;
  final _secondScreenViews = <String, Future<_SecondScreenView?>>{};
  String? _castTab;
  WindowState? _castWindow;

  StreamSubscription<AgentConfirmation>? _agentSubscription;
  StreamSubscription<String>? _agentClosedSubscription;
  StreamSubscription<ElevationState>? _elevationSubscription;
  StreamSubscription<IncomingVoiceCall>? _callSubscription;
  StreamSubscription<ControlSwitchEvent>? _switchSubscription;
  StreamSubscription<IncomingCameraRequest>? _cameraSubscription;

  /// Requests to look at the camera that have a window, by session id and
  /// request id.
  final Map<(String, int), _CameraWindow> _cameraWindows = {};

  /// Calls that ring, by session id: the window, and whether it is settled.
  final Map<String, _PendingWindow> _callWindows = {};

  /// Requests to swap that have a window, by session id and request id.
  final Map<(String, int), _SwitchWindow> _switchWindows = {};

  /// Agent confirmations that have a window (or are about to), by id.
  final Map<String, _PendingWindow> _agentWindows = {};

  /// Requests for administrator access that have a window (or are about to),
  /// by request id.
  final Map<String, _PendingWindow> _elevationWindows = {};

  /// Open windows by the question they show: an [IncomingRequest], the id of an
  /// [AgentConfirmation], or `elevation:` and the id of an [ElevationRequest].
  final Map<Object, int> _windows = {};

  /// View ids of the windows currently asking the user.
  Iterable<int> get openWindows => _windows.values;

  void start() {
    // Quitting disconnects whoever controls this computer: the quit dialog asks.
    workspace.hostSessionCount = () => client.currentHostSessions.length;
    // Learns who is connected before anybody can leave, so an ending has a name.
    if (client.hostPanel != null) {
      HostEndNotices.of(client);
      HostRejectionNotices.of(client);
    }
    if (sessionPanel && panel == null) {
      panel = HostPanelController(client: client, workspace: workspace, l10n: () => _l10n)..start();
    }
    if (sessionPanel && castPanel == null && casts != null) {
      castPanel = CastSenderPanel(
        hub: CastHub.of(casts!),
        workspace: workspace,
        l10n: () => _l10n,
      )..start();
    }
    _subscription ??= client.incomingRequests.listen((r) => unawaited(_show(r)));
    if (sessionPanel && kvmIndicator == null && kvm != null) {
      kvmIndicator = KvmIndicator(
        hub: KvmHub.of(kvm!),
        workspace: workspace,
        l10n: () => _l10n,
      )..start();
    }
    _castSubscription ??= casts?.receiverState
        .map((state) => state.current)
        .distinct((previous, next) => previous?.sessionId == next?.sessionId)
        .listen((incoming) => unawaited(_showCast(incoming)));

    _secondScreenSubscription ??= secondScreens?.sessions.listen(_showSecondScreens);

    final c = client;
    if (c is HostAgentAccess) {
      _agentSubscription ??= (c as HostAgentAccess).agentConfirmations.listen(
        (a) => unawaited(_showAgent(a)),
      );
      _agentClosedSubscription ??= (c as HostAgentAccess).agentConfirmationsClosed.listen(
        _closeAgentWindow,
      );
    }
    if (hostElevationOf(c) case final elevation?) {
      _elevationSubscription ??= elevation.hostElevationChanges.listen(_onElevation);
      _onElevation(elevation.hostElevationState);
    }
    if (HostVoice.of(c) case final voice?) {
      _callSubscription ??= voice.voice.incomingVoiceCalls
          .where((call) => call.hosted)
          .listen((call) => unawaited(_showCall(call)));
    }
    if (c.controlSwitch case final access?) {
      _switchSubscription ??= access.controlSwitchEvents.listen(_onSwitch);
    }
    if (c.camera case final access?) {
      // The hub follows every session's camera from now on, so the control
      // window and the card know when one turns on.
      HostCamera.of(c);
      _cameraSubscription ??= access.incomingCameraRequests.listen(
        (r) => unawaited(_showCamera(r)),
      );
    }
  }

  Future<void> dispose() async {
    // Every subscription is cancelled at once; waiting for one must not delay
    // the others.
    final subscriptions = [
      _subscription,
      _castSubscription,
      _secondScreenSubscription,
      _agentSubscription,
      _agentClosedSubscription,
      _elevationSubscription,
      _callSubscription,
      _switchSubscription,
      _cameraSubscription,
    ];
    _cameraSubscription = null;
    for (final window in _cameraWindows.values) {
      unawaited(window.watch?.cancel());
    }
    _cameraWindows.clear();
    _subscription = null;
    _castSubscription = null;
    _secondScreenSubscription = null;
    _showSecondScreens(const []);
    _agentSubscription = null;
    _agentClosedSubscription = null;
    _elevationSubscription = null;
    _callSubscription = null;
    _switchSubscription = null;
    panel?.dispose();
    panel = null;
    castPanel?.dispose();
    castPanel = null;
    kvmIndicator?.dispose();
    kvmIndicator = null;
    await Future.wait([for (final subscription in subscriptions) ?subscription?.cancel()]);
  }

  /// The core resolved confirmation [id] without us: close its window and do
  /// not answer, there is nothing left to answer.
  void _closeAgentWindow(String id) {
    final window = _agentWindows.remove(id);
    if (window == null) return;
    window.decided = true;
    final viewId = window.viewId;
    if (viewId != null) workspace.closeAuxWindow(viewId);
  }

  /// The host's administrator-mode state changed: a request that waits for the
  /// person here gets its window; one that is not waiting any more (answered,
  /// withdrawn, timed out) loses it, without an answer.
  void _onElevation(ElevationState state) {
    final waiting = state.phase == ElevationPhase.waitingApproval ? state.request : null;
    for (final id in _elevationWindows.keys.toList()) {
      if (id != waiting?.id) _closeElevationWindow(id);
    }
    if (waiting != null && !_elevationWindows.containsKey(waiting.id)) {
      unawaited(_showElevation(waiting));
    }
  }

  void _closeElevationWindow(String id) {
    final window = _elevationWindows.remove(id);
    if (window == null) return;
    window.decided = true;
    final viewId = window.viewId;
    if (viewId != null) workspace.closeAuxWindow(viewId);
  }

  Future<void> _showElevation(ElevationRequest request) async {
    final access = hostElevationOf(client)!;
    final window = _PendingWindow();
    _elevationWindows[request.id] = window;
    final key = 'elevation:${request.id}';

    /// The first answer goes to the core; a late one (the request lapsed or was
    /// taken back) is dropped without a word.
    Future<void> answer(bool allow) async {
      if (window.decided) return;
      window.decided = true;
      try {
        await access.answerElevation(request.id, allow: allow);
      } on KdError {
        // Nothing left to decide: the window just closes.
      }
    }

    int? viewId;
    try {
      viewId = await workspace.openAuxWindow(
        title: _l10n.hostElevateWindowTitle,
        size: elevationWindowSize,
        alwaysOnTop: true,
        builder: (context) => ElevationRequestPage(
          request: request,
          onAnswer: answer,
          onClose: () {
            final id = window.viewId;
            if (id != null) workspace.closeAuxWindow(id);
          },
        ),
        onClosed: () {
          _windows.remove(key);
          _elevationWindows.remove(request.id);
          if (!window.decided) unawaited(answer(false));
        },
      );
    } on Object {
      _elevationWindows.remove(request.id);
      unawaited(answer(false));
      return;
    }
    window.viewId = viewId;
    _windows[key] = viewId;
    // The request may have been settled while the window was being created.
    if (window.decided && !_elevationWindows.containsKey(request.id)) {
      workspace.closeAuxWindow(viewId);
      return;
    }
    unawaited(workspace.host.focusWindow(viewId));
  }

  // Voice calls -----------------------------------------------------------------

  void _closeCallWindow(String sessionId) {
    final window = _callWindows.remove(sessionId);
    if (window == null) return;
    window.decided = true;
    final viewId = window.viewId;
    if (viewId != null) workspace.closeAuxWindow(viewId);
  }

  /// A controller calls: a small window rings until the call is answered,
  /// declined, over, or gone unanswered. Closing it declines the call.
  Future<void> _showCall(IncomingVoiceCall call) async {
    final live = HostVoice.of(client)?.liveOf(call.sessionId);
    if (live == null || !live.ringingIn) return;
    // A newer call replaces the window of an older one.
    _closeCallWindow(call.sessionId);
    HostSessionInfo? caller;
    for (final s in client.currentHostSessions) {
      if (s.sessionId == call.sessionId) caller = s;
    }
    final l = _l10n;
    final window = _PendingWindow();
    _callWindows[call.sessionId] = window;
    final key = 'call:${call.sessionId}';
    int? viewId;
    try {
      viewId = await workspace.openAuxWindow(
        title: l.voiceIncomingWindowTitle,
        size: callWindowSize,
        alwaysOnTop: true,
        builder: (context) => IncomingCallPage(
          live: live,
          callerName: caller == null ? '' : hostControllerName(l, caller),
          callerId: caller?.controllerId ?? '',
          onClose: () {
            window.decided = true;
            final id = window.viewId;
            if (id != null) workspace.closeAuxWindow(id);
          },
        ),
        // Closed with the window's own button: the call is declined.
        onClosed: () {
          _windows.remove(key);
          if (identical(_callWindows[call.sessionId], window)) _callWindows.remove(call.sessionId);
          if (!window.decided && live.ringingIn) unawaited(live.reject().catchError((Object _) {}));
        },
      );
    } on Object {
      // No window could be opened, so nobody can answer here: the control
      // window still offers the call.
      _callWindows.remove(call.sessionId);
      return;
    }
    window.viewId = viewId;
    _windows[key] = viewId;
    // The call may have been settled while the window was being created.
    if (window.decided || !live.ringingIn) {
      workspace.closeAuxWindow(viewId);
      return;
    }
    unawaited(workspace.host.focusWindow(viewId));
  }

  // Swapping who controls whom --------------------------------------------------

  void _onSwitch(ControlSwitchEvent event) {
    final key = (event.sessionId, event.requestId);
    switch (event.phase) {
      case ControlSwitchPhase.incoming:
        unawaited(_showSwitch(event));
      case ControlSwitchPhase.connecting:
        _switchWindows[key]?.prompt.connecting();
      case ControlSwitchPhase.failed:
        final window = _switchWindows[key];
        if (window == null) return;
        if (window.prompt.stage == ControlSwitchStage.asking) {
          // It lapsed, or the controller took it back, before anyone answered.
          _closeSwitchWindow(key);
        } else {
          window.prompt.failed(event.reason);
        }
      case ControlSwitchPhase.completed:
        final session = event.newSession;
        if (session == null) return;
        // The old connection ends because of this: say nothing about it.
        HostEndNotices.of(client).markSwapped(event.sessionId);
        SessionViewState.of(session).swapNotePending = true;
        workspace.openSession(session);
        _closeSwitchWindow(key);
      case ControlSwitchPhase.requested:
        break;
    }
  }

  void _closeSwitchWindow((String, int) key) {
    final window = _switchWindows.remove(key);
    if (window == null) return;
    window.closing = true;
    final viewId = window.viewId;
    if (viewId != null) workspace.closeAuxWindow(viewId);
  }

  Future<void> _showSwitch(ControlSwitchEvent event) async {
    final access = client.controlSwitch;
    if (access == null) return;
    final key = (event.sessionId, event.requestId);
    final prompt = ControlSwitchPrompt(event);
    final window = _SwitchWindow(prompt);
    _switchWindows[key] = window;
    final windowKey = 'switch:${event.sessionId}:${event.requestId}';

    /// The first answer goes to the core; one that comes too late (the request
    /// lapsed) is dropped, and the window says what happened.
    Future<void> answer(bool allow) =>
        access.answerControlSwitch(event.sessionId, event.requestId, allow: allow);

    int? viewId;
    try {
      viewId = await workspace.openAuxWindow(
        title: _l10n.controlSwitchWindowTitle,
        size: controlSwitchWindowSize,
        alwaysOnTop: true,
        builder: (context) => ControlSwitchRequestPage(
          prompt: prompt,
          onAnswer: answer,
          onClose: () {
            final id = window.viewId;
            if (id != null) workspace.closeAuxWindow(id);
          },
        ),
        // Closed with the window's own button before answering: a refusal.
        onClosed: () {
          _windows.remove(windowKey);
          _switchWindows.remove(key);
          if (!window.closing && prompt.stage == ControlSwitchStage.asking) {
            unawaited(answer(false).catchError((Object _) {}));
          }
        },
      );
    } on Object {
      _switchWindows.remove(key);
      unawaited(answer(false).catchError((Object _) {}));
      return;
    }
    window.viewId = viewId;
    _windows[windowKey] = viewId;
    // The request may have been settled while the window was being created.
    if (window.closing || !_switchWindows.containsKey(key)) {
      workspace.closeAuxWindow(viewId);
      return;
    }
    unawaited(workspace.host.focusWindow(viewId));
  }

  // Looking at the camera ---------------------------------------------------------

  void _closeCameraWindow((String, int) key) {
    final window = _cameraWindows.remove(key);
    if (window == null) return;
    window.closing = true;
    unawaited(window.watch?.cancel());
    final viewId = window.viewId;
    if (viewId != null) workspace.closeAuxWindow(viewId);
  }

  /// The camera of the session this request belongs to changed: the window
  /// follows it. The camera being on ends the question (the control window
  /// shows it from then on); a question that lapsed or was taken back loses its
  /// window without an answer; a camera that could not be opened says why.
  void _onCameraState((String, int) key, CameraViewState? state) {
    final window = _cameraWindows[key];
    if (window == null) return;
    final prompt = window.prompt;
    final mine = state != null && state.id == key.$2;
    if (!mine) {
      _closeCameraWindow(key);
      return;
    }
    switch (state.phase) {
      case CameraPhase.viewing:
        _closeCameraWindow(key);
      case CameraPhase.starting:
        prompt.starting();
      case CameraPhase.idle:
        final reason = state.failure;
        if (prompt.stage == CameraPromptStage.starting &&
            reason != null &&
            reason != CameraFailure.revoked) {
          prompt.failed(reason);
        } else if (prompt.stage != CameraPromptStage.failed) {
          _closeCameraWindow(key);
        }
      case CameraPhase.requesting || CameraPhase.awaitingConsent:
        break;
    }
  }

  Future<void> _showCamera(IncomingCameraRequest request) async {
    final access = client.camera;
    if (access == null) return;
    final session = access.sessionCamera(request.sessionId, hosted: true);
    final key = (request.sessionId, request.requestId);
    HostSessionInfo? controller;
    for (final s in client.currentHostSessions) {
      if (s.sessionId == request.sessionId) controller = s;
    }
    final prompt = CameraPrompt(
      request: request,
      controllerName: controller?.controllerName ?? '',
      controllerId: controller?.controllerId ?? '',
    );
    final window = _CameraWindow(prompt);
    _cameraWindows[key] = window;
    window.watch = session.changes.listen((state) => _onCameraState(key, state));
    final windowKey = 'camera:${request.sessionId}:${request.requestId}';

    Future<void> answer(bool allow) => session.answer(request.requestId, allow: allow);

    int? viewId;
    try {
      viewId = await workspace.openAuxWindow(
        title: _l10n.hostCameraWindowTitle,
        size: cameraWindowSize,
        alwaysOnTop: true,
        builder: (context) => CameraRequestPage(
          prompt: prompt,
          onAnswer: answer,
          onClose: () {
            final id = window.viewId;
            if (id != null) workspace.closeAuxWindow(id);
          },
        ),
        // Closed with the window's own button before answering: a refusal.
        onClosed: () {
          _windows.remove(windowKey);
          if (identical(_cameraWindows[key], window)) {
            _cameraWindows.remove(key);
            unawaited(window.watch?.cancel());
          }
          if (!window.closing && prompt.stage == CameraPromptStage.asking) {
            unawaited(answer(false).catchError((Object _) {}));
          }
        },
      );
    } on Object {
      _cameraWindows.remove(key);
      unawaited(window.watch?.cancel());
      unawaited(answer(false).catchError((Object _) {}));
      return;
    }
    window.viewId = viewId;
    _windows[windowKey] = viewId;
    // The request may have been settled while the window was being created.
    if (window.closing || !_cameraWindows.containsKey(key)) {
      workspace.closeAuxWindow(viewId);
      return;
    }
    unawaited(workspace.host.focusWindow(viewId));
  }

  AppLocalizations get _l10n {
    final language = SettingsController.instance.value.language;
    final locale = KdApp.localeFor(language) ?? ui.PlatformDispatcher.instance.locale;
    return lookupAppLocalizations(Locale(locale.languageCode == 'zh' ? 'zh' : 'en'));
  }

  void _showSecondScreens(List<SecondScreenSession> sessions) {
    final viewing = {
      for (final screen in sessions)
        if (screen.session != null && !screen.session!.currentState.isClosed) screen.id: screen,
    };
    for (final id in _secondScreenViews.keys.toList()) {
      if (!viewing.containsKey(id)) {
        final view = _secondScreenViews.remove(id)!;
        unawaited(view.then((value) => value?.close(workspace)));
      }
    }
    for (final entry in viewing.entries) {
      _secondScreenViews.putIfAbsent(entry.key, () => _openSecondScreen(entry.value));
    }
  }

  Future<_SecondScreenView?> _openSecondScreen(SecondScreenSession screen) async {
    try {
      final opened = await workspace.openSecondScreen(screen);
      if (opened != null) {
        return _SecondScreenView(screen, opened.tab.id, opened.window)..watch(workspace);
      }
    } on Object catch (error) {
      debugPrint('Could not present the extended display: $error');
    }
    await screen.stop();
    return null;
  }

  Future<void> _showCast(IncomingCast? incoming) async {
    final oldTab = _castTab;
    final oldWindow = _castWindow;
    _castTab = null;
    _castWindow = null;
    if (oldWindow?.isMain ?? false) await oldWindow!.controls.setFullscreen(false);
    if (oldTab != null) await workspace.closeTab(oldTab);
    if (incoming == null ||
        casts?.currentReceiverState.current?.sessionId != incoming.sessionId ||
        incoming.session.currentState.isClosed) {
      return;
    }
    final tab = workspace.openCast(incoming);
    _castTab = tab.id;
    final window = await workspace.detachTab(tab.id) ?? workspace.windowOfTab(tab.id);
    if (_castTab != tab.id || window == null) return;
    if (!window.fullscreen.value) {
      _castWindow = window;
      await window.controls.setFullscreen(true);
    }
  }

  Future<void> _show(IncomingRequest request) async {
    final tracked = _TrackedRequest(request);
    final cast = request is CastOffer ? request : null;
    final invite = request is KvmIncomingRequest ? request : null;
    var closed = false;
    unawaited(
      request.closed.then((_) {
        closed = true;
        tracked.decided = true;
        final id = _windows[request];
        if (id != null) workspace.closeAuxWindow(id);
      }),
    );
    int? viewId;
    try {
      viewId = await workspace.openAuxWindow(
        title: invite != null
            ? _l10n.kvmInviteWindowTitle
            : cast != null
            ? _l10n.castOfferWindowTitle
            : _l10n.hostWindowTitle,
        // The note about the others who are already in, and the scam warning for a controller
        // never seen before, take some room.
        size: invite != null
            ? kvmInviteWindowSize
            : cast != null
            ? Size(
                castOfferWindowSize.width,
                castOfferWindowSize.height +
                    (cast.firstContact ? castOfferFirstContactExtraHeight : 0) +
                    (cast.replacesCurrent ? castOfferReplacesExtraHeight : 0),
              )
            : Size(
                windowSize.width,
                windowSize.height +
                    (tracked.onlineParticipants.isEmpty ? 0 : 136) +
                    (tracked.firstContact ? scamWarningExtraHeight : 0),
              ),
        alwaysOnTop: true,
        builder: (context) {
          void close() {
            final id = viewId;
            if (id != null) workspace.closeAuxWindow(id);
          }

          return invite != null
              ? KvmInvitePage(request: tracked, incoming: invite, onClose: close)
              : cast != null
              ? CastOfferPage(request: tracked, offer: cast, onClose: close)
              : IncomingRequestPage(request: tracked, onClose: close);
        },
        // The window went away (close button, quit): treat it as a refusal.
        onClosed: () {
          _windows.remove(request);
          if (!tracked.decided) unawaited(tracked.reject());
        },
      );
    } on Object {
      // No window could be opened, so nobody can answer: refuse.
      unawaited(tracked.reject());
      return;
    }
    _windows[request] = viewId;
    if (closed) {
      workspace.closeAuxWindow(viewId);
      return;
    }
    // Make sure the user notices it even if another window has focus.
    unawaited(workspace.host.focusWindow(viewId));
  }

  Future<void> _showAgent(AgentConfirmation confirmation) async {
    final access = client as HostAgentAccess;
    final window = _PendingWindow();
    _agentWindows[confirmation.id] = window;

    /// The first answer goes to the core; a late one (the core already timed
    /// out and refused) is dropped without a word.
    Future<void> answer(bool allow) async {
      if (window.decided) return;
      window.decided = true;
      try {
        await access.answerAgentConfirmation(confirmation.id, allow: allow);
      } on KdError {
        // Nothing left to decide: the window just closes.
      }
    }

    int? viewId;
    try {
      viewId = await workspace.openAuxWindow(
        title: _l10n.hostAgentWindowTitle,
        size: const Size(460, 560),
        alwaysOnTop: true,
        builder: (context) => AgentConfirmationPage(
          confirmation: confirmation,
          onAnswer: answer,
          onClose: () {
            final id = window.viewId;
            if (id != null) workspace.closeAuxWindow(id);
          },
        ),
        onClosed: () {
          _windows.remove(confirmation.id);
          _agentWindows.remove(confirmation.id);
          if (!window.decided) unawaited(answer(false));
        },
      );
    } on Object {
      _agentWindows.remove(confirmation.id);
      unawaited(answer(false));
      return;
    }
    window.viewId = viewId;
    _windows[confirmation.id] = viewId;
    // The core may have resolved it while the window was being created.
    if (window.decided && !_agentWindows.containsKey(confirmation.id)) {
      workspace.closeAuxWindow(viewId);
      return;
    }
    unawaited(workspace.host.focusWindow(viewId));
  }
}

/// One confirmation window (agent or administrator access): its view id once it
/// exists, and whether the question is settled (answered, or resolved by the
/// core).
class _PendingWindow {
  int? viewId;
  bool decided = false;
}

/// A window that asks about looking at the camera, and the request it follows.
class _CameraWindow {
  _CameraWindow(this.prompt);

  final CameraPrompt prompt;
  int? viewId;
  StreamSubscription<CameraViewState?>? watch;

  /// The coordinator closes it, as the request is settled: no answer to give.
  bool closing = false;
}

/// A window that asks whether to take over control, and the request it follows.
class _SwitchWindow {
  _SwitchWindow(this.prompt);

  final ControlSwitchPrompt prompt;
  int? viewId;

  /// The coordinator closes it, as the request is settled: no answer to give.
  bool closing = false;
}

/// Remembers whether a decision was made, so that closing the window after
/// "Allow" or "Reject" does not reject a second time.
class _TrackedRequest implements IncomingRequest, IncomingCollaborationAccess {
  _TrackedRequest(this._inner);

  final IncomingRequest _inner;
  bool decided = false;

  /// The controllers already online, which the confirmation window tells.
  @override
  List<OnlineCollaborationParticipant> get onlineParticipants => _inner.onlineParticipants;

  @override
  String get controllerName => _inner.controllerName;
  @override
  String get controllerId => _inner.controllerId;
  @override
  String get fingerprint => _inner.fingerprint;
  @override
  String get sas => _inner.sas;
  @override
  bool get firstContact => _inner.firstContact;
  @override
  Set<Permission> get requestedPermissions => _inner.requestedPermissions;
  @override
  DateTime get expiresAt => _inner.expiresAt;
  @override
  Future<void> get closed => _inner.closed;

  @override
  Future<void> approve(Set<Permission> granted) => _answer(() => _inner.approve(granted));

  @override
  Future<void> reject() => _answer(_inner.reject);

  Future<void> _answer(Future<void> Function() answer) async {
    if (decided) return;
    decided = true;
    try {
      await answer();
    } on KdError catch (error) {
      if (error.code != KdErrorCode.timeout) rethrow;
    }
  }
}

class _SecondScreenView {
  _SecondScreenView(this.screen, this.tab, this.window);

  final SecondScreenSession screen;
  final String tab;
  final WindowState window;
  StreamSubscription<WindowEvent>? _events;
  Timer? _settled;

  void watch(Workspace workspace) {
    _events = workspace.host.events.listen((event) {
      if (event is WindowGeometryChanged && event.viewId == window.viewId ||
          event is WindowFullscreenChanged && event.viewId == window.viewId) {
        _settled?.cancel();
        _settled = Timer(const Duration(milliseconds: 250), () => unawaited(_report(workspace)));
      }
    });
    unawaited(_report(workspace));
  }

  Future<void> _report(Workspace workspace) async {
    try {
      final geometry = (await workspace.host.snapshot()).byViewId(window.viewId)?.frame.center;
      final view = ui.PlatformDispatcher.instance.views
          .where((view) => view.viewId == window.viewId)
          .firstOrNull;
      await screen.updateScreen(
        screen: secondScreenMetrics(view),
        center: geometry == null ? null : (x: geometry.dx, y: geometry.dy),
      );
    } on Object catch (error) {
      if (screen.session?.currentState.isClosed == false) {
        debugPrint('Could not report the display mode: $error');
      }
    }
  }

  Future<void> close(Workspace workspace) async {
    _settled?.cancel();
    await _events?.cancel();
    if (window.isMain) await window.controls.setFullscreen(false);
    await workspace.closeTab(tab);
    await screen.unpinWindow();
  }
}
