import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_texture/kd_texture.dart';

import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

/// Local native integration entry point; all endpoints and secrets come from defines.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: CircularProgressIndicator())),
    ),
  );
  try {
    await _connect();
  } catch (error, stack) {
    // ignore: avoid_print
    print('NATIVE_SMOKE failed: $error\n$stack');
    runApp(
      MaterialApp(
        home: Scaffold(body: SafeArea(child: SelectableText('$error'))),
      ),
    );
  }
}

Future<void> _connect() async {
  final client = NativeKubeDeskClient(
    serverAddress: const String.fromEnvironment('KD_SERVER'),
    serverKey: const String.fromEnvironment('KD_SERVER_KEY'),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: await NativeKubeDeskClient.defaultDataDir());
  // ignore: avoid_print
  print('NATIVE_SMOKE core started platform=${client.localDevice.platform}');
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();
  MobilePrefs.instance = await MobilePrefs.load();
  final session = await client.connect(
    const ConnectRequest(
      peerId: String.fromEnvironment('KD_SMOKE_PEER'),
      password: String.fromEnvironment('KD_SMOKE_PASSWORD'),
    ),
  );
  session.stats.listen((stats) {
    // ignore: avoid_print
    print('NATIVE_SMOKE stats fps=${stats.fps} codec=${stats.codec} texture=${session.textureId}');
  });
  runApp(KdApp(home: SessionPage(session: session)));
  Timer.periodic(const Duration(seconds: 5), (_) async {
    // ignore: avoid_print
    print('NATIVE_SMOKE texture ${await KdTexture.diagnostics()}');
  });
  final remote = await session.files.remoteHome();
  final entries = await session.files.listRemote(remote);
  // ignore: avoid_print
  print('NATIVE_SMOKE file entries=${entries.length}');
  final echo = session.chat.changes.firstWhere(
    (messages) =>
        messages.any((message) => !message.fromMe && message.text == 'mobile native chat'),
  );
  await session.chat.send('mobile native chat');
  await echo.timeout(const Duration(seconds: 10));
  // ignore: avoid_print
  print('NATIVE_SMOKE chat echo passed');
}
