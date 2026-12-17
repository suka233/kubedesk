// Debug-only entry point for looking at one screen without clicking through
// the app, for example:
//
//   flutter run -t lib/dev_preview.dart \
//     --dart-define=KD_SCENE=session --dart-define=KD_THEME=dark --dart-define=KD_LANG=zh
//
// Options can also be given at launch without rebuilding: as entry-point
// arguments (`scene=session`, Android: `--esal dart_entrypoint_args scene=session,theme=dark`)
// as environment variables (`KD_SCENE=session`) or as lines `scene=session`
// in a file `kd_preview.txt` in the app's temporary directory (iOS simulator:
// write it into the `tmp` folder of `xcrun simctl get_app_container <device>
// <bundle id> data`).
//
// KD_SIZE=small lays the app out as on a 320 x 568 phone. KD_PLATFORM=android makes the
// mock an Android phone on the iOS simulator, so the host groups show. KD_TOUCH is the touch
// mode of the session: touchpad (the default) or direct.
//
// Session scenes also print every input the mock desktop receives to the log, one line each
// starting with `KD_INPUT` (scroll frames with their phases, pointer moves, buttons), to check
// gestures on a device with `adb logcat -s flutter`.
//
// Settings scenes (features/settings/dev_preview_scenes.dart): settings-top, settings-proxy,
// settings-proxy-error, settings-host, settings-accept, settings-security, settings-idle,
// settings-allowlist, settings-lock, settings-lock-section, settings-unlock, settings-unlocked,
// settings-pin, settings-display, settings-name, settings-managed, settings-home-device,
// settings-home-rename.
//
// KD_SCENE: onboarding, home, settings, host, scan, scan-login, scan-login-admin,
// scan-login-admin-untrusted, scan-login-admin-needs-code (an administrator sign-in code, scanned
// by an administrator, by one whose session did not start on an allowed network, and by one who
// turned two-step verification on in such a session and has not signed in again), scan-connect,
// session, session-picker (the choice of touch mode over the session), server-error,
// server-error-settings (why the server connection failed, on the home page and in the
// settings), session-assist (privacy mode, recording and a permission change),
// session-restart (waiting for the other computer to restart), workspace (a session on a
// desktop with several apps, for the window workspace: open More, then Window workspace;
// the Terminal window has the zoom buttons), workspace-fallback (the same, on a computer
// whose virtual display fails, so that the first window chosen says so),
// files, chat,
// connect-progress, connect-password, connect-offline, connect-keychanged, and the
// home scenes of features/home/dev_preview_scenes.dart (connect-candidates,
// connect-duplicates, connect-notfound, recent-list, recent-actions, recent-alias,
// recent-addbook, recent-addbook-signin, recent-addbook-none, and the address book
// scenes book, book-out, book-actions, book-sheet, book-picker), host-end-policy,
// host-end-idle, host-end-shutdown, host-end-here (why an incoming session ended),
// host-reject-ip, host-reject-auth (a refused incoming connection).
// The app itself never imports this file.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import 'features/chat/chat_sheet.dart';
import 'features/connect/connect_flow.dart';
import 'features/home/dev_preview_scenes.dart';
import 'features/home/home_gate.dart';
import 'features/scan/scan_page.dart';
import 'features/scan/scanner_backend.dart';
import 'features/session/touch_mode_choices.dart';
import 'features/settings/dev_preview_scenes.dart';
import 'features/workspace/dev_preview_scenes.dart';
import 'shell/kd_app.dart';
import 'shell/mobile_prefs.dart';
import 'shell/routes.dart';
import 'shell/settings_controller.dart';

late String _scene;
late String _theme;
late String _lang;
late String _mode;
late String _size;
late String _platform;

/// Value of option [name] (`scene`, `theme`, `lang`, `touch`): entry-point
/// argument, else environment variable, else a line `name=value` of
/// `kd_preview.txt` in the app's temporary directory, else the compile-time
/// define.
String _option(List<String> args, String name, String define) {
  for (final a in args) {
    if (a.startsWith('$name=')) return a.substring(name.length + 1);
  }
  final env = Platform.environment['KD_${name.toUpperCase()}'];
  if (env != null && env.isNotEmpty) return env;
  final file = File('${Directory.systemTemp.path}/kd_preview.txt');
  if (file.existsSync()) {
    for (final line in file.readAsLinesSync()) {
      if (line.startsWith('$name=')) return line.substring(name.length + 1);
    }
  }
  return define;
}

