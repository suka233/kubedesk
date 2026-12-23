import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'annotation.dart';
import 'app_view.dart';
import 'assistance.dart';
import 'errors.dart';
import 'windows_sessions.dart';
import 'workspace.dart';

// ---------------------------------------------------------------------------
// Server and device
// ---------------------------------------------------------------------------

enum ServerStatusKind { offline, connecting, online, error }

/// Connection state towards the configured server.
@immutable
class ServerStatus {
  const ServerStatus._(
    this.kind, {
    this.deviceId,
    this.errorCode,
    this.message,
    this.retryAt,
    this.retryReason,
  });

  const ServerStatus.offline() : this._(ServerStatusKind.offline);
  const ServerStatus.connecting({DateTime? retryAt, String? retryReason})
    : this._(ServerStatusKind.connecting, retryAt: retryAt, retryReason: retryReason);
  const ServerStatus.online(String deviceId) : this._(ServerStatusKind.online, deviceId: deviceId);
  const ServerStatus.error(String code, [String message = ''])
    : this._(ServerStatusKind.error, errorCode: code, message: message);

  final ServerStatusKind kind;

  /// Set when [kind] is [ServerStatusKind.online].
  final String? deviceId;

  /// Set when [kind] is [ServerStatusKind.error]; one of [KdErrorCode].
  final String? errorCode;
  final String? message;

  /// Next automatic retry, when waiting between attempts.
  final DateTime? retryAt;

  /// Latest registration refusal while connecting, if it was [KdErrorCode.blocked]
  /// or [KdErrorCode.rateLimited].
  final String? retryReason;

  bool get isOnline => kind == ServerStatusKind.online;

  @override
  bool operator ==(Object other) =>
      other is ServerStatus &&
      other.kind == kind &&
      other.deviceId == deviceId &&
      other.errorCode == errorCode &&
      other.message == message &&
      other.retryAt == retryAt &&
      other.retryReason == retryReason;

  @override
  int get hashCode => Object.hash(kind, deviceId, errorCode, message, retryAt, retryReason);
}

enum DevicePlatform {
  windows,
  macos,
  linux,
  android,
  ios,
  web,
  unknown;

  /// Returns the recognized platform for a wire name, if available.
  static DevicePlatform? fromName(String? name) =>
      values.where((value) => value != unknown && value.name == name).firstOrNull;
}

/// Identity of this machine.
@immutable
class LocalDevice {
  const LocalDevice({
    required this.name,
    required this.fingerprint,
    required this.platform,
    this.id,
  });

  /// Short device ID; null while the device is not registered with a server.
  final String? id;
  final String name;

  /// Public-key fingerprint, grouped for display (for example `ab12 cd34 ...`).
  final String fingerprint;
  final DevicePlatform platform;
}

/// Result of probing a server address during first-time setup.
@immutable
class ServerProbe {
  const ServerProbe({
    required this.address,
    required this.fingerprint,
    required this.isHttp,
    required this.isFirstUse,
    required this.isSelfSigned,
    this.serverName,
  });

  /// Normalised address that was probed.
  final String address;
  final String fingerprint;

  /// True when the address uses plain `http`, so the fingerprint cannot be
  /// authenticated by the transport itself.
  final bool isHttp;

  /// True when this server has not been trusted before and the user has to
  /// confirm the fingerprint.
  final bool isFirstUse;

  /// True when discovery verified a TLS certificate binding to the server key.
  final bool isSelfSigned;
  final String? serverName;
}

// ---------------------------------------------------------------------------
// Connecting
// ---------------------------------------------------------------------------

enum ConnectPath { auto, direct, relay }

/// Session video preference. HEVC is reported as H265 in codec statistics.
enum VideoCodec { auto, av1, vp9, h264, hevc }

@immutable
class ConnectRequest {
  const ConnectRequest({
    required this.peerId,
    this.password,
    this.rememberPassword = false,
    this.connectCode = '',
    this.path = ConnectPath.auto,
    this.viewOnly = false,
    this.acceptNewPeerKey = false,
    this.preferredVideoCodec = VideoCodec.auto,
    this.deferDisplaySelection = false,
    this.tunnelOnly = false,
    this.onStage,
    this.onSas,
  });

  final String peerId;
  final String? password;

  /// Saves the supplied password locally if it authenticates as a fixed password.
  final bool rememberPassword;

  /// One-use server authorization, independent of local password/approval.
  final String connectCode;
  final ConnectPath path;
  final bool viewOnly;

  /// Set after the user confirmed a [KdErrorCode.peerKeyChanged] warning.
  final bool acceptNewPeerKey;

  /// Preferred codec for this connection when both endpoints support it.
  final VideoCodec preferredVideoCodec;

  /// Leaves the main display unsubscribed until a video source is selected.
  final bool deferDisplaySelection;

  /// Asks for port forwarding and nothing else: the other computer shares no screen.
  final bool tunnelOnly;

  /// Called as the handshake progresses (connecting, authenticating,
  /// waitingApproval, connected) so the interface can show what is going on
  /// while `connect` is still pending.
  final void Function(SessionStateKind stage)? onStage;

  /// The code to compare with the one shown on the other computer.
  final void Function(String code)? onSas;

