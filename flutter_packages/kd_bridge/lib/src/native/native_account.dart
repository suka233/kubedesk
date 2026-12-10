import 'dart:async';
import 'dart:convert';

import '../../kd_bridge.dart';
import 'generated/api.dart' as rust;
import 'native_session.dart';

/// Metadata adapter; credentials and refresh persistence belong to the SDK.
class NativeAccount implements AccountService {
  NativeAccount({required this.call, required this.server, this.canClaimDevice});

  final bool Function()? canClaimDevice;

  final Future<String> Function(String) call;
  final String Function() server;
  final _changes = StreamController<AccountUser?>.broadcast();
  final _claimResults = StreamController<DeviceClaimResult>.broadcast();
  AccountUser? _user;
  DeviceClaimResult? _lastClaim;
  int _deferredClaimCount = 0;
  Future<void> _sessionActions = Future.value();
  bool _restoring = false;
  String? _configured;
  Future<void>? _configuration;
  bool _disposed = false;
  int _onlineCount = 0;
  int? _retryAfterOnlineCount;

  Future<dynamic> _request(Map<String, Object?> request) async =>
      jsonDecode(await nativeCall(() => call(jsonEncode(request))));

  static AccountUser _parseUser(Map<String, dynamic> value) => AccountUser(
    id: value['id'] as String,
    username: value['username'] as String,
    displayName: value['display_name'] as String,
    isAdmin: value['role'] == 'admin',
    totpEnabled: value['totp_enabled'] == true,
    adminTrusted: value['admin_trusted'] == true,
  );

  void _setUser(dynamic value, {bool restoring = false}) {
    final next = value == null ? null : _parseUser(value as Map<String, dynamic>);
    if (next?.id != _user?.id) _lastClaim = null;
    _user = next;
    if (!restoring) _retryAfterOnlineCount = null;
    _setRestoring(restoring);
  }

  void _setRestoring(bool restoring) {
    _restoring = restoring;
    if (!_disposed) _changes.add(_user);
  }

  /// Restores an account only for the currently configured server.
  Future<void> configure({bool refresh = false}) async {
    while (_configuration != null) {
      try {
        await _configuration;
      } on KdError {
        // A concurrent restore may have failed before this configuration.
      }
    }
    final address = server();
    if (!refresh && _configured == address) return;
    if (_configured != address) {
      _user = null;
      _lastClaim = null;
    }
    _configured = address;
    await _runRestore(address, 'configure');
  }

  Future<void> _runRestore(String address, String kind) async {
    final configuration = _restore(address, kind);
    _configuration = configuration;
    try {
      await configuration;
    } finally {
      _configuration = null;
      _resumeIfReady();
    }
  }

  Future<void> _restore(String address, String kind) async {
    final onlineCount = _onlineCount;
    _retryAfterOnlineCount = null;
    if (kind == 'configure') _setRestoring(true);
    try {
      final value = await _request({
        'kind': kind,
        if (kind == 'configure') 'server': address,
      });
      _setUser(value);
    } on KdError catch (error) {
      switch (error.code) {
        case KdErrorCode.network || KdErrorCode.timeout || KdErrorCode.serverUnavailable:
          _retryAfterOnlineCount = onlineCount;
        case KdErrorCode.notSignedIn:
          _setUser(null);
          return;
        default:
          if (_user == null) _configured = null;
          _setRestoring(false);
      }
      rethrow;
    }
  }

  /// Resumes a pending restoration once for each new server connection.
  void serverOnline() {
    _onlineCount++;
    _resumeIfReady();
  }

  void _resumeIfReady() {
    final address = _configured;
    final failedOn = _retryAfterOnlineCount;
    if (!_disposed &&
        _configuration == null &&
        address != null &&
        address == server() &&
        failedOn != null &&
        failedOn < _onlineCount) {
      unawaited(_restoreOnReconnect(address));
    }
  }

  Future<void> _restoreOnReconnect(String address) async {
    try {
      await _runRestore(address, 'restore');
    } on KdError {
      // A transport failure leaves restoration pending for the next connection.
    }
  }

  /// Receives identity and deferred claim results from the runtime.
  void receive(rust.NativeEvent event) {
    switch (event.kind) {
      case 'account_user':
        final value = jsonDecode(event.text);
        if (!_restoring || value != null) _setUser(value, restoring: _restoring);
      case 'account_device_claim':
        final value = jsonDecode(event.text) as Map<String, dynamic>;
        if (_user?.id == value['user_id']) {
          _deferredClaimCount++;
          _publishClaim(_parseClaim(value['result']));
        }
    }
  }

