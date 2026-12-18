import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/nearby/cast_hub.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import 'recorder.dart';
import 'scene_support.dart';
import 'second_screen_demo.dart';
import 'second_screen_stage.dart';
import 'signature_stage.dart';

/// Scenes for the website slot `second-screen` and the README clip: a tablet beside a Mac
/// becomes its second screen, a window is dragged across the edge onto it, and fingers work
/// on it there.
void registerSecondScreenScenes() {
  mediaScene(
    'second-screen',
    stageSpec(_long.total, _long.poster),
    (run) => _secondScreen(run, _long),
  );
  mediaScene(
    'second-screen-short',
    stageSpec(_short.total, _short.poster),
    (run) => _secondScreen(run, _short),
  );
}

/// When each part of a recording starts, in seconds. The long recording does the whole of it:
/// the dialog, the code, the side. The short one starts with the tablet already a second
/// screen of the Mac.
class _Plan {
  const _Plan({
    required this.setUp,
    this.tabletGlance = 0,
    required this.appShot,
    this.row = 0,
    this.side = 0,
    this.code = 0,
    this.start = 0,
    this.back = 0,
    this.done = 0,
    required this.grab,
    required this.drag,
    required this.tabletShot,
    this.tap = 0,
    required this.scroll,
    required this.reset,
    required this.caption,
    required this.totalSeconds,
    required this.posterSeconds,
  });

  /// The tablet is not a second screen yet: the dialog makes it one.
  final bool setUp;

  /// The camera goes to the tablet to read its code (not in the short one), and then to the
  /// window of the app.
  final double tabletGlance;
  final double appShot;

  /// The clicks of the dialog: the button of the row, the side, the box of the code, the button
  /// that starts it; the camera coming back while the Mac sets the tablet up, so that the tablet
  /// is seen to light; the button that closes the dialog.
  final double row;
  final double side;
  final double code;
  final double start;
  final double back;
  final double done;

  /// The reference window is taken hold of, and how long it is dragged.
  final double grab;
  final double drag;

  /// The camera goes to the window on the tablet; the finger taps the save button (not in the
  /// short one); the two fingers scroll; the camera comes back; the closing line.
  final double tabletShot;
  final double tap;
  final double scroll;
  final double reset;
  final double caption;

  final double totalSeconds;
  final double posterSeconds;

  Duration get total => Duration(milliseconds: (totalSeconds * 1000).round());
  Duration get poster => Duration(milliseconds: (posterSeconds * 1000).round());
}

const _long = _Plan(
  setUp: true,
  tabletGlance: 0.3,
  appShot: 2.1,
  row: 3.05,
  side: 4.0,
  code: 4.65,
  start: 5.9,
  back: 6.05,
  done: 7.95,
  grab: 8.65,
  drag: 1.15,
  tabletShot: 9.8,
  tap: 10.9,
  scroll: 11.3,
  reset: 13.0,
  caption: 13.2,
  totalSeconds: 15.0,
  posterSeconds: 14.5,
);

const _short = _Plan(
  setUp: false,
  appShot: 0.3,
  grab: 2.2,
  drag: 1.2,
  tabletShot: 3.4,
  scroll: 4.4,
  reset: 6.0,
  caption: 6.1,
  totalSeconds: 8.0,
  posterSeconds: 7.5,
);

/// The tablet's own idea of casting: it is receiving, with a code to read out, which is what
/// the Mac asks for. Nothing else about casting happens on it in this scene.
class _TabletCast implements CastApi {
  _TabletCast(this._state);

  final CastReceiverState _state;

  @override
  CastReceiverState get currentReceiverState => _state;
  @override
  Stream<CastReceiverState> get receiverState => Stream.value(_state);
  @override
  Future<void> setReceiving(bool on) async {}
  @override
  Future<void> setTrustedDirect(bool on) async {}
  @override
  Stream<CastOffer> get offers => const Stream.empty();
  @override
  Stream<List<CastTarget>> get targets => Stream.value(const []);
  @override
  Future<List<CastSource>> sources() async => const [];
  @override
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code}) =>
      throw UnsupportedError('The tablet of the scene does not cast.');
  @override
  ClientAttempt<CastSending> startCastFromQr(String payload, CastOptions options) =>
      throw UnsupportedError('The tablet of the scene does not cast.');
  @override
  Stream<List<CastSending>> get sending => Stream.value(const []);
  @override
  List<CastSending> get currentSending => const [];
  @override
  Future<void> stopSending() async {}
}

