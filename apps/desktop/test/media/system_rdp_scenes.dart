import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/rdp/rdp_tunnels.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/desktop_process.dart';

import 'desk_stage.dart';
import 'recorder.dart';
import 'scene_support.dart';
import 'signature_stage.dart';
import 'system_rdp_stage.dart';

/// Scenes for the clip `system-rdp`: a click in the real menu of a device opens it in the
/// Remote Desktop client of this system, through a tunnel of KubeDesk.
void registerSystemRdpScenes() {
  mediaScene('system-rdp', deskSpec(14, 13.2), (run) => _systemRdp(run, _long));
  // The camera moves much for a short WebP: with fewer frames each of them can be better.
  mediaScene('system-rdp-short', deskSpec(8.6, 8, fps: 24), (run) => _systemRdp(run, _short));
}

/// When each step happens, in seconds.
typedef _Plan = ({
  double shot,
  double more,
  double item,
  double back,
  double tunnel,
  double login,
  double close,
  double type,
  double typeFor,
  double signIn,
  double file,
  double mark,
  double wide,
  double caption,
});

const _Plan _long = (
  shot: 1.1,
  more: 2.45,
  item: 3.2,
  back: 3.55,
  tunnel: 4.0,
  login: 5.45,
  close: 5.5,
  type: 6.55,
  typeFor: 0.8,
  signIn: 7.75,
  file: 9.1,
  mark: 10.2,
  wide: 11.1,
  caption: 11.5,
);

const _Plan _short = (
  shot: 0.35,
  more: 1.3,
  item: 1.9,
  back: 2.1,
  tunnel: 2.4,
  login: 3.25,
  close: 3.2,
  type: 3.95,
  typeFor: 0.5,
  signIn: 4.75,
  file: 5.45,
  mark: 6.1,
  wide: 6.55,
  caption: 6.9,
);

