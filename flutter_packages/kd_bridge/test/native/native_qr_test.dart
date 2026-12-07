import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/native_account.dart';
import 'package:kd_bridge/src/native/native_qr.dart';

void main() {
  late HttpServer server;
  late Uri address;
  late List<String> calls;
  NativeQr adapter({String? token = 'account-token', NativeAccount? account}) => NativeQr(
    server: () => address,
    fingerprint: () => 'test-fingerprint',
    device: () => const LocalDevice(
      id: 'device-one',
      name: 'Example',
      fingerprint: 'peer',
      platform: DevicePlatform.macos,
    ),
    password: () => 'ABC234',
    currentUser: () => account?.currentUser,
    call:
        account?.qrRequest ??
        (method, path, body, authenticated) async {
          if (authenticated && token == null) throw const KdError('not_signed_in', 'Sign in first');
          final http = HttpClient();
          try {
            final request = await http.openUrl(method, address.replace(path: '/api/v1$path'));
            if (authenticated) {
              request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
            }
            if (body != null) {
              request.headers.contentType = ContentType.json;
              request.write(jsonEncode(body));
            }
            final response = await request.close();
            final text = await utf8.decoder.bind(response).join();
            return text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
          } finally {
            http.close(force: true);
          }
        },
    probe: (uri) async =>
        ServerProbe(
          address: uri,
          fingerprint: 'test-fingerprint',
          isHttp: true,
          isFirstUse: false,
          isSelfSigned: false,
        ),
  );
  String payload(
    String kind, {
    String fingerprint = 'test-fingerprint',
    int? expiry,
    bool isAdmin = false,
  }) => Uri(
    scheme: 'kubedesk',
    host: kind,
    path: kind == 'login' ? '/abcdefghijklmnopqrstuvwx' : '',
    queryParameters: {
      'v': '1',
      'server': address.toString(),
      'fp': fingerprint,
      'expires': (expiry ?? DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch)
          .toString(),
      if (isAdmin) 'admin': 'true',
      if (kind == 'connect') 'peer': 'device-one',
      if (kind == 'connect') 'code': 'abcdefghijklmnopqrstuvwx',
    },
  ).toString();
  setUp(() async {
    calls = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    address = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((req) async {
      calls.add('${req.method} ${req.uri.path}');
      if (req.method == 'GET') {
        expect(req.headers.value(HttpHeaders.authorizationHeader), isNull);
        req.response.write('{"status":"pending"}');
      } else if (req.uri.path.endsWith('/approve')) {
        expect(req.headers.value(HttpHeaders.authorizationHeader), 'Bearer account-token');
        expect(jsonDecode(await utf8.decoder.bind(req).join())['approve'], isFalse);
        req.response.statusCode = 204;
      } else {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
        expect(body['device_id'], 'device-one');
        expect(body['scopes'], isNot(contains('chat')));
        req.response.write(
          jsonEncode({
            'connect_code': 'abcdefghijklmnopqrstuvwx',
            'expires_at': DateTime.now().toUtc().add(const Duration(minutes: 2)).toIso8601String(),
          }),
        );
      }
      await req.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
  });
  test('QR pins, expiry and duplicate query parameters are checked before use', () async {
    final qr = adapter();
    final result = await qr.resolve(payload('connect')) as QrConnect;
    expect(result.connectCode, 'abcdefghijklmnopqrstuvwx');
    await expectLater(
      qr.resolve(payload('connect', fingerprint: 'changed')),
      throwsA(isA<KdError>().having((e) => e.code, 'code', 'server_key_mismatch')),
    );
    await expectLater(
      qr.resolve(payload('connect', expiry: 0)),
      throwsA(isA<KdError>().having((e) => e.code, 'code', 'qr_expired')),
    );
    await expectLater(
      qr.resolve('${payload('connect')}&peer=another'),
      throwsA(isA<KdError>().having((e) => e.code, 'code', 'invalid_qr')),
    );
    expect(calls, isEmpty);
  });
  test(
    'login decision requires a resolved live request and account, and is consumed once',
    () async {
      final qr = adapter();
      final action = await qr.resolve(payload('login')) as QrWebLogin;
      expect(action.isAdmin, isFalse);
      expect(action.clientIp, isNull);
      expect(action.userAgent, isNull);
      await qr.respond(action.requestId, false);
      await expectLater(
        qr.respond(action.requestId, false),
        throwsA(isA<KdError>().having((e) => e.code, 'code', 'qr_expired')),
      );
      final anonymous = adapter(token: null);
      final other = await anonymous.resolve(payload('login')) as QrWebLogin;
      await expectLater(
        anonymous.respond(other.requestId, true),
        throwsA(isA<KdError>().having((e) => e.code, 'code', 'not_signed_in')),
      );
      await expectLater(
        anonymous.resolve(payload('login', isAdmin: true)),
        throwsA(isA<KdError>().having((e) => e.code, 'code', 'not_signed_in')),
      );
      expect(calls.where((c) => c.startsWith('POST')).length, 1);
    },
  );

  test('ordinary login QR follows the current account display name', () async {
    final account = NativeAccount(
      server: () => address.toString(),
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        switch (request['kind']) {
          case 'configure':
          case 'sign_out':
            return 'null';
          case 'sign_in':
            return jsonEncode({
              'id': 'user-one',
              'username': 'example',
              'display_name': 'Example User',
              'role': 'user',
              'totp_enabled': false,
            });
          case 'claim_this_device':
            return '"added"';
          case 'web_login_status':
            expect(request['authenticated'], isNull);
            return '{"status":"pending"}';
          default:
            fail('Unexpected account request: $request');
        }
      },
    );
    addTearDown(account.dispose);
    final qr = adapter(account: account);
    final code = payload('login');

    expect((await qr.resolve(code) as QrWebLogin).accountName, isNull);
    await account.signIn(username: 'example', password: 'test-password');
    expect((await qr.resolve(code) as QrWebLogin).accountName, 'Example User');
    await account.signOut();
    expect((await qr.resolve(code) as QrWebLogin).accountName, isNull);
  });

  test('administrator QR uses account details and keeps a request pending after 403', () async {
    final bridgeCalls = <Map<String, dynamic>>[];
    final expiresAt = DateTime.now().toUtc().add(const Duration(minutes: 1));
    var clientIp = '192.0.2.41';
    var trusted = false;
    final account = NativeAccount(
      server: () => address.toString(),
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        bridgeCalls.add(request);
        switch (request['kind']) {
          case 'configure':
            return jsonEncode({
              'id': 'admin-one',
              'username': 'admin',
              'display_name': 'Example Administrator',
              'role': 'admin',
              'totp_enabled': true,
            });
          case 'web_login_status':
            if (request['authenticated'] != true) return '{"status":"pending"}';
            return jsonEncode({
              'status': 'pending',
              'admin': true,
              'expires_at': expiresAt.toIso8601String(),
              'client_ip': clientIp.isEmpty ? null : clientIp,
              if (clientIp.isNotEmpty) 'user_agent': 'Browser/1.0',
            });
          case 'web_login':
            if (!trusted) {
              throw const rust.BridgeError(
                code: KdErrorCode.qrApproverUntrusted,
                message: 'Account API status 403',
              );
            }
            return 'null';
          default:
            fail('Unexpected account request: $request');
        }
      },
    );
    addTearDown(account.dispose);
    final qr = adapter(account: account);
    final ordinary = await qr.resolve(payload('login')) as QrWebLogin;
    expect(bridgeCalls.last, {'kind': 'web_login_status', 'entry_id': ordinary.requestId});

    final adminCode = payload('login', isAdmin: true);
    final login = await qr.resolve(adminCode) as QrWebLogin;
    expect(bridgeCalls.last, {
      'kind': 'web_login_status',
      'entry_id': login.requestId,
      'authenticated': true,
    });
    expect(login.isAdmin, isTrue);
    expect(login.accountName, 'Example Administrator');
    expect(login.expiresAt, expiresAt);
    expect(login.clientIp, '192.0.2.41');
    expect(login.userAgent, 'Browser/1.0');

    clientIp = '';
    final withoutDetails = await qr.resolve(adminCode) as QrWebLogin;
    expect(withoutDetails.clientIp, isNull);
    expect(withoutDetails.userAgent, isNull);

    final untrusted = throwsA(
      isA<KdError>()
          .having((e) => e.code, 'code', KdErrorCode.qrApproverUntrusted)
          .having((e) => e.message, 'message', 'Account API status 403'),
    );
    await expectLater(qr.respond(login.requestId, true), untrusted);
    await expectLater(qr.respond(login.requestId, false), untrusted);
    trusted = true;
    await qr.respond(login.requestId, true);
    await expectLater(
      qr.respond(login.requestId, true),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.qrExpired)),
    );
    expect(
      bridgeCalls.where((call) => call['kind'] == 'web_login').map((call) => call['approve']),
      [true, false, true],
    );
  });

  test('connect QR uses server one-use authorization and a separate local password', () async {
    final encoded = await adapter().create();
    final uri = Uri.parse(encoded);
    expect(uri.queryParameters['code'], 'abcdefghijklmnopqrstuvwx');
    expect(uri.queryParameters['password'], 'ABC234');
    expect(uri.queryParameters['fp'], 'test-fingerprint');
    expect(calls.single, 'POST /api/v1/integrations/sessions');
  });
}
