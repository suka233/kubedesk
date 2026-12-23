import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';
import 'package:kubedesk_desktop/windowing/remote_app_windows.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../windowing/fake_window_host.dart';
import 'desk_stage.dart';
import 'recorder.dart';
import 'remote_app_demo.dart';
import 'remote_desktop_scenes.dart';
import 'scene_support.dart';
import 'signature_stage.dart';
import 'window_bar_stage.dart';

/// Scenes for the clip `window-bar`: the capsule on the window of a remote app becomes a thin
/// bar in its real menu, and the bars at the top of KubeDesk's own window become one.
void registerWindowBarScenes() {
  mediaScene('window-bar', deskSpec(15, 14.3), (run) => _windowBar(run, _long));
  mediaScene('window-bar-short', deskSpec(8.8, 8.3), (run) => _windowBar(run, _short));
}

/// When each step happens, in seconds. [weak] to [recover] and [bars] to [merge] are only in
/// the long recording.
typedef _Plan = ({
  double shot,
  double open,
  double more,
  double style,
  double bar,
  double close,
  double? weak,
  double? recover,
  double hover,
  double leave,
  double? bars,
  double? merge,
  double wide,
  double caption,
});

const _Plan _long = (
  shot: 0.9,
  open: 2.2,
  more: 3.05,
  style: 3.55,
  bar: 4.05,
  close: 4.2,
  weak: 6.95,
  recover: 7.9,
  hover: 8.4,
  leave: 9.1,
  bars: 9.4,
  merge: 11.4,
  wide: 12.8,
  caption: 13.15,
);

const _Plan _short = (
  shot: 0.45,
  open: 0.92,
  more: 1.75,
  style: 2.2,
  bar: 2.65,
  close: 2.75,
  weak: null,
  recover: null,
  hover: 5.15,
  leave: 5.6,
  bars: null,
  merge: null,
  wide: 6.2,
  caption: 6.6,
);