Future<void> _systemRdp(MediaRecorder run, _Plan plan) async {
  final long = plan == _long;
  final zh = run.locale.languageCode == 'zh';
  final words = zh ? RdpWords.zh : RdpWords.en;
  final model = RdpStageModel();
  addTearDown(model.dispose);
  final front = StageFront(run, long ? 'system-rdp' : 'system-rdp-short');
  addTearDown(front.dispose);
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());

  // The entry is offered on Windows and macOS, and the client of the system is the stage's.
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  final started = Completer<void>();
  final closed = Completer<ProcessResult>();
  desktopProcess = (_, _) {
    started.complete();
    return closed.future;
  };
  run.afterDispose = () async {
    for (final tunnel in RdpTunnels.instance.all) {
      unawaited(tunnel.close());
    }
    closed.complete(ProcessResult(1, 0, '', ''));
    await run.tester.pump(const Duration(seconds: 30));
    desktopProcess = Process.run;
    debugDefaultTargetPlatformOverride = null;
  };

  final client = await run.startClient(DevicePlatform.windows);
  await client.setDeviceName(zh ? '工作电脑' : 'Work PC');
  client
    ..updateMockDeviceId('w34567891')
    ..simulateSavedPassword(MockDemo.frontDesk.id)
    ..mockAccountDevices = [
      AccountDevice(
        id: 'w34567891',
        name: zh ? '工作电脑' : 'Work PC',
        platform: 'windows',
        online: true,
        isLocal: true,
        ownerId: 'user-mia',
      ),
      for (final device in [MockDemo.frontDesk, MockDemo.macBook, MockDemo.server])
        AccountDevice(
          id: device.id,
          name: zh ? device.zh : device.en,
          platform: device.platform,
          online: device.online,
          ownerId: 'user-mia',
          lastSeenAt: device.online ? null : MockDemo.wallEpoch.subtract(const Duration(days: 2)),
        ),
    ];

  final shell = await desktopShell(client, kRdpKube.size, platform: 'windows');
  await SettingsController.instance.update((s) => s.copyWith(remoteDesktopExplained: true));
  await run.mount(
    shell,
    theme: run.dark ? KdTheme.dark() : KdTheme.light(),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, navigator) => RdpStage(model: model, words: words, shell: navigator!),
  );
  for (var i = 0; i < 20; i++) {
    await run.tester.pump(const Duration(milliseconds: 100));
  }
  // The home page is scrolled a little, to the devices.
  final page = find.descendant(
    of: find.byType(HomeView),
    matching: find.byType(SingleChildScrollView),
  );
  run.tester.widget<SingleChildScrollView>(page.first).controller!.jumpTo(172);
  await run.tester.pump();
  final more = find.byKey(ValueKey('device-more-${MockDemo.frontDesk.id}'));

  final cues = CameraCues(run);
  run
    ..foreground = front.paint
    ..beforeFrame = () {
      cues.fire();
      model.tick(run.elapsed);
    };

  void look(Rect Function() at, double zoom) => run.camera.focusRect(
    at,
    zoom: zoom,
    duration: seconds(0.85),
    dim: 0.28,
    vignette: 0.08,
    blur: 1.2,
  );

  /// Is on [target] at [at] and clicks it.
  Future<void> press(Offset Function() target, double at, {double travel = 0.36}) async {
    await run.until(at - travel - 0.12);
    await run.moveToPoint(target(), duration: seconds(travel));
    await run.until(at);
    await run.click();
  }

  await run.place(deskRect(kRdpPc, const Rect.fromLTWH(760, 640, 1, 1)).topLeft);
  front.say(long ? words.start : words.quick);
  await run.wait(const Duration(milliseconds: 40));
  await front.keepFirst();

  // The menu of the device.
  cues.at(plan.shot, () {
    final row = run.tester.getRect(more);
    look(
      () => Rect.fromLTRB(
        deskRect(kRdpPc, kRdpKube).left + 60,
        row.top - 60,
        row.right + 14,
        row.bottom + 90,
      ),
      2.4,
    );
  });
  if (long) cues.at(plan.shot + 0.6, () => front.say(words.click));
  await press(() => run.tester.getCenter(more), plan.more, travel: long ? 0.6 : 0.5);
  final item = find.byKey(const ValueKey('menu-open-rdp'));
  while (item.evaluate().isEmpty) {
    await run.wait(const Duration(milliseconds: 34));
  }
  await press(() => beside(run.tester.getRect(item)), plan.item);

  // The connection, and the tunnel over the way between the two.
  await run.until(plan.back);
  run.camera.reset(duration: seconds(0.8));
  await run.until(plan.tunnel);
  model.tunnelAt = run.elapsed;
  front.say(words.build, note: words.buildNote);
  await run.moveToPoint(
    loginRect(const Rect.fromLTWH(150, 304, 1, 1)).topLeft,
    duration: seconds(0.6),
  );
  for (var i = 0; i < 60 && !started.isCompleted; i++) {
    await run.wait(const Duration(milliseconds: 34));
  }
  model.address = RdpTunnels.instance.all.single.forward.localAddress;

  // The client asks for the account of that computer.
  // Its window comes up around the same middle, so one shot is enough for both.
  cues.at(
    plan.close,
    () => look(
      () => Rect.lerp(
        loginRect(Offset.zero & kRdpLogin.size),
        deskRect(kRdpPc, kRdpClient),
        model.client,
      )!,
      2.2,
    ),
  );
  await run.until(plan.login);
  model.loginAt = run.elapsed;
  await run.until(plan.login + 0.3);
  front.say(words.signIn);
  await run.until(plan.type);
  await run.animate(seconds(plan.typeFor), (t) => model.typed = (t * 8).round());
  await press(() => beside(loginRect(kLoginButton)), plan.signIn, travel: 0.26);
  await run.wait(const Duration(milliseconds: 130));
  model.signedInAt = run.elapsed;
  (RdpTunnels.instance.all.single.forward as MockPortForward).simulateConnections(1);

  // Its desktop.
  await run.until(plan.file - 0.5);
  front.say(words.work);
  await run.moveToPoint(
    farRect(kFarFile).center,
    duration: seconds(long ? 0.45 : 0.35),
  );
  await run.until(plan.file - 0.14);
  await run.click();
  model.selected = true;
  await run.until(plan.file);
  await run.click();
  model.fileAt = run.elapsed;
  await press(() => beside(farRect(kFarMark)), plan.mark, travel: 0.4);
  model.arrivedAt = run.elapsed;

  await run.until(plan.wide);
  run.camera.reset(duration: seconds(0.85));
  await run.until(plan.caption);
  front.say(words.caption, strong: true);
}