  ConnectRequest copyWith({
    String? peerId,
    String? password,
    bool? rememberPassword,
    bool? acceptNewPeerKey,
    ConnectPath? path,
    bool? viewOnly,
    VideoCodec? preferredVideoCodec,
    void Function(SessionStateKind stage)? onStage,
    void Function(String code)? onSas,
  }) => ConnectRequest(
    peerId: peerId ?? this.peerId,
    password: password ?? this.password,
    rememberPassword: rememberPassword ?? this.rememberPassword,
    connectCode: connectCode,
    path: path ?? this.path,
    viewOnly: viewOnly ?? this.viewOnly,
    acceptNewPeerKey: acceptNewPeerKey ?? this.acceptNewPeerKey,
    preferredVideoCodec: preferredVideoCodec ?? this.preferredVideoCodec,
    deferDisplaySelection: deferDisplaySelection,
    tunnelOnly: tunnelOnly,
    onStage: onStage ?? this.onStage,
    onSas: onSas ?? this.onSas,
  );
}

/// An entry of the recent-connections list.
@immutable
class RecentConnection {
  const RecentConnection({
    required this.peerId,
    required this.name,
    required this.platform,
    required this.lastConnectedAt,
    this.online,
    this.alias = '',
    this.pinned = false,
  });

  final String peerId;
  final String name;
  final DevicePlatform platform;
  final DateTime lastConnectedAt;
  final String alias;
  final bool pinned;

  /// Presence at the last refresh; null when unknown.
  final bool? online;

  RecentConnection copyWith({String? alias, bool? pinned}) => RecentConnection(
    peerId: peerId,
    name: name,
    platform: platform,
    lastConnectedAt: lastConnectedAt,
    online: online,
    alias: alias ?? this.alias,
    pinned: pinned ?? this.pinned,
  );
}

// ---------------------------------------------------------------------------
// Host side
// ---------------------------------------------------------------------------

enum Permission { view, input, clipboard, file, audio, terminal, tunnel, restart, agent, voice }

/// A session in which a remote user controls this machine.
@immutable
class HostSessionInfo {
  const HostSessionInfo({
    required this.sessionId,
    required this.controllerName,
    required this.controllerId,
    required this.startedAt,
    required this.permissions,
    this.sessionPermissions = const {},
    this.maxPermissions = const {},
    this.controllerPlatform = DevicePlatform.unknown,
    this.path,
    DirectRoute? directRoute,
    this.bytesSent = 0,
    this.bytesReceived = 0,
    this.approval = SessionApproval.user,
    this.workspaceAdjustment,
    this.virtualDisplay,
    this.matchedDisplay,
    this.appView,
    this.annotation,
  }) : directRoute = path == LinkPath.direct ? directRoute : null;

  final String sessionId;
  final String controllerName;
  final String controllerId;
  final DateTime startedAt;
  final Set<Permission> permissions;

  /// Current fine-grained grants of this session.
  final Set<SessionPermission> sessionPermissions;

  /// What the host approved at the start; [ClientAssistance.setHostPermissions]
  /// can only narrow within it.
  final Set<SessionPermission> maxPermissions;

  /// Operating system of the controlling device, when it reported one.
  final DevicePlatform controllerPlatform;

  /// How the session's media travels; null while unknown.
  final LinkPath? path;

  /// Address class of a direct path, when known.
  final DirectRoute? directRoute;

  /// Cumulative encrypted application bytes sent by this host.
  final int bytesSent;

  /// Cumulative encrypted application bytes received by this host.
  final int bytesReceived;

  /// Whether a person at this machine approved the session or it was let in
  /// automatically (fixed password with unattended access, policy).
  final SessionApproval approval;

  /// Current window that will be restored when this session releases it.
  final HostWorkspaceAdjustment? workspaceAdjustment;

  /// A controller-created virtual display currently owned by this session.
  final HostVirtualDisplay? virtualDisplay;

  /// The virtual primary display currently matching this controller's viewport.
  final MatchedDisplay? matchedDisplay;

  /// The screen that shows one application for this controller.
  final AppViewDisplay? appView;

  /// Latest negotiated whiteboard state for the incoming controller.
  final AnnotationState? annotation;

  /// Replaces the current path and cumulative traffic counters.
  HostSessionInfo withTraffic({
    required LinkPath? path,
    required DirectRoute? directRoute,
    required int bytesSent,
    required int bytesReceived,
  }) => HostSessionInfo(
    sessionId: sessionId,
    controllerName: controllerName,
    controllerId: controllerId,
    startedAt: startedAt,
    permissions: permissions,
    sessionPermissions: sessionPermissions,
    maxPermissions: maxPermissions,
    controllerPlatform: controllerPlatform,
    path: path,
    directRoute: directRoute,
    bytesSent: bytesSent,
    bytesReceived: bytesReceived,
    approval: approval,
    workspaceAdjustment: workspaceAdjustment,
    virtualDisplay: virtualDisplay,
    matchedDisplay: matchedDisplay,
    appView: appView,
    annotation: annotation,
  );

  /// Replaces only the current workspace placement indicator.
  HostSessionInfo withWorkspaceAdjustment(HostWorkspaceAdjustment? value) => HostSessionInfo(
    sessionId: sessionId,
    controllerName: controllerName,
    controllerId: controllerId,
    startedAt: startedAt,
    permissions: permissions,
    sessionPermissions: sessionPermissions,
    maxPermissions: maxPermissions,
    controllerPlatform: controllerPlatform,
    path: path,
    directRoute: directRoute,
    bytesSent: bytesSent,
    bytesReceived: bytesReceived,
    approval: approval,
    workspaceAdjustment: value,
    virtualDisplay: virtualDisplay,
    matchedDisplay: matchedDisplay,
    appView: appView,
    annotation: annotation,
  );

