import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/nearby/cast_hub.dart';
import 'package:kubedesk_desktop/features/nearby/cast_sender_bar.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../windowing/fake_window_host.dart';
import 'cast_demo.dart';
import 'cast_stage.dart';
import 'recorder.dart';
import 'signature_stage.dart';

/// Scenes for the website slot `cast` and the README clip: a window of the laptop is shown on
/// the big screen of a meeting room by typing the code the screen shows.
void registerCastScenes() {
  mediaScene('cast', stageSpec(_long.total, _long.poster), (run) => _cast(run, _long));
  mediaScene('cast-short', stageSpec(_short.total, _short.poster), (run) => _cast(run, _short));
}

/// When each part of a recording happens, in seconds. The short one has the page of Nearby
/// devices open from the start, where the long one opens it with a click.
class _Plan {
  const _Plan({
    this.peekShot,
    required this.leftShot,
    this.nearbyClick,
    required this.deviceClick,
    required this.tileClick,
    required this.inputClick,
    required this.typeAt,
    required this.typeFor,
    required this.startClick,
    required this.backShot,
    required this.doneClick,
    required this.framingShot,
    required this.flipClick,
    required this.endShot,
    required this.caption,
    required this.totalSeconds,
    required this.posterSeconds,
    this.connectFor = 0.8,
  });

  /// The camera goes to the code on the big screen (it leaves at [leftShot]).
  final double? peekShot;

  /// The camera goes to the app on the laptop; the click that opens Nearby devices (null: it
  /// is open already).
  final double leftShot;
  final double? nearbyClick;

  /// The click on the big screen's row, on the window to show, in the code, and the digits,
  /// and the click that starts.
  final double deviceClick;
  final double tileClick;
  final double inputClick;
  final double typeAt;
  final double typeFor;
  final double startClick;

  /// The camera goes back to the whole stage, the dialog is closed, the camera frames the
  /// deck and the big screen, the page is turned, and the camera goes back for the last line.
  final double backShot;
  final double doneClick;
  final double framingShot;
  final double flipClick;
  final double endShot;
  final double caption;

  final double totalSeconds;
  final double posterSeconds;
  final double connectFor;

  Duration get total => Duration(milliseconds: (totalSeconds * 1000).round());
  Duration get poster => Duration(milliseconds: (posterSeconds * 1000).round());
}

const _long = _Plan(
  peekShot: 0.8,
  leftShot: 2.4,
  nearbyClick: 3.5,
  deviceClick: 5.1,
  tileClick: 6.1,
  inputClick: 6.75,
  typeAt: 7.0,
  typeFor: 0.9,
  startClick: 8.45,
  backShot: 9.3,
  doneClick: 9.95,
  framingShot: 10.4,
  flipClick: 11.5,
  endShot: 12.8,
  caption: 13.05,
  totalSeconds: 14.8,
  posterSeconds: 14.3,
);

const _short = _Plan(
  peekShot: 0.15,
  leftShot: 1.3,
  deviceClick: 1.9,
  tileClick: 2.65,
  inputClick: 3.2,
  typeAt: 3.4,
  typeFor: 0.66,
  startClick: 4.45,
  backShot: 5.05,
  doneClick: 5.65,
  framingShot: 5.8,
  flipClick: 6.55,
  endShot: 7.1,
  caption: 7.3,
  totalSeconds: 8.6,
  posterSeconds: 8.2,
  connectFor: 0.55,
);

/// The window of the app as the laptop shows it: the shell of the desktop app with the bar of
/// casting above the page, as the real windows have it.
Future<Widget> _senderShell(MockKubeDeskClient client, Size size, CastHub hub) async {
  client.setSystemPermissions(
    const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
  );
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  final previousClock = SecondClock.source;
  SecondClock.source = client.options.now;
  addTearDown(() => SecondClock.source = previousClock);

  final host = FakeWindowHost(caps: const WindowCapabilities(platform: 'windows', multiView: false))
    ..addWindow(0, Offset.zero & size, kind: WindowKind.main);
  final workspace = Workspace.instance = Workspace(host: host);
  await workspace.init();
  addTearDown(workspace.dispose);
  HomeNavigation.reset();
  ConnectFlow.running.value = false;
  return WindowScope(
    controls: workspace.mainWindow.controls,
    child: WindowShell(
      workspace: workspace,
      window: workspace.mainWindow,
      tabBarPosition: settings.value.tabBarPosition,
      bannerBuilder: (context) => CastSenderBar(hub: hub),
      tabBuilder: (_, tab) => switch (tab.kind) {
        TabKind.home => const HomePage(),
        TabKind.connecting => ConnectionTabPage(
          connection: tab.connection!,
          onClose: () => unawaited(workspace.closeTab(tab.id)),
        ),
        TabKind.session || TabKind.display => SessionPage(
          session: tab.session!,
          displayId: tab.displayId,
        ),
        TabKind.camera => const SizedBox.shrink(),
      },
    ),
  );
}

