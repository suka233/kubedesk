import 'client.dart';
import 'errors.dart';
import 'models.dart';
import 'session.dart';

/// Exact independently switchable grants used by native feature channels.
enum SessionPermission {
  view,
  input,
  clipboardRead,
  clipboardWrite,
  fileRead,
  fileWrite,
  audio,
  voice,
  camera,
  restart,
  privacy,
  chat,
  terminal,
  tunnel,
  annotation,
}

enum RemotePowerAction { lock, logout, restart }

class AssistanceState {
  const AssistanceState({
    this.audioEnabled = false,
    this.volume = 1,
    this.privacyEnabled = false,
    this.recordingPath,
    this.recordingRequired = false,
    this.waitingRestart = false,
    this.privacyBlocksInput = false,
  });
  final bool audioEnabled;
  final double volume;
  final bool privacyEnabled;
  final String? recordingPath;
  final bool recordingRequired;
  final bool waitingRestart;

  /// Whether privacy mode also blocks the host's local keyboard and mouse.
  final bool privacyBlocksInput;
}

class LanDevice {
  const LanDevice({
    required this.id,
    required this.name,
    required this.fingerprint,
    required this.addresses,
  });
  final String id;
  final String name;

  /// An untrusted hint to compare with the authenticated identity.
  final String fingerprint;
  final List<String> addresses;
}

class GuestShare {
  const GuestShare({required this.url, required this.expiresAt, required this.permissions});
  final String url;
  final DateTime expiresAt;
  final Set<SessionPermission> permissions;

  /// Routes likely guest links to the guest connection flow for core validation.
  static bool looksLikeLink(String text) {
    final link = text.trim();
    if (link.toLowerCase().startsWith('kubedesk://guest')) return true;
    final uri = Uri.tryParse(link);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty &&
        uri.path.startsWith('/g/');
  }
}

/// Optional native adapter contract; interfaces and mocks do not open OS devices.
abstract interface class SessionAssistance {
  AssistanceState get assistanceState;
  Stream<AssistanceState> get assistanceChanges;
  Set<SessionPermission> get grantedPermissions;
  Stream<Set<SessionPermission>> get permissionChanges;
  Future<void> setAudio({required bool enabled, double? volume});
  Future<void> setPrivacy({required bool enabled, bool blockLocalInput = false});
  Future<void> power(RemotePowerAction action, {bool reconnect = false});
  Future<void> startRecording(String path);
  Future<void> stopRecording();
}

abstract interface class ClientAssistance {
  Future<void> setHostPermissions(String sessionId, Set<SessionPermission> permissions);
  Future<void> setLanDiscovery(bool enabled);

  /// The persisted discovery choice, readable after a restart.
  bool get lanDiscoveryEnabled;
  Stream<bool> get lanDiscoveryChanges;
  Future<List<LanDevice>> discoverLan();

  /// Authenticates exactly like [KubeDeskClient.connect]; retry with the
  /// password or [acceptNewPeerKey] after `password_required` / `peer_key_changed`.
  Future<RemoteSession> connectLan(
    LanDevice device, {
    String? password,
    bool viewOnly = false,
    bool acceptNewPeerKey = false,
  });
  Future<void> wake(String deviceId);
  Future<GuestShare> createGuestShare({
    required Set<SessionPermission> permissions,
    Duration ttl = const Duration(minutes: 5),
  });

  /// Resolving a share must retain the receiving host's confirmation policy.
  Future<RemoteSession> connectGuest(
    String url, {
    String? password,
    bool acceptNewPeerKey = false,
  });
}

/// Optional capability of a controller-side [RemoteSession]: link health and
/// whether the remote device can actually apply the input it granted.
abstract interface class SessionHealth {
  LinkStatus get linkStatus;
  Stream<LinkStatus> get linkStatusChanges;
  HostInputStatus get hostInputStatus;
  Stream<HostInputStatus> get hostInputStatusChanges;

  /// Whether the host's macOS login is locked. Null when the host has no report.
  bool? get macosScreenLocked;
  Stream<bool?> get macosScreenLockedChanges;
}

/// Optional capability of a desktop [KubeDeskClient]: the host-side panel.
abstract interface class HostPanel {
  /// Who hosts incoming sessions; switches without restarting the app when a
  /// background service starts or stops.
  HostBackend get hostBackend;
  Stream<HostBackend> get hostBackendChanges;

  /// Whether this login can manage the installed background service.
  HostServiceConnection get hostServiceConnection;
  Stream<HostServiceConnection> get hostServiceConnectionChanges;

  /// Public information from the installed Windows service, when available.
  WindowsHostStatus? get hostServiceStatus;
  Stream<WindowsHostStatus?> get hostServiceStatusChanges;

  /// The app's own controller identity while the service manages hosting.
  /// Null until available, or when the app hosts.
  LocalDevice? get applicationDevice;

  /// Chat with the controller of one incoming session. Messages stay
  /// available until the session ends; sending afterwards fails.
  Chat hostChat(String sessionId);

  /// Live controller activity across incoming sessions.
  Stream<HostActivity> get hostActivity;

  /// Completion diagnostics for incoming sessions, including policy expiry.
  Stream<HostSessionEnd> get hostSessionEnds;

  /// Live, local notifications for refused incoming connection attempts.
  Stream<HostRejection> get hostRejections;
}

extension RemoteSessionHealth on RemoteSession {
  /// Null when this session cannot report health.
  SessionHealth? get health {
    final value = this;
    return value is SessionHealth ? value as SessionHealth : null;
  }
}

extension KubeDeskClientHostPanel on KubeDeskClient {
  /// Null on platforms without a host panel.
  HostPanel? get hostPanel {
    final value = this;
    return value is HostPanel ? value as HostPanel : null;
  }
}

extension RemoteSessionAssistance on RemoteSession {
  SessionAssistance get assistance {
    final value = this;
    if (value is SessionAssistance) return value as SessionAssistance;
    throw const KdError('unsupported', 'Assistance adapter is unavailable');
  }
}

extension KubeDeskClientAssistance on KubeDeskClient {
  ClientAssistance get assistance {
    final value = this;
    if (value is ClientAssistance) return value as ClientAssistance;
    throw const KdError('unsupported', 'Assistance adapter is unavailable');
  }
}