/// The Mac's casting, with the devices of the scene as the ones near it: the pretend client's
/// own list has English names and nothing the scene could point at.
class _NearbyCast implements CastApi {
  _NearbyCast(this._inner, this._devices);

  final CastApi _inner;
  final List<CastTarget> _devices;

  @override
  CastReceiverState get currentReceiverState => _inner.currentReceiverState;
  @override
  Stream<CastReceiverState> get receiverState => _inner.receiverState;
  @override
  Future<void> setReceiving(bool on) => _inner.setReceiving(on);
  @override
  Future<void> setTrustedDirect(bool on) => _inner.setTrustedDirect(on);
  @override
  Stream<CastOffer> get offers => _inner.offers;
  @override
  Stream<List<CastTarget>> get targets => Stream.value(_devices);
  @override
  Future<List<CastSource>> sources() => _inner.sources();
  @override
  ClientAttempt<CastSending> startCast(CastTarget target, CastOptions options, {String? code}) =>
      _inner.startCast(target, options, code: code);
  @override
  ClientAttempt<CastSending> startCastFromQr(String payload, CastOptions options) =>
      _inner.startCastFromQr(payload, options);
  @override
  Stream<List<CastSending>> get sending => _inner.sending;
  @override
  List<CastSending> get currentSending => _inner.currentSending;
  @override
  Future<void> stopSending() => _inner.stopSending();
}

class _MacClient extends MockKubeDeskClient {
  _MacClient({required super.options, required this.nearby});

  /// The devices near the Mac.
  final List<CastTarget> nearby;

  late final CastApi _nearbyCast = _NearbyCast(mockCast, nearby);

  @override
  CastApi get cast => _nearbyCast;
}

const _tabletId = 'demo-tablet';
const _tabletKey = 'demo-tablet-key';
const _code = '314159';