Future<void> _cast(MediaRecorder run, _Plan plan) async {
  final zh = run.locale.languageCode == 'zh';
  final words = zh ? CastWords.chinese : CastWords.english;
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());
  double now() => run.elapsed.inMicroseconds / 1000000;

  // The two devices. The big screen shows a code, and what the laptop types is checked against
  // it, so the digits on both sides are the same.
  final options = run.demoOptions(DevicePlatform.windows);
  final receiverCast = DemoCast(
    options: options,
    words: words,
    code: kCastCode,
    qrPayload: 'kubedesk://cast?id=meeting-room&address=192.0.2.8%3A5000&code=$kCastCode',
    targetsAfter: const Duration(milliseconds: 200),
    screen: const CastScreen(
      pixelWidth: 3840,
      pixelHeight: 2160,
      scale: 2,
      refreshHz: 60,
      platform: 'macos',
      touch: false,
    ),
  );
  final senderCast = DemoCast(
    options: options,
    words: words,
    targetList: demoTargets(words),
    sourceList: demoSources(words),
    connectFor: seconds(plan.connectFor),
  )..peer = receiverCast;
  final client = CastDemoClient(options: options, demoCast: senderCast);
  KubeDeskClient.instance = client;
  addTearDown(client.dispose);
  final starting = client.start(dataDir: '.');
  await run.tester.pump(options.stepDelay);
  await starting;

  final senderHub = CastHub.of(senderCast);
  final receiverHub = CastHub.of(receiverCast);
  final model = CastStageModel(receiver: receiverCast, receiverHub: receiverHub);
  addTearDown(model.dispose);

  // The big screen is a window of its own, of a workspace of its own.
  final screenHost = FakeWindowHost(
    caps: const WindowCapabilities(platform: 'macos', multiView: false),
  )..addWindow(0, Offset.zero & kScreenPoints, kind: WindowKind.main);
  final screenWorkspace = Workspace(host: screenHost);
  await screenWorkspace.init();
  screenWorkspace.mainWindow.fullscreen.value = true;
  addTearDown(screenWorkspace.dispose);

  final shell = await _senderShell(client, kKubeRect.size, senderHub);
  final base = run.dark ? KdTheme.dark() : KdTheme.light();
  await run.mount(
    shell,
    theme: base,
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, navigator) => CastStage(
      model: model,
      navigator: navigator!,
      words: words,
      receiverScreen: CastReceiverScreen(
        model: model,
        hub: receiverHub,
        controls: screenWorkspace.mainWindow.controls,
        words: words,
      ),
    ),
  );
  if (plan.nearbyClick == null) HomeNavigation.openNearby();
  // The screens settle before the recording begins: the lists have come, the panels are open.
  for (var i = 0; i < 40; i++) {
    await run.tester.pump(const Duration(milliseconds: 50));
  }

  final cues = CameraCues(run);
  run.beforeFrame = () {
    model.tick(run.elapsed);
    cues.fire();
  };
  await run.tester.pump();

  // The pointer glides to what it is to click and follows it if it moves on the way (the
  // dialog is still opening), so that it lands on it.
  const settle = Duration(milliseconds: 220);
  var pointer = Offset.zero;
  Future<void> glide(Offset Function() to, Duration length) async {
    final from = pointer;
    await run.animate(length, (t) {
      final end = to();
      final e = Curves.easeInOutCubic.transform(t);
      final gap = end - from;
      final bend = gap.distance == 0
          ? Offset.zero
          : Offset(-gap.dy, gap.dx) / gap.distance * gap.distance * 0.06 * math.sin(math.pi * e);
      pointer = Offset.lerp(from, end, e)! + bend;
      return run.place(pointer);
    });
  }

  Future<void> clickPoint(Offset Function() to, double at, {double travel = 0.6}) async {
    await run.until(at - travel - 0.22);
    final room = at - 0.22 - now();
    await glide(to, seconds(room.clamp(0.25, travel)));
    await run.wait(settle);
    await run.click();
  }

  Future<void> clickAt(Finder target, double at, {double travel = 0.6}) async {
    // The thing to click comes with the page or the dialog that holds it.
    await run.until(at - travel - 0.22);
    for (var i = 0; i < 60 && target.evaluate().isEmpty; i++) {
      await run.wait(const Duration(milliseconds: 34));
    }
    Offset center() => target.evaluate().isEmpty ? pointer : run.tester.getCenter(target);
    final room = at - 0.22 - now();
    await glide(center, seconds(room.clamp(0.25, travel)));
    await run.wait(settle);
    await run.click();
  }

  Rect kube() => laptopOnStage(kKubeRect);
  Rect deck() => laptopOnStage(kSlideRect);
  Rect screen() => screenOnStage(Offset.zero & kScreenPoints);
  // The deck and the big screen, down to the foot of the screen, so that the line at the
  // bottom stays in the picture.
  Rect framing() => Rect.fromLTRB(deck().left, screen().top, screen().right, 660);

  void focus(Rect Function() rect, double zoom, {double length = 0.85}) => run.camera.focusRect(
    rect,
    zoom: zoom,
    duration: seconds(length),
    dim: 0.3,
    vignette: 0.1,
    blur: 1.4,
  );
  void wide({double length = 0.85}) => run.camera.reset(duration: seconds(length));

  // The hand starts on the deck, which is what the laptop shows to begin with.
  pointer = deck().center;
  await run.place(pointer);
  model.say(plan.peekShot == null ? words.sayPick : words.sayReceive);

  // ---------------------------------------------------------------------------------
  // The big screen shows the code; then to the laptop.
  if (plan.peekShot case final shot?) {
    await run.until(shot);
    focus(
      () {
        final card = find.descendant(
          of: find.byType(CastReceiverScreen),
          matching: find.byKey(const ValueKey('cast-code-card')),
        );
        return card.evaluate().isEmpty ? screen() : run.tester.getRect(card);
      },
      2.3,
    );
  }
  await run.until(plan.leftShot);
  focus(kube, 2.6);
  if (plan.peekShot != null) model.say(words.sayPick);
  if (plan.nearbyClick case final at?) {
    await clickAt(find.byKey(const ValueKey('nearby-entry')), at, travel: 0.8);
  }

  // ---------------------------------------------------------------------------------
  // The big screen is picked, then the window, then the code is typed, then it starts.
  final deviceRow = find.descendant(
    of: find.byKey(const ValueKey('target-meeting-room')),
    matching: find.byType(FilledButton),
  );
  await clickAt(deviceRow, plan.deviceClick);
  await clickAt(find.byKey(const ValueKey('cast-source-window-slides')), plan.tileClick);
  final code = find.byKey(const ValueKey('cast-code-input'));
  await clickAt(code, plan.inputClick);
  await run.until(plan.typeAt);
  await run.type(code, kCastCode, interval: seconds(plan.typeFor / kCastCode.length));
  await clickAt(find.byKey(const ValueKey('cast-start')), plan.startClick);

  // ---------------------------------------------------------------------------------
  // Once it is live the camera goes back: the big screen goes full screen with the window
  // and the bar of casting comes in on the laptop.
  await run.until(plan.backShot);
  wide();
  model.say(words.sayLive);
  await clickAt(find.byKey(const ValueKey('cast-live-done')), plan.doneClick, travel: 0.45);

  // ---------------------------------------------------------------------------------
  // The page is turned on the laptop and on the big screen.
  await run.until(plan.framingShot);
  focus(framing, 1.12, length: 0.8);
  await clickPoint(
    () => Offset(deck().left + deck().width * 0.72, deck().top + deck().height * 0.6),
    plan.flipClick,
    travel: 0.7,
  );
  model.flipAt = run.elapsed;
  cues.at(plan.flipClick + 0.05, () => model.say(words.sayFlip));

  await run.until(plan.endShot);
  wide(length: 0.8);
  await run.until(plan.caption);
  model.say(words.caption, strong: true);
}