  /// Replaces the current whiteboard indicator.
  HostSessionInfo withAnnotation(AnnotationState? value) => HostSessionInfo(
    sessionId: sessionId,
    controllerName: controllerName,
    controllerId: controllerId,
    startedAt: startedAt,
    permissions: permissions,
    sessionPermissions: sessionPermissions,
    maxPermissions: maxPermissions,
    controllerPlatform: controllerPlatform,
    path: path,
    directRoute: directRoute,
    bytesSent: bytesSent,
    bytesReceived: bytesReceived,
    approval: approval,
    workspaceAdjustment: workspaceAdjustment,
    virtualDisplay: virtualDisplay,
    matchedDisplay: matchedDisplay,
    appView: appView,
    annotation: value,
  );

  HostSessionInfo withVirtualDisplay(HostVirtualDisplay? value) => HostSessionInfo(
    sessionId: sessionId,
    controllerName: controllerName,
    controllerId: controllerId,
    startedAt: startedAt,
    permissions: permissions,
    sessionPermissions: sessionPermissions,
    maxPermissions: maxPermissions,
    controllerPlatform: controllerPlatform,
    path: path,
    directRoute: directRoute,
    bytesSent: bytesSent,
    bytesReceived: bytesReceived,
    approval: approval,
    workspaceAdjustment: workspaceAdjustment,
    virtualDisplay: value,
    matchedDisplay: matchedDisplay,
    appView: appView,
    annotation: annotation,
  );

  HostSessionInfo withMatchedDisplay(MatchedDisplay? value) => HostSessionInfo(
    sessionId: sessionId,
    controllerName: controllerName,
    controllerId: controllerId,
    startedAt: startedAt,
    permissions: permissions,
    sessionPermissions: sessionPermissions,
    maxPermissions: maxPermissions,
    controllerPlatform: controllerPlatform,
    path: path,
    directRoute: directRoute,
    bytesSent: bytesSent,
    bytesReceived: bytesReceived,
    approval: approval,
    workspaceAdjustment: workspaceAdjustment,
    virtualDisplay: virtualDisplay,
    matchedDisplay: value,
    appView: appView,
    annotation: annotation,
  );

  /// Replaces only the screen that shows one application.
  HostSessionInfo withAppView(AppViewDisplay? value) => HostSessionInfo(
    sessionId: sessionId,
    controllerName: controllerName,
    controllerId: controllerId,
    startedAt: startedAt,
    permissions: permissions,
    sessionPermissions: sessionPermissions,
    maxPermissions: maxPermissions,
    controllerPlatform: controllerPlatform,
    path: path,
    directRoute: directRoute,
    bytesSent: bytesSent,
    bytesReceived: bytesReceived,
    approval: approval,
    workspaceAdjustment: workspaceAdjustment,
    virtualDisplay: virtualDisplay,
    matchedDisplay: matchedDisplay,
    appView: value,
    annotation: annotation,
  );
}

/// Extended display created by a controller, in physical pixels.
@immutable
class HostVirtualDisplay {
  const HostVirtualDisplay({required this.id, required this.width, required this.height});

  final int id;
  final int width;
  final int height;
}

/// Geometry of the display matching a controller window.
@immutable
class MatchedDisplay {
  const MatchedDisplay({
    required this.id,
    required this.width,
    required this.height,
    required this.hiDpi,
  });

  final int id;
  final int width;
  final int height;
  final bool hiDpi;
}

/// Who approved an incoming session.
enum SessionApproval {
  /// A person at this machine accepted the request.
  user,

  /// Admitted without a prompt: unattended password or administrator policy.
  automatic,
}

/// Who hosts this device's incoming sessions.
enum HostBackend {
  /// This app hosts incoming sessions itself.
  app,

  /// An installed background service hosts them; the app is its control
  /// panel and shows the service's identity.
  service,
}

/// Availability of the installed service's local control panel.
enum HostServiceConnection {
  /// The background service is stopped or absent.
  notRunning,

  /// The service or its console control connection is starting.
  starting,

  /// The service is running for a different Windows login session.
  otherSession,

  /// The app is connected to the service as its control panel.
  attached,

  /// The installed Windows service exposes public status to this login.
  readOnly;

  /// The app can connect to other devices while the service hosts this device.
  bool get controllerOnly => this == starting || this == otherSession || this == readOnly;

  HostServiceAccess get access => switch (this) {
    attached => HostServiceAccess.full,
    readOnly => HostServiceAccess.readOnly,
    _ => HostServiceAccess.unavailable,
  };
}

enum HostServiceAccess { full, readOnly, unavailable }

enum HostServiceReadOnlyReason {
  differentConsoleUser,
  fullPanelUnavailable,

  /// Only local administrators can open the full panel while the console is vacant.
  vacantConsoleNeedsAdministrator,
}

/// Public information about one Windows session offered to remote controllers.
@immutable
class HostWindowsSession {
  const HostWindowsSession({
    required this.id,
    required this.kind,
    this.username,
    required this.selectable,
  });

  final int id;
  final WindowsSessionKind kind;
  final String? username;
  final bool selectable;
}

/// Public service identity and status for the current Windows login.
@immutable
class WindowsHostStatus {
  const WindowsHostStatus({
    this.deviceId,
    required this.deviceName,
    required this.serverStatus,
    this.readOnlyReason,
    this.currentWindowsSessionId,
    this.windowsSessions,
  });

  final String? deviceId;
  final String deviceName;
  final ServerStatusKind serverStatus;
  final HostServiceReadOnlyReason? readOnlyReason;
  final int? currentWindowsSessionId;

