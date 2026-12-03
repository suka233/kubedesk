import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../api/account.dart';
import '../api/client.dart';
import '../api/errors.dart';
import '../api/models.dart';
import 'mock_demo.dart';
import 'mock_options.dart';

/// Accounts and credentials of the mock server, for previews and tests.
abstract final class MockAccounts {
  /// Password of every mock account.
  static const password = 'demo123';

  /// Verification code for signing in, enabling or disabling two-step verification.
  static const totpCode = '123456';

  static const _totpSecret = 'JBSWY3DPEHPK3PXP';

  /// Characters displayed on mock login challenges.
  static const captchaAnswer = 'K7A9M';

  static const _captchaPng =
      'iVBORw0KGgoAAAANSUhEUgAAAKQAAAAwCAAAAAC6KY7IAAABeElEQVR42tWZXbKDIAxGXY3bP5tjAfc+dawm5IcA'
      'NS8dhMjxA0ImPWh5G/GV3qG972iLjcTHLYfM2FGzuEzQu1hJJu/dty03C4+O9ay73EwEKVzu89967aydF5sGeQoW'
      'iYuW3/U5t3YBJC7FIpCtHrIth7z2ffkNQd4GIziXQD7OrtLrgRR8ry4P9xRkZyK5PR9SCb4qJPMgeRwTR+BzbyuT'
      'MqKkF1LsH4C8z/vdb0BqKeo99FogvT4ikAwq2bszKpV033cWZHffCbM4IfFDfkZQBdlnTCkpjMBzJe2GbPMhiQWg'
      'RzeJXE68Nj1KDkdJByTBAFUKGc3oF0FqZ5t6SJwZEJVKKlHSo6QvTevkkUlI0zUIiRbKY1tShaQashVBElHSOc8Q'
      'pBib6iD5/MZySUxI+/viSobTNA2SnZDNCRlUMlZeikFi1shDSo6Wo/JlLoxa3Ftr5ryvZs4m9Xj5cttn8Uf25OrF'
      'pxryR5Xc/QfpZCXZtSf32B9vTGpLeG3ySAAAAABJRU5ErkJggg==';

  /// Signed in at start; no second step.
  static const plain = 'alex';

  /// Asks for [totpCode] after the password.
  static const withTotp = 'sam';

  /// Sees the devices of every user.
  static const admin = 'root';

  /// Administrator whose account session came from outside the allowed network.
  static const untrustedAdmin = 'public-admin';

  /// Fails with `network` after the password was accepted.
  static const unreachable = 'net';

  /// Fails with `forbidden` after the password was accepted.
  static const forbidden = 'blocked';

  static const _users = <String, AccountUser>{
    plain: AccountUser(
      id: 'user-1',
      username: plain,
      displayName: 'Alex Morgan',
      isAdmin: false,
      totpEnabled: false,
      adminTrusted: true,
    ),
    withTotp: AccountUser(
      id: 'user-2',
      username: withTotp,
      displayName: 'Sam Rivera',
      isAdmin: false,
      totpEnabled: true,
      adminTrusted: true,
    ),
    admin: AccountUser(
      id: 'user-3',
      username: admin,
      displayName: 'Root Admin',
      isAdmin: true,
      totpEnabled: true,
      adminTrusted: true,
    ),
    untrustedAdmin: AccountUser(
      id: 'user-6',
      username: untrustedAdmin,
      displayName: 'Public Admin',
      isAdmin: true,
      totpEnabled: false,
      adminTrusted: false,
    ),
    unreachable: AccountUser(
      id: 'user-4',
      username: unreachable,
      displayName: 'Network Test',
      isAdmin: false,
      totpEnabled: false,
      adminTrusted: true,
    ),
    forbidden: AccountUser(
      id: 'user-5',
      username: forbidden,
      displayName: 'Blocked Test',
      isAdmin: false,
      totpEnabled: false,
      adminTrusted: true,
    ),
  };

  /// The account called [username], or null.
  static AccountUser? find(String username) => _users[username.trim().toLowerCase()];
}

