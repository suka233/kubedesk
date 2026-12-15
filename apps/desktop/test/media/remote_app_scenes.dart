import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/remote_app_windows.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart' show WindowKind;
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../windowing/fake_window_host.dart';
import 'recorder.dart';
import 'remote_app_demo.dart';
import 'remote_app_stage.dart';
import 'remote_desktop_scenes.dart';
import 'scene_support.dart';
import 'signature_stage.dart';

/// Scenes for the website slot `remote-app` and the README clip: an app of the Mac
/// opens as a window of its own on the Windows desktop, and another beside it.
void registerRemoteAppScenes() {
  mediaScene(
    'remote-app',
    stageSpec(_long.total, _long.poster),
    (run) => _remoteApp(run, _long),
  );
  mediaScene(
    'remote-app-short',
    stageSpec(_short.total, _short.poster),
    (run) => _remoteApp(run, _short),
  );
}

/// The steps of opening one app, in seconds of the recording: the camera goes to the window of
/// the app (where it is not there already), the three clicks (the display menu, the remote
/// app entry, the app in the list), the camera comes back, the Mac moves the window to the
/// screen it keeps out of sight, the desktop opens the window and its first picture comes.
class _Open {
  const _Open({
    required this.shot,
    required this.displays,
    required this.remote,
    required this.row,
    required this.back,
    required this.slide,
    required this.window,
    required this.picture,
  });

  final double? shot;
  final double displays;
  final double remote;
  final double row;
  final double back;
  final double slide;
  final double window;
  final double picture;
}

/// When each part of a recording starts, in seconds.
class _Plan {
  const _Plan({
    this.first,
    this.typeShot = 0,
    this.typeClick = 0,
    this.typeFor = 0,
    this.stageShot = 0,
    this.stageUntil = 0,
    required this.second,
    required this.minimize,
    required this.drag,
    required this.caption,
    required this.totalSeconds,
    required this.posterSeconds,
    this.zoomKube = 2.3,
  });

  /// The notes opened in this recording (the long one); the short one has them open from the
  /// start.
  final _Open? first;

  /// The camera goes to the window, the click into it, and how long the typing takes; the
  /// camera goes over to the stage, and stays there until [stageUntil].
  final double typeShot;
  final double typeClick;
  final double typeFor;
  final double stageShot;
  final double stageUntil;

  /// The browser.
  final _Open second;

  /// The window of the app is put away, the browser is put beside the notes, and the
  /// closing line comes in.
  final double minimize;
  final double drag;
  final double caption;

  final double totalSeconds;
  final double posterSeconds;
  final double zoomKube;

  Duration get total => Duration(milliseconds: (totalSeconds * 1000).round());
  Duration get poster => Duration(milliseconds: (posterSeconds * 1000).round());
}

const _long = _Plan(
  first: _Open(
    shot: 0.5,
    displays: 1.65,
    remote: 2.45,
    row: 3.25,
    back: 3.4,
    slide: 3.6,
    window: 4.2,
    picture: 5.15,
  ),
  typeShot: 4.65,
  typeClick: 5.7,
  typeFor: 1.0,
  stageShot: 6.7,
  stageUntil: 8.65,
  second: _Open(
    shot: 8.65,
    displays: 9.5,
    remote: 10.1,
    row: 10.7,
    back: 10.8,
    slide: 11.05,
    window: 11.6,
    picture: 12.5,
  ),
  minimize: 12.7,
  drag: 13.0,
  caption: 13.9,
  totalSeconds: 15.6,
  posterSeconds: 15.1,
);

const _short = _Plan(
  second: _Open(
    shot: 0.35,
    displays: 1.3,
    remote: 1.95,
    row: 2.6,
    back: 2.7,
    slide: 2.9,
    window: 3.4,
    picture: 4.3,
  ),
  minimize: 4.45,
  drag: 4.75,
  caption: 5.7,
  totalSeconds: 8.0,
  posterSeconds: 7.5,
  zoomKube: 2.2,
);

const _notesId = 1;
const _browserId = 2;
const _calendarId = 3;

Finder _toolbarIcon(IconData icon) =>
    find.descendant(of: find.byType(SessionToolbar), matching: find.byIcon(icon));

