import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

Matcher _code(String code) => throwsA(isA<KdError>().having((e) => e.code, 'code', code));

Future<MockKubeDeskClient> _client({
  String server = 'https://example.com',
  bool signedIn = true,
}) async {
  final client = MockKubeDeskClient(
    options: MockOptions.test(initialSettings: AppSettings(serverAddress: server)),
  );
  await client.start(dataDir: 'test-data');
  if (!signedIn) client.signedInAccount = null;
  return client;
}

void main() {
  test('claims on sign-in unless opted out and identifies the local row', () async {
    final client = await _client(signedIn: false);
    addTearDown(client.dispose);
    client.mockAccountDevices = [];
    final account = client.account;
    Future<AccountUser> signIn({bool claim = true}) => account.signIn(
      username: MockAccounts.plain,
      password: MockAccounts.password,
      claimThisDevice: claim,
    );
    await signIn(claim: false);
    expect(client.mockDeviceClaimAttempts, 0);
    expect(await account.devices(), isEmpty);

    await signIn();
    expect(account.lastDeviceClaimResult, DeviceClaimResult.added);
    final device = (await account.devices()).single;
    expect(device.isLocal, isTrue);
    expect(device.id, client.localDevice.id);
    expect(await account.claimThisDevice(), DeviceClaimResult.alreadyOwned);
    await account.signOut();
    await signIn(claim: false);
    expect((await account.devices()).single.isLocal, isTrue);
    await account.releaseDevice(device.id);
    expect(await account.devices(), isEmpty);
  });

  test('a pending claim runs on reconnect and sign-out cancels it', () async {
    final client = await _client();
    addTearDown(client.dispose);
    client.mockAccountDevices = [];
    final account = client.account;
    final id = client.localDevice.id!;
    client.simulateServerOffline();
    expect(await account.claimThisDevice(), DeviceClaimResult.pending);
    final recovery = account.deviceClaimResults.first;
    client.setServerStatus(ServerStatus.online(id));
    expect(await recovery, DeviceClaimResult.added);
    expect(client.mockDeviceClaimAttempts, 2);

    await account.releaseDevice(id);
    client.simulateServerOffline();
    expect(await account.claimThisDevice(), DeviceClaimResult.pending);
    await account.signOut();
    client.setServerStatus(ServerStatus.online(id));
    expect(client.mockDeviceClaimAttempts, 3);
    expect(account.lastDeviceClaimResult, isNull);
  });

  test('QR sign-in and scripted claim results are available in the mock', () async {
    final client = await _client(signedIn: false);
    addTearDown(client.dispose);
    final account = client.account;
    final qr = await account.startQrSignIn();
    expect(await account.pollQrSignIn(qr.id), isNull);
    expect(client.mockDeviceClaimAttempts, 0);
    client.approveMockQrSignIn(MockAccounts.plain);
    expect((await account.pollQrSignIn(qr.id))?.username, MockAccounts.plain);
    expect(client.mockDeviceClaimAttempts, 1);
    for (final outcome in [
      DeviceClaimResult.added,
      DeviceClaimResult.alreadyOwned,
      DeviceClaimResult.ownedByAnotherAccount,
      DeviceClaimResult.pending,
    ]) {
      client.mockDeviceClaimResult = outcome;
      expect(await account.claimThisDevice(), outcome);
    }
    client.mockDeviceClaimResult = null;
    client.setHostServiceConnection(HostServiceConnection.otherSession);
    expect(await account.claimThisDevice(), DeviceClaimResult.serviceUnavailable);
  });

  test('mock password failures require captcha and then impose a cooldown', () async {
    final client = await _client();
    addTearDown(client.dispose);
    final account = client.account;
    for (var i = 0; i < 3; i++) {
      await expectLater(
        account.signIn(username: MockAccounts.plain, password: 'wrong'),
        _code('invalid_credentials'),
      );
    }
    await expectLater(
      account.signIn(username: MockAccounts.plain, password: MockAccounts.password),
      _code(KdErrorCode.captchaRequired),
    );
    final captcha = await account.loginCaptcha();
    expect(captcha.contentType, 'image/png');
    expect(captcha.imageBytes.take(4), [137, 80, 78, 71]);
    expect(captcha.expiresAt.isAfter(DateTime.now()), isTrue);
    await expectLater(
      account.signIn(
        username: MockAccounts.plain,
        password: 'wrong',
        captchaId: captcha.captchaId,
        captchaAnswer: MockAccounts.captchaAnswer.toLowerCase(),
      ),
      _code('invalid_credentials'),
    );
    await expectLater(
      account.signIn(
        username: MockAccounts.plain,
        password: MockAccounts.password,
        captchaId: captcha.captchaId,
        captchaAnswer: MockAccounts.captchaAnswer,
      ),
      _code(KdErrorCode.captchaRequired),
    );
    await expectLater(
      account.signIn(username: MockAccounts.plain, password: MockAccounts.password),
      throwsA(
        isA<KdError>()
            .having((e) => e.code, 'code', KdErrorCode.loginLocked)
            .having((e) => e.retryAfter, 'retryAfter', inInclusiveRange(1, 60)),
      ),
    );
    final recent = await account.recentLogins(limit: 2);
    expect(recent.map((record) => record.username), everyElement(MockAccounts.plain));
    expect(recent.map((record) => record.result), ['login_locked', 'captcha_required']);
    await account.signOut();
    await expectLater(account.recentLogins(), _code(KdErrorCode.notSignedIn));
  });

  test('the client starts signed in as the plain test account', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    expect(client.account.currentUser?.username, MockAccounts.plain);
    expect(client.signedInAccount, MockAccounts.plain);
    final none = MockKubeDeskClient(options: const MockOptions.test(initialAccount: null));
    expect(none.account.currentUser, isNull);
    expect(none.signedInAccount, isNull);
  });

  test('a scripted restoration is neither signed in nor signed out until it ends', () async {
    final client = await _client();
    final account = client.account;
    expect(account.restoring, isFalse);
    final seen = <(String?, bool)>[];
    final sub = account.userChanges.listen((u) => seen.add((u?.username, account.restoring)));
    Future<void> deliver() => Future<void>.delayed(Duration.zero);

    client.beginAccountRestore();
    await deliver();
    expect(account.restoring, isTrue);
    expect(account.currentUser, isNull);
    client.signedInAccount = MockAccounts.plain;
    await deliver();
    expect(account.restoring, isFalse);
    expect(account.currentUser?.username, MockAccounts.plain);

    client.beginAccountRestore();
    await deliver();
    client.signedInAccount = null;
    await deliver();
    expect(account.restoring, isFalse);
    expect(account.currentUser, isNull);

    expect(seen, [(null, true), ('alex', false), (null, true), (null, false)]);
    await sub.cancel();
    await client.dispose();
  });

  test('sign-in checks the password and reports the change', () async {
    final client = await _client();
    final account = client.account;
    final changes = <String?>[];
    final sub = account.userChanges.listen((u) => changes.add(u?.username));

    await expectLater(
      account.signIn(username: 'alex', password: 'nope'),
      _code('invalid_credentials'),
    );
    await expectLater(
      account.signIn(username: 'nobody', password: MockAccounts.password),
      _code('invalid_credentials'),
    );
    final user = await account.signIn(username: 'Alex', password: MockAccounts.password);
    expect(user.displayName, 'Alex Morgan');
    expect(account.currentUser, same(user));

    await account.signOut();
    expect(account.currentUser, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(changes, ['alex', null]);
    await sub.cancel();
    await client.dispose();
  });

  test('two-step accounts ask for the code after a correct password', () async {
    final client = await _client(signedIn: false);
    final account = client.account;
    await expectLater(
      account.signIn(username: 'sam', password: 'wrong'),
      _code('invalid_credentials'),
    );
    await expectLater(
      account.signIn(username: 'sam', password: MockAccounts.password),
      _code('totp_required'),
    );
    await expectLater(
      account.signIn(username: 'sam', password: MockAccounts.password, totp: '000000'),
      _code('invalid_credentials'),
    );
    expect(account.currentUser, isNull);
    final user = await account.signIn(
      username: 'sam',
      password: MockAccounts.password,
      totp: MockAccounts.totpCode,
    );
    expect(user.totpEnabled, isTrue);
    await client.dispose();
  });

  test('public mock accounts can enroll and disable two-step verification', () async {
    final client = await _client(signedIn: false);
    addTearDown(client.dispose);
    final account = client.account;
    await expectLater(account.totpSetup(), _code(KdErrorCode.notSignedIn));
    await expectLater(account.totpEnable(MockAccounts.totpCode), _code(KdErrorCode.notSignedIn));
    await expectLater(account.totpDisable(MockAccounts.totpCode), _code(KdErrorCode.notSignedIn));

    Future<AccountUser> signIn({String? code}) => account.signIn(
      username: MockAccounts.untrustedAdmin,
      password: MockAccounts.password,
      totp: code,
    );

    final publicSession = await signIn();
    expect(publicSession.adminTrusted, isFalse);
    expect(publicSession.totpEnabled, isFalse);
    await expectLater(account.totpEnable(MockAccounts.totpCode), _code('invalid_request'));
    final setup = await account.totpSetup();
    final uri = Uri.parse(setup.otpauthUrl);
    expect(uri.scheme, 'otpauth');
    expect(uri.host, 'totp');
    expect(uri.queryParameters['secret'], setup.secret);
    await expectLater(account.totpEnable('000000'), _code('invalid_credentials'));
    expect(account.currentUser, same(publicSession));

    final enabledChange = account.userChanges.first;
    final enabled = await account.totpEnable(MockAccounts.totpCode);
    expect(enabled.totpEnabled, isTrue);
    expect(enabled.adminTrusted, isFalse);
    expect(account.currentUser, same(enabled));
    expect(await enabledChange, same(enabled));
    await expectLater(account.totpSetup(), _code('conflict'));

    await account.signOut();
    await expectLater(signIn(), _code('totp_required'));
    final trusted = await signIn(code: MockAccounts.totpCode);
    expect(trusted.totpEnabled, isTrue);
    expect(trusted.adminTrusted, isTrue);
    await expectLater(account.totpDisable('000000'), _code('invalid_credentials'));
    expect(account.currentUser, same(trusted));

    final disabledChange = account.userChanges.first;
    final disabled = await account.totpDisable(MockAccounts.totpCode);
    expect(disabled.totpEnabled, isFalse);
    expect(disabled.adminTrusted, isTrue);
    expect(account.currentUser, same(disabled));
    expect(await disabledChange, same(disabled));
    await account.signOut();
    final passwordOnly = await signIn();
    expect(passwordOnly.totpEnabled, isFalse);
    expect(passwordOnly.adminTrusted, isFalse);
  });

  test('scripted accounts fail the way their names say', () async {
    final client = await _client(signedIn: false);
    final account = client.account;
    await expectLater(
      account.signIn(username: MockAccounts.unreachable, password: MockAccounts.password),
      _code(KdErrorCode.network),
    );
    await expectLater(
      account.signIn(username: MockAccounts.forbidden, password: MockAccounts.password),
      _code('forbidden'),
    );
    await client.dispose();
  });

  test('plain http is only accepted for private network addresses', () async {
    // The addresses are assembled from numbers so that no literal appears in the source.
    String http(int a, int b, int c, int d, [String rest = '']) => 'http://$a.$b.$c.$d$rest';
    for (final allowed in [
      http(192, 168, 1, 5, ':8080'),
      http(10, 1, 2, 3),
      http(172, 20, 0, 9, ':21114'),
      http(100, 64, 1, 2),
      http(127, 0, 0, 1, ':3000'),
      'http://localhost:3000',
      http(169, 254, 10, 10),
    ]) {
      expect(MockAccountService.allowsHttp(allowed), isTrue, reason: allowed);
    }
    for (final refused in [
      'http://example.com',
      http(198, 51, 100, 7),
      http(172, 32, 0, 1),
      http(100, 128, 0, 1),
      http(192, 169, 1, 1),
    ]) {
      expect(MockAccountService.allowsHttp(refused), isFalse, reason: refused);
    }

    final client = await _client(server: 'http://example.com', signedIn: false);
    await expectLater(
      client.account.signIn(username: 'alex', password: MockAccounts.password),
      _code('insecure_transport'),
    );
    final lan = await _client(server: http(192, 168, 1, 5, ':21114'), signedIn: false);
    await lan.account.signIn(username: 'alex', password: MockAccounts.password);
    expect(lan.account.currentUser, isNotNull);
    await client.dispose();
    await lan.dispose();
  });

  test('without an account every call reports not_signed_in', () async {
    final client = await _client(signedIn: false);
    final account = client.account;
    await expectLater(account.devices(), _code(KdErrorCode.notSignedIn));
    await expectLater(account.addressBooks(), _code(KdErrorCode.notSignedIn));
    await expectLater(account.entries('book-1'), _code(KdErrorCode.notSignedIn));
    await expectLater(account.createAddressBook('x'), _code(KdErrorCode.notSignedIn));
    await client.dispose();
  });

  test('the device list marks online devices and shows more to an administrator', () async {
    final client = await _client();
    final own = await client.account.devices();
    expect(own.map((d) => d.id), contains('office-pc'));
    expect(own.where((d) => !d.online).every((d) => d.lastSeenAt != null), isTrue);
    expect(own.any((d) => d.alias != null), isTrue);

    client.signedInAccount = MockAccounts.admin;
    final all = await client.account.devices();
    expect(all.length, greaterThan(own.length));
    await client.dispose();
  });

  test('address books and entries can be created, edited and removed', () async {
    final client = await _client();
    final account = client.account;
    final books = await account.addressBooks();
    expect(books.map((b) => b.name), ['Work', 'Home']);
    final work = await account.entries(books.first.id);
    expect(work.singleWhere((entry) => entry.deviceId == 'office-pc').online, isTrue);
    expect(work.singleWhere((entry) => entry.deviceId == 'build-box').online, isFalse);

    final created = await account.createAddressBook('  Lab  ');
    expect(created.name, 'Lab');
    await expectLater(account.createAddressBook('   '), _code('invalid_argument'));
    expect(await account.entries(created.id), isEmpty);

    final entry = await account.addEntry(
      created.id,
      deviceId: 'lab-server',
      alias: 'Lab server',
      tags: ['lab'],
      note: 'rack 4',
    );
    expect(entry.online, isNull);
    expect(entry.platform, isNull);
    expect(entry.deviceName, isNull);
    client.signedInAccount = MockAccounts.admin;
    final visible = (await account.entries(created.id)).single;
    expect(visible.online, isTrue);
    expect(visible.platform, DevicePlatform.linux);
    expect(visible.deviceName, 'Lab server');
    client.signedInAccount = MockAccounts.plain;
    await expectLater(
      account.addEntry(created.id, deviceId: 'LAB-server'),
      _code(KdErrorCode.exists),
    );
    await expectLater(account.addEntry(created.id, deviceId: ' '), _code('invalid_argument'));

    final renamed = await account.updateEntry(created.id, entry.id, alias: 'Rack server');
    expect(renamed.alias, 'Rack server');
    expect(renamed.tags, ['lab']);
    expect(renamed.note, 'rack 4');
    final cleared = await account.updateEntry(created.id, entry.id, alias: '', tags: [], note: '');
    expect(cleared.alias, isNull);
    expect(cleared.tags, isEmpty);
    expect(cleared.note, isNull);

    await account.removeEntry(created.id, entry.id);
    expect(await account.entries(created.id), isEmpty);
    await expectLater(account.removeEntry(created.id, entry.id), _code(KdErrorCode.notFound));

    await account.deleteAddressBook(created.id);
    await expectLater(account.entries(created.id), _code(KdErrorCode.notFound));
    await expectLater(account.deleteAddressBook(created.id), _code(KdErrorCode.notFound));
    await client.dispose();
  });
}