  /// Null when Windows could not provide a current inventory.
  final List<HostWindowsSession>? windowsSessions;

  bool get online => serverStatus == ServerStatusKind.online;

  /// Null when the current session or its inventory is unknown.
  bool? get currentWindowsSessionSelectable {
    final id = currentWindowsSessionId;
    if (id == null) return null;
    return windowsSessions?.any((session) => session.id == id && session.selectable);
  }
}

/// What the controller is doing in an incoming session, for a live indicator.
enum HostActivityKind { input, clipboard, fileTransfer, terminal }

/// One burst of controller activity. Cores report each kind at most about
/// once a second per session.
@immutable
class HostActivity {
  const HostActivity({required this.sessionId, required this.kind, required this.at});

  final String sessionId;
  final HostActivityKind kind;
  final DateTime at;
}

/// Operating-system permissions the host side needs (macOS).
enum SystemPermission { screenRecording, accessibility }

@immutable
class SystemPermissionStatus {
  const SystemPermissionStatus({
    required this.applicable,
    this.screenRecording = false,
    this.accessibility = false,
  });

  /// False on platforms that need no manual permission setup.
  final bool applicable;
  final bool screenRecording;
  final bool accessibility;

  bool get allGranted => !applicable || (screenRecording && accessibility);

  bool isGranted(SystemPermission p) => switch (p) {
    SystemPermission.screenRecording => screenRecording,
    SystemPermission.accessibility => accessibility,
  };
}

// ---------------------------------------------------------------------------
// Session
// ---------------------------------------------------------------------------

enum SessionStateKind { connecting, authenticating, waitingApproval, connected, closed }

@immutable
class SessionState {
  const SessionState(this.kind, {this.closeReason, this.closedBy});

  final SessionStateKind kind;

  /// For [SessionStateKind.closed]: a [KdErrorCode] or `local`/`remote` when
  /// the session ended normally. When the host ends it on purpose the code is
  /// [KdErrorCode.disconnectedByHost], [KdErrorCode.hostShutdown] or
  /// [KdErrorCode.endedByPolicy] instead of `remote`.
  final String? closeReason;

  /// With [KdErrorCode.disconnectedByParticipant]: the other controller's display name.
  final String? closedBy;

  bool get isClosed => kind == SessionStateKind.closed;

  @override
  bool operator ==(Object other) =>
      other is SessionState &&
      other.kind == kind &&
      other.closeReason == closeReason &&
      other.closedBy == closedBy;

  @override
  int get hashCode => Object.hash(kind, closeReason, closedBy);
}

enum LinkPath { direct, relayQuic, relayWs }

/// Physical route of a direct path.
enum DirectRoute { lan, overlay, internet }

/// Health of a connected session's link, judged from the time since anything
/// arrived from the peer (not from the frame rate: a still desktop sends no
/// frames).
enum LinkHealth {
  good,

  /// Nothing has arrived for a few seconds; the transport has not given up.
  stalled,

  /// The transport lost the path and is trying to restore it.
  reconnecting,
}

@immutable
class LinkStatus {
  const LinkStatus(this.health, {this.since, this.attempt});

  static const good = LinkStatus(LinkHealth.good);

  final LinkHealth health;

  /// When the current health began; null for [LinkHealth.good].
  final DateTime? since;

  /// Reconnect attempt number while [LinkHealth.reconnecting].
  final int? attempt;

  @override
  bool operator ==(Object other) =>
      other is LinkStatus &&
      other.health == health &&
      other.since == since &&
      other.attempt == attempt;

  @override
  int get hashCode => Object.hash(health, since, attempt);
}

/// Why the remote device cannot apply input even though it was granted.
enum HostInputIssue {
  /// macOS host without the Accessibility permission.
  accessibilityMissing,

  /// The remote desktop shows a secure desktop (sign-in, lock or UAC prompt)
  /// that only an installed background service can operate.
  secureDesktop,

  /// The focused remote window runs elevated and the host does not.
  elevatedWindow,

  /// Injection keeps failing for another reason.
  injectionFailed,
}

@immutable
class HostInputStatus {
  const HostInputStatus.ok() : issue = null;
  const HostInputStatus.blocked(HostInputIssue this.issue);

  final HostInputIssue? issue;

  bool get ok => issue == null;

  @override
  bool operator ==(Object other) => other is HostInputStatus && other.issue == issue;

  @override
  int get hashCode => issue.hashCode;
}

@immutable
class SessionStats {
  const SessionStats({
    this.fps = 0,
    this.displayFps = const {},
    this.displayFrameSizes = const {},
    this.bitrateKbps = 0,
    this.rttMs = 0,
    this.path = LinkPath.direct,
    DirectRoute? directRoute,
    this.bytesSent = 0,
    this.bytesReceived = 0,
    this.codec = '',
    this.decodeMs = 0,
  }) : directRoute = path == LinkPath.direct ? directRoute : null;

  final double fps;

  /// Decoded frames per second by app window stream ID.
  final Map<int, double> displayFps;

  /// Actual dimensions in pixels of the latest decoded picture per display ID.
  final Map<int, ui.Size> displayFrameSizes;
  final int bitrateKbps;
  final int rttMs;
  final LinkPath path;

  /// Address class of a direct path, when known.
  final DirectRoute? directRoute;

  /// Cumulative encrypted application bytes sent by this controller.
  final int bytesSent;

  /// Cumulative encrypted application bytes received by this controller.
  final int bytesReceived;
  final String codec;
  final double decodeMs;
}