final _navigatorKey = GlobalKey<NavigatorState>();

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  _scene = _option(args, 'scene', const String.fromEnvironment('KD_SCENE', defaultValue: 'home'));
  _theme = _option(args, 'theme', const String.fromEnvironment('KD_THEME', defaultValue: 'light'));
  _lang = _option(args, 'lang', const String.fromEnvironment('KD_LANG', defaultValue: 'en'));
  _mode = _option(
    args,
    'touch',
    const String.fromEnvironment('KD_TOUCH', defaultValue: 'touchpad'),
  );
  _size = _option(args, 'size', const String.fromEnvironment('KD_SIZE', defaultValue: 'full'));
  _platform = _option(
    args,
    'platform',
    const String.fromEnvironment('KD_PLATFORM', defaultValue: ''),
  );
  final client = MockKubeDeskClient(
    options: MockOptions(
      platform: Platform.isIOS && _platform != 'android'
          ? DevicePlatform.ios
          : DevicePlatform.android,
      initialSettings: AppSettings(
        serverAddress: _scene == 'onboarding' ? '' : 'https://rd.example.com',
        theme: _theme == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
        language: _lang == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
      ),
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();
  MobilePrefs.instance = MobilePrefs();
  await MobilePrefs.instance.setTouchMode(
    TouchMode.values.firstWhere((m) => m.name == _mode, orElse: () => TouchMode.touchpad),
  );

  runApp(
    _Sized(
      child: KdApp(
        navigatorKey: _navigatorKey,
        casts: client.cast,
        home: HomeGate(casts: client.cast, secondScreens: client.secondScreen),
      ),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_open(client)));
}

/// With `size=small` the app is laid out as on a 320 x 568 phone, centred on the
/// real screen, to check the narrowest layouts.
class _Sized extends StatelessWidget {
  const _Sized({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (_size != 'small') return child;
    const size = Size(320, 568);
    // Listens to the real window, so the box follows the keyboard.
    final base = MediaQuery.of(context);
    // The box sits above the real keyboard; while one is up, the app inside it
    // is laid out as if a 250 high keyboard covered its bottom.
    final keyboard = base.viewInsets.bottom > 0 ? 250.0 : 0.0;
    return ColoredBox(
      color: const Color(0xFF000000),
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 44),
          child: SizedBox.fromSize(
            size: size,
            child: MediaQuery(
              data: base.copyWith(
                size: size,
                padding: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
                viewInsets: EdgeInsets.only(bottom: keyboard),
              ),
              child: ClipRect(child: child),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _open(MockKubeDeskClient client) async {
  await Future<void>.delayed(const Duration(milliseconds: 1500));
  final context = _navigatorKey.currentContext;
  if (context == null || !context.mounted) return;
  switch (_scene) {
    case 'settings':
      unawaited(AppRoutes.openSettings(context));
    case 'host-end-policy' || 'host-end-idle' || 'host-end-shutdown' || 'host-end-here':
      // A controller connects for a moment, then the session ends.
      if (_scene == 'host-end-idle') {
        client.simulateHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 30));
      }
      final info = client.simulateHostSession(controllerName: 'Alice Chen');
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      client.simulateHostSessionEnd(
        info.sessionId,
        switch (_scene) {
          'host-end-shutdown' => HostSessionEndReason.hostShutdown,
          'host-end-here' => HostSessionEndReason.disconnectedByHost,
          'host-end-idle' => HostSessionEndReason.idleTimeout,
          _ => HostSessionEndReason.endedByPolicy,
        },
      );
    case 'host-reject-ip':
      client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: '203.0.113.5');
    case 'host-reject-auth':
      // Five failed authentications in a row from one address merge into one banner.
      for (var i = 0; i < 5; i++) {
        client.simulateHostRejection(
          HostRejectionCode.authenticationFailed,
          sourceAddress: '203.0.113.5',
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    case 'host':
      unawaited(AppRoutes.openHostEntry(context));
    case 'scan':
      unawaited(AppRoutes.openScan(context));
    case 'scan-login':
      unawaited(_scan(context, MockQr.loginPayload()));
    case 'scan-login-admin' || 'scan-login-admin-untrusted' || 'scan-login-admin-needs-code':
      client.signedInAccount = _scene == 'scan-login-admin'
          ? MockAccounts.admin
          : MockAccounts.untrustedAdmin;
      if (_scene == 'scan-login-admin-needs-code') {
        await client.totpSetup();
        await client.totpEnable(MockAccounts.totpCode);
        if (!context.mounted) return;
      }
      unawaited(
        _scan(
          context,
          MockQr.loginPayload(
            isAdmin: true,
            clientIp: '203.0.113.42',
            userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Chrome/126.0.0.0',
          ),
        ),
      );
    case 'scan-connect':
      unawaited(_scan(context, MockQr.connectPayload()));
    case 'server-error' || 'server-error-settings':
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, _serverError));
      if (_scene == 'server-error-settings') unawaited(AppRoutes.openSettings(context));
    case 'session' || 'session-picker' || 'files' || 'chat':
      final session = await client.connect(const ConnectRequest(peerId: 'office-pc'));
      if (!context.mounted) return;
      _logInput(session as MockRemoteSession);
      unawaited(AppRoutes.openSession(context, session));
      if (_scene == 'session-picker') {
        await Future<void>.delayed(const Duration(milliseconds: 2000));
        if (context.mounted) unawaited(pickTouchMode(context, MobilePrefs.instance.touchMode));
      }
      if (_scene == 'chat') {
        session.simulateRemoteChat('Lunch at 12?');
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        if (context.mounted) unawaited(showChatSheet(context, session));
      } else if (_scene == 'files') {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        if (context.mounted) unawaited(AppRoutes.openFiles(context, session));
      }
    case 'workspace' || 'workspace-fallback':
      final session = PreviewSession(
        chinese: _lang == 'zh',
        options: _scene == 'workspace'
            ? const MockOptions()
            : const MockOptions(workspaceVirtualDisplay: true, workspaceVirtualDisplayFails: true),
      );
      _logInput(session);
      unawaited(AppRoutes.openSession(context, session));
    case 'session-assist' || 'session-restart':
      final session =
          await client.connect(const ConnectRequest(peerId: 'office-pc')) as MockRemoteSession;
      if (!context.mounted) return;
      unawaited(AppRoutes.openSession(context, session));
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      if (_scene == 'session-restart') {
        // Never completes, so that the waiting card stays for a screenshot.
        session.mockRestartGate = Completer<void>().future;
        unawaited(session.power(RemotePowerAction.restart, reconnect: true));
      } else {
        await session.setPrivacy(enabled: true);
        session
          ..simulateRecordingPolicy()
          ..simulatePermissions(
            SessionPermission.values.toSet().difference({
              SessionPermission.audio,
              SessionPermission.clipboardWrite,
            }),
          );
      }
    case final scene when homeScenes.contains(scene):
      unawaited(playHomeScene(scene, client));
    case final scene when settingsScenes.contains(scene):
      unawaited(playSettingsScene(scene, client, context));
    case 'connect-progress':
      unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'slow')));
    case 'connect-password':
      unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'pw-1')));
    case 'connect-offline':
      unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'offline')));
    case 'connect-keychanged':
      unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'keychanged')));
  }
}

