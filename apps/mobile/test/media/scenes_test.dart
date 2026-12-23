import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/mobile_theme.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../../desktop/test/media/recorder.dart';
import 'admin_qr_scene.dart';
import 'mobile_touch_scene.dart';
import 'phone_app_scene.dart';
import 'phone_resume_scene.dart';
import 'phone_switch_scene.dart';
import 'scroll_bar_scene.dart';
import 'takeover_scene.dart';

void main() {
  registerMobileTouchScene();
  registerAdminQrScenes();
  registerMobileScrollBarScenes();
  registerPhoneAppScenes();
  registerTakeoverScenes();
  registerPhoneSwitchScenes();
  registerPhoneResumeScenes();
  mediaScene(
    'mobile-home',
    const MediaSpec(
      size: Size(390, 844),
      pixelRatio: 2,
      fps: 1,
      duration: Duration(seconds: 1),
      touch: true,
    ),
    (run) async {
      final client = await run.startClient(DevicePlatform.android);
      final settings = SettingsController.instance = SettingsController(client);
      await settings.load();
      addTearDown(settings.dispose);
      MobilePrefs.instance = MobilePrefs();
      run.tester.view.padding = const FakeViewPadding(top: 48, bottom: 32);
      await run.mount(
        const HomeGate(),
        theme: mobileTheme(run.dark ? KdTheme.dark() : KdTheme.light()),
        localizations: AppLocalizations.delegate,
        supportedLocales: AppLocalizations.supportedLocales,
      );
      await run.tester.pumpAndSettle(const Duration(milliseconds: 160));
      expect(find.byType(HomePage), findsOneWidget);
      expect(client.currentServerStatus.isOnline, isTrue);
    },
  );
}
