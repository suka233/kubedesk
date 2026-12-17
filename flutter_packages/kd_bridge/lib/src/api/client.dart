import 'dart:async';

import 'assistance.dart';
import 'cast.dart';
import 'errors.dart';
import 'kvm.dart';
import 'models.dart';
import 'qr.dart';
import 'second_screen.dart';
import 'session.dart';

/// Optional Android foreground screen-sharing control.
abstract interface class PhoneHostClient {
  bool get isScreenSharing;
  Future<void> setScreenSharing(bool enabled);
}

/// Optional: clients that know whether the build ships a default server.
abstract interface class DefaultServerClient {
  /// True when this build ships a default server and the configured server is that one.
  bool get usesDefaultServer;
}

extension KubeDeskDefaultServer on KubeDeskClient {
  /// False for clients that do not know a default server.
  bool get usingDefaultServer {
    final client = this;
    return client is DefaultServerClient && (client as DefaultServerClient).usesDefaultServer;
  }
}

/// The single entry point from the user interface into the core.
///
/// [instance] is injected at start-up with either the mock or the native
/// implementation.
/// A cancellable asynchronous operation. Cancellation is idempotent.
class ClientAttempt<T> {
  ClientAttempt(this.result, this.cancel);
  final Future<T> result;
  final Future<void> Function() cancel;
}

abstract class KubeDeskClient {
  static late KubeDeskClient instance;

  CastApi get cast;
  SecondScreenApi get secondScreen;

  Future<void> start({required String dataDir});

  KvmApi get kvm;

  // Server and identity ----------------------------------------------------

  Stream<ServerStatus> get serverStatus;
  ServerStatus get currentServerStatus;
  LocalDevice get localDevice;

  /// Requests an immediate server retry and returns once the request is queued.
  Future<void> reconnectServer();

  // Host side --------------------------------------------------------------

  /// Current one-time password.
  String get oneTimePassword;
  Future<String> refreshOneTimePassword();

  /// Sets the fixed password; `null` clears it.
  Future<void> setFixedPassword(String? password);
  bool get hasFixedPassword;
  Stream<bool> get fixedPasswordChanges;

  /// Requests that need a local decision.
  Stream<IncomingRequest> get incomingRequests;

  /// Sessions in which someone controls this machine right now.
  Stream<List<HostSessionInfo>> get hostSessions;
  List<HostSessionInfo> get currentHostSessions;
  Future<void> disconnectHostSession(String sessionId);

  /// State of the operating-system permissions the host side needs.
  Stream<SystemPermissionStatus> get systemPermissions;
  Future<SystemPermissionStatus> checkSystemPermissions();

  /// Opens the system settings page for [permission].
  Future<void> openSystemSettings(SystemPermission permission);

  // Controller side --------------------------------------------------------

  /// Throws [KdError] on failure.
  Future<RemoteSession> connect(ConnectRequest request);

  /// Whether this peer has a fixed password saved locally for the current server.
  Future<bool> hasSavedPassword(String peerId);

  /// Removes this peer's saved password for the current server.
  Future<void> forgetPassword(String peerId);

  /// Native implementations cancel the handshake; the fallback closes a late result.
  ClientAttempt<RemoteSession> beginConnect(ConnectRequest request) => _attempt(connect(request));

  /// Starts a LAN handshake that can be cancelled before a session exists.
  ClientAttempt<RemoteSession> beginConnectLan(LanDevice device, ConnectRequest request) =>
      _attempt(
        assistance.connectLan(
          device,
          password: request.password,
          viewOnly: request.viewOnly,
          acceptNewPeerKey: request.acceptNewPeerKey,
        ),
      );

  /// Starts a guest handshake that can be cancelled before a session exists.
  ClientAttempt<RemoteSession> beginConnectGuest(String url, ConnectRequest request) => _attempt(
    assistance.connectGuest(
      url,
      password: request.password,
      acceptNewPeerKey: request.acceptNewPeerKey,
    ),
  );

  ClientAttempt<RemoteSession> _attempt(Future<RemoteSession> result) {
    var cancelled = false;
    final pending = result.then((session) async {
      if (cancelled) {
        await session.close();
        throw const KdError('cancelled', 'Connection cancelled');
      }
      return session;
    });
    return ClientAttempt(pending, () async {
      cancelled = true;
    });
  }

  /// Contacts [address] and reports its fingerprint; throws [KdError].
  Future<ServerProbe> probeServer(String address);

  /// Native implementations close the discovery request on cancellation.
  ClientAttempt<ServerProbe> beginProbe(String address) =>
      ClientAttempt(probeServer(address), () async {});
  Future<void> trustServer(String address, String fingerprint);

  Stream<List<RecentConnection>> get recentConnections;
  List<RecentConnection> get currentRecentConnections;
  Future<void> removeRecentConnection(String peerId);

  // QR codes ---------------------------------------------------------------

  /// Interprets the text of a scanned QR code. Throws [KdError] with
  /// `KdErrorCode.invalidQr` or `KdErrorCode.qrExpired`.
  /// Administrator QR details require a signed-in administrator account.
  Future<QrAction> resolveQr(String payload);

  /// Approves the web sign-in described by a [QrWebLogin]. A server rejection with
  /// [KdErrorCode.qrApproverUntrusted] leaves the request pending.
  Future<void> approveWebLogin(String requestId);

  /// Rejects the web sign-in described by a [QrWebLogin] with the same account requirements.
  Future<void> rejectWebLogin(String requestId);

  /// Text for a QR code that lets another device connect to this one without
  /// typing the ID and password. The code is short-lived; call again to get
  /// a fresh one.
  Future<String> createConnectQr();

  // Settings ---------------------------------------------------------------

  Future<AppSettings> loadSettings();
  Future<void> saveSettings(AppSettings settings);
}
