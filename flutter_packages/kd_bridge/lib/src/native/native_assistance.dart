import 'dart:async';
import 'dart:convert';

import '../../kd_bridge.dart';
import 'generated/api.dart' as rust;
import 'native_annotation.dart';
import 'native_session.dart';
import 'native_store.dart';

Set<SessionPermission> _grants(dynamic values) => Set.unmodifiable(
  (values as List<dynamic>).map(
    (value) => SessionPermission.values.byName(value as String),
  ),
);

/// Decodes the optional placement indicator from either host backend.
HostWorkspaceAdjustment? nativeWorkspaceAdjustment(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  return HostWorkspaceAdjustment(
    windowId: value['window_id'] as int,
    title: value['title'] as String,
    appName: value['app_name'] as String,
    virtualDisplay: value['virtual_display'] as bool? ?? false,
  );
}

/// Decodes the active display from direct host events and service snapshots.
HostVirtualDisplay? nativeHostVirtualDisplay(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  return HostVirtualDisplay(
    id: value['id'] as int,
    width: value['width'] as int,
    height: value['height'] as int,
  );
}

/// Decodes the screen that shows one application, as it comes in an event or a
/// reply: null where there is none.
AppViewDisplay? nativeAppViewDisplay(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  return AppViewDisplay(
    appViewId: value['app_view_id'] as int? ?? 0,
    id: value['id'] as int,
    width: value['width'] as int,
    height: value['height'] as int,
    hiDpi: value['hi_dpi'] as bool? ?? false,
    appName: value['app_name'] as String? ?? '',
    seamless: value['seamless'] as bool? ?? false,
  );
}

MatchedDisplay? nativeMatchedDisplay(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  return MatchedDisplay(
    id: value['id'] as int,
    width: value['width'] as int,
    height: value['height'] as int,
    hiDpi: value['hi_dpi'] as bool,
  );
}

/// Decodes the SDK's current and initial grants without a lossy enum conversion.
HostSessionInfo nativeHostStarted(rust.NativeEvent event) {
  final metadata = jsonDecode(event.text) as Map<String, dynamic>;
  return HostSessionInfo(
    sessionId: event.sessionId,
    controllerId: event.peerId,
    controllerName: metadata['peer_name'] as String,
    startedAt: metadata['started_at_ms'] == null
        ? DateTime.now()
        : DateTime.fromMillisecondsSinceEpoch(
            metadata['started_at_ms'] as int,
            isUtc: true,
          ),
    permissions: Set.unmodifiable(
      event.permissions.map(Permission.values.byName),
    ),
    sessionPermissions: _grants(metadata['session_permissions']),
    maxPermissions: _grants(metadata['max_permissions']),
    controllerPlatform:
        DevicePlatform.values
            .where((value) => value.name == metadata['controller_platform'])
            .firstOrNull ??
        DevicePlatform.unknown,
    path: nativeLinkPath(metadata['path']),
    directRoute: nativeDirectRoute(metadata['direct_route']),
    bytesSent: metadata['bytes_sent'] as int? ?? 0,
    bytesReceived: metadata['bytes_received'] as int? ?? 0,
    approval: metadata['approval'] == 'automatic'
        ? SessionApproval.automatic
        : SessionApproval.user,
    annotation: nativeAnnotationState(metadata['annotation']),
    virtualDisplay: nativeHostVirtualDisplay(metadata['virtual_display']),
    matchedDisplay: nativeMatchedDisplay(metadata['matched_display']),
    appView: nativeAppViewDisplay(metadata['app_view']),
    workspaceAdjustment: nativeWorkspaceAdjustment(
      metadata['workspace_adjustment'],
    ),
  );
}

/// Keeps the original ceiling while following live, authoritative permissions.
HostSessionInfo nativeHostUpdated(
  rust.NativeEvent event,
  HostSessionInfo old, [
  Map<String, dynamic>? metadata,
]) {
  metadata ??= jsonDecode(event.text) as Map<String, dynamic>;
  final permissions = _grants(metadata['session_permissions']);
  return HostSessionInfo(
    sessionId: old.sessionId,
    controllerId: old.controllerId,
    controllerName: old.controllerName,
    startedAt: old.startedAt,
    permissions: Set.unmodifiable(
      event.permissions.map(Permission.values.byName),
    ),
    sessionPermissions: permissions,
    maxPermissions: Set.unmodifiable({
      ...old.maxPermissions.where((grant) => grant != SessionPermission.camera),
      if (permissions.contains(SessionPermission.camera)) SessionPermission.camera,
    }),
    controllerPlatform: old.controllerPlatform,
    path: metadata.containsKey('path') ? nativeLinkPath(metadata['path']) : old.path,
    directRoute: metadata.containsKey('path')
        ? nativeDirectRoute(metadata['direct_route'])
        : old.directRoute,
    bytesSent: metadata['bytes_sent'] as int? ?? old.bytesSent,
    bytesReceived: metadata['bytes_received'] as int? ?? old.bytesReceived,
    approval: old.approval,
    annotation: metadata.containsKey('annotation')
        ? nativeAnnotationState(metadata['annotation'])
        : old.annotation,
    virtualDisplay: metadata.containsKey('virtual_display')
        ? nativeHostVirtualDisplay(metadata['virtual_display'])
        : old.virtualDisplay,
    matchedDisplay: metadata.containsKey('matched_display')
        ? nativeMatchedDisplay(metadata['matched_display'])
        : old.matchedDisplay,
    appView: metadata.containsKey('app_view')
        ? nativeAppViewDisplay(metadata['app_view'])
        : old.appView,
    workspaceAdjustment: metadata.containsKey('workspace_adjustment')
        ? nativeWorkspaceAdjustment(metadata['workspace_adjustment'])
        : old.workspaceAdjustment,
  );
}

