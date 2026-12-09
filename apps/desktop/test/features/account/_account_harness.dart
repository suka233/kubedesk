import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';

/// Mock client whose account calls can be made to fail once, by method name
/// (`signIn`, `loginCaptcha`, `recentLogins`, `totpSetup`, `totpEnable`, `totpDisable`, `signOut`, `devices`, `addressBooks`, `createAddressBook`,
/// `deleteAddressBook`, `entries`, `addEntry`, `updateEntry`, `removeEntry`, `releaseDevice`).
class AccountSpyClient extends MockKubeDeskClient {
  AccountSpyClient({super.options});

  final Map<String, KdError> _failures = {};

  /// How many times the entries of an address book were asked for.
  int entryRequests = 0;

  /// The `claimThisDevice` choice of every sign-in, in order.
  final List<bool> signInClaims = [];

  /// How often the interface asked the server to reconnect right now.
  int reconnects = 0;

  @override
  Future<void> reconnectServer() {
    reconnects++;
    return super.reconnectServer();
  }

  /// While set, `claimThisDevice` waits for it.
  Completer<void>? claimGate;

  @override
  Future<DeviceClaimResult> claimThisDevice() async {
    await claimGate?.future;
    return super.claimThisDevice();
  }

  @override
  Future<void> releaseDevice(String deviceId) async {
    _maybeFail('releaseDevice');
    return super.releaseDevice(deviceId);
  }

  /// The presence the pretend server reports for a device ID in the entries
  /// (true, false or null for "cannot tell"), instead of the mock's own answer.
  final Map<String, bool?> entryPresence = {};

  /// What the pretend server says about the device of an entry: its platform and
  /// the name it reports (each may be null for "unknown"), instead of the
  /// mock's own answer.
  final Map<String, ({DevicePlatform? platform, String? deviceName})> entryDevice = {};

  void failNext(String method, KdError error) => _failures[method] = error;

  void _maybeFail(String method) {
    final error = _failures.remove(method);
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
    _maybeFail('signIn');
    signInClaims.add(claimThisDevice);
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

/// Client, settings and workspace of an account test, installed as the
/// process-wide instances. The mock account `alex` is signed in unless
/// [signedIn] is false; sign in with the accounts of [MockAccounts].
class AccountEnv {
  AccountEnv._(this.client, this.settings, this.host, this.workspace);

  final AccountSpyClient client;
  final SettingsController settings;
  final FakeWindowHost host;
  final Workspace workspace;

  static Future<AccountEnv> create(
    WidgetTester tester, {
    bool signedIn = true,
    String serverAddress = 'https://example.com',
    DevicePlatform platform = DevicePlatform.macos,
    HostPlatformSupport hostPlatformSupport = const HostPlatformSupport.supported(),
  }) async {
    final client = AccountSpyClient(
      options: MockOptions.test(
        platform: platform,
        initialSettings: AppSettings(serverAddress: serverAddress),
        initialAccount: signedIn ? MockAccounts.plain : null,
        hostPlatformSupport: hostPlatformSupport,
      ),
    );
    KubeDeskClient.instance = client;
    await tester.runAsync(() => client.start(dataDir: '.'));
    final settings = SettingsController(client);
    SettingsController.instance = settings;
    await tester.runAsync(settings.load);
    final host = FakeWindowHost()
      ..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    final workspace = Workspace(host: host);
    Workspace.instance = workspace;
    await tester.runAsync(workspace.init);
    HomeNavigation.reset();
    ConnectFlow.running.value = false;
    addTearDown(() => unawaited(client.dispose()));
    return AccountEnv._(client, settings, host, workspace);
  }

  Future<void> useChineseAndDark(WidgetTester tester) async {
    await settings.update(
      (s) => s.copyWith(language: LanguageSetting.zh, theme: ThemeSetting.dark),
    );
    await tester.pump();
  }
}
