import 'assistance.dart';
import 'client.dart';
import 'errors.dart';
import 'session.dart';

/// Presentation platform reported by the participant.
enum CollaborationPlatform { unknown, windows, macos, linux, android, ios, web, cli }

/// Whether this participant is a human controller, the host user, or an agent.
enum CollaborationParticipantKind { remote, local, agent }

/// The visible grant on the controlled desktop.
enum CollaborationMode { idle, automatic, locked, local }

/// Transient activity reported by the host.
enum CollaborationNoticeKind {
  joined,
  left,
  blocked,
  controlRequested,
  requestRejected,
  sharedAction,
}

/// A shared operation whose effects can be seen by other controllers.
enum CollaborationSharedAction {
  matchWindow,
  virtualDisplay,
  switchDirection,
  lockScreen,
  logout,
  restart,
}

/// A participant's session-local identity and presentation data.
class CollaborationParticipant {
  const CollaborationParticipant({
    required this.id,
    required this.displayName,
    required this.platform,
    required this.colorIndex,
    required this.kind,
    required this.canInput,
    this.speaking = false,
    this.inVoice = false,
    this.voiceMuted = false,
    this.voiceMutedByHost = false,
    this.remoteApps = const [],
    this.matchingWindow = false,
  });

  /// Opaque participant ID. Zero identifies the local user on each desktop.
  final int id;

  /// The supplied account display name or the device name.
  final String displayName;

  /// The platform label advertised at connection time.
  final CollaborationPlatform platform;

  /// Zero-based index in the eight-color palette. Colors repeat for larger groups.
  final int colorIndex;

  /// The participant's role on this desktop.
  final CollaborationParticipantKind kind;

  /// Whether the participant has the Input grant.
  final bool canInput;

  /// Whether voice activity currently indicates this participant is speaking.
  final bool speaking;

  /// Whether this participant has joined the desktop's group call.
  final bool inVoice;

  /// Whether this participant's microphone is muted.
  final bool voiceMuted;

  /// Whether the host's mute is still in effect for this participant.
  final bool voiceMutedByHost;

  /// Names of the remote applications this participant has open.
  /// Only reported when [CollaborationState.canDisconnectOthers] is true.
  final List<String> remoteApps;

  /// Whether this participant matches the desktop to their window.
  /// Only reported when [CollaborationState.canDisconnectOthers] is true.
  final bool matchingWindow;
}

/// Roster and control status for the current desktop.
class CollaborationState {
  const CollaborationState({
    this.supported = false,
    this.participants = const [],
    this.selfId,
    this.mode = CollaborationMode.idle,
    this.holderId,
    this.since,
    this.requestingIds = const [],
    this.holderPosition,
    this.holderDisplayId,
    this.followOperator = true,
    this.voiceActive = false,
    this.disconnectSupported = false,
    this.canDisconnectOthers = false,
  });

  /// Whether the peer negotiated collaboration.
  final bool supported;

  /// All attached participants, including the local user. Empty while unavailable.
  final List<CollaborationParticipant> participants;

  /// This controller's participant ID, when attached with View access.
  final int? selfId;

  /// This controller's palette index for the current desktop.
  int? get myColorIndex {
    for (final participant in participants) {
      if (participant.id == selfId) return participant.colorIndex;
    }
    return null;
  }

  /// The current mode, including a temporary local input override.
  final CollaborationMode mode;

  /// The visible operator's ID. Zero identifies the local user.
  final int? holderId;

  /// UTC time when this control mode began, using the host's clock.
  final DateTime? since;

  /// Participant IDs with a pending request for control.
  final List<int> requestingIds;

  /// Legacy cursor field. Read [SessionCollaborationAccess.holderPositions] for motion.
  final CollaborationPoint? holderPosition;

  /// Display containing the operator's cursor in this session's layout.
  final int? holderDisplayId;

  /// The viewer's follow preference, which defaults to enabled.
  final bool followOperator;