/// Adapts host assistance metadata without accessing desktop devices.
class NativeClientAssistance implements ClientAssistance, HostAgentAccess {
  NativeClientAssistance({
    required this.store,
    required this.call,
    required this.connect,
  }) : _enabled = store.agentEnabled;

  final NativeStore store;
  final Future<String> Function(String) call;
  final Future<RemoteSession> Function(Map<String, Object?>) connect;
  final _enabledChanges = StreamController<bool>.broadcast();
  final _pausedChanges = StreamController<bool>.broadcast();
  final _confirmations = StreamController<AgentConfirmation>.broadcast();
  final _pending = <String, AgentConfirmation>{};
  final _closed = StreamController<String>.broadcast();
  final _lanChanges = StreamController<bool>.broadcast();
  final _activityChanges = StreamController<List<AgentActivity>>.broadcast();
  final _activity = <AgentActivity>[];
  Future<void> _policy = Future.value();
  bool _enabled;
  bool _paused = false;

  Future<dynamic> _request(Map<String, Object?> request) async =>
      jsonDecode(await nativeCall(() => call(jsonEncode(request))));

  void _setEnabled(bool enabled) {
    if (_enabled != enabled) {
      _enabled = enabled;
      _enabledChanges.add(enabled);
    }
    if (!enabled) _closePending();
  }

  void _setPaused(bool paused) {
    if (_paused != paused) {
      _paused = paused;
      _pausedChanges.add(paused);
    }
  }

  void _closePending([String? sessionId]) {
    final ids = _pending.values
        .where((value) => sessionId == null || value.sessionId == sessionId)
        .map((value) => value.id)
        .toList();
    for (final id in ids) {
      _pending.remove(id);
      _closed.add(id);
    }
  }

  /// Receives the SDK's aggregate pause state and one-shot confirmations.
  void receive(rust.NativeEvent event) {
    switch (event.kind) {
      case 'lan_discovery':
        final enabled = jsonDecode(event.text) as bool;
        if (store.lanDiscovery != enabled) {
          store.lanDiscovery = enabled;
          _lanChanges.add(enabled);
        }
      case 'agent_enabled':
        _setEnabled(jsonDecode(event.text) as bool);
      case 'agent_paused':
        _setPaused(jsonDecode(event.text) as bool);
      case 'agent_confirmation':
        final value = jsonDecode(event.text) as Map<String, dynamic>;
        final confirmation = AgentConfirmation(
          id: value['id'] as String,
          sessionId: event.sessionId,
          peerName: value['peer_name'] as String,
          method: value['method'] as String,
          summary: value['summary'] as String,
          requestedAt: DateTime.fromMillisecondsSinceEpoch(
            value['requested_at_ms'] as int,
            isUtc: true,
          ),
          expiresAt: DateTime.fromMillisecondsSinceEpoch(
            value['expires_at_ms'] as int,
            isUtc: true,
          ),
        );
        if (_pending.containsKey(confirmation.id)) return;

        _pending[confirmation.id] = confirmation;
        _confirmations.add(confirmation);
      case 'agent_stopped':
        _closePending(event.sessionId);
      case 'agent_confirmation_closed':
        _pending.remove(event.text);
        _closed.add(event.text);
      case 'agent_activity':
        final value = jsonDecode(event.text) as Map<String, dynamic>;
        _activity.insert(
          0,
          AgentActivity(
            sessionId: event.sessionId,
            peerName: value['peer_name'] as String,
            method: value['method'] as String,
            allowed: value['allowed'] as bool,
            at: DateTime.fromMillisecondsSinceEpoch(
              value['at_ms'] as int,
              isUtc: true,
            ),
          ),
        );
        if (_activity.length > 50) _activity.removeRange(50, _activity.length);
        _activityChanges.add(currentAgentActivity);
    }
  }

  Future<void> _changePolicy(Future<void> Function() change) {
    final next = _policy.catchError((Object _) {}).then((_) => change());
    _policy = next;
    return next;
  }