/// Origin or purpose reported for a display by the host.
enum RemoteDisplayKind {
  physical,
  windowMatch,
  remoteVirtual,
  workspace,

  /// The screen that shows one application of the other computer.
  appView,

  /// The picture of one window of an application (with the menus that belong to
  /// it): a stream of its own, not a screen of the other computer.
  appViewWindow,
}

@immutable
class RemoteDisplay {
  const RemoteDisplay({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    this.scale = 1.0,
    this.primary = false,
    this.x = 0,
    this.y = 0,
    this.logicalX,
    this.logicalY,
    this.isVirtual = false,
    this.kind,
    this.virtualOrdinal,
  });

  final int id;
  final String name;

  /// Size in remote physical pixels.
  final int width;
  final int height;
  final double scale;
  final bool primary;

  /// Host-reported desktop origin in pixels.
  final int x;
  final int y;

  /// Shared desktop origin in Quartz points, when provided by the host.
  /// Divide width and height by scale when laying out displays in these units.
  final double? logicalX;
  final double? logicalY;
  final bool isVirtual;

  /// Null for older hosts or an unrecognized kind. Use [name] in that case.
  final RemoteDisplayKind? kind;

  /// One-based ordinal for a remote virtual display, stable in this session.
  final int? virtualOrdinal;
}

/// Remote cursor state. [position] is in remote display pixels.
@immutable
class RemoteCursor {
  const RemoteCursor({
    this.shape,
    this.hotspot = ui.Offset.zero,
    this.position = ui.Offset.zero,
    this.visible = true,
    this.displayId,
    this.movedExternally = false,
  });

  /// Cursor bitmap; null means "draw the default arrow".
  final ui.Image? shape;

  /// Hotspot inside [shape], in shape pixels.
  final ui.Offset hotspot;
  final ui.Offset position;
  final bool visible;

  /// Display containing [position], if the session has received a position.
  final int? displayId;

  /// True on a position update caused by movement outside this controller.
  /// Available when cursor follow is negotiated.
  /// Snapshots, shape updates, and visibility updates carry false.
  final bool movedExternally;
}

enum QualityKind { auto, speed, balanced, quality, custom }

@immutable
class QualityPreset {
  const QualityPreset._(this.kind, {this.fps, this.kbps});

  static const auto = QualityPreset._(QualityKind.auto);
  static const speed = QualityPreset._(QualityKind.speed);
  static const balanced = QualityPreset._(QualityKind.balanced);
  static const quality = QualityPreset._(QualityKind.quality);

  const QualityPreset.custom({required int fps, required int kbps})
    : this._(QualityKind.custom, fps: fps, kbps: kbps);

  final QualityKind kind;
  final int? fps;
  final int? kbps;

  @override
  bool operator ==(Object other) =>
      other is QualityPreset && other.kind == kind && other.fps == fps && other.kbps == kbps;

  @override
  int get hashCode => Object.hash(kind, fps, kbps);
}

enum KeyboardMode { mapped, translate }

/// Which device composes text from keystrokes.
enum InputMethodMode { local, remote }

/// The host's current keyboard input source.
@immutable
class RemoteInputSource {
  const RemoteInputSource({
    required this.id,
    required this.localizedName,
    required this.asciiCapable,
  });

  final String id;
  final String localizedName;
  final bool asciiCapable;

  @override
  bool operator ==(Object other) =>
      other is RemoteInputSource &&
      other.id == id &&
      other.localizedName == localizedName &&
      other.asciiCapable == asciiCapable;

  @override
  int get hashCode => Object.hash(id, localizedName, asciiCapable);
}

enum MouseButton { left, right, middle, back, forward }

/// Contact phase of a pixel scroll gesture.
enum ScrollPhase { began, changed, ended, cancelled }

/// Phase of controller-generated scrolling after contact ends.
enum MomentumPhase { began, continued, ended }

// ---------------------------------------------------------------------------
// Clipboard and chat
// ---------------------------------------------------------------------------

enum ClipboardKind { text, image, files }

enum ClipboardDirection { sent, received }

/// Content exchanged when the app manages the system clipboard.
@immutable
sealed class ClipboardContent {
  const ClipboardContent._();

  const factory ClipboardContent.text(String text) = ClipboardText;
  factory ClipboardContent.png(Uint8List bytes) = ClipboardPng;
}

/// Plain Unicode text, including the text alternative of rich content.
final class ClipboardText extends ClipboardContent {
  const ClipboardText(this.text) : super._();

  final String text;

  @override
  bool operator ==(Object other) => other is ClipboardText && other.text == text;

  @override
  int get hashCode => text.hashCode;
}

/// An immutable PNG byte snapshot.
final class ClipboardPng extends ClipboardContent {
  ClipboardPng(Uint8List bytes) : bytes = Uint8List.fromList(bytes).asUnmodifiableView(), super._();

  final Uint8List bytes;

  @override
  bool operator ==(Object other) => other is ClipboardPng && listEquals(other.bytes, bytes);

  @override
  int get hashCode => Object.hashAll(bytes);
}

@immutable
class ClipboardEvent {
  const ClipboardEvent({
    required this.direction,
    required this.kind,
    required this.summary,
    required this.at,
    this.supported = true,
  });

  final ClipboardDirection direction;
  final ClipboardKind kind;

  /// A short, local text preview or a description of the content type.
  final String summary;
  final DateTime at;

  /// False when the received item was skipped because it cannot be synced.
  final bool supported;
}

@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.text,
    required this.fromMe,
    required this.at,
  });

  final String id;
  final String text;
  final bool fromMe;
  final DateTime at;
}

