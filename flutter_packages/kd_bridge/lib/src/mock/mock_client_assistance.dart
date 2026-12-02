import 'dart:async';

import '../api/assistance.dart';
import '../api/client.dart';
import '../api/errors.dart';
import '../api/models.dart';
import '../api/session.dart';
import 'mock_options.dart';
import 'mock_session.dart';

/// LAN, sharing and host controls without network or operating-system side effects.
mixin MockClientAssistance on KubeDeskClient implements ClientAssistance {
  MockOptions get options;

  /// Account the mock pretends to be signed in with; null makes guest links
  /// fail with `not_signed_in`.
  String? get signedInAccount;

  bool mockDiscoveryEnabled = false;
  final _discoveryEvents = StreamController<bool>.broadcast();

  /// The host ID guest links point to; the local device when null. A scripted
  /// ID such as `pw-desk` makes a guest link ask for a password.
  String? mockGuestHostId;

  /// What [discoverLan] finds. The first entry keeps its ID stable for tests.
  List<LanDevice> mockLanDevices = const [
    LanDevice(
      id: 'lan-example',
      name: 'Example desktop',
      fingerprint: 'mock-fingerprint',
      addresses: ['192.0.2.1:5000'],
    ),
    LanDevice(
      id: 'lan-studio',
      name: 'Studio workstation',
      fingerprint: '7d1c 94ab 03e6 5f28',
      addresses: ['192.0.2.24:5000', '[2001:db8::24]:5000'],
    ),
    LanDevice(
      id: 'pw-lan-laptop',
      name: 'Guest room laptop',
      fingerprint: 'c4a0 6be1 98d2 17f3',
      addresses: ['192.0.2.57:5000'],
    ),
  ];

  /// Device IDs [wake] reports as `not_found`: no address was remembered
  /// because the device never connected before.
  final Set<String> mockWakeUnknown = {'front-desk'};
  final List<String> mockWakeRequests = [];
  final Map<String, GuestShare> _shares = {};
  int _shareSequence = 0;

  /// Null refuses guest access; tests/previews supply the receiving host's decision.
  Future<bool> Function(GuestShare share)? guestApproval;
  void applyMockHostPermissions(String id, Set<SessionPermission> permissions);

  @override
  Future<void> setHostPermissions(String sessionId, Set<SessionPermission> permissions) async =>
      applyMockHostPermissions(sessionId, permissions);
  @override
  Future<void> setLanDiscovery(bool enabled) async {
    if (mockDiscoveryEnabled == enabled) return;
    mockDiscoveryEnabled = enabled;
    if (!_discoveryEvents.isClosed) _discoveryEvents.add(enabled);
  }

  @override
  bool get lanDiscoveryEnabled => mockDiscoveryEnabled;
  @override
  Stream<bool> get lanDiscoveryChanges => _discoveryEvents.stream;

  /// Closes the streams; part of the client's `dispose`.
  void disposeClientAssistance() => unawaited(_discoveryEvents.close());

  @override
  Future<List<LanDevice>> discoverLan() async {
    await mockWait(options.stepDelay * 2);
    return List.unmodifiable(mockLanDevices);
  }

  @override
  Future<RemoteSession> connectLan(
    LanDevice device, {
    String? password,
    bool viewOnly = false,
    bool acceptNewPeerKey = false,
  }) => connect(
    ConnectRequest(
      peerId: device.id,
      path: ConnectPath.direct,
      password: password,
      viewOnly: viewOnly,
      acceptNewPeerKey: acceptNewPeerKey,
    ),
  );
  @override
  Future<void> wake(String deviceId) async {
    await mockWait(options.stepDelay);
    if (mockWakeUnknown.contains(deviceId.toLowerCase())) {
      throw const KdError(KdErrorCode.notFound, 'No network address remembered for this device');
    }
    mockWakeRequests.add(deviceId);
  }

  @override
  Future<GuestShare> createGuestShare({
    required Set<SessionPermission> permissions,
    Duration ttl = const Duration(minutes: 5),
  }) async {
    await mockWait(options.stepDelay);
    if (signedInAccount == null) {
      throw const KdError(KdErrorCode.notSignedIn, 'Guest links need a signed-in account');
    }
    if (permissions.isEmpty || ttl.inSeconds < 1 || ttl.inSeconds > 3600) {
      throw const KdError('invalid_argument', 'Invalid guest scope or expiry');
    }
    final url = Uri(
      scheme: 'kubedesk',
      host: 'guest',
      queryParameters: {
        'server': 'https://example.com',
        'id': mockGuestHostId ?? localDevice.id ?? 'guest-device',
        'code': 'mock-${++_shareSequence}',
      },
    ).toString();
    final share = GuestShare(
      url: url,
      expiresAt: DateTime.now().add(ttl),
      permissions: Set.unmodifiable(permissions),
    );
    _shares[url] = share;
    return share;
  }

  @override
  Future<RemoteSession> connectGuest(
    String url, {
    String? password,
    bool acceptNewPeerKey = false,
  }) async {
    final share = _shares[url];
    if (share == null || !DateTime.now().isBefore(share.expiresAt)) {
      _shares.remove(url);
      throw const KdError('rejected', 'Share expired or already used');
    }
    // Authentication comes first and leaves the link usable for a retry with a
    // password or a confirmed key; the host's decision consumes it.
    final session = await connect(
      ConnectRequest(
        peerId: Uri.parse(url).queryParameters['id']!,
        password: password,
        acceptNewPeerKey: acceptNewPeerKey,
      ),
    );
    _shares.remove(url);
    if (!await (guestApproval?.call(share) ?? Future.value(false))) {
      await session.close();
      throw const KdError('rejected', 'Receiving host declined guest access');
    }
    if (session is MockRemoteSession) session.simulatePermissions(share.permissions);
    return session;
  }
}