  /// The display to follow while another participant holds control.
  int? get followTargetDisplayId =>
      followOperator && selfId != null && holderId != null && holderId != selfId
      ? holderDisplayId ?? holderPosition?.displayId
      : null;

  /// Legacy cursor target. Use [followTargetDisplayId] and the cursor stream.
  CollaborationPoint? get followTarget => followTargetDisplayId != null ? holderPosition : null;

  /// Whether a group call is in progress on the controlled desktop.
  final bool voiceActive;

  /// Whether the host lets trusted controllers end the sessions of others at all.
  final bool disconnectSupported;

  /// Whether this controller is trusted to do so with
  /// [SessionCollaborationAccess.disconnectParticipant].
  final bool canDisconnectOthers;
}

class CollaborationPoint {
  const CollaborationPoint({required this.displayId, required this.x, required this.y});

  /// Display ID in this session's current display inventory.
  final int displayId;

  /// Horizontal and vertical fractions in [0, 1] from the display's top-left.
  final double x;
  final double y;
}

class CollaborationPointer {
  const CollaborationPointer(this.participantId, this.point);

  /// The sender's ID in the participant roster.
  final int participantId;

  /// Null hides a pointer. Indications always carry a point.
  final CollaborationPoint? point;
}

class CollaborationNotice {
  const CollaborationNotice(this.kind, this.participant, {this.action});

  /// The event that occurred on the controlled desktop.
  final CollaborationNoticeKind kind;

  /// The relevant participant, including the operator for a blocked notice.
  final CollaborationParticipant participant;

  /// Present for a shared action that completed.
  final CollaborationSharedAction? action;
}

class CollaborationPowerConfirmation {
  const CollaborationPowerConfirmation(this.action, this.otherParticipants);

  /// The power action checked by the preflight request.
  final RemotePowerAction action;

  /// Number of other remote connections this action is expected to disconnect.
  final int otherParticipants;
}

abstract interface class SessionCollaborationAccess {
  /// The latest collaboration snapshot.
  CollaborationState get state;

  /// Updates to the current desktop, roster, grant, and pending requests.
  Stream<CollaborationState> get changes;

  /// Latest real cursor in the current session display layout.
  CollaborationPoint? get holderPosition;

  /// Operator cursor motion, up to 30 samples per second. Null clears the cursor.
  Stream<CollaborationPoint?> get holderPositions;

  /// Motion samples from other viewers, limited to 30 per second per sender.
  /// Views can fade a pointer after three seconds without motion.
  Stream<CollaborationPointer> get pointers;

  /// Indication points, including one's own indication as relayed by the host.
  Stream<CollaborationPointer> get signals;

  /// Joins, departures, requests, blocked inputs, and completed shared actions.
  Stream<CollaborationNotice> get notices;

  /// Requests control from the current holder or takes an available grant.
  Future<void> requestControl();

  /// Withdraws the caller's pending request, if any.
  Future<void> cancelRequest();

  /// Enables or disables following the real cursor when another participant operates.
  Future<void> setFollowOperator(bool enabled);

  /// Relinquishes the caller's grant.
  Future<void> giveBackControl();

  /// Changes the caller's grant between automatic and locked.
  Future<void> setLocked(bool locked);

  /// Accepts or rejects a pending request by its participant ID.
  Future<void> answerRequest(int participantId, {required bool accept});

  /// Ends another controller's session, returning the windows and displays it changed.
  /// Its user is told who did it, and it does not reconnect by itself. Completes once
  /// the host has accepted; the participant leaves the roster shortly afterwards.
  /// Fails with [KdErrorCode.permissionDenied] unless [CollaborationState.canDisconnectOthers].
  Future<void> disconnectParticipant(int participantId);

  /// Sends a spectator pointer via the collaboration channel.
  Future<void> movePointer(CollaborationPoint point);

  /// Hides the caller's spectator pointer on other controllers.
  Future<void> hidePointer();