// ---------------------------------------------------------------------------
// Files
// ---------------------------------------------------------------------------

@immutable
class FileEntry {
  const FileEntry({
    required this.name,
    required this.isDir,
    required this.size,
    required this.modified,
  });

  final String name;
  final bool isDir;

  /// Bytes; 0 for directories.
  final int size;
  final DateTime modified;
}

enum TransferDirection { upload, download }

enum TransferState { queued, running, paused, done, failed, conflict }

enum ConflictPolicy { ask, overwrite, skip, rename }

/// Describes the clash that put a job into [TransferState.conflict].
@immutable
class TransferConflict {
  const TransferConflict({
    required this.fileName,
    required this.existingSize,
    required this.existingModified,
    required this.incomingSize,
    required this.incomingModified,
  });

  final String fileName;
  final int existingSize;
  final DateTime existingModified;
  final int incomingSize;
  final DateTime incomingModified;
}

@immutable
class TransferJob {
  const TransferJob({
    required this.id,
    required this.direction,
    required this.source,
    required this.target,
    required this.totalBytes,
    required this.doneBytes,
    required this.state,
    this.error,
    this.conflict,
    this.bytesPerSecond = 0,
  });

  final String id;
  final TransferDirection direction;
  final String source;
  final String target;
  final int totalBytes;
  final int doneBytes;
  final TransferState state;

  /// A [KdErrorCode] or free text when [state] is [TransferState.failed].
  final String? error;
  final TransferConflict? conflict;
  final int bytesPerSecond;

  double get progress => totalBytes <= 0 ? 0 : (doneBytes / totalBytes).clamp(0.0, 1.0);

  bool get isActive =>
      state == TransferState.queued ||
      state == TransferState.running ||
      state == TransferState.paused ||
      state == TransferState.conflict;
}

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

enum ThemeSetting { system, light, dark }

enum LanguageSetting { system, zh, en }

enum TabBarPosition { top, left }

/// Initial scaling of a new viewer session.
enum DisplayScale { fit, original, stretch }

enum ProxyKind { none, socks5, http }

/// Explicit proxy for discovery, server APIs and relayed sessions.
@immutable
class ProxySettings {
  const ProxySettings({
    this.kind = ProxyKind.none,
    this.host = '',
    this.port = 0,
    this.username = '',
    this.password = '',
  });

  final ProxyKind kind;
  final String host;
  final int port;
  final String username;
  final String password;

  ProxySettings copyWith({
    ProxyKind? kind,
    String? host,
    int? port,
    String? username,
    String? password,
  }) => ProxySettings(
    kind: kind ?? this.kind,
    host: host ?? this.host,
    port: port ?? this.port,
    username: username ?? this.username,
    password: password ?? this.password,
  );

  @override
  bool operator ==(Object other) =>
      other is ProxySettings &&
      kind == other.kind &&
      host == other.host &&
      port == other.port &&
      username == other.username &&
      password == other.password;

  @override
  int get hashCode => Object.hash(kind, host, port, username, password);
}

/// Local approval policy for incoming requests.
enum ApprovalMode { fixedPasswordDirect, passwordDirect, alwaysConfirm }

@immutable
class AppSettings {
  const AppSettings({
    this.serverAddress = '',
    this.proxy = const ProxySettings(),
    this.theme = ThemeSetting.system,
    this.language = LanguageSetting.system,
    this.tabBarPosition = TabBarPosition.top,
    this.defaultQuality = QualityPreset.auto,
    this.keyboardMode = KeyboardMode.mapped,
    this.macShortcutMapping = true,
    this.defaultScale = DisplayScale.fit,
    this.showRemoteCursor = true,
    this.swapMouseButtons = false,
    this.openDisplayTabs = true,
    this.approvalMode = ApprovalMode.fixedPasswordDirect,
    this.defaultPermissions = const {
      Permission.view,
      Permission.input,
      Permission.clipboard,
      Permission.file,
    },
    this.otpLength = 6,
    this.launchAtLogin = false,
    this.toolbarPinned = false,
    this.toolbarPosition = 0.5,
    this.privacyNoticeDismissed = false,
    this.remoteDesktopExplained = false,
  });

  final String serverAddress;
  final ProxySettings proxy;
  final ThemeSetting theme;
  final LanguageSetting language;
  final TabBarPosition tabBarPosition;
  final QualityPreset defaultQuality;
  final KeyboardMode keyboardMode;

  /// Default modifier mapping for non-Mac controllers connected to a Mac.
  final bool macShortcutMapping;
  final DisplayScale defaultScale;
  final bool showRemoteCursor;
  final bool swapMouseButtons;

  /// Opens each display in its own tab when a new desktop session connects.
  final bool openDisplayTabs;

  /// Host side: which verified passwords may bypass a local confirmation.
  final ApprovalMode approvalMode;

  /// Host side: permissions pre-selected in the confirmation window.
  final Set<Permission> defaultPermissions;

  /// Length of the generated one-time password (6, 8 or 10).
  final int otpLength;

  /// Start with the operating system (applied by the service layer).
  final bool launchAtLogin;

  /// Viewer side: the session toolbar stays on screen instead of tucking away.
  final bool toolbarPinned;

  /// Viewer side: where the session toolbar sits along the top edge, from 0
  /// (at the left) to 1 (at the right).
  final double toolbarPosition;

  /// The person closed the first-run privacy notice that builds with a default
  /// server show on the home page.
  final bool privacyNoticeDismissed;

  /// The person read what to expect before opening Remote Desktop the first time.
  final bool remoteDesktopExplained;

