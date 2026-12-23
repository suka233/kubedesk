import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/generated/frb_generated.dart';

class FakeDiscoveryProbe implements rust.DiscoveryProbe {
  FakeDiscoveryProbe(this.api);

  final FakeSettingsApi api;

  @override
  Future<rust.DiscoveryInfo> fetch({required String address, String? proxy}) async {
    api.probes.add((address: address, proxy: proxy));
    return rust.DiscoveryInfo(
      address: address,
      serverKey: api.presentedKey ?? api.embeddedKey,
      selfSignedTls: api.presentedSelfSignedTls,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeSettingsApi implements KdRustApi {
  final events = StreamController<rust.NativeEvent>.broadcast();
  final hostCalls = <Map<String, Object?>>[];
  bool service = false;
  Map<String, Object?>? backgroundStatus;
  String embeddedServer = 'https://example.com';
  String embeddedKey = base64Encode(List.filled(32, 1));
  String? presentedKey;
  bool presentedSelfSignedTls = false;
  bool settingsLocked = false;
  String? switchUnavailable;
  rust.BridgeError? startError;
  rust.ClientInfo? localStart;
  rust.ClientInfo? clientBeforeStartReply;
  rust.SessionInfo? connectReply;
  Future<void>? connectGate;
  Future<rust.SessionInfo> Function(String, Map<String, dynamic>)? onConnectAssistance;
  final cancelledConnects = <String>[];
  rust.BridgeError? connectError;
  String? connectPreferredVideoCodec;
  bool? connectDeferredDisplay;
  bool? connectTunnelOnly;
  Future<void> Function(rust.SessionCommand)? onSessionCommand;
  Future<String> Function(Map<String, dynamic>)? onFeatureCall;
  Future<String>? accountRestore;
  Future<String> Function(Map<String, dynamic>)? onAccountCall;
  int reconnectRequests = 0;
  final starts = <({String server, List<int>? key, String? proxy})>[];
  final probes = <({String address, String? proxy})>[];

  void install() => KdRust.initMock(api: this);

  Future<void> dispose() async {
    await events.close();
    KdRust.dispose();
  }

  @override
  void crateApiPrepareSettingsDirectory({required String path}) {}

  @override
  rust.DiscoveryProbe crateApiCreateDiscoveryProbe() => FakeDiscoveryProbe(this);

  @override
  String crateApiDefaultServer() => embeddedServer;

  @override
  String crateApiDefaultServerPublicKey() => embeddedKey;

  @override
  String crateApiServerFingerprint({required List<int> key}) => 'server-fingerprint';

  @override
  Stream<rust.NativeEvent> crateApiEvents() {
    scheduleMicrotask(
      () => events.add(
        const rust.NativeEvent(
          kind: 'ready',
          sessionId: '',
          operationId: '',
          text: '',
          permissions: [],
          peerId: '',
        ),
      ),
    );
    return events.stream;
  }

  @override
  Future<rust.ClientInfo> crateApiStart({
    required String dataDir,
    required String server,
    Uint8List? serverKey,
    required String approvalMode,
    required int otpLength,
    required List<String> permissions,
    required bool agentEnabled,
    required bool lanDiscovery,
    String? proxy,
  }) async {
    starts.add((server: server, key: serverKey, proxy: proxy));
    if (service) {
      events.add(
        rust.NativeEvent(
          kind: 'service_mode',
          sessionId: '',
          operationId: '',
          text: jsonEncode({
            'enabled': true,
            'app_device_id': 'app-device',
            'app_fingerprint': 'app-fingerprint',
            'server': embeddedServer,
            'server_key': base64Decode(embeddedKey),
          }),
          permissions: const [],
          peerId: '',
        ),
      );
    }
    if (clientBeforeStartReply case final info?) {
      emit('client', '', client: info);
      await Future<void>.delayed(Duration.zero);
    }
    return localStart ??
        rust.ClientInfo(
          deviceId: service ? 'service-device' : 'device-one',
          fingerprint: service ? 'service-fingerprint' : 'device-fingerprint',
          status: service || server.isNotEmpty ? 'online' : 'offline',
          oneTimePassword: service ? 'service-once' : '',
          hasFixedPassword: service,
          startError: startError,
        );
  }

  @override
  Future<String> crateApiAccountCall({required String payload}) async {
    final call = onAccountCall;
    if (call != null) return call(jsonDecode(payload) as Map<String, dynamic>);
    return accountRestore ?? 'null';
  }

  @override
  Future<void> crateApiReconnectServer() async {
    reconnectRequests++;
  }

  @override
  Future<rust.SessionInfo> crateApiConnect({
    required String operationId,
    required String peerId,
    String? password,
    required bool rememberPassword,
    required String path,
    required bool viewOnly,
    required bool acceptNewKey,
    required String connectCode,
    required bool cursorFollow,
    String? preferredVideoCodec,
    required bool deferDisplaySelection,
    required bool tunnelOnly,
  }) async {
    connectPreferredVideoCodec = preferredVideoCodec;
    connectDeferredDisplay = deferDisplaySelection;
    connectTunnelOnly = tunnelOnly;
    if (connectGate case final gate?) await gate;
    if (connectError case final error?) throw error;
    return connectReply!;
  }

  @override
  Future<rust.SessionInfo> crateApiConnectAssistance({
    required String operationId,
    required String payload,
  }) => onConnectAssistance!(operationId, jsonDecode(payload) as Map<String, dynamic>);

  @override
  Future<void> crateApiCancelConnect({required String operationId}) async {
    cancelledConnects.add(operationId);
  }

  @override
  Future<void> crateApiSessionCommand({
    required String sessionId,
    required rust.SessionCommand command,
  }) async {
    await onSessionCommand?.call(command);
  }

  @override
  Future<String> crateApiFeatureCall({required String sessionId, required String payload}) =>
      onFeatureCall!(jsonDecode(payload) as Map<String, dynamic>);

  @override
  Future<void> crateApiStop() async {}

  @override
  Future<String> crateApiRefreshPassword() async {
    hostCalls.add({'kind': 'refresh'});
    return 'service-rotated';
  }

  @override
  Future<void> crateApiSetFixedPassword({String? password}) async {
    hostCalls.add({'kind': 'fixed', 'password': password});
  }

  @override
  Future<void> crateApiDisconnectHost({required String sessionId}) async {
    hostCalls.add({'kind': 'disconnect', 'id': sessionId});
  }

  @override
  Future<String> crateApiClientAssistance({required String payload}) async {
    final request = jsonDecode(payload) as Map<String, dynamic>;
    // A Linux client asks once at startup; answer like an X11 desktop that can host.
    if (request['kind'] == 'host_platform_support') {
      return jsonEncode({'level': 'experimental', 'sessionType': 'x11', 'reason': null});
    }
    if (request['kind'] == 'background_status') {
      return jsonEncode(backgroundStatus ?? {'available': service, 'enabled': service});
    }
    hostCalls.add(request);
    if (request['kind'] == 'settings_check' && settingsLocked) {
      throw const rust.BridgeError(code: 'settings_locked', message: 'PIN required');
    }
    if (request['kind'] == 'control_switch_availability') return jsonEncode(switchUnavailable);
    return 'null';
  }

  void emit(
    String kind,
    String text, {
    String sessionId = '',
    String operationId = '',
    rust.SessionInfo? session,
    rust.ClientInfo? client,
    rust.IncomingInfo? incoming,
  }) {
    events.add(
      rust.NativeEvent(
        kind: kind,
        text: text,
        sessionId: sessionId,
        operationId: operationId,
        permissions: [],
        peerId: '',
        session: session,
        client: client,
        incoming: incoming,
      ),
    );
  }

  @override
  Future<void> crateApiApprove({
    required int requestId,
    required bool allow,
    required List<String> permissions,
  }) async {
    hostCalls.add({
      'kind': 'approve',
      'id': requestId,
      'allow': allow,
      'permissions': permissions,
    });
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