/// What the core says when the server cannot be reached: long, English, one run of text.
const _serverError =
    'error sending request for url (https://rd.example.com/api/v1/devices/register): '
    'client error (Connect): tcp connect error: Connection refused (os error 111); '
    'tried 3 addresses, last attempt after 5003 ms';

/// Prints what the mock desktop receives, so that gestures made on a real screen (with
/// `adb shell input`) can be checked in the log: scroll frames with their phases, and every
/// other input in order.
void _logInput(MockRemoteSession session) {
  var scrolls = 0;
  var others = 0;
  Timer.periodic(const Duration(milliseconds: 30), (_) {
    final scroll = session.debugScrollEvents;
    for (; scrolls < scroll.length; scrolls++) {
      final e = scroll[scrolls];
      debugPrint(
        'KD_INPUT scroll ${e.dx.toStringAsFixed(1)},${e.dy.toStringAsFixed(1)} '
        'phase=${e.phase?.name ?? '-'} momentum=${e.momentum?.name ?? '-'}',
      );
    }
    // The wheel lines the scrolls also leave in the log would only repeat them.
    final log = [
      for (final l in session.debugInputLog)
        if (!l.startsWith('wheel') && l != 'release-all') l,
    ];
    for (; others < log.length; others++) {
      debugPrint('KD_INPUT ${log[others]}');
    }
  });
}

/// Opens the scanner on a stand-in camera that "reads" [payload] after a moment.
Future<void> _scan(BuildContext context, String payload) {
  final backend = _PreviewScanner(payload);
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ScanPage(backendFactory: () => backend),
    ),
  );
}

class _PreviewScanner extends QrScannerBackend {
  _PreviewScanner(this.payload);

  final String payload;
  final StreamController<String> _codes = StreamController.broadcast();

  @override
  ScannerStatus get status => ScannerStatus.ready;
  @override
  bool get torchSupported => true;
  @override
  bool get torchOn => false;
  @override
  Stream<String> get codes => _codes.stream;

  @override
  Future<void> start() async {
    Timer(const Duration(milliseconds: 1800), () => _codes.add(payload));
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> setTorch({required bool on}) async {}

  @override
  Widget buildPreview(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF2B3340), Color(0xFF11151B)],
      ),
    ),
    child: SizedBox.expand(),
  );
}