Future<void> _remoteApp(MediaRecorder run, _Plan plan) async {
  final zh = run.locale.languageCode == 'zh';
  final demo = zh ? DemoWords.chinese : DemoWords.english;
  final words = zh ? RemoteAppWords.zh : RemoteAppWords.en;
  final scene = DemoMacScene(demo);
  addTearDown(scene.dispose);
  final model = RemoteAppStageModel(scene);
  addTearDown(model.dispose);
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());
  double now() => run.elapsed.inMicroseconds / 1000000;

  // The screen this window sits on limits how large the window of an app may be asked.
  run.tester.view.display.size = const Size(2560, 1600);

  // The apps of the Mac: three are running, with a window each on its screen.
  final icons = (await run.tester.runAsync(
    () => Future.wait<Uint8List>([
      demoIconPng(DemoIconKind.notes),
      demoIconPng(DemoIconKind.browser),
    ]),
  ))!;
  final apps = [
    WorkspaceApp(
      id: _notesId,
      name: demo.notesApp,
      running: true,
      launchable: true,
      identifier: 'demo.notes',
      iconPng: icons[0],
    ),
    WorkspaceApp(
      id: _browserId,
      name: demo.browserApp,
      running: true,
      launchable: true,
      identifier: 'demo.browser',
      iconPng: icons[1],
    ),
    WorkspaceApp(
      id: _calendarId,
      name: demo.calendarApp,
      running: true,
      launchable: true,
      identifier: 'demo.calendar',
    ),
    WorkspaceApp(
      id: 4,
      name: demo.galleryApp,
      running: false,
      launchable: true,
      identifier: 'demo.gallery',
    ),
  ];
  final client = await startHeldClient(
    run,
    DevicePlatform.windows,
    remoteVirtualDisplays: true,
    rasterScale: 2,
    appView: MockAppViewOptions(
      apps: apps,
      initialWindows: const [],
      multiSupported: true,
      windowFontFamily: kDemoFont,
      chinese: zh,
    ),
  );
  final mac = RemoteAppMac(
    options: client.options,
    scene: scene,
    // Each of these apps has the one window it shows on the Mac's screen, so that it
    // opens at once.
    catalogs: {
      _notesId: AppViewWindowCatalog(
        windows: [
          AppViewWindowChoice(
            windowId: DemoPage.notes.windowId,
            title: demo.notesTitle,
            frontmost: true,
          ),
        ],
      ),
      _browserId: AppViewWindowCatalog(
        windows: [
          AppViewWindowChoice(
            windowId: DemoPage.roadmap.windowId,
            title: demo.roadmapTitle,
            frontmost: true,
          ),
        ],
      ),
    },
    peerName: zh ? MockDemo.macBook.zh : MockDemo.macBook.en,
    peerId: MockDemo.macBook.id,
  );
  addTearDown(mac.close);

  // The native layer of the remote app's windows is the stage's desktop.
  final host = FakeWindowHost(firstViewId: 40);
  final registry = RemoteAppViewRegistry()..windows = RemoteAppWindows(host);
  final registryBefore = RemoteAppViewRegistry.instance;
  RemoteAppViewRegistry.instance = registry;
  addTearDown(() => RemoteAppViewRegistry.instance = registryBefore);
  addTearDown(registry.dispose);

  final shell = await desktopShell(client, kKubeRect.size, platform: 'windows');
  final base = run.dark ? KdTheme.dark() : KdTheme.light();
  await run.mount(
    shell,
    theme: base,
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, navigator) => RemoteAppStage(
      model: model,
      navigator: navigator!,
      host: host,
      registry: registry,
      words: words,
      demo: demo,
    ),
  );
  Workspace.instance.openSession(mac);
  await mac.selectDisplay(2);
  SessionViewState.of(mac).toolbarPinned = true;
  for (var i = 0; i < 40 && find.byType(SessionToolbar).evaluate().isEmpty; i++) {
    await run.tester.pump(const Duration(milliseconds: 100));
  }
  // The pictures of the app icons are decoded before anything asks for them.
  final context = run.tester.element(find.byType(SessionToolbar));
  await run.tester.runAsync(() async {
    for (final app in apps) {
      final icon = app.iconPng;
      if (icon != null) await precacheImage(MemoryImage(icon), context);
    }
  });

  // The windows of the app leave timers behind (their grace periods); the test ends once
  // they have run out.
  run.afterDispose = () => run.tester.pump(const Duration(seconds: 30));
  final cues = CameraCues(run);
  run.beforeFrame = () {
    model.tick(run.elapsed);
    mac.debugRenderFrame();
    cues.fire();
  };
  await run.tester.pump();

  final appView = SessionAppView.of(mac)!;
  final displays = _toolbarIcon(Icons.desktop_windows_outlined);
  final remoteRow = find.byKey(const ValueKey('app-view-entry'));
  Finder pickerRow(int id) => find.byKey(ValueKey('app-picker-row-$id'));
  const settle = Duration(milliseconds: 220);
  final known = <int>{};

  /// The view of the app that was just asked for, once the pretend host has numbered it.
  Future<int> newView() async {
    for (var i = 0; i < 30; i++) {
      final fresh = mac.appViewState.views.keys.where((id) => !known.contains(id)).toList();
      if (fresh.isNotEmpty) {
        known.add(fresh.first);
        return fresh.first;
      }
      await run.wait(const Duration(milliseconds: 34));
    }
    throw StateError('The app was not started.');
  }

  /// Moves to [target] so as to click it at [at], and clicks.
  Future<void> clickAt(Finder target, double at, {double travel = 0.55}) async {
    await run.until(at - travel - 0.22);
    // A menu or a list that was just asked for is there a frame or two later.
    for (var i = 0; i < 30 && target.evaluate().isEmpty; i++) {
      await run.wait(const Duration(milliseconds: 34));
    }
    final room = at - 0.22 - now();
    await run.clickOn(target, travel: seconds(room.clamp(0.2, travel)), settle: settle);
  }

  Future<void> clickPoint(Offset point, double at, {double travel = 0.55}) async {
    await run.until(at - travel - 0.22);
    final room = at - 0.22 - now();
    await run.clickAtPoint(point, travel: seconds(room.clamp(0.2, travel)), settle: settle);
  }

  Rect kube() => pcRectOnStage(kKubeRect);

  // The camera on the window of the app: the toolbar and what opens from it.
  void toKube({double length = 0.8}) => run.camera.focusRect(
    kube,
    zoom: plan.zoomKube,
    duration: seconds(length),
    dim: 0.3,
    vignette: 0.1,
    blur: 1.4,
  );

  /// What the pretend host does once an app was asked for: its stage, the window on
  /// it, then the picture.
  Future<void> host_(
    _Open open, {
    required int appViewId,
    required DemoPage page,
    required Rect rest,
    required Rect stage,
    required void Function(Duration at) slide,
    required int focus,
  }) async {
    await run.until(open.slide);
    slide(run.elapsed);
    await run.until(open.window);
    mac.simulateAppViewWindows([
      demoHostWindow(page, demo, at: rest.topLeft - stage.topLeft, active: true),
    ], appViewId: appViewId);
    scene.active = page;
    model.focus = focus;
    await run.tester.pump();
  }

  /// Clicks through the display menu to the list of apps and chooses [appId]; the app
  /// is asked for as the last click lands.
  Future<int> chooseApp(_Open open, int appId) async {
    model.focus = 0;
    await clickAt(displays, open.displays);
    await clickAt(remoteRow, open.remote);
    await clickAt(pickerRow(appId), open.row, travel: 0.6);
    // The pretend host numbers the app's view; take the one that is new.
    return newView();
  }

  // ----------------------------------------------------------------------------
  // The notes, before the recording begins where it does not show them opened.
  if (plan.first == null) {
    unawaited(
      appView.open(
        apps[0],
        controls: Workspace.instance.mainWindow.controls,
        title: (name) => name,
        view: run.tester.view,
      ),
    );
    for (var i = 0; i < 12; i++) {
      await run.tester.pump(const Duration(milliseconds: 50));
    }
    final id = await newView();
    mac.simulateAppViewWindows([
      demoHostWindow(
        DemoPage.notes,
        demo,
        at: kNotesRest.topLeft - kNotesStage.topLeft,
        active: true,
      ),
    ], appViewId: id);
    for (var i = 0; i < 12; i++) {
      await run.tester.pump(const Duration(milliseconds: 50));
    }
    mac.showPicture(DemoPage.notes.windowId);
    scene.typed = demo.typedLine;
    scene.editing = true;
    scene.active = DemoPage.notes;
    const before = Duration(seconds: -8);
    model
      ..notesStageAt = before
      ..notesSlideAt = before
      ..focus = 1;
    for (final view in host.remoteViewsOf(WindowKind.remoteApp)) {
      model.seen[view] = before;
    }
    // Let what the opening left on screen (its toast) go.
    for (var i = 0; i < 70; i++) {
      await run.tester.pump(const Duration(milliseconds: 100));
    }
  }

  model.say(words.sayStart);
  await run.place(const Offset(300, 336));

  // ----------------------------------------------------------------------------
  // The first app: choose it, watch it come over, type in it.
  if (plan.first case final open?) {
    await run.until(open.shot!);
    toKube();
    await run.until(open.displays - 0.35);
    model.say(words.sayPick);
    final id = await chooseApp(open, _notesId);
    model.notesStageAt = run.elapsed;
    await run.until(open.back);
    run.camera.reset(duration: seconds(0.85));
    model.say(words.sayMoved);
    await host_(
      open,
      appViewId: id,
      page: DemoPage.notes,
      rest: kNotesRest,
      stage: kNotesStage,
      slide: (at) => model.notesSlideAt = at,
      focus: 1,
    );
    // The camera goes to the window while it opens.
    await run.until(plan.typeShot);
    run.camera.focusRect(
      () => pcRectOnStage(kPcNotes),
      zoom: 3.2,
      duration: seconds(0.8),
      dim: 0.3,
      vignette: 0.1,
      blur: 1.4,
    );
    await run.until(open.picture);
    mac.showPicture(DemoPage.notes.windowId);
    // Into the text, and type.
    final win = pcRectOnStage(kPcNotes);
    final text = Offset(win.left + win.width * 0.66, win.top + win.height * 0.62);
    await clickPoint(text, plan.typeClick, travel: 0.5);
    scene.editing = true;
    model.say(words.sayType);
    final line = demo.typedLine;
    // The keys are letters whatever is written, as the input method of this computer
    // composes the text of a language that is not typed key by key.
    final keys = zh ? 'asdfghj'.substring(0, line.length) : line;
    // Over to the screen of the Mac where the window stands, while the typing goes on.
    cues.at(plan.stageShot, () {
      run.camera.focusRect(
        () => macRect(kNotesStage),
        zoom: 3.0,
        duration: seconds(0.8),
        dim: 0.3,
        vignette: 0.1,
        blur: 1.4,
      );
    });
    await run.typeKeys(keys, interval: seconds(plan.typeFor / keys.length));
    await run.until(plan.stageUntil);
  }

  // ----------------------------------------------------------------------------
  // The browser, and then the two side by side.
  final open = plan.second;
  await run.until(open.shot!);
  toKube();
  if (plan.first == null) {
    await run.until(open.displays - 0.35);
    model.say(words.sayPick);
  }
  final id = await chooseApp(open, _browserId);
  model.browserStageAt = run.elapsed;
  model.say(words.sayBrowser);
  await run.until(open.back);
  run.camera.reset(duration: seconds(0.85));
  await host_(
    open,
    appViewId: id,
    page: DemoPage.roadmap,
    rest: kBrowserRest,
    stage: kBrowserStage,
    slide: (at) => model.browserSlideAt = at,
    focus: 2,
  );
  await run.until(open.picture);
  mac.showPicture(DemoPage.roadmap.windowId);

  // The app's window is put away, and the browser is moved up beside the notes.
  await run.until(plan.minimize);
  model.kubeMinimizeAt = run.elapsed;
  await run.until(plan.drag - 0.5);
  final from = pcRectOnStage(kPcBrowserOpen);
  // The window is held by its title bar, off to the side of the island at its middle.
  final grip = Offset(from.left + from.width * 0.2, from.top + 7);
  await run.moveToPoint(grip, duration: seconds(0.45));
  await run.until(plan.drag);
  model.browserDragAt = run.elapsed;
  final shift = pcRectOnStage(kPcBrowserSide).topLeft - from.topLeft;
  await run.animate(seconds(0.85), (progress) {
    final eased = Curves.easeInOutCubic.transform(progress);
    return run.place(grip + shift * eased);
  });
  // The hand lets go and rests on the empty desktop.
  await run.moveToPoint(
    pcRectOnStage(const Rect.fromLTWH(300, 560, 1, 1)).topLeft,
    duration: seconds(0.5),
  );
  await run.until(plan.caption);
  model.say(words.caption, strong: true);
}