/// Account sign-in, devices and address books held in memory.
///
/// Every call needs a signed-in user (`not_signed_in` otherwise). The server
/// address of the settings decides whether `http` is allowed (`insecure_transport`),
/// following the same rule as the real client: loopback, private, link-local
/// and carrier-grade NAT addresses only.
mixin MockAccountService on KubeDeskClient implements AccountService {
  MockOptions get options;
  HostServiceConnection get hostServiceConnection;

  /// The configured server address, read for the transport check.
  String get mockServerAddress;

  AccountUser? _user;
  bool _restoring = false;
  bool _accountReady = false;
  final _userEvents = StreamController<AccountUser?>.broadcast();
  final _claimResults = StreamController<DeviceClaimResult>.broadcast();
  DeviceClaimResult? _lastClaim;
  ({String userId, String server})? _pendingClaim;
  final _localClaimOwners = <String, String>{};
  AccountQrChallenge? _qrChallenge;
  AccountUser? _approvedQrUser;
  int _qrSeq = 0;

  /// Overrides the claim outcome for tests and previews. Null uses mock server state.
  DeviceClaimResult? mockDeviceClaimResult;

  /// Number of explicit, sign-in and deferred claim attempts.
  int mockDeviceClaimAttempts = 0;
  int _bookSeq = 100;
  int _entrySeq = 100;
  int _captchaSeq = 0;
  int _loginSeq = 0;
  final _captchas = <String, DateTime>{};
  final _loginFailures = <String, int>{};
  final _loginCooldowns = <String, DateTime>{};
  final _recentFailures = <DateTime>[];
  final _loginRecords = <String, List<AccountLoginRecord>>{};
  final _totpEnabled = <String, bool>{};
  final _totpPending = <String, DateTime>{};

  /// Devices the signed-in user sees. Edit it to script a preview or a test.
  late List<AccountDevice> mockAccountDevices = switch (options.demoData) {
    final demo? => [
      for (final device in MockDemo.devices)
        AccountDevice(
          id: device.id,
          name: demo.deviceName(device),
          platform: device.platform,
          online: device.online,
          lastSeenAt: device.online ? null : MockDemo.wallEpoch.subtract(const Duration(days: 2)),
        ),
    ],
    null => _seedDevices(),
  };

  /// Devices of other users, added for administrators.
  late List<AccountDevice> mockOtherUsersDevices = options.demoData == null
      ? _seedOthersDevices()
      : [];

  final Map<String, AddressBook> _books = {};
  final Map<String, List<AddressBookEntry>> _entries = {};

  /// Requests that reached the "server", for tests: `signIn:alex`, `signOut`...
  final List<String> mockAccountCalls = [];

  void _ensureAccountState() {
    if (_accountReady) return;
    _accountReady = true;
    _user = _findAccount(options.initialAccount ?? '');
    if (_user case final user?) {
      _recordLogin(user.username, options.now(), 'refresh', 'success');
    }
    if (options.demoData case final demo?) {
      const bookId = 'book-1';
      _books[bookId] = AddressBook(id: bookId, name: demo.chinese ? '工作' : 'Work');
      _entries[bookId] = [
        for (final device in MockDemo.devices)
          AddressBookEntry(id: 'entry-${device.id}', deviceId: device.id),
      ];
      return;
    }
    _books['book-1'] = const AddressBook(id: 'book-1', name: 'Work');
    _books['book-2'] = const AddressBook(id: 'book-2', name: 'Home');
    _entries['book-1'] = const [
      AddressBookEntry(
        id: 'entry-1',
        deviceId: 'office-pc',
        alias: 'Office PC',
        tags: ['work', 'windows'],
        note: 'Second floor, near the printer',
      ),
      AddressBookEntry(
        id: 'entry-2',
        deviceId: 'design-imac',
        alias: 'Design iMac',
        tags: ['work'],
      ),
      AddressBookEntry(id: 'entry-3', deviceId: 'build-box', tags: ['ci', 'linux']),
    ];
    _entries['book-2'] = const [
      AddressBookEntry(
        id: 'entry-4',
        deviceId: 'mac-mini',
        alias: 'Living room Mac',
        note: 'Runs the media library',
      ),
    ];
  }

  AccountUser? _findAccount(String username) {
    final demo = options.demoData;
    if (demo == null) return MockAccounts.find(username);
    for (final person in MockDemo.people) {
      if (person.username != username.trim().toLowerCase()) continue;
      return AccountUser(
        id: 'user-${person.username}',
        username: person.username,
        displayName: demo.personName(person),
        isAdmin: false,
        totpEnabled: false,
        adminTrusted: true,
      );
    }
    return null;
  }

  AccountUser _requireUser() {
    _ensureAccountState();
    final user = _user;
    if (user == null) throw const KdError(KdErrorCode.notSignedIn, 'Sign in first');
    return user;
  }

  /// Name of the signed-in account, or null. Setting it signs in (or out)
  /// without a password; a name that is not a mock account becomes a plain user.
  String? get signedInAccount {
    _ensureAccountState();
    return _user?.username;
  }

  set signedInAccount(String? name) {
    _ensureAccountState();
    final user = name == null
        ? null
        : _findAccount(name) ??
              AccountUser(
                id: 'user-x',
                username: name,
                displayName: name,
                isAdmin: false,
                totpEnabled: false,
                adminTrusted: true,
              );
    if (user?.id != _pendingClaim?.userId) _pendingClaim = null;
    _setUser(
      user == null ? null : _withTotp(user, _totpEnabled[user.username] ?? user.totpEnabled),
    );
    retryMockDeviceClaim();
  }

  static AccountUser _withTotp(AccountUser user, bool enabled, {bool? adminTrusted}) => AccountUser(
    id: user.id,
    username: user.username,
    displayName: user.displayName,
    isAdmin: user.isAdmin,
    totpEnabled: enabled,
    adminTrusted: adminTrusted ?? user.adminTrusted,
  );

  void _setUser(AccountUser? user, {bool restoring = false}) {
    if (user?.id != _user?.id) _lastClaim = null;
    _user = user;
    _restoring = restoring;
    if (!_userEvents.isClosed) _userEvents.add(user);
  }

  /// Starts a restoration like the real client does at launch: nobody is the
  /// current user and [restoring] is true until the account is set, with
  /// [signedInAccount] (a name, or null when nobody was signed in).
  void beginAccountRestore() {
    _ensureAccountState();
    _setUser(null, restoring: true);
  }

  @override
  AccountUser? get currentUser {
    _ensureAccountState();
    return _user;
  }

  @override
  bool get restoring => _restoring;

  @override
  Stream<AccountUser?> get userChanges => _userEvents.stream;

  /// Whether `http` to [address] is acceptable: the host is a literal address
  /// or name inside the private ranges the real client allows.
  static bool allowsHttp(String address) {
    final host = Uri.tryParse(address)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return false;
    if (host == 'localhost' || host.endsWith('.localhost') || host == '::1') return true;
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final octets = [for (final p in parts) int.tryParse(p)];
    if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
    final a = octets[0]!;
    final b = octets[1]!;
    return a == 127 ||
        a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 169 && b == 254) ||
        (a == 100 && b >= 64 && b <= 127);
  }

  void _checkAccountTransport() {
    final address = mockServerAddress.trim().toLowerCase();
    if (address.isEmpty) throw const KdError(KdErrorCode.network, 'No server configured');
    if (address.startsWith('http://') && !allowsHttp(address)) {
      throw const KdError('insecure_transport', 'Plain http is limited to private networks');
    }
  }

  void _recordLogin(String username, DateTime at, String method, String result, [String? reason]) {
    final records = _loginRecords.putIfAbsent(username, () => []);
    records.insert(
      0,
      AccountLoginRecord(
        id: 'mock-login-${++_loginSeq}',
        at: at,
        username: username,
        ip: '192.0.2.1',
        userAgent: 'Preview client',
        method: method,
        result: result,
        reason: reason,
      ),
    );
    if (records.length > 200) records.removeLast();
  }

  /// Records the current account's simulated decision about a web login.
  void recordMockQrDecision({required bool approved}) {
    if (currentUser case final user?) {
      _recordLogin(
        user.username,
        DateTime.now(),
        'qr',
        approved ? 'qr_approved' : 'qr_denied',
        approved ? null : 'rejected_by_user',
      );
    }
  }

  KdError _failedLogin(String username, DateTime at, String method, String result, String reason) {
    _recentFailures.add(at);
    if (_recentFailures.length > 3) _recentFailures.removeAt(0);
    final failures = _loginFailures.update(username, (count) => count + 1, ifAbsent: () => 1);
    final seconds = failures % 5 == 0 ? math.min(1800, 60 << math.min(failures ~/ 5 - 1, 5)) : 0;
    if (seconds > 0) _loginCooldowns[username] = at.add(Duration(seconds: seconds));
    _recordLogin(username, at, method, result, reason);
    if (result == KdErrorCode.captchaRequired) {
      return const KdError(KdErrorCode.captchaRequired, 'Request a new verification image');
    }
    if (seconds > 0) return KdError.withRetryAfter(KdErrorCode.loginLocked, seconds);
    return const KdError('invalid_credentials', 'Invalid username, password or verification code');
  }

  @override
  Future<AccountUser> signIn({
    required String username,
    required String password,
    String? totp,
    String? captchaId,
    String? captchaAnswer,
    bool claimThisDevice = true,
  }) async {
    _ensureAccountState();
    mockAccountCalls.add('signIn:$username');
    await mockWait(options.stepDelay);
    _checkAccountTransport();
    final name = username.trim().toLowerCase();
    final now = DateTime.now();
    if (_loginCooldowns[name] case final deadline? when deadline.isAfter(now)) {
      _recordLogin(name, now, 'password', 'login_locked', 'cooldown');
      throw KdError.withRetryAfter(
        KdErrorCode.loginLocked,
        (deadline.difference(now).inMilliseconds + 999) ~/ 1000,
      );
    }
    if (captchaId != null && captchaAnswer != null) {
      final expires = _captchas.remove(captchaId);
      if (expires == null ||
          !expires.isAfter(now) ||
          captchaAnswer.toUpperCase() != MockAccounts.captchaAnswer) {
        throw _failedLogin(name, now, 'password', 'captcha_required', 'captcha_invalid');
      }
    } else if (_recentFailures.length == 3 &&
        _recentFailures.first.isAfter(now.subtract(const Duration(minutes: 15)))) {
      _recordLogin(name, now, 'password', 'captcha_required', 'captcha_missing');
      throw const KdError(KdErrorCode.captchaRequired, 'A verification image is required');
    }
    final user = _findAccount(name);
    if (user == null || password != MockAccounts.password) {
      throw _failedLogin(name, now, 'password', 'failure', 'invalid_credentials');
    }
    final enabled = _totpEnabled[name] ?? user.totpEnabled;
    if (enabled) {
      if (totp == null) {
        _recordLogin(name, now, 'totp', 'failure', 'totp_required');
        throw const KdError('totp_required', 'A verification code is required');
      }
      if (totp != MockAccounts.totpCode) {
        throw _failedLogin(name, now, 'totp', 'totp_failed', 'invalid_totp');
      }
    }
    if (user.username == MockAccounts.unreachable) {
      throw const KdError(KdErrorCode.network, 'The server did not answer');
    }
    if (user.username == MockAccounts.forbidden) {
      throw const KdError('forbidden', 'This account cannot sign in here');
    }
    _loginFailures.remove(name);
    _loginCooldowns.remove(name);
    _recordLogin(name, now, enabled ? 'totp' : 'password', 'success');
    final signedIn = _withTotp(user, enabled, adminTrusted: user.adminTrusted || enabled);
    return _finishSignIn(signedIn, claimThisDevice: claimThisDevice);
  }

  AccountUser _finishSignIn(AccountUser user, {required bool claimThisDevice}) {
    _pendingClaim = null;
    _lastClaim = null;
    _qrChallenge = null;
    _approvedQrUser = null;
    _setUser(user);
    if (claimThisDevice) _claim(user);
    return user;
  }

  @override
  Future<AccountQrChallenge> startQrSignIn() async {
    _ensureAccountState();
    _checkAccountTransport();
    final id = 'mock-account-qr-${++_qrSeq}';
    final challenge = AccountQrChallenge(
      id: id,
      payload: 'kubedesk://login/$id',
      expiresAt: DateTime.now().add(const Duration(minutes: 2)),
    );
    _qrChallenge = challenge;
    _approvedQrUser = null;
    return challenge;
  }

  /// Approves the current mock QR sign-in as [username].
  void approveMockQrSignIn(String username) {
    _approvedQrUser = _findAccount(username);
  }

  @override
  Future<AccountUser?> pollQrSignIn(String id, {bool claimThisDevice = true}) async {
    _checkAccountTransport();
    final challenge = _qrChallenge;
    if (challenge == null || id != challenge.id || !challenge.expiresAt.isAfter(DateTime.now())) {
      throw const KdError(KdErrorCode.qrExpired, 'The QR sign-in expired');
    }
    final user = _approvedQrUser;
    if (user == null) return null;
    final enabled = _totpEnabled[user.username] ?? user.totpEnabled;
    _recordLogin(user.username, DateTime.now(), 'qr', 'success');
    return _finishSignIn(_withTotp(user, enabled), claimThisDevice: claimThisDevice);
  }

  @override
  Future<AccountCaptcha> loginCaptcha() async {
    mockAccountCalls.add('loginCaptcha');
    await mockWait(options.stepDelay);
    _checkAccountTransport();
    final now = DateTime.now();
    final id = 'mock-captcha-${++_captchaSeq}';
    final expires = now.add(const Duration(minutes: 2));
    _captchas.removeWhere((_, expiry) => !expiry.isAfter(now));
    _captchas[id] = expires;
    return AccountCaptcha(
      captchaId: id,
      imageBytes: base64Decode(MockAccounts._captchaPng),
      contentType: 'image/png',
      expiresAt: expires,
    );
  }

  @override
  Future<List<AccountLoginRecord>> recentLogins({int? limit}) async {
    mockAccountCalls.add('recentLogins');
    await mockWait(options.stepDelay);
    final user = _requireUser();
    final count = limit ?? 20;
    if (count < 1 || count > 200) {
      throw const KdError(KdErrorCode.invalidArgument, 'limit must be between 1 and 200');
    }
    return List.unmodifiable((_loginRecords[user.username] ?? []).take(count));
  }

  @override
  Future<AccountTotpSetup> totpSetup() async {
    mockAccountCalls.add('totpSetup');
    await mockWait(options.stepDelay);
    final user = _requireUser();
    _checkAccountTransport();
    if (user.totpEnabled) {
      throw const KdError('conflict', 'Two-step verification is already enabled');
    }
    _totpPending[user.username] = DateTime.now().add(const Duration(minutes: 10));
    final uri = Uri(
      scheme: 'otpauth',
      host: 'totp',
      pathSegments: ['KubeDesk:${user.username}'],
      queryParameters: {
        'secret': MockAccounts._totpSecret,
        'issuer': 'KubeDesk',
        'algorithm': 'SHA1',
        'digits': '6',
        'period': '30',
      },
    );
    return AccountTotpSetup(secret: MockAccounts._totpSecret, otpauthUrl: uri.toString());
  }

  @override
  Future<AccountUser> totpEnable(String code) => _setTotp(code, enabled: true);

  @override
  Future<AccountUser> totpDisable(String code) => _setTotp(code, enabled: false);

  Future<AccountUser> _setTotp(String code, {required bool enabled}) async {
    mockAccountCalls.add(enabled ? 'totpEnable' : 'totpDisable');
    await mockWait(options.stepDelay);
    final user = _requireUser();
    _checkAccountTransport();
    if (enabled && _totpPending[user.username]?.isAfter(DateTime.now()) != true) {
      throw const KdError('invalid_request', 'Set up a new secret first');
    }
    if (!enabled && !user.totpEnabled) {
      throw const KdError('invalid_request', 'Two-step verification is not enabled');
    }
    if (code != MockAccounts.totpCode) {
      throw const KdError('invalid_credentials', 'Invalid username, password or verification code');
    }
    _totpPending.remove(user.username);
    _totpEnabled[user.username] = enabled;
    final updated = _withTotp(user, enabled);
    _setUser(updated);
    return updated;
  }

  @override
  Future<void> signOut() async {
    _ensureAccountState();
    mockAccountCalls.add('signOut');
    await mockWait(options.stepDelay);
    _pendingClaim = null;
    _qrChallenge = null;
    _approvedQrUser = null;
    _lastClaim = null;
    _setUser(null);
  }

  @override
  DeviceClaimResult? get lastDeviceClaimResult => _lastClaim;

  @override
  Stream<DeviceClaimResult> get deviceClaimResults => _claimResults.stream;

  @override
  Future<DeviceClaimResult> claimThisDevice() async => _claim(_requireUser());

  DeviceClaimResult _claim(AccountUser user) {
    mockDeviceClaimAttempts++;
    final device = localDevice;
    final id = device.id;
    final owner = _localClaimOwners[id];
    final result =
        mockDeviceClaimResult ??
        (hostServiceConnection.controllerOnly
            ? DeviceClaimResult.serviceUnavailable
            : !currentServerStatus.isOnline || id == null
            ? DeviceClaimResult.pending
            : owner != null && owner != user.id
            ? DeviceClaimResult.ownedByAnotherAccount
            : mockAccountDevices.any((entry) => entry.id == id)
            ? DeviceClaimResult.alreadyOwned
            : DeviceClaimResult.added);
    _pendingClaim = result == DeviceClaimResult.pending
        ? (userId: user.id, server: mockServerAddress)
        : null;
    if (id != null &&
        (result == DeviceClaimResult.added || result == DeviceClaimResult.alreadyOwned)) {
      _localClaimOwners[id] = user.id;
      if (!mockAccountDevices.any((entry) => entry.id == id)) {
        mockAccountDevices = [
          ...mockAccountDevices,
          AccountDevice(
            id: id,
            name: device.name,
            platform: device.platform.name,
            online: currentServerStatus.isOnline,
          ),
        ];
      }
    }
    _lastClaim = result;
    if (!_claimResults.isClosed) _claimResults.add(result);
    return result;
  }

  /// Resumes a pending claim when the simulated connection and account are ready.
  void retryMockDeviceClaim() {
    final pending = _pendingClaim;
    final user = _user;
    if (pending != null &&
        user?.id == pending.userId &&
        pending.server == mockServerAddress &&
        currentServerStatus.isOnline &&
        !hostServiceConnection.controllerOnly) {
      _claim(user!);
    }
  }

  @override
  Future<void> releaseDevice(String deviceId) async {
    final user = _requireUser();
    final owner = _localClaimOwners[deviceId];
    if ((owner != null && owner != user.id) ||
        !mockAccountDevices.any((device) => device.id == deviceId)) {
      throw const KdError(KdErrorCode.notFound, 'No owned device with that ID');
    }
    _localClaimOwners.remove(deviceId);
    mockAccountDevices = mockAccountDevices.where((device) => device.id != deviceId).toList();
    if (localDevice.id == deviceId) _pendingClaim = null;
  }

  @override
  Future<List<AccountDevice>> devices() async {
    final user = _requireUser();
    mockAccountCalls.add('devices');
    await mockWait(options.stepDelay);
    _requireUser();
    return List.unmodifiable(
      _visibleDevices(user).map((device) {
        final isLocal = device.id == localDevice.id;
        final ownerId =
            _localClaimOwners[device.id] ??
            device.ownerId ??
            (mockAccountDevices.contains(device) ? user.id : null);
        if (!isLocal && device.ownerId == ownerId) return device;
        return AccountDevice(
          id: device.id,
          name: device.name,
          alias: device.alias,
          platform: device.platform,
          online: isLocal ? currentServerStatus.isOnline : device.online,
          lastSeenAt: device.lastSeenAt,
          tags: device.tags,
          isLocal: isLocal,
          ownerId: ownerId,
        );
      }),
    );
  }

  Iterable<AccountDevice> _visibleDevices(AccountUser user) sync* {
    yield* mockAccountDevices.where(
      (device) => user.isAdmin || (_localClaimOwners[device.id] ?? user.id) == user.id,
    );
    if (user.isAdmin) yield* mockOtherUsersDevices;
  }

  @override
  Future<List<AddressBook>> addressBooks() async {
    _requireUser();
    await mockWait(options.stepDelay);
    return List.unmodifiable(_books.values);
  }

  @override
  Future<AddressBook> createAddressBook(String name) async {
    _requireUser();
    await mockWait(options.stepDelay);
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw const KdError('invalid_argument', 'A name is required');
    final book = AddressBook(id: 'book-${++_bookSeq}', name: trimmed);
    _books[book.id] = book;
    _entries[book.id] = const [];
    return book;
  }

  @override
  Future<void> deleteAddressBook(String bookId) async {
    _requireUser();
    await mockWait(options.stepDelay);
    if (_books.remove(bookId) == null) throw const KdError(KdErrorCode.notFound, 'No such book');
    _entries.remove(bookId);
  }

  List<AddressBookEntry> _bookEntries(String bookId) {
    final list = _entries[bookId];
    if (list == null) throw const KdError(KdErrorCode.notFound, 'No such book');
    return list;
  }

  AddressBookEntry _withDevice(AddressBookEntry entry, AccountUser user) {
    final device = _visibleDevices(
      user,
    ).where((device) => device.id == entry.deviceId).firstOrNull;
    return AddressBookEntry(
      id: entry.id,
      deviceId: entry.deviceId,
      alias: entry.alias,
      tags: entry.tags,
      note: entry.note,
      online: device?.online,
      platform: DevicePlatform.fromName(device?.platform),
      deviceName: device?.name,
    );
  }

  @override
  Future<List<AddressBookEntry>> entries(String bookId) async {
    _requireUser();
    await mockWait(options.stepDelay);
    final user = _requireUser();
    return List.unmodifiable(
      _bookEntries(bookId).map((entry) => _withDevice(entry, user)),
    );
  }

  @override
  Future<AddressBookEntry> addEntry(
    String bookId, {
    required String deviceId,
    String? alias,
    List<String> tags = const [],
    String? note,
  }) async {
    _requireUser();
    await mockWait(options.stepDelay);
    final list = _bookEntries(bookId);
    final id = deviceId.trim();
    if (id.isEmpty) throw const KdError('invalid_argument', 'A device ID is required');
    if (list.any((e) => e.deviceId.toLowerCase() == id.toLowerCase())) {
      throw const KdError(KdErrorCode.exists, 'The device is already in this book');
    }
    final entry = AddressBookEntry(
      id: 'entry-${++_entrySeq}',
      deviceId: id,
      alias: _blankToNull(alias),
      tags: List.unmodifiable(tags),
      note: _blankToNull(note),
    );
    _entries[bookId] = [...list, entry];
    return _withDevice(entry, _requireUser());
  }

  /// Passing null leaves a field as it is; an empty string or list clears it.
  @override
  Future<AddressBookEntry> updateEntry(
    String bookId,
    String entryId, {
    String? alias,
    List<String>? tags,
    String? note,
  }) async {
    _requireUser();
    await mockWait(options.stepDelay);
    final list = _bookEntries(bookId);
    final index = list.indexWhere((e) => e.id == entryId);
    if (index < 0) throw const KdError(KdErrorCode.notFound, 'No such entry');
    final old = list[index];
    final next = AddressBookEntry(
      id: old.id,
      deviceId: old.deviceId,
      alias: alias == null ? old.alias : _blankToNull(alias),
      tags: tags == null ? old.tags : List.unmodifiable(tags),
      note: note == null ? old.note : _blankToNull(note),
    );
    _entries[bookId] = [...list]..[index] = next;
    return _withDevice(next, _requireUser());
  }

  @override
  Future<void> removeEntry(String bookId, String entryId) async {
    _requireUser();
    await mockWait(options.stepDelay);
    final list = _bookEntries(bookId);
    if (!list.any((e) => e.id == entryId)) {
      throw const KdError(KdErrorCode.notFound, 'No such entry');
    }
    _entries[bookId] = [
      for (final e in list)
        if (e.id != entryId) e,
    ];
  }

  static String? _blankToNull(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// Closes the user stream; part of the client's `dispose`.
  void disposeAccount() {
    unawaited(_claimResults.close());
    unawaited(_userEvents.close());
  }

  static List<AccountDevice> _seedDevices() {
    final now = DateTime.now();
    return [
      const AccountDevice(
        id: 'desk-482907',
        name: 'Studio Mac',
        platform: 'macos',
        online: true,
        tags: ['this computer'],
      ),
      const AccountDevice(id: 'office-pc', name: 'Office PC', platform: 'windows', online: true),
      const AccountDevice(
        id: 'mac-mini',
        name: 'Mac mini (living room)',
        alias: 'Living room Mac',
        platform: 'macos',
        online: true,
        tags: ['home'],
      ),
      AccountDevice(
        id: 'build-box',
        name: 'Build box',
        platform: 'linux',
        online: false,
        lastSeenAt: now.subtract(const Duration(hours: 3)),
        tags: ['ci'],
      ),
      const AccountDevice(
        id: 'design-imac',
        name: 'Design iMac',
        platform: 'macos',
        online: true,
      ),
      AccountDevice(
        id: 'front-desk',
        name: 'Front desk PC',
        platform: 'windows',
        online: false,
        lastSeenAt: now.subtract(const Duration(days: 1, hours: 2)),
      ),
      const AccountDevice(
        id: 'pixel-8',
        name: 'Pixel phone',
        alias: 'Alex phone',
        platform: 'android',
        online: true,
      ),
    ];
  }

  static List<AccountDevice> _seedOthersDevices() => [
    const AccountDevice(
      id: 'lab-server',
      name: 'Lab server',
      platform: 'linux',
      online: true,
      tags: ['lab'],
    ),
    AccountDevice(
      id: 'reception-pc',
      name: 'Reception PC',
      platform: 'windows',
      online: false,
      lastSeenAt: DateTime.now().subtract(const Duration(days: 9)),
    ),
  ];
}
