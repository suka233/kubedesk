import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:kd_bridge/error_reporting.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/native.dart';

import 'features/connect/connect_flow.dart';
import 'features/home/home_gate.dart';
import 'features/workspace/pinyin_table.dart';
import 'shell/kd_app.dart';
import 'shell/mobile_prefs.dart';
import 'shell/settings_controller.dart';
import 'shell/startup_gate.dart';

Future<void> main(List<String> arguments) async {
  final elapsed = Stopwatch()..start();
  final binding = WidgetsFlutterBinding.ensureInitialized();
  installDartErrorReporting();
  LicenseRegistry.addLicense(
    () => Stream.value(const LicenseEntryWithLineBreaks(['Unicode Unihan data'], unihanLicense)),
  );
  final guestLinks = defaultTargetPlatform == TargetPlatform.android ? AndroidGuestLinks() : null;

  final mock = arguments.contains('--mock') || const bool.fromEnvironment('KD_MOCK');
  // Each attempt gets its own client: a native client that failed halfway
  // cannot be started again. The failed client is released first, as far as it
  // can be.
  KubeDeskClient? attempted;
  Future<void> startup() async {
    final failed = attempted;
    if (failed is NativeKubeDeskClient) {
      try {
        await failed.dispose();
      } on Object {
        // Whatever it holds cannot be released any further.
      }
    }
    final KubeDeskClient client = mock
        ? MockKubeDeskClient(
            options: MockOptions(
              platform: Platform.isIOS ? DevicePlatform.ios : DevicePlatform.android,
            ),
          )
        : NativeKubeDeskClient(
            // The cursor on the picture is the phone's own, so the other
            // computer stops echoing its position back and only says when
            // somebody else moved it.
            cursorFollow: true,
            serverAddress: const String.fromEnvironment('KD_SERVER').isEmpty
                ? null
                : const String.fromEnvironment('KD_SERVER'),
            serverKey: const String.fromEnvironment('KD_SERVER_KEY').isEmpty
                ? null
                : const String.fromEnvironment('KD_SERVER_KEY'),
          );
    attempted = client;
    KubeDeskClient.instance = client;
    SettingsController.instance = SettingsController(client);
    try {
      final directory = mock
          ? (await Directory.systemTemp.createTemp('kubedesk-')).path
          : await NativeKubeDeskClient.defaultDataDir();
      await client.start(dataDir: directory);
      await SettingsController.instance.load();
      MobilePrefs.instance = await MobilePrefs.load();
      debugPrint('stage=dart_local elapsed_ms=${elapsed.elapsedMilliseconds}');
    } on Object catch (error) {
      final message = 'stage=dart_local_failed error=$error';
      debugPrint(message);
      try {
        NativeKubeDeskClient.logDartError(message);
      } on Object {
        // Keep the original startup error if logging fails.
      }
      rethrow;
    }
  }

  runApp(
    StartupGate(
      initial: startup()..ignore(),
      retry: startup,
      ready: (context) {
        if (elapsed.isRunning) {
          binding.addPostFrameCallback((_) {
            elapsed.stop();
            debugPrint('stage=flutter_first_frame elapsed_ms=${elapsed.elapsedMilliseconds}');
          });
          guestLinks?.showPending();
        }
        final client = attempted;
        return KdApp(
          navigatorKey: guestLinks?.navigatorKey,
          casts: client?.cast,
          home: HomeGate(
            casts: client?.cast,
            secondScreens: client?.secondScreen,
            // Only the Android build can be controlled, and it keeps the requests that wait for
            // an answer where the page can read them.
            hostApprovals: client is NativeKubeDeskClient
                ? client.androidHostApprovals?.currentRequest
                : null,
          ),
        );
      },
    ),
  );
}

/// Hands Android intent URLs to the existing guest flow once its navigator is mounted.
class AndroidGuestLinks with WidgetsBindingObserver {
  AndroidGuestLinks() {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    final initial = Uri.tryParse(binding.platformDispatcher.defaultRouteName);
    if (_isGuestLink(initial)) _pending = initial;
  }

  final navigatorKey = GlobalKey<NavigatorState>();
  Uri? _pending;

  static bool _isGuestLink(Uri? uri) => uri?.scheme == 'kubedesk' && uri?.host == 'guest';

  void showPending() {
    if (_pending == null) return;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      final context = navigatorKey.currentContext;
      final link = _pending;
      if (context == null || link == null) return;
      _pending = null;
      unawaited(ConnectFlow.runGuest(context, link.toString()));
    });
    binding.ensureVisualUpdate();
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    final uri = routeInformation.uri;
    if (_isGuestLink(uri)) {
      _pending = uri;
      showPending();
    }
    return uri.hasScheme;
  }

  void dispose() {
    _pending = null;
    WidgetsBinding.instance.removeObserver(this);
  }
}