  AppSettings copyWith({
    String? serverAddress,
    ProxySettings? proxy,
    ThemeSetting? theme,
    LanguageSetting? language,
    TabBarPosition? tabBarPosition,
    QualityPreset? defaultQuality,
    KeyboardMode? keyboardMode,
    bool? macShortcutMapping,
    DisplayScale? defaultScale,
    bool? showRemoteCursor,
    bool? swapMouseButtons,
    bool? openDisplayTabs,
    ApprovalMode? approvalMode,
    Set<Permission>? defaultPermissions,
    int? otpLength,
    bool? launchAtLogin,
    bool? toolbarPinned,
    double? toolbarPosition,
    bool? privacyNoticeDismissed,
    bool? remoteDesktopExplained,
  }) => AppSettings(
    serverAddress: serverAddress ?? this.serverAddress,
    proxy: proxy ?? this.proxy,
    theme: theme ?? this.theme,
    language: language ?? this.language,
    tabBarPosition: tabBarPosition ?? this.tabBarPosition,
    defaultQuality: defaultQuality ?? this.defaultQuality,
    keyboardMode: keyboardMode ?? this.keyboardMode,
    macShortcutMapping: macShortcutMapping ?? this.macShortcutMapping,
    defaultScale: defaultScale ?? this.defaultScale,
    showRemoteCursor: showRemoteCursor ?? this.showRemoteCursor,
    swapMouseButtons: swapMouseButtons ?? this.swapMouseButtons,
    openDisplayTabs: openDisplayTabs ?? this.openDisplayTabs,
    approvalMode: approvalMode ?? this.approvalMode,
    defaultPermissions: defaultPermissions ?? this.defaultPermissions,
    otpLength: otpLength ?? this.otpLength,
    launchAtLogin: launchAtLogin ?? this.launchAtLogin,
    toolbarPinned: toolbarPinned ?? this.toolbarPinned,
    toolbarPosition: toolbarPosition ?? this.toolbarPosition,
    privacyNoticeDismissed: privacyNoticeDismissed ?? this.privacyNoticeDismissed,
    remoteDesktopExplained: remoteDesktopExplained ?? this.remoteDesktopExplained,
  );
}

/// Host preferences; administrative metadata is supplied by the hosting process.
@immutable
class HostSecuritySettings {
  const HostSecuritySettings({
    this.idleDisconnectMinutes = 0,
    this.ipAllowlist = const [],
    this.lockOnSessionEnd = false,
    this.keepAwake = false,
    this.autoRecord = false,
    this.recordingDirectory = '',
    this.workspaceVirtualDisplay = false,
    this.allowRemoteVirtualDisplays = false,
    this.allowUnattendedCamera = false,
    this.fraudWarnings = true,
    this.serverIdleDisconnectMinutes = 0,
    this.managed = const {},
  });

  final int idleDisconnectMinutes;
  final List<String> ipAllowlist;
  final bool lockOnSessionEnd;
  final bool keepAwake;
  final bool autoRecord;
  final String recordingDirectory;
  final bool workspaceVirtualDisplay;
  final bool allowRemoteVirtualDisplays;
  final bool allowUnattendedCamera;

  /// Local preference for first-contact warnings and confirmation after a password change.
  /// Effective first-contact protection. A policy that disables it also adds
  /// `'fraudWarnings'` to [managed].
  final bool fraudWarnings;
  final int serverIdleDisconnectMinutes;
  final Set<String> managed;

  HostSecuritySettings copyWith({
    int? idleDisconnectMinutes,
    List<String>? ipAllowlist,
    bool? lockOnSessionEnd,
    bool? keepAwake,
    bool? autoRecord,
    String? recordingDirectory,
    bool? workspaceVirtualDisplay,
    bool? allowRemoteVirtualDisplays,
    bool? allowUnattendedCamera,
    bool? fraudWarnings,
    int? serverIdleDisconnectMinutes,
    Set<String>? managed,
  }) => HostSecuritySettings(
    idleDisconnectMinutes: idleDisconnectMinutes ?? this.idleDisconnectMinutes,
    ipAllowlist: ipAllowlist ?? this.ipAllowlist,
    lockOnSessionEnd: lockOnSessionEnd ?? this.lockOnSessionEnd,
    keepAwake: keepAwake ?? this.keepAwake,
    autoRecord: autoRecord ?? this.autoRecord,
    recordingDirectory: recordingDirectory ?? this.recordingDirectory,
    workspaceVirtualDisplay: workspaceVirtualDisplay ?? this.workspaceVirtualDisplay,
    allowRemoteVirtualDisplays: allowRemoteVirtualDisplays ?? this.allowRemoteVirtualDisplays,
    allowUnattendedCamera: allowUnattendedCamera ?? this.allowUnattendedCamera,
    fraudWarnings: fraudWarnings ?? this.fraudWarnings,
    serverIdleDisconnectMinutes: serverIdleDisconnectMinutes ?? this.serverIdleDisconnectMinutes,
    managed: managed ?? this.managed,
  );

  Map<String, Object?> toJson() => {
    'idleDisconnectMinutes': idleDisconnectMinutes,
    'ipAllowlist': ipAllowlist,
    'lockOnSessionEnd': lockOnSessionEnd,
    'keepAwake': keepAwake,
    'autoRecord': autoRecord,
    'recordingDirectory': recordingDirectory,
    if (workspaceVirtualDisplay) 'workspaceVirtualDisplay': true,
    if (allowRemoteVirtualDisplays) 'allowRemoteVirtualDisplays': true,
    if (allowUnattendedCamera) 'allowUnattendedCamera': true,
    if (!fraudWarnings) 'fraudWarnings': false,
    'serverIdleDisconnectMinutes': serverIdleDisconnectMinutes,
    'managed': managed.toList(),
  };

