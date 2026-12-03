import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/mobile_theme.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../../desktop/test/media/recorder.dart';

/// The phone controls the front desk computer: touchpad and direct touch, two
/// fingers to move the picture, and the window workspace.
void registerMobileTouchScene() {
  mediaScene(
    'mobile-touch',
    const MediaSpec(
      // 330 x 715 at 1.2 is exactly the 396 x 858 opening of the phone frame.
      size: Size(330, 715),
      pixelRatio: 1.2,
      fps: 15,
      duration: Duration(milliseconds: 13400),
      posterAt: Duration(seconds: 11),
      touch: true,
    ),
    _mobileTouch,
  );
}

/// Where the picture of the remote display sits in the phone, and where the
/// cursor of the touchpad mode is.
class _Steering {
  _Steering(this.run);

  final MediaRecorder run;

  TouchEngine get engine => run.tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;
  Offset get origin => run.tester.getTopLeft(find.byType(RemoteSurface));

  /// Screen position of a point of the remote display.
  Offset onScreen(Offset remote) => origin + engine.view.toView(remote);

  /// Slides one finger over the screen, in a few strokes as a hand would, until
  /// the touchpad cursor is over [target] (a point of the remote display).
  Future<void> moveCursorTo(Offset target, {Offset from = const Offset(120, 560)}) async {
    var start = from;
    for (var i = 0; i < 3; i++) {
      final view = engine.view;
      final distance = view.toView(target) - view.toView(engine.cursor);
      if (distance.distance < 10) return;
      // One unit of finger travel moves the cursor by the gain of the engine.
      var finger = distance / 1.4;
      if (finger.distance > 150) finger = finger / finger.distance * 150;
      final ms = (380 + finger.distance * 5).round();
      await run.swipe(start, start + finger, duration: Duration(milliseconds: ms));
      await run.wait(const Duration(milliseconds: 140));
      start = from;
    }
  }
}

Future<void> _mobileTouch(MediaRecorder run) async {
  final client = await run.startClient(DevicePlatform.android);
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  final prefs = MobilePrefs.instance = MobilePrefs();
  await prefs.setTouchMode(TouchMode.touchpad);
  skipSessionCoach();
  final peer = client.currentRecentConnections.firstWhere(
    (device) => device.platform == DevicePlatform.windows,
  );
  final connecting = client.connect(ConnectRequest(peerId: peer.peerId, password: '123456'));
  await run.tester.pump(const Duration(milliseconds: 500));
  final session = await connecting as MockRemoteSession;
  await run.mount(
    SessionPage(session: session),
    theme: mobileTheme(run.dark ? KdTheme.dark() : KdTheme.light()),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
  );
  run.beforeFrame = session.debugRenderFrame;
  await run.tester.pump(const Duration(milliseconds: 200));
  final steering = _Steering(run);
  final desktop = DemoLayout(const Size(1920, 1080), DevicePlatform.windows, 0);

  // The picture of the whole desktop, still.
  await run.wait(const Duration(milliseconds: 600));

  // Touchpad: slide a finger to move the cursor, tap to click.
  await steering.moveCursorTo(desktop.fileTile(1).center);
  await run.wait(const Duration(milliseconds: 250));
  await run.place(const Offset(150, 500));
  await run.click();
  await run.wait(const Duration(milliseconds: 500));

  // Two fingers spread to zoom the picture, and drag to move it.
  final focal = steering.onScreen(const Offset(1500, 560));
  await run.twoFingers(
    focal,
    spread: 70,
    endSpread: 190,
    duration: const Duration(milliseconds: 900),
  );
  await run.wait(const Duration(milliseconds: 300));
  // Bring the folder window to the middle of the phone.
  final toMiddle = const Offset(165, 380) - steering.onScreen(desktop.files.center);
  await run.twoFingers(
    const Offset(165, 440),
    delta: toMiddle,
    spread: 110,
    duration: const Duration(milliseconds: 800),
  );
  await run.wait(const Duration(milliseconds: 350));

  // The mode button opens the picker; pick direct touch.
  final modeButton = find.byIcon(Icons.touch_app_outlined);
  await run.place(run.tester.getCenter(modeButton));
  await run.click();
  await run.wait(const Duration(milliseconds: 1200));
  await run.place(run.tester.getCenter(find.byKey(const ValueKey('touch-mode-direct'))));
  await run.click();
  await run.wait(const Duration(milliseconds: 800));

  // Direct touch: the cursor goes where the finger lands.
  await run.place(steering.onScreen(desktop.fileTile(0).center));
  await run.click();
  await run.wait(const Duration(milliseconds: 800));

  // The picker also offers the window workspace.
  await run.place(run.tester.getCenter(find.byIcon(Icons.ads_click_rounded)));
  await run.click();
  await run.wait(const Duration(milliseconds: 800));
  await run.place(run.tester.getCenter(find.byKey(const ValueKey('picker-workspace-entry'))));
  await run.click();
  await run.wait(const Duration(milliseconds: 1200));
  await run.place(run.tester.getCenter(find.byKey(const ValueKey('ws-window-10'))));
  await run.click();
  await run.wait(const Duration(milliseconds: 1600));
}