  Future<T> _sessionAction<T>(Future<T> Function() action) {
    final next = _sessionActions.then((_) => action());
    _sessionActions = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  @override
  AccountUser? get currentUser => _user;
  @override
  bool get restoring => _restoring;
  @override
  Stream<AccountUser?> get userChanges => _changes.stream;

  @override
  Future<AccountUser> signIn({
    required String username,
    required String password,
    String? totp,
    String? captchaId,
    String? captchaAnswer,
    bool claimThisDevice = true,
  }) => _sessionAction(() async {
    await configure();
    final value = await _request({
      'kind': 'sign_in',
      'username': username,
      'password': password,
      'totp': ?totp,
      'captcha_id': ?captchaId,
      'captcha_answer': ?captchaAnswer,
    });
    return _finishSignIn(value, claimThisDevice: claimThisDevice);
  });

  @override
  Future<AccountQrChallenge> startQrSignIn() => _sessionAction(() async {
    await configure();
    final value = await _request({'kind': 'qr_sign_in_start'}) as Map<String, dynamic>;
    return AccountQrChallenge(
      id: value['qr_id'] as String,
      payload: value['qr_payload'] as String,
      expiresAt: DateTime.parse(value['expires_at'] as String),
    );
  });

  @override
  Future<AccountUser?> pollQrSignIn(String id, {bool claimThisDevice = true}) =>
      _sessionAction(() async {
        await configure();
        final value = await _request({'kind': 'qr_sign_in_poll', 'entry_id': id});
        if (value == null) return null;
        return _finishSignIn(value, claimThisDevice: claimThisDevice);
      });

  Future<AccountUser> _finishSignIn(dynamic value, {required bool claimThisDevice}) async {
    _setUser(value);
    final user = _user!;
    _lastClaim = null;
    if (claimThisDevice && (canClaimDevice?.call() ?? true)) {
      await _claim(user, fromSignIn: true);
    }
    return user;
  }

  @override
  Future<AccountCaptcha> loginCaptcha() async {
    await configure();
    final value = await _request({'kind': 'login_captcha'}) as Map<String, dynamic>;
    return AccountCaptcha(
      captchaId: value['captcha_id'] as String,
      imageBytes: base64Decode(value['image_base64'] as String),
      contentType: value['content_type'] as String,
      expiresAt: DateTime.parse(value['expires_at'] as String),
    );
  }

  @override
  Future<List<AccountLoginRecord>> recentLogins({int? limit}) async =>
      (await _authenticated({'kind': 'recent_logins', 'limit': ?limit}) as List<dynamic>)
          .map((item) {
            final value = item as Map<String, dynamic>;
            return AccountLoginRecord(
              id: value['id'] as String,
              at: DateTime.parse(value['at'] as String),
              username: value['username'] as String?,
              ip: value['ip'] as String?,
              userAgent: value['user_agent'] as String?,
              method: value['method'] as String,
              result: value['result'] as String,
              reason: value['reason'] as String?,
            );
          })
          .toList(growable: false);

  @override
  Future<AccountTotpSetup> totpSetup() async {
    final value = await _authenticated({'kind': 'totp_setup'}) as Map<String, dynamic>;
    final secret = value.remove('secret') as String;
    final otpauthUrl = value.remove('otpauth_url') as String;
    return AccountTotpSetup(secret: secret, otpauthUrl: otpauthUrl, extra: Map.unmodifiable(value));
  }

  @override
  Future<AccountUser> totpEnable(String code) => _setTotp('totp_enable', code);

  @override
  Future<AccountUser> totpDisable(String code) => _setTotp('totp_disable', code);

  Future<AccountUser> _setTotp(String kind, String code) async {
    final value = await _authenticated({'kind': kind, 'code': code});
    _setUser(value);
    return _user!;
  }

  @override
  Future<void> signOut() => _sessionAction(() async {
    await configure();
    try {
      await _request({'kind': 'sign_out'});
    } finally {
      _setUser(null);
    }
  });

  static DeviceClaimResult _parseClaim(dynamic value) => switch (value) {
    'added' => DeviceClaimResult.added,
    'already_owned' => DeviceClaimResult.alreadyOwned,
    'owned_by_another_account' => DeviceClaimResult.ownedByAnotherAccount,
    'pending' => DeviceClaimResult.pending,
    'unsupported' => DeviceClaimResult.unsupported,
    'service_unavailable' => DeviceClaimResult.serviceUnavailable,
    'different_server' => DeviceClaimResult.differentServer,
    _ => DeviceClaimResult.failed,
  };

  void _publishClaim(DeviceClaimResult result) {
    _lastClaim = result;
    if (!_disposed) _claimResults.add(result);
  }

  Future<DeviceClaimResult> _claim(AccountUser user, {bool fromSignIn = false}) async {
    final address = _configured;
    final deferredCount = _deferredClaimCount;
    DeviceClaimResult result;
    try {
      result = _parseClaim(await _request({'kind': 'claim_this_device', 'user_id': user.id}));
    } on KdError catch (error) {
      if (error.code == KdErrorCode.notSignedIn && _configured == address && _user?.id == user.id) {
        _setUser(null);
      }
      if (!fromSignIn) rethrow;
      result = DeviceClaimResult.failed;
    }
    if (_configured == address &&
        _user?.id == user.id &&
        (result != DeviceClaimResult.pending || _deferredClaimCount == deferredCount)) {
      _publishClaim(result);
    }
    return result;
  }

  @override
  DeviceClaimResult? get lastDeviceClaimResult => _lastClaim;

  @override
  Stream<DeviceClaimResult> get deviceClaimResults => _claimResults.stream;

  @override
  Future<DeviceClaimResult> claimThisDevice() => _sessionAction(() async {
    await configure();
    final user = _user;
    if (user == null) throw const KdError(KdErrorCode.notSignedIn, 'Sign in to add this device');
    return _claim(user);
  });

  @override
  Future<void> releaseDevice(String deviceId) => _sessionAction(() async {
    await _authenticated({'kind': 'device_release', 'device_id': deviceId});
  });

  Future<dynamic> _authenticated(Map<String, Object?> request) async {
    await configure();
    try {
      return await _request(request);
    } on KdError catch (error) {
      if (error.code == 'not_signed_in') _setUser(null);
      rethrow;
    }
  }

  @override
  Future<List<AccountDevice>> devices() async =>
      (await _authenticated({'kind': 'devices'}) as List<dynamic>)
          .map((item) {
            final value = item as Map<String, dynamic>;
            return AccountDevice(
              id: value['id'] as String,
              name: value['name'] as String,
              alias: value['alias'] as String?,
              platform: value['platform'] as String,
              online: value['online'] as bool,
              lastSeenAt: value['last_seen_at'] == null
                  ? null
                  : DateTime.parse(value['last_seen_at'] as String),
              tags: List<String>.unmodifiable(value['tags'] as List<dynamic>),
              isLocal: value['is_local'] == true,
              ownerId: (value['owner'] as Map<String, dynamic>?)?['id'] as String?,
            );
          })
          .toList(growable: false);

  static AddressBook _book(dynamic item) {
    final value = item as Map<String, dynamic>;
    return AddressBook(id: value['id'] as String, name: value['name'] as String);
  }

  static AddressBookEntry _entry(dynamic item) {
    final value = item as Map<String, dynamic>;
    return AddressBookEntry(
      id: value['id'] as String,
      deviceId: value['device_id'] as String,
      alias: value['alias'] as String?,
      note: value['note'] as String?,
      tags: List<String>.unmodifiable(value['tags'] as List<dynamic>),
      online: value['online'] as bool?,
      platform: DevicePlatform.fromName(value['platform'] as String?),
      deviceName: value['device_name'] as String?,
    );
  }

  @override
  Future<List<AddressBook>> addressBooks() async =>
      (await _authenticated({'kind': 'books'}) as List<dynamic>).map(_book).toList(growable: false);
  @override
  Future<AddressBook> createAddressBook(String name) async =>
      _book(await _authenticated({'kind': 'book_create', 'name': name}));
  @override
  Future<void> deleteAddressBook(String bookId) async {
    await _authenticated({'kind': 'book_delete', 'book_id': bookId});
  }

  @override
  Future<List<AddressBookEntry>> entries(String bookId) async =>
      (await _authenticated({'kind': 'entries', 'book_id': bookId}) as List<dynamic>)
          .map(_entry)
          .toList(growable: false);
  @override
  Future<AddressBookEntry> addEntry(
    String bookId, {
    required String deviceId,
    String? alias,
    List<String> tags = const [],
    String? note,
  }) async => _entry(
    await _authenticated({
      'kind': 'entry_add',
      'book_id': bookId,
      'device_id': deviceId,
      'alias': alias ?? '',
      'tags': tags,
      'note': note ?? '',
    }),
  );
  @override
  Future<AddressBookEntry> updateEntry(
    String bookId,
    String entryId, {
    String? alias,
    List<String>? tags,
    String? note,
  }) async => _entry(
    await _authenticated({
      'kind': 'entry_update',
      'book_id': bookId,
      'entry_id': entryId,
      'alias': ?alias,
      'tags': ?tags,
      'note': ?note,
    }),
  );
  @override
  Future<void> removeEntry(String bookId, String entryId) async {
    await _authenticated({'kind': 'entry_remove', 'book_id': bookId, 'entry_id': entryId});
  }

  /// QR operations share the configured SDK account transport.
  Future<Map<String, dynamic>> qrRequest(
    String method,
    String path,
    Map<String, Object?>? body,
    bool authenticated,
  ) async {
    if (method == 'GET') {
      return await _authenticated({
            'kind': 'web_login_status',
            'entry_id': Uri(path: path).pathSegments[2],
            if (authenticated) 'authenticated': true,
          })
          as Map<String, dynamic>;
    }
    if (path.startsWith('/auth/qr/') && path.endsWith('/approve')) {
      await _authenticated({
        'kind': 'web_login',
        'entry_id': Uri(path: path).pathSegments[2],
        'approve': body?['approve'] == true,
      });
      return {};
    }
    return await _authenticated({
          'kind': 'qr_share',
          'device_id': body?['device_id'],
          'scopes': body?['scopes'],
          'ttl_seconds': body?['ttl_seconds'],
        })
        as Map<String, dynamic>;
  }

  Future<void> dispose() async {
    _disposed = true;
    try {
      await _configuration;
    } on KdError {
      // Restoration may still be waiting on the network during shutdown.
    }
    await _changes.close();
    await _claimResults.close();
  }
}