Future<void> _windowBar(MediaRecorder run, _Plan plan) async {
  final long = plan.weak != null;
  final zh = run.locale.languageCode == 'zh';
  final words = zh ? BarWords.zh : BarWords.en;
  final demo = zh ? DemoWords.chinese : DemoWords.english;
  final scene = BarMacScene(demo);
  addTearDown(scene.dispose);
  final model = BarStageModel();
  addTearDown(model.dispose);
  final front = StageFront(run, long ? 'window-bar' : 'window-bar-short');
  addTearDown(front.dispose);
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());
  run.tester.view.display.size = const Size(2560, 1600);

  // The person has met the capsule before, so it does not come out by itself.
  final memoryBefore = AppViewMemory.instance;
  AppViewMemory.instance = AppViewMemory(toolbarIntroduced: true);
  addTearDown(() => AppViewMemory.instance = memoryBefore);

  final icon = (await run.tester.runAsync<Uint8List>(() => demoIconPng(DemoIconKind.notes)))!;
  final app = WorkspaceApp(
    id: 1,
    name: demo.notesApp,
    running: true,
    launchable: true,
    identifier: 'demo.notes',
    iconPng: icon,
  );
  final client = await startHeldClient(
    run,
    DevicePlatform.windows,
    remoteVirtualDisplays: true,
    rasterScale: 2,
    appView: MockAppViewOptions(
      apps: [app],
      initialWindows: const [],
      multiSupported: true,
      windowFontFamily: kDemoFont,
      chinese: zh,
    ),
  );
  final mac = RemoteAppMac(
    options: client.options,
    scene: scene,
    catalogs: {
      app.id: AppViewWindowCatalog(
        windows: [
          AppViewWindowChoice(
            windowId: DemoPage.notes.windowId,
            title: demo.notesTitle,
            frontmost: true,
          ),
        ],
      ),
    },
    peerName: zh ? MockDemo.macBook.zh : MockDemo.macBook.en,
    peerId: MockDemo.macBook.id,
  );
  addTearDown(mac.close);

  final host = FakeWindowHost(firstViewId: 40);
  final registry = RemoteAppViewRegistry()..windows = RemoteAppWindows(host);
  final registryBefore = RemoteAppViewRegistry.instance;
  RemoteAppViewRegistry.instance = registry;
  addTearDown(() => RemoteAppViewRegistry.instance = registryBefore);
  addTearDown(registry.dispose);

  await run.mount(
    await desktopShell(client, kBarKube.size, platform: 'windows'),
    theme: run.dark ? KdTheme.dark() : KdTheme.light(),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, navigator) => BarStage(
      model: model,
      scene: scene,
      words: words,
      shell: navigator!,
      host: host,
      registry: registry,
    ),
  );
  Workspace.instance.openSession(mac);
  // The windows of the app leave timers behind; the test ends once they have run out.
  run.afterDispose = () => run.tester.pump(const Duration(seconds: 30));
  final cues = CameraCues(run);
  run
    ..foreground = front.paint
    ..beforeFrame = () {
      cues.fire();
      model.tick(run.elapsed);
      mac.debugRenderFrame();
    };

  // The notes are open in a window of their own before the recording begins.
  unawaited(
    SessionAppView.of(mac)!.open(
      app,
      controls: Workspace.instance.mainWindow.controls,
      title: (name) => name,
      view: run.tester.view,
    ),
  );
  for (var i = 0; i < 40 && mac.appViewState.views.isEmpty; i++) {
    await run.tester.pump(const Duration(milliseconds: 50));
  }
  mac.simulateAppViewWindows(
    [barHostWindow(demo)],
    appViewId: mac.appViewState.views.keys.single,
  );
  mac.showPicture(DemoPage.notes.windowId);
  for (var i = 0; i < 80; i++) {
    model.tick(run.elapsed);
    mac.debugRenderFrame();
    await run.tester.pump(const Duration(milliseconds: 100));
  }

  Finder key(String name) => find.byKey(ValueKey(name));
  // On the island, whichever way it looks, and clear of its buttons once it is out.
  final island = barNotes(const Rect.fromLTWH(350, 14, 1, 1)).topLeft;

  void look(Rect Function() at, double zoom, {double length = 0.85, double dim = 0.28}) =>
      run.camera.focusRect(
        at,
        zoom: zoom,
        duration: seconds(length),
        dim: dim,
        vignette: 0.08,
        blur: 1.2,
      );

  /// Is on [target] at [at] and clicks it.
  Future<void> press(Finder target, double at, {double travel = 0.34}) async {
    await run.until(at - travel - 0.12);
    for (var i = 0; i < 20 && target.evaluate().isEmpty; i++) {
      await run.wait(const Duration(milliseconds: 34));
    }
    await run.moveToPoint(beside(run.tester.getRect(target)), duration: seconds(travel));
    await run.until(at);
    await run.click();
  }

  await run.place(barNotes(const Rect.fromLTWH(560, 330, 1, 1)).topLeft);
  front.say(long ? words.start : words.covered);
  await run.wait(const Duration(milliseconds: 40));
  await front.keepFirst();

  // The capsule, close up, and its menu.
  cues.at(plan.shot, () => look(() => barNotes(const Rect.fromLTWH(0, 0, 760, 500)), 2.15));
  if (long) cues.at(plan.shot + 0.35, () => front.say(words.covered));
  await run.until(plan.open - 0.55);
  await run.moveToPoint(island, duration: seconds(0.55));
  await press(key('app-island-more'), plan.more, travel: 0.25);
  front.say(words.pick);
  // The choice of the style opens beside its row as the pointer comes to it.
  final row = key('app-island-style');
  await run.until(plan.style - 0.35);
  await run.moveToPoint(
    Offset.lerp(run.tester.getCenter(row), run.tester.getRect(row).centerRight, 0.8)!,
    duration: seconds(0.35),
  );
  await press(key('app-island-style-bar'), plan.bar, travel: 0.3);

  // It goes back as a thin bar, a second and a half after the pointer has left.
  await run.until(plan.close);
  look(() => barNotes(const Rect.fromLTWH(0, 0, 760, 128)), 3.3, length: 0.9);
  await run.moveToPoint(
    barNotes(const Rect.fromLTWH(545, 96, 1, 1)).topLeft,
    duration: seconds(0.5),
  );
  await run.until(plan.close + 1.3);
  front.say(words.bare);

  if (plan.weak case final weak?) {
    await run.until(weak);
    mac.simulateLinkStalled(since: client.options.now());
    front.say(words.weak);
    await run.until(plan.recover!);
    mac.simulateLinkRecovered();
  }

  // The buttons come out where the pointer rests on it.
  await run.until(plan.hover - 0.4);
  await run.moveToPoint(island, duration: seconds(0.4));
  front.say(words.point);
  await run.until(plan.leave);

  if (plan.bars case final bars?) {
    cues
      ..at(bars, () => look(() => barTitle(two: true), 1.9, length: 0.9))
      ..at(bars + 0.3, () => model.splitAt = run.elapsed);
    await run.moveToPoint(
      barNotes(const Rect.fromLTWH(300, 400, 1, 1)).topLeft,
      duration: seconds(0.8),
    );
    await run.until(bars + 0.45);
    front.say(words.two);
    await run.until(bars + 0.85);
    model.marksAt = run.elapsed;
    await run.until(plan.merge!);
    model.mergeAt = run.elapsed;
    front.say(words.one);
    await run.until(plan.wide);
    model.marksOffAt = run.elapsed;
    run.camera.reset(duration: seconds(0.85));
  } else {
    cues.at(plan.wide, () => run.camera.reset(duration: seconds(0.8)));
    await run.moveToPoint(
      barNotes(const Rect.fromLTWH(560, 330, 1, 1)).topLeft,
      duration: seconds(0.7),
    );
  }
  await run.until(plan.caption);
  front.say(words.caption, strong: true);
  if (long) {
    await run.moveToPoint(
      barNotes(const Rect.fromLTWH(560, 330, 1, 1)).topLeft,
      duration: seconds(0.8),
    );
  }
}
