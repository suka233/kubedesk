import 'dart:typed_data';

import 'client.dart';
import 'errors.dart';
import 'models.dart';

/// The signed-in account on the configured server.
class AccountUser {
  const AccountUser({
    required this.id,
    required this.username,
    required this.displayName,
    required this.isAdmin,
    required this.totpEnabled,
    this.adminTrusted = false,
  });

  final String id;
  final String username;
  final String displayName;
  final bool isAdmin;
  final bool totpEnabled;

  /// Whether the server trusts this session for administrator QR decisions.
  final bool adminTrusted;
}

/// One-time image challenge for password sign-in.
class AccountCaptcha {
  const AccountCaptcha({
    required this.captchaId,
    required this.imageBytes,
    required this.contentType,
    required this.expiresAt,
  });

  final String captchaId;
  final Uint8List imageBytes;
  final String contentType;
  final DateTime expiresAt;
}

/// A QR sign-in request created on this device.
class AccountQrChallenge {
  const AccountQrChallenge({
    required this.id,
    required this.payload,
    required this.expiresAt,
  });

  final String id;
  final String payload;
  final DateTime expiresAt;
}

/// Outcome of adding this device to the current account.
enum DeviceClaimResult {
  added,
  alreadyOwned,
  ownedByAnotherAccount,

  /// Saved locally for another attempt after reconnecting.
  pending,

  /// The hosting service does not implement device claiming.
  unsupported,

  /// The App cannot access the hosting service from this session.
  serviceUnavailable,

  /// The hosting service and the account are configured for different servers.
  differentServer,

  /// A registration error or an unexpected automatic claim failure.
  failed,
}

/// Credentials to configure an authenticator for the current account.
class AccountTotpSetup {
  const AccountTotpSetup({
    required this.secret,
    required this.otpauthUrl,
    this.extra = const {},
  });

  /// Base32 key for manual setup.
  final String secret;

  /// Provisioning URI to encode as a QR code.
  final String otpauthUrl;

  /// Additional fields supplied by the server.
  final Map<String, Object?> extra;
}

/// A sign-in event for the current account.
class AccountLoginRecord {
  const AccountLoginRecord({
    required this.id,
    required this.at,
    required this.method,
    required this.result,
    this.username,
    this.ip,
    this.userAgent,
    this.reason,
  });

  final String id;
  final DateTime at;
  final String? username;
  final String? ip;
  final String? userAgent;
  final String method;
  final String result;
  final String? reason;
}

/// A device visible to the signed-in account (its own, or all for admins).
class AccountDevice {
  const AccountDevice({
    required this.id,
    required this.name,
    this.alias,
    required this.platform,
    required this.online,
    this.lastSeenAt,
    this.tags = const [],
    this.isLocal = false,
    this.ownerId,
  });

  final String id;
  final String name;
  final String? alias;

  /// `windows`, `macos`, `linux`, `android`, `ios` or `web`.
  final String platform;
  final bool online;
  final DateTime? lastSeenAt;
  final List<String> tags;

  /// Whether this entry represents this App's current host on the account server.
  final bool isLocal;

  /// The owning account's ID, if the server has assigned the device to an account.
  final String? ownerId;
}

class AddressBook {
  const AddressBook({required this.id, required this.name});
  final String id;
  final String name;
}

/// Passwords are never stored in address books.
class AddressBookEntry {
  const AddressBookEntry({
    required this.id,
    required this.deviceId,
    this.alias,
    this.tags = const [],
    this.note,
    this.online,
    this.platform,
    this.deviceName,
  });

  final String id;
  final String deviceId;
  final String? alias;
  final List<String> tags;
  final String? note;

  /// Server presence at the time of the request, or null if unavailable.
  final bool? online;

  /// Platform of the device visible to this account, when known.
  final DevicePlatform? platform;

  /// Device-reported name available to this account.
  final String? deviceName;
}

/// Account sign-in, the account's devices and address books.
///
/// Use [loginCaptcha] after `captcha_required`. `login_locked` may carry
/// [KdError.retryAfter] seconds. `totp_required` asks for the account's code.
abstract interface class AccountService {
  /// Restored from the previous run when its refresh token is still valid.
  AccountUser? get currentUser;

  /// True while restoring saved credentials or waiting for the server to return.
  /// [currentUser] becomes available after the server validates the credentials.
  bool get restoring;

  /// Emits whenever [currentUser] or [restoring] changes, with the current user.
  Stream<AccountUser?> get userChanges;

  /// Signs in with a password and the optional second-step code.
  Future<AccountUser> signIn({
    required String username,
    required String password,
    String? totp,
    String? captchaId,
    String? captchaAnswer,
    bool claimThisDevice = true,
  });

  /// Starts a QR sign-in for this App. Display the returned payload for scanning.
  Future<AccountQrChallenge> startQrSignIn();

  /// Finishes this App's QR sign-in. Returns null while awaiting approval.
  /// An expired or rejected challenge throws `qr_expired`.
  Future<AccountUser?> pollQrSignIn(String id, {bool claimThisDevice = true});

  /// Gets a fresh verification image without requiring an account session.
  Future<AccountCaptcha> loginCaptcha();

  /// Returns the latest sign-in events for the current account, newest first.
  Future<List<AccountLoginRecord>> recentLogins({int? limit});

  /// Starts two-step enrollment for the signed-in account.
  Future<AccountTotpSetup> totpSetup();

  /// Confirms setup and updates [currentUser] and [userChanges].
  /// If an administrator's [AccountUser.adminTrusted] is false, prompt them
  /// to sign in again with their password and a fresh TOTP code.
  Future<AccountUser> totpEnable(String code);

  /// Disables two-step verification with a fresh code from the enrolled
  /// authenticator and updates [currentUser] and [userChanges].
  Future<AccountUser> totpDisable(String code);

  /// Revokes the refresh token on the server and forgets it locally.
  Future<void> signOut();

  /// Latest claim result for this login, or null before any attempt.
  DeviceClaimResult? get lastDeviceClaimResult;

  /// Emits claim results, including a deferred attempt after reconnecting.
  Stream<DeviceClaimResult> get deviceClaimResults;

  /// Adds the local host to the signed-in account.
  Future<DeviceClaimResult> claimThisDevice();

  /// Removes an owned device from the account.
  Future<void> releaseDevice(String deviceId);

  Future<List<AccountDevice>> devices();

  Future<List<AddressBook>> addressBooks();
  Future<AddressBook> createAddressBook(String name);
  Future<void> deleteAddressBook(String bookId);

  Future<List<AddressBookEntry>> entries(String bookId);
  Future<AddressBookEntry> addEntry(
    String bookId, {
    required String deviceId,
    String? alias,
    List<String> tags = const [],
    String? note,
  });
  Future<AddressBookEntry> updateEntry(
    String bookId,
    String entryId, {
    String? alias,
    List<String>? tags,
    String? note,
  });
  Future<void> removeEntry(String bookId, String entryId);
}

extension KubeDeskClientAccount on KubeDeskClient {
  AccountService get account {
    final value = this;
    if (value is AccountService) return value as AccountService;
    throw const KdError('unsupported', 'Accounts are unavailable');
  }
}