Future<void> _secondScreen(MediaRecorder run, _Plan plan) async {
  final zh = run.locale.languageCode == 'zh';
  final words = zh ? SecondWords.chinese : SecondWords.english;
  final model = SecondScreenModel();
  addTearDown(model.dispose);
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());
  double now() => run.elapsed.inMicroseconds / 1000000;

  // The Mac, with the tablet and a computer that is not receiving among the devices near it.
  final tablet = CastTarget(
    id: _tabletId,
    name: words.tabletTitle,
    platform: 'android',
    reach: CastReach.lan,
    acceptsCasts: true,
    trusted: false,
    online: true,
    fingerprint: _tabletKey,
  );
  final options = run.demoOptions(
    DevicePlatform.macos,
    stepDelay: const Duration(milliseconds: 700),
  );
  final client = _MacClient(
    options: options,
    nearby: [
      tablet,
      CastTarget(
        id: 'demo-pc',
        name: zh ? '工作电脑' : 'Work PC',
        platform: 'windows',
        reach: CastReach.lan,
        acceptsCasts: false,
        trusted: false,
        online: true,
      ),
    ],
  );
  KubeDeskClient.instance = client;
  addTearDown(client.dispose);
  final starting = client.start(dataDir: '.');
  await run.tester.pump(options.stepDelay);
  await starting;
  // The tablet's screen is 2560 x 1600 pixels at two to the point.
  client.mockSecondScreen.hostScreen = (width: 2560, height: 1600, scale: 2, refreshHz: 60);
  if (plan.setUp) client.mockSecondScreen.simulatePreferredSide(_tabletKey, SecondScreenSide.left);

  final receiver = CastHub.of(
    _TabletCast(
      const CastReceiverState(
        receiving: true,
        code: _code,
        qrPayload: 'kubedesk://cast?id=demo-tablet&address=192.0.2.8%3A5000&code=$_code',
      ),
    ),
  );
  addTearDown(receiver.dispose);

  final shell = await desktopShell(client, kAppRect.size, platform: 'macos');
  await run.mount(
    shell,
    theme: run.dark ? KdTheme.dark() : KdTheme.light(),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, navigator) => SecondScreenStage(
      model: model,
      navigator: navigator!,
      receiver: receiver,
      words: words,
    ),
  );
  run.beforeFrame = () => model.tick(run.elapsed);

  // The page of Nearby devices, scrolled to the second screen card.
  HomeNavigation.openNearby();
  for (var i = 0; i < 12; i++) {
    await run.tester.pump(const Duration(milliseconds: 50));
  }
  Future<void> showCard() async {
    unawaited(
      Scrollable.ensureVisible(
        run.tester.element(find.byKey(const ValueKey('nearby-second-screen'))),
        alignment: 0,
        duration: Duration.zero,
      ),
    );
    await run.tester.pump(const Duration(milliseconds: 50));
  }

  await showCard();
  if (!plan.setUp) {
    // The tablet is a second screen of the Mac before the recording begins.
    unawaited(
      client.secondScreen
          .useAsSecondScreen(tablet, side: SecondScreenSide.right, code: _code)
          .result,
    );
    for (var i = 0; i < 25; i++) {
      await run.tester.pump(const Duration(milliseconds: 50));
    }
    model
      ..connectingAt = const Duration(seconds: -4)
      ..liveAt = const Duration(seconds: -3);
    await showCard();
  }

  // The reference window is raised and the chat window is in the background.
  Rect appRect() => planeRectToStage(kAppRect);
  Rect referenceRect() => planeRectToStage(
    Rect.fromLTWH(
      model.reference.dx,
      model.reference.dy,
      kReferenceSize.width,
      kReferenceSize.height,
    ),
  );
  final dialog = find.descendant(of: find.byType(KdDialog), matching: find.byType(Material));

  void toApp({double length = 0.9, double zoom = 2.8}) => run.camera.focusRect(
    appRect,
    zoom: zoom,
    duration: seconds(length),
    dim: 0.28,
    vignette: 0.1,
    blur: 1.2,
  );

  /// Moves to [target] so as to click it at [at], and clicks.
  Future<void> clickAt(Finder target, double at, {double travel = 0.55}) async {
    await run.until(at - travel - 0.22);
    // What was just asked for is there a frame or two later.
    for (var i = 0; i < 30 && target.evaluate().isEmpty; i++) {
      await run.wait(const Duration(milliseconds: 34));
    }
    final room = at - 0.22 - now();
    await run.clickOn(
      target,
      travel: seconds(room.clamp(0.2, travel)),
      settle: const Duration(milliseconds: 220),
    );
  }

  // The hand rests on the Mac's desktop.
  await run.place(planeToStage(const Offset(760, 826)));

  if (plan.setUp) {
    model.say(words.sayReceive);
    // The tablet shows the code that the Mac will ask for.
    await run.until(plan.tabletGlance);
    run.camera.focusRect(
      () => kTabletScreenRect,
      zoom: 2.2,
      duration: seconds(0.8),
      dim: 0.28,
      vignette: 0.1,
      blur: 1.2,
    );
    await run.until(plan.appShot);
    toApp();
    await run.until(plan.appShot + 0.3);
    model.say(words.sayPair);

    // The button of the tablet's row opens the dialog.
    final rowButton = find.descendant(
      of: find.byKey(const ValueKey('second-target-$_tabletId')),
      matching: find.byType(FilledButton),
    );
    await clickAt(rowButton, plan.row, travel: 0.7);
    await run.until(plan.row + 0.3);
    run.camera.focusRect(
      () => dialog.evaluate().isEmpty ? null : run.tester.getRect(dialog.first),
      zoom: 3.2,
      duration: seconds(0.8),
      dim: 0.34,
      vignette: 0.12,
      blur: 1.4,
    );

    // The side: the tablet was on the left last time; this time it is on the right.
    await clickAt(find.byKey(const ValueKey('side-right')), plan.side);
    // The code, which is what the tablet shows.
    final codeBoxes = find.byKey(const ValueKey('second-code-input'));
    await clickAt(codeBoxes, plan.code, travel: 0.5);
    await run.type(
      find.descendant(of: codeBoxes, matching: find.byType(TextField)),
      _code,
      interval: const Duration(milliseconds: 100),
    );
    await clickAt(find.byKey(const ValueKey('second-use-start')), plan.start, travel: 0.6);
    model.connectingAt = run.elapsed;

    // The camera comes back while the Mac sets the tablet up, so that the tablet is seen to
    // light when the dialog says it is a second screen.
    await run.until(plan.back);
    run.camera.reset(duration: seconds(0.9));
    final done = find.byKey(const ValueKey('second-live-done'));
    for (var i = 0; i < 120 && done.evaluate().isEmpty; i++) {
      await run.wait(const Duration(milliseconds: 34));
    }
    model.liveAt = run.elapsed;
    model.say(words.sayLive);
    await clickAt(done, plan.done, travel: 0.7);
    await showCard();
  } else {
    model.say(words.sayReady);
    await run.until(plan.appShot);
    toApp();
  }

  // ----------------------------------------------------------------------------
  // The window is taken by its title bar and dragged across the edge.
  const grip = Offset(70, 19);
  await run.until(plan.grab - 0.65);
  if (plan.setUp) model.say(words.sayDrag);
  await run.moveToPoint(
    planeToStage(kReferenceAt + grip),
    duration: seconds(0.55),
  );
  await run.until(plan.grab);
  model
    ..held = true
    ..referenceFront = true;
  run.camera.focusRect(
    lagging(referenceRect, rate: 0.2),
    zoom: 2.4,
    duration: seconds(0.8),
    dim: 0.2,
    vignette: 0.08,
    blur: 0.8,
  );
  await run.animate(seconds(plan.drag), (progress) {
    final eased = Curves.easeInOutCubic.transform(progress);
    model.reference = Offset.lerp(kReferenceAt, kReferenceLanding, eased)!;
    return run.place(planeToStage(model.reference + grip));
  });
  model.held = false;

  // ----------------------------------------------------------------------------
  // The camera on the window on the tablet, and the fingers.
  await run.until(plan.tabletShot);
  run.camera.focusRect(
    referenceRect,
    zoom: 3.8,
    duration: seconds(0.85),
    dim: 0.3,
    vignette: 0.1,
    blur: 1.4,
  );
  model.say(words.sayTouch);
  // The hand leaves the mouse: the tablet is worked with fingers.
  await run.moveToPoint(const Offset(1150, 760), duration: seconds(0.6));
  final origin = kReferenceLanding - kTabletAt;
  final button = origin + kSaveButton.center;
  if (plan.tap > 0) {
    await run.until(plan.tap - 0.7);
    await _tap(run, model, button);
  }
  await run.until(plan.scroll);
  await _scroll(run, model, origin + const Offset(218, 220));

  await run.until(plan.reset);
  run.camera.reset(duration: seconds(0.9));
  await run.until(plan.caption);
  model.say(words.caption, strong: true);
}

