import '../api/errors.dart';
import '../api/models.dart';
import '../api/qr.dart';

/// Text format of the QR codes the mock understands. The real format belongs
/// to the core; these helpers only let the interface and its tests produce
/// and read codes without a backend.
abstract final class MockQr {
  static const _scheme = 'kubedesk';

  /// Text of a web sign-in code. A [requestId] of `expired` yields a code that
  /// resolves to `KdErrorCode.qrExpired`.
  static String loginPayload({
    String requestId = 'req-4821',
    String serverAddress = 'https://rd.example.com',
    String clientLabel = 'Chrome on Windows',
    bool isAdmin = false,
    String? clientIp,
    String? userAgent,
  }) => Uri(
    scheme: _scheme,
    host: 'login',
    queryParameters: {
      'req': requestId,
      'srv': serverAddress,
      'client': clientLabel,
      if (isAdmin) 'admin': 'true',
      'client_ip': ?clientIp,
      'user_agent': ?userAgent,
    },
  ).toString();

  /// Text of a connection code; [password] is the one-time code it carries.
  static String connectPayload({
    String peerId = 'office-pc',
    String peerName = 'Office PC',
    DevicePlatform platform = DevicePlatform.windows,
    String? password = 'demo123',
    String? serverAddress,
  }) => Uri(
    scheme: _scheme,
    host: 'connect',
    queryParameters: {
      'id': peerId,
      'name': peerName,
      'os': platform.name,
      'pw': ?password,
      'srv': ?serverAddress,
    },
  ).toString();

  /// Decodes [payload]; throws [KdError] for text that is not a code of this
  /// application and for an expired sign-in code.
  static QrAction resolve(String payload, {String? accountName, DateTime? now}) {
    final uri = Uri.tryParse(payload.trim());
    if (uri == null || uri.scheme != _scheme) {
      throw const KdError(KdErrorCode.invalidQr, 'not a KubeDesk code');
    }
    final q = uri.queryParameters;
    switch (uri.host) {
      case 'login':
        final id = q['req'];
        if (id == null || id.isEmpty) throw const KdError(KdErrorCode.invalidQr, 'no request');
        if (id == 'expired') throw const KdError(KdErrorCode.qrExpired, 'code expired');
        final isAdmin = q['admin'] == 'true';
        return QrWebLogin(
          requestId: id,
          serverAddress: q['srv'] ?? '',
          clientLabel: q['client'] ?? '',
          expiresAt: (now ?? DateTime.now()).add(const Duration(minutes: 2)),
          accountName: accountName,
          isAdmin: isAdmin,
          clientIp: isAdmin ? q['client_ip'] : null,
          userAgent: isAdmin ? q['user_agent'] : null,
        );
      case 'connect':
        final id = q['id'];
        if (id == null || id.isEmpty) throw const KdError(KdErrorCode.invalidQr, 'no device');
        return QrConnect(
          peerId: id,
          peerName: q['name'] ?? id,
          platform: DevicePlatform.values.firstWhere(
            (p) => p.name == q['os'],
            orElse: () => DevicePlatform.unknown,
          ),
          password: q['pw'],
          serverAddress: q['srv'],
        );
      default:
        throw const KdError(KdErrorCode.invalidQr, 'unknown code type');
    }
  }
}