  /// Sends an indication independently of the desktop's real pointer.
  Future<void> signal(CollaborationPoint point);

  /// Reads the current disconnect count from the host for the confirmation UI.
  Future<CollaborationPowerConfirmation> preparePowerAction(RemotePowerAction action);

  /// Executes an action if the disconnect count still matches. Restart can also reconnect.
  Future<void> confirmPowerAction(
    CollaborationPowerConfirmation confirmation, {
    bool reconnect = false,
  });
}

class HostCollaborationDesktop {
  const HostCollaborationDesktop(this.id, this.state, this.sessions);

  /// Opaque Windows login key, or '0' for a standalone desktop.
  final String id;

  /// The roster and visible control state in this desktop.
  final CollaborationState state;

  /// Participant ID to existing host-session ID, for looking up session cards.
  final Map<int, String> sessions;
}

class HostCollaborationNotice {
  const HostCollaborationNotice(this.desktopId, this.notice);

  /// The ID of the host desktop in which the event occurred.
  final String desktopId;

  /// The event in that desktop.
  final CollaborationNotice notice;
}

abstract interface class HostCollaborationAccess {
  /// Most recent list of desktops with active participants.
  List<HostCollaborationDesktop> get desktops;

  /// Updates to that list and to the state of its desktops.
  Stream<List<HostCollaborationDesktop>> get changes;

  /// Transient events tagged with their desktop ID.
  Stream<HostCollaborationNotice> get notices;

  /// Clears the remote grant and starts a local control interval.
  Future<void> reclaim(String desktopId);

  /// Leaves the current holder in automatic mode.
  Future<void> unlock(String desktopId);

  /// Gives an eligible viewer control. Physical local input still has priority.
  Future<void> transfer(String desktopId, int participantId);

  /// Mutes a remote microphone. That participant can unmute themselves.
  Future<void> muteVoiceParticipant(String desktopId, int participantId);

  /// Joins the current group call using this desktop's local audio devices.
  /// Completes immediately if the local user has already joined.
  /// Fails with `KdErrorCode.noActiveGroupVoice` when the call has ended.
  Future<void> joinLocalVoice(String desktopId);

  /// Changes the local user's microphone in the group call.
  Future<void> setLocalVoiceMuted(String desktopId, bool muted);

  /// Leaves the group call as the local user.
  Future<void> leaveLocalVoice(String desktopId);
}

/// A controller already online when the host received the approval request.
class OnlineCollaborationParticipant {
  const OnlineCollaborationParticipant(this.displayName, this.platform);

  /// The account display name or device name at the time of the request.
  final String displayName;

  /// The presentation platform at the time of the request.
  final CollaborationPlatform platform;
}

/// Adapter implemented by clients that expose collaboration.
abstract interface class SessionCollaborationProvider {
  SessionCollaborationAccess get sessionCollaboration;
}

abstract interface class HostCollaborationProvider {
  HostCollaborationAccess get hostCollaborationAccess;
}

abstract interface class IncomingCollaborationAccess {
  /// Controllers online in the target desktop when this approval was requested.
  List<OnlineCollaborationParticipant> get onlineParticipants;
}

extension RemoteSessionCollaboration on RemoteSession {
  /// Collaboration stream and actions, when the session implements them.
  SessionCollaborationAccess? get collaboration => switch (this) {
    final SessionCollaborationProvider provider => provider.sessionCollaboration,
    _ => null,
  };
}

extension ClientCollaboration on KubeDeskClient {
  /// Local host collaboration interface, when the client implements it.
  HostCollaborationAccess? get hostCollaboration => switch (this) {
    final HostCollaborationProvider provider => provider.hostCollaborationAccess,
    _ => null,
  };
}

extension IncomingCollaboration on IncomingRequest {
  /// Controllers already online in the target desktop.
  List<OnlineCollaborationParticipant> get onlineParticipants => switch (this) {
    final IncomingCollaborationAccess request => request.onlineParticipants,
    _ => const [],
  };
}
