import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/sign_in_sheet.dart';

import '../../support/harness.dart';

/// Mock client whose account calls can be made to fail once, by method name
/// (`signIn`, `loginCaptcha`, `recentLogins`, `totpSetup`, `totpEnable`, `totpDisable`, `signOut`, `devices`, `addressBooks`, `createAddressBook`,
/// `deleteAddressBook`, `entries`, `addEntry`, `updateEntry`, `removeEntry`, `claimThisDevice`,
/// `releaseDevice`),
/// that counts device and entry requests, the calls to reconnect the server and the devices
/// taken out of the account, and can report any online state for the entries of an address book.
class AccountSpyClient extends MockKubeDeskClient {
  AccountSpyClient({super.options});

  final Map<String, KdError> _failures = {};
  int deviceRequests = 0;
  int entryRequests = 0;

  /// How often the app asked the server connection to try again at once.
  int reconnectCalls = 0;

  /// IDs of the devices taken out of the account, in order.
  final List<String> releasedDevices = [];

  /// The `claimThisDevice` flag of every sign-in request, in order.
  final List<bool> signInClaimFlags = [];

  /// The presence the pretend server reports for a device ID in the entries
  /// (true, false or null for "cannot tell"), instead of the mock's own answer.
  final Map<String, bool?> entryPresence = {};

  /// What the pretend server says about the device of an entry: its platform and
  /// the name it reports (each may be null for "unknown"), instead of the
  /// mock's own answer.
  final Map<String, ({DevicePlatform? platform, String? deviceName})> entryDevice = {};

  /// While set, `devices()` waits for it.
  Completer<void>? deviceGate;

  void failNext(String method, KdError error) => _failures[method] = error;

  /// Makes every call of [method] fail until [clearFailures].
  void failAlways(String method, KdError error) => _alwaysFailing[method] = error;

  void clearFailures() => _alwaysFailing.clear();

  final Map<String, KdError> _alwaysFailing = {};

  @override
  Future<void> reconnectServer() {
    reconnectCalls++;
    return super.reconnectServer();
  }

  @override
  Future<DeviceClaimResult> claimThisDevice() async {
    _maybeFail('claimThisDevice');
    return super.claimThisDevice();
  }

  @override
  Future<void> releaseDevice(String deviceId) async {
    _maybeFail('releaseDevice');
    await super.releaseDevice(deviceId);
    releasedDevices.add(deviceId);
  }

  void _maybeFail(String method) {
    final error = _failures.remove(method) ?? _alwaysFailing[method];
    if (error != null) throw error;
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
    signInClaimFlags.add(claimThisDevice);
    _maybeFail('signIn');
    return super.signIn(
      username: username,
      password: password,
      totp: totp,
      captchaId: captchaId,
      captchaAnswer: captchaAnswer,
      claimThisDevice: claimThisDevice,
    );
  }

  @override
  Future<AccountCaptcha> loginCaptcha() async {
    _maybeFail('loginCaptcha');
    return super.loginCaptcha();
  }

  @override
  Future<List<AccountLoginRecord>> recentLogins({int? limit}) async {
    _maybeFail('recentLogins');
    return super.recentLogins(limit: limit);
  }

  @override
  Future<AccountTotpSetup> totpSetup() async {
    _maybeFail('totpSetup');
    return super.totpSetup();
  }

  @override
  Future<AccountUser> totpEnable(String code) async {
    _maybeFail('totpEnable');
    return super.totpEnable(code);
  }

  @override
  Future<AccountUser> totpDisable(String code) async {
    _maybeFail('totpDisable');
    return super.totpDisable(code);
  }

  @override
  Future<void> signOut() async {
    _maybeFail('signOut');
    return super.signOut();
  }

  @override
  Future<List<AccountDevice>> devices() async {
    deviceRequests++;
    await deviceGate?.future;
    _maybeFail('devices');
    return super.devices();
  }

  @override
  Future<List<AddressBook>> addressBooks() async {
    _maybeFail('addressBooks');
    return super.addressBooks();
  }

  @override
  Future<AddressBook> createAddressBook(String name) async {
    _maybeFail('createAddressBook');
    return super.createAddressBook(name);
  }

  @override
  Future<void> deleteAddressBook(String bookId) async {
    _maybeFail('deleteAddressBook');
    return super.deleteAddressBook(bookId);
  }

  @override
  Future<List<AddressBookEntry>> entries(String bookId) async {
    entryRequests++;
    _maybeFail('entries');
    return [
      for (final e in await super.entries(bookId))
        entryPresence.containsKey(e.deviceId) || entryDevice.containsKey(e.deviceId)
            ? AddressBookEntry(
                id: e.id,
                deviceId: e.deviceId,
                alias: e.alias,
                tags: e.tags,
                note: e.note,
                online: entryPresence.containsKey(e.deviceId)
                    ? entryPresence[e.deviceId]
                    : e.online,
                platform: entryDevice.containsKey(e.deviceId)
                    ? entryDevice[e.deviceId]!.platform
                    : e.platform,
                deviceName: entryDevice.containsKey(e.deviceId)
                    ? entryDevice[e.deviceId]!.deviceName
                    : e.deviceName,
              )
            : e,
    ];
  }

  @override
  Future<AddressBookEntry> addEntry(
    String bookId, {
    required String deviceId,
    String? alias,
    List<String> tags = const [],
    String? note,
  }) async {
    _maybeFail('addEntry');
    return super.addEntry(bookId, deviceId: deviceId, alias: alias, tags: tags, note: note);
  }

  @override
  Future<AddressBookEntry> updateEntry(
    String bookId,
    String entryId, {
    String? alias,
    List<String>? tags,
    String? note,
  }) async {
    _maybeFail('updateEntry');
    return super.updateEntry(bookId, entryId, alias: alias, tags: tags, note: note);
  }

  @override
  Future<void> removeEntry(String bookId, String entryId) async {
    _maybeFail('removeEntry');
    return super.removeEntry(bookId, entryId);
  }
}

/// Shows [home] with an [AccountSpyClient]. [account] is signed in at the
/// start (none when null); [setup] runs before the app starts, to script the
/// client.
Future<AccountSpyClient> pumpAccount(
  WidgetTester tester,
  Widget home, {
  String? account,
  String server = kTestServer,
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  bool settle = true,
  void Function(AccountSpyClient client)? setup,
}) async {
  final client = await pumpMobileApp(
    tester,
    home,
    account: account,
    size: size,
    textScale: textScale,
    settle: settle,
    settings: AppSettings(serverAddress: server, language: language, theme: theme),
    createClient: (options) {
      final client = AccountSpyClient(options: options);
      setup?.call(client);
      return client;
    },
  );
  return client as AccountSpyClient;
}

/// A page with one button that opens the sign-in sheet and records its result.
class SignInOpener extends StatelessWidget {
  const SignInOpener({super.key, required this.results});

  final List<bool> results;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FilledButton(
        key: const ValueKey('open-sign-in'),
        onPressed: () async => results.add(await showSignInSheet(context)),
        child: const Text('Open'),
      ),
    ),
  );
}

/// Types into the sign-in sheet's fields.
Future<void> fillSignIn(WidgetTester tester, String username, String password) async {
  await tester.enterText(find.byKey(const ValueKey('sign-in-username')), username);
  await tester.enterText(find.byKey(const ValueKey('sign-in-password')), password);
  await tester.pump();
}
