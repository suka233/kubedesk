import 'dart:async';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_texture/kd_texture.dart';
import 'package:kubedesk_mobile/features/host/host_entry_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

/// Opens the real Android permission and sharing flow for local validation.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: CircularProgressIndicator())),
    ),
  );
  try {
    final client = NativeKubeDeskClient(
      serverAddress: const String.fromEnvironment('KD_SERVER'),
      serverKey: const String.fromEnvironment('KD_SERVER_KEY'),
    );
    KubeDeskClient.instance = client;
    await client.start(dataDir: await NativeKubeDeskClient.defaultDataDir());
    if (const bool.fromEnvironment('KD_SMOKE_AUTO_APPROVE')) {
      await client.saveSettings(
        (await client.loadSettings()).copyWith(approvalMode: ApprovalMode.passwordDirect),
      );
    }
    SettingsController.instance = SettingsController(client);
    await SettingsController.instance.load();
    MobilePrefs.instance = await MobilePrefs.load();
    runApp(const KdApp(home: HostEntryPage()));
    Timer.periodic(const Duration(seconds: 3), (_) async {
      // ignore: avoid_print
      print(
        'HOST_SMOKE id=${client.localDevice.id} sharing=${client.isScreenSharing} '
        'otp=${client.oneTimePassword} diagnostics=${await KdTexture.diagnostics()}',
      );
    });
  } catch (error, stack) {
    // ignore: avoid_print
    print('HOST_SMOKE failed: $error\n$stack');
    runApp(
      MaterialApp(
        home: Scaffold(body: SafeArea(child: SelectableText('$error'))),
      ),
    );
  }
}
