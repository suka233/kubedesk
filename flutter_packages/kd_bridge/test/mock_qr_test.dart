import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

MockKubeDeskClient newClient({DevicePlatform platform = DevicePlatform.android}) =>
    MockKubeDeskClient(options: MockOptions.test(platform: platform));

void main() {
  group('resolveQr', () {
    test('reads a web sign-in code', () async {
      final c = newClient();
      final action = await c.resolveQr(MockQr.loginPayload(requestId: 'r1'));
      expect(action, isA<QrWebLogin>());
      final login = action as QrWebLogin;
      expect(login.requestId, 'r1');
      expect(login.clientLabel, 'Chrome on Windows');
      expect(login.accountName, 'alex');
      expect(login.expiresAt.isAfter(DateTime.now()), isTrue);
      expect(login.isAdmin, isFalse);
      expect(login.clientIp, isNull);
      expect(login.userAgent, isNull);
      expect(c.account.currentUser?.adminTrusted, isTrue);
    });

    test('reads a connection code with its one-time password', () async {
      final c = newClient();
      final action = await c.resolveQr(
        MockQr.connectPayload(peerId: 'mac-mini', platform: DevicePlatform.macos, password: 'x7'),
      );
      final connect = action as QrConnect;
      expect(connect.peerId, 'mac-mini');
      expect(connect.platform, DevicePlatform.macos);
      expect(connect.password, 'x7');
      expect(connect.serverAddress, isNull);
    });

    test('rejects text that is not a code of this application', () async {
      final c = newClient();
      for (final text in ['', 'hello', 'https://example.com', 'kubedesk://nothing?x=1']) {
        await expectLater(
          c.resolveQr(text),
          throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.invalidQr)),
          reason: text,
        );
      }
    });

    test('reports an expired sign-in code', () async {
      final c = newClient();
      await expectLater(
        c.resolveQr(MockQr.loginPayload(requestId: 'expired')),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.qrExpired)),
      );
    });
  });

  group('web sign-in', () {
    test('approve and reject are recorded', () async {
      final c = newClient();
      await c.approveWebLogin('a');
      await c.rejectWebLogin('b');
      expect(c.approvedWebLogins, ['a']);
      expect(c.rejectedWebLogins, ['b']);
    });

    test('approving without an account fails', () async {
      final c = newClient()..signedInAccount = null;
      await expectLater(
        c.approveWebLogin('a'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notSignedIn)),
      );
      final login = await c.resolveQr(MockQr.loginPayload()) as QrWebLogin;
      expect(login.accountName, isNull);
    });

    test('administrator decisions require a trusted session and can be retried', () async {
      final c = newClient()..signedInAccount = MockAccounts.untrustedAdmin;
      final payload = MockQr.loginPayload(
        requestId: 'admin-request',
        isAdmin: true,
        clientIp: '192.0.2.41',
        userAgent: 'Browser/1.0',
      );
      final login = await c.resolveQr(payload) as QrWebLogin;
      expect(login.isAdmin, isTrue);
      expect(login.clientIp, '192.0.2.41');
      expect(login.userAgent, 'Browser/1.0');
      expect(c.account.currentUser?.isAdmin, isTrue);
      expect(c.account.currentUser?.adminTrusted, isFalse);
      final untrusted = throwsA(
        isA<KdError>().having((e) => e.code, 'code', KdErrorCode.qrApproverUntrusted),
      );
      await expectLater(c.approveWebLogin(login.requestId), untrusted);
      await expectLater(c.rejectWebLogin(login.requestId), untrusted);
      expect(c.approvedWebLogins, isEmpty);
      expect(c.rejectedWebLogins, isEmpty);

      final ordinary = await c.resolveQr(MockQr.loginPayload()) as QrWebLogin;
      await c.approveWebLogin(ordinary.requestId);
      c.signedInAccount = MockAccounts.admin;
      await c.rejectWebLogin(login.requestId);
      expect(c.approvedWebLogins, [ordinary.requestId]);
      expect(c.rejectedWebLogins, [login.requestId]);
      await expectLater(
        c.resolveQr(payload),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.qrExpired)),
      );
    });

    test('administrator details require a signed-in administrator', () async {
      final c = newClient();
      final payload = MockQr.loginPayload(isAdmin: true);
      await expectLater(
        c.resolveQr(payload),
        throwsA(isA<KdError>().having((e) => e.code, 'code', 'forbidden')),
      );
      c.signedInAccount = null;
      await expectLater(
        c.resolveQr(payload),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notSignedIn)),
      );
      c.signedInAccount = MockAccounts.admin;
      final login = await c.resolveQr(payload) as QrWebLogin;
      expect(login.clientIp, isNull);
      expect(login.userAgent, isNull);
    });
  });

  test('createConnectQr produces a code that resolves to this device', () async {
    final c = newClient();
    final payload = await c.createConnectQr();
    final connect = await c.resolveQr(payload) as QrConnect;
    expect(connect.password, c.oneTimePassword);
    expect(connect.platform, DevicePlatform.android);
    expect(connect.peerName, c.localDevice.name);
  });

  test('a phone reports the system permissions its host side needs', () async {
    final c = newClient();
    expect((await c.checkSystemPermissions()).applicable, isTrue);
    final ios = newClient(platform: DevicePlatform.ios);
    expect((await ios.checkSystemPermissions()).applicable, isFalse);
  });
}