  factory HostSecuritySettings.fromJson(
    Map<String, dynamic> json,
  ) => HostSecuritySettings(
    idleDisconnectMinutes: json['idleDisconnectMinutes'] as int? ?? 0,
    ipAllowlist: List.unmodifiable(
      (json['ipAllowlist'] as List<dynamic>?)?.cast<String>() ?? const <String>[],
    ),
    lockOnSessionEnd: json['lockOnSessionEnd'] as bool? ?? false,
    keepAwake: json['keepAwake'] as bool? ?? false,
    autoRecord: json['autoRecord'] as bool? ?? false,
    recordingDirectory: json['recordingDirectory'] as String? ?? '',
    workspaceVirtualDisplay: json['workspaceVirtualDisplay'] as bool? ?? false,
    allowRemoteVirtualDisplays: json['allowRemoteVirtualDisplays'] as bool? ?? false,
    allowUnattendedCamera: json['allowUnattendedCamera'] as bool? ?? false,
    fraudWarnings: json['fraudWarnings'] as bool? ?? true,
    serverIdleDisconnectMinutes: json['serverIdleDisconnectMinutes'] as int? ?? 0,
    managed: Set.unmodifiable(
      (json['managed'] as List<dynamic>?)?.cast<String>() ?? const <String>[],
    ),
  );

  @override
  bool operator ==(Object other) =>
      other is HostSecuritySettings &&
      idleDisconnectMinutes == other.idleDisconnectMinutes &&
      listEquals(ipAllowlist, other.ipAllowlist) &&
      lockOnSessionEnd == other.lockOnSessionEnd &&
      keepAwake == other.keepAwake &&
      autoRecord == other.autoRecord &&
      recordingDirectory == other.recordingDirectory &&
      workspaceVirtualDisplay == other.workspaceVirtualDisplay &&
      allowRemoteVirtualDisplays == other.allowRemoteVirtualDisplays &&
      allowUnattendedCamera == other.allowUnattendedCamera &&
      fraudWarnings == other.fraudWarnings &&
      serverIdleDisconnectMinutes == other.serverIdleDisconnectMinutes &&
      setEquals(managed, other.managed);

  @override
  int get hashCode => Object.hash(
    idleDisconnectMinutes,
    Object.hashAll(ipAllowlist),
    lockOnSessionEnd,
    keepAwake,
    autoRecord,
    recordingDirectory,
    workspaceVirtualDisplay,
    allowRemoteVirtualDisplays,
    allowUnattendedCamera,
    fraudWarnings,
    serverIdleDisconnectMinutes,
    Object.hashAllUnordered(managed),
  );
}

/// The host-side reason for a completed incoming session.
@immutable
class HostSessionEnd {
  const HostSessionEnd({required this.sessionId, required this.reason, this.disconnectedBy});
  final String sessionId;

  /// A stable code from [HostSessionEndReason].
  final String reason;

  /// With [HostSessionEndReason.disconnectedByParticipant]: that controller's display name.
  final String? disconnectedBy;
}

/// Stable reasons for the end of an incoming session.
abstract final class HostSessionEndReason {
  /// The controller closed the session normally.
  static const normal = 'normal';

  /// The peer violated the session protocol.
  static const protocolError = 'protocol_error';

  /// The peer closed with an authentication failure.
  static const authFailed = 'auth_failed';

  /// The requested session or operation was forbidden.
  static const permissionDenied = KdErrorCode.permissionDenied;

  /// The host ended the inactive session after its configured timeout.
  static const idleTimeout = KdErrorCode.idleTimeout;

  /// One endpoint closed after an internal failure.
  static const internalError = 'internal_error';

  /// The local host operator disconnected the session.
  static const disconnectedByHost = KdErrorCode.disconnectedByHost;

  /// Another controller of this computer disconnected the session.
  static const disconnectedByParticipant = KdErrorCode.disconnectedByParticipant;

  /// The host app, service, or computer shut down.
  static const hostShutdown = KdErrorCode.hostShutdown;

  /// An administrator or a policy change ended the session.
  static const endedByPolicy = KdErrorCode.endedByPolicy;

  /// The connection was lost without an authenticated close.
  static const network = KdErrorCode.network;

  /// No recognized close reason was received.
  static const unknown = 'unknown';
}

/// An incoming connection refused by this host.
@immutable
class HostRejection {
  const HostRejection({required this.code, required this.at, this.sourceAddress});

  /// A coarse reason from [HostRejectionCode].
  final String code;

  /// Trusted source IP when available, without a port.
  final String? sourceAddress;

  /// Time of the refusal as recorded by the host.
  final DateTime at;
}

/// Stable refusal categories for the local host panel.
abstract final class HostRejectionCode {
  /// The IP allowlist blocks this address or requires a trusted source address.
  static const ipNotAllowed = 'ip_not_allowed';

  /// The host has no free incoming connection slots.
  static const connectionLimit = 'connection_limit';

  /// The host operator declined or local policy refused the request.
  static const permissionDenied = KdErrorCode.permissionDenied;

  /// The host did not confirm within the approval deadline.
  static const approvalTimeout = 'approval_timeout';

  /// Authentication failed. Details are private to the authentication exchange.
  static const authenticationFailed = 'authentication_failed';
}