/// One finger comes in, presses the button and lets go; the button answers.
Future<void> _tap(MediaRecorder run, SecondScreenModel model, Offset button) async {
  final from = button + const Offset(150, 130);
  await run.animate(const Duration(milliseconds: 560), (progress) {
    final eased = Curves.easeInOutCubic.transform(progress);
    model
      ..touches = [
        Touch(Offset.lerp(from, button, eased)!, opacity: (progress * 4).clamp(0.0, 1.0)),
      ]
      ..changed();
  });
  await run.animate(const Duration(milliseconds: 110), (progress) {
    model
      ..touches = [Touch(button, press: progress)]
      ..changed();
  });
  model
    ..saved = true
    ..pressedAt = run.elapsed
    ..tapAt = button
    ..tappedAt = run.elapsed;
  await run.animate(const Duration(milliseconds: 150), (progress) {
    model
      ..touches = [Touch(button, press: 1 - progress)]
      ..changed();
  });
  await run.animate(const Duration(milliseconds: 260), (progress) {
    model
      ..touches = [Touch(button + const Offset(14, 20) * progress, opacity: 1 - progress)]
      ..changed();
  });
  model
    ..touches = const []
    ..changed();
}

/// Two fingers rest on the content and move up; the content follows, and goes on a little
/// after they are lifted.
Future<void> _scroll(MediaRecorder run, SecondScreenModel model, Offset center) async {
  const spread = 40.0;
  const travel = 150.0;
  List<Touch> fingers(double lift, double press, double opacity) => [
    Touch(center + Offset(-spread, 30 - lift), press: press, opacity: opacity),
    Touch(center + const Offset(spread, 30) - Offset(0, lift), press: press, opacity: opacity),
  ];
  await run.animate(const Duration(milliseconds: 260), (progress) {
    model
      ..touches = fingers(0, 0.6 * progress, progress)
      ..bar = progress
      ..changed();
  });
  await run.animate(const Duration(milliseconds: 880), (progress) {
    final eased = Curves.easeInOut.transform(progress);
    model
      ..touches = fingers(travel * eased, 0.6, 1)
      ..scroll = travel * eased
      ..changed();
  });
  await run.animate(const Duration(milliseconds: 200), (progress) {
    model
      ..touches = fingers(travel + 16 * progress, 0.6 * (1 - progress), 1 - progress)
      ..scroll = travel + 30 * Curves.easeOutCubic.transform(progress)
      ..changed();
  });
  model
    ..touches = const []
    ..changed();
  await run.animate(const Duration(milliseconds: 350), (progress) {
    model
      ..scroll = travel + 30 + 18 * Curves.easeOutCubic.transform(progress)
      ..bar = 1 - progress
      ..changed();
  });
}
