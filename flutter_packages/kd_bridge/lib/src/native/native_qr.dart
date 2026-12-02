import '../../kd_bridge.dart';

/// Server-scoped QR operations using the SDK account for authenticated calls.
class NativeQr {
  NativeQr({
    required this.server,
    required this.fingerprint,
    required this.device,
    required this.password,
    required this.currentUser,
    required this.probe,
    required this.call,
  });
  final Uri Function() server;
  final String Function() fingerprint;
  final LocalDevice Function() device;
  final String Function() password;

  /// Reads the current account when resolving a login QR code.
  final AccountUser? Function() currentUser;

  final Future<ServerProbe> Function(String) probe;
  final Future<Map<String, dynamic>> Function(
    String method,
    String path,
    Map<String, Object?>? body,
    bool authenticated,
  )
  call;
  final _pending = <String, DateTime>{};

  Future<Map<String, dynamic>> request(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool authenticated = false,
  }) => call(method, path, body, authenticated);

  Future<QrAction> resolve(String payload) async {
    try {
      if (payload.length > 8192) throw const FormatException();
      final uri = Uri.parse(payload);
      final q = uri.queryParameters;
      if (uri.scheme != 'kubedesk' ||
          !{'login', 'connect'}.contains(uri.host) ||
          q['v'] != '1' ||
          uri.hasFragment ||
          uri.userInfo.isNotEmpty ||
          uri.queryParametersAll.values.any((v) => v.length != 1)) {
        throw const FormatException();
      }
      final address = Uri.parse(q['server'] ?? '');
      if (address != server()) {
        throw const KdError(
          'server_key_mismatch',
          'Configure and trust the QR server before scanning',
        );
      }
      final result = await probe(address.toString());
      if (result.isFirstUse || q['fp'] != fingerprint() || result.fingerprint != q['fp']) {
        throw const KdError(
          'server_key_mismatch',
          'QR server fingerprint does not match the trusted server',
        );
      }
      final expiry = DateTime.fromMillisecondsSinceEpoch(
        int.parse(q['expires'] ?? ''),
        isUtc: true,
      );
      if (!expiry.isAfter(DateTime.now())) {
        throw const KdError('qr_expired', 'The QR code has expired');
      }
      if (expiry.difference(DateTime.now()) > const Duration(hours: 1)) {
        throw const FormatException();
      }
      if (uri.host == 'login') {
        if (uri.pathSegments.length != 1 ||
            !RegExp(r'^[A-Za-z0-9_-]{20,128}$').hasMatch(uri.pathSegments.single)) {
          throw const FormatException();
        }
        final id = uri.pathSegments.single;
        final isAdmin = q['admin'] == 'true';
        final status = await request('GET', '/auth/qr/$id', authenticated: isAdmin);
        if (status['status'] != 'pending') {
          throw const KdError('qr_expired', 'The login request has ended');
        }
        var expiresAt = expiry;
        if (isAdmin) {
          if (status['admin'] != true) throw const FormatException();
          expiresAt = DateTime.parse(status['expires_at'] as String);
          if (!expiresAt.isAfter(DateTime.now())) {
            throw const KdError('qr_expired', 'The login request has ended');
          }
        }
        final clientIp = isAdmin ? status['client_ip'] as String? : null;
        final userAgent = isAdmin ? status['user_agent'] as String? : null;
        _pending[id] = expiresAt;
        return QrWebLogin(
          requestId: id,
          serverAddress: address.toString(),
          clientLabel: q['label'] ?? 'Web browser',
          expiresAt: expiresAt,
          accountName: currentUser()?.displayName,
          isAdmin: isAdmin,
          clientIp: clientIp,
          userAgent: userAgent,
        );
      }
      final peer = q['peer'] ?? '';
      final code = q['code'] ?? '';
      if (!RegExp(r'^[a-zA-Z0-9-]{1,64}$').hasMatch(peer) ||
          !RegExp(r'^[A-Za-z0-9_-]{20,128}$').hasMatch(code)) {
        throw const FormatException();
      }
      return QrConnect(
        peerId: peer,
        peerName: q['name'] ?? peer,
        platform:
            DevicePlatform.values.where((p) => p.name == q['platform']).firstOrNull ??
            DevicePlatform.unknown,
        password: q['password'],
        serverAddress: address.toString(),
        connectCode: code,
        serverFingerprint: q['fp'],
      );
    } on KdError {
      rethrow;
    } catch (_) {
      throw const KdError('invalid_qr', 'Invalid connection or login QR code');
    }
  }

  Future<void> respond(String id, bool approve) async {
    if (_pending[id]?.isAfter(DateTime.now()) != true) {
      throw const KdError('qr_expired', 'Resolve a current login QR code first');
    }
    await request('POST', '/auth/qr/$id/approve', body: {'approve': approve}, authenticated: true);
    // The server leaves an untrusted approver's request pending.
    _pending.remove(id);
  }

  Future<String> create() async {
    final local = device();
    if (local.id == null) throw const KdError('offline', 'Register the device first');
    final j = await request(
      'POST',
      '/integrations/sessions',
      body: {
        'device_id': local.id,
        'scopes': ['view', 'input', 'clipboard', 'file'],
        'ttl_seconds': 120,
      },
      authenticated: true,
    );
    return Uri(
      scheme: 'kubedesk',
      host: 'connect',
      queryParameters: {
        'v': '1',
        'server': server().toString(),
        'fp': fingerprint(),
        'peer': local.id!,
        'name': local.name,
        'platform': local.platform.name,
        'code': j['connect_code'] as String,
        'expires': DateTime.parse(j['expires_at'] as String).millisecondsSinceEpoch.toString(),
        if (password().isNotEmpty) 'password': password(),
      },
    ).toString();
  }
}