  @override
  bool get agentEnabled => _enabled;
  @override
  Stream<bool> get agentEnabledChanges => _enabledChanges.stream;
  @override
  Future<void> setAgentEnabled(bool enabled) => _changePolicy(() async {
    await _request({'kind': 'agent_enabled', 'enabled': enabled});
    _setEnabled(enabled);
    if (!enabled) {
      _closePending();
      _setPaused(false);
    }
    store.agentEnabled = enabled;
    await store.save();
  });

  @override
  Stream<AgentConfirmation> get agentConfirmations => _confirmations.stream;
  @override
  Future<void> answerAgentConfirmation(String id, {required bool allow}) async {
    if (_pending.remove(id) == null) {
      throw const KdError(
        'timeout',
        'The agent confirmation expired or was answered',
      );
    }
    await _request({'kind': 'agent_answer', 'id': id, 'allow': allow});
  }

  @override
  bool get agentPaused => _paused;
  @override
  Stream<bool> get agentPausedChanges => _pausedChanges.stream;

  @override
  List<AgentActivity> get currentAgentActivity => List.unmodifiable(_activity);
  @override
  Stream<List<AgentActivity>> get agentActivity => _activityChanges.stream;

  @override
  Future<void> setHostPermissions(
    String sessionId,
    Set<SessionPermission> permissions,
  ) async {
    await _request({
      'kind': 'host_permissions',
      'session_id': sessionId,
      'permissions': permissions.map((permission) => permission.name).toList(),
    });
  }

  @override
  Future<void> setLanDiscovery(bool enabled) => _changePolicy(() async {
    await _request({'kind': 'lan_discovery', 'enabled': enabled});
    final previous = store.lanDiscovery;
    store.lanDiscovery = enabled;
    await store.save();
    if (previous != enabled) _lanChanges.add(enabled);
  });

  @override
  Future<List<LanDevice>> discoverLan() async {
    final values = await _request({'kind': 'discover_lan'}) as List<dynamic>;
    return values
        .map((value) {
          final device = value as Map<String, dynamic>;
          return LanDevice(
            id: device['id'] as String,
            name: device['name'] as String,
            fingerprint: device['fingerprint'] as String,
            addresses: List<String>.from(device['addresses'] as List<dynamic>),
          );
        })
        .toList(growable: false);
  }

  @override
  bool get lanDiscoveryEnabled => store.lanDiscovery;
  @override
  Stream<bool> get lanDiscoveryChanges => _lanChanges.stream;
  @override
  Stream<String> get agentConfirmationsClosed => _closed.stream;

  @override
  Future<RemoteSession> connectLan(
    LanDevice device, {
    String? password,
    bool viewOnly = false,
    bool acceptNewPeerKey = false,
  }) => connect(
    nativeLanConnectPayload(
      device,
      ConnectRequest(
        peerId: device.id,
        password: password,
        viewOnly: viewOnly,
        acceptNewPeerKey: acceptNewPeerKey,
      ),
    ),
  );

  @override
  Future<void> wake(String deviceId) async {
    await _request({'kind': 'wake', 'id': deviceId});
  }

  @override
  Future<GuestShare> createGuestShare({
    required Set<SessionPermission> permissions,
    Duration ttl = const Duration(minutes: 5),
  }) async {
    final value =
        await _request({
              'kind': 'guest_create',
              'permissions': permissions.map((permission) => permission.name).toList(),
              'ttl_seconds': ttl.inSeconds,
            })
            as Map<String, dynamic>;
    return GuestShare(
      url: value['url'] as String,
      expiresAt: DateTime.parse(value['expires_at'] as String),
      permissions: (value['permissions'] as List<dynamic>)
          .map((name) => SessionPermission.values.byName(name as String))
          .toSet(),
    );
  }

  @override
  Future<RemoteSession> connectGuest(
    String url, {
    String? password,
    bool acceptNewPeerKey = false,
  }) => connect(
    nativeGuestConnectPayload(
      url,
      ConnectRequest(
        peerId: url,
        password: password,
        acceptNewPeerKey: acceptNewPeerKey,
      ),
    ),
  );

  Future<void> dispose() async {
    _pending.clear();
    await Future.wait([
      _enabledChanges.close(),
      _pausedChanges.close(),
      _confirmations.close(),
      _closed.close(),
      _lanChanges.close(),
      _activityChanges.close(),
    ]);
  }
}

/// Wire parameters for a native LAN handshake.
Map<String, Object?> nativeLanConnectPayload(LanDevice device, ConnectRequest request) => {
  'kind': 'connect_lan',
  'password': request.password,
  'view_only': request.viewOnly,
  'accept_new_peer_key': request.acceptNewPeerKey,
  'device': {
    'id': device.id,
    'name': device.name,
    'fingerprint': device.fingerprint,
    'addresses': device.addresses,
  },
};

/// Wire parameters for a native guest handshake.
Map<String, Object?> nativeGuestConnectPayload(String url, ConnectRequest request) => {
  'kind': 'connect_guest',
  'url': url,
  'password': request.password,
  'accept_new_peer_key': request.acceptNewPeerKey,
};
