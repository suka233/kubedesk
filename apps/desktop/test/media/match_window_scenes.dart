import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import 'match_split_stage.dart';
import 'recorder.dart';
import 'remote_desktop_scenes.dart';
import 'scene_support.dart';
import 'signature_stage.dart';

/// Scenes for the website slot `match-window` and the README clip: the window
/// of the controller on the left, the screens of the controlled Mac on the
/// right, and what the one does to the other.
void registerMatchWindowScenes() {
  mediaScene(
    'match-window',
    stageSpec(
      const Duration(milliseconds: 14000),
      const Duration(milliseconds: 13300),
    ),
    (run) => _matchSplit(run, _longPlan),
  );
  mediaScene(
    'match-window-short',
    stageSpec(
      const Duration(milliseconds: 8000),
      const Duration(milliseconds: 7500),
    ),
    (run) => _matchSplit(run, _shortPlan),
  );
}

/// A new size for the window: the corner is dragged to it.
class _Drag {
  const _Drag(
    this.to, {
    required this.start,
    required this.length,
    this.cornerShot,
    this.hostShot,
    this.backShot,
  });

  /// The size of the picture area, in physical pixels.
  final Size to;

  /// Seconds into the scene at which the pointer starts to drag, and how long
  /// the drag takes.
  final double start;
  final double length;

  /// Seconds at which the camera goes to the corner of the window, to the
  /// screen of the other computer (once the drag has ended) and back to the whole
  /// stage, if it does.
  final double? cornerShot;
  final double? hostShot;
  final double? backShot;
}

/// Seconds into a scene at which each step starts.
class _Plan {
  const _Plan({
    required this.menuShot,
    required this.openMenu,
    required this.switchOn,
    required this.pullBack,
    required this.closeMenu,
    required this.drags,
    required this.caption,
    this.menuZoom = 3.3,
  });

  /// The camera starts toward the display menu; the click on its icon.
  final double menuShot;
  final double openMenu;

  /// The click on the switch, the camera leaving the menu, the menu closing.
  final double switchOn;
  final double pullBack;
  final double closeMenu;
  final double menuZoom;

  final List<_Drag> drags;

  /// The closing line comes in, and the lines before it: the virtual screen is
  /// there, and the corner is being dragged.
  final double caption;
}

const _longPlan = _Plan(
  menuShot: 1.15,
  openMenu: 2.15,
  switchOn: 3.55,
  pullBack: 3.3,
  closeMenu: 3.9,
  drags: [
    _Drag(
      Size(1680, 700),
      start: 6.25,
      length: 0.65,
      cornerShot: 5.3,
      hostShot: 6.9,
      backShot: 8.95,
    ),
    _Drag(Size(1000, 1400), start: 9.85, length: 0.6),
    _Drag(Size(1200, 1200), start: 11.4, length: 0.55),
  ],
  caption: 12.6,
);

const _shortPlan = _Plan(
  menuShot: 0.5,
  openMenu: 1.4,
  switchOn: 2.85,
  pullBack: 2.6,
  closeMenu: 3.2,
  drags: [
    _Drag(Size(1000, 1400), start: 3.8, length: 0.5),
    _Drag(Size(1200, 1200), start: 5.3, length: 0.5),
  ],
  caption: 6.5,
  menuZoom: 3.0,
);

/// The window is wider than the screen of the Mac, so that the picture has bars
/// at both sides until the screen follows the window. Sizes of the picture area
/// are given in physical pixels; the app counts in logical ones, which are 10/7
/// of a physical pixel apart at the recording's pixel ratio.
const _startPhysical = Size(1600, 900);

Size _logical(Size physical) => physical * (1 / kStageRatio);

Finder _toolbarIcon(IconData icon) => find.descendant(
  of: find.byType(SessionToolbar),
  matching: find.byIcon(icon),
);

Future<void> _matchSplit(MediaRecorder run, _Plan plan) async {
  // The screen this window sits on limits how large the matched screen may be.
  const screen = Size(2560, 1600);
  run.tester.view.display.size = screen;
  final client = await startHeldClient(
    run,
    DevicePlatform.windows,
    remoteVirtualDisplays: true,
    // One display at a time: a new display then replaces the picture of the tab.
    multiDisplay: false,
    rasterScale: 2,
  );
  final area = ValueNotifier<Size>(_logical(_startPhysical));
  addTearDown(area.dispose);
  final words = run.locale.languageCode == 'zh' ? SplitWords.zh : SplitWords.en;
  final model = SplitStageModel(area: area, screen: screen);
  addTearDown(model.dispose);
  final windowKey = GlobalKey();
  final shell = await desktopShell(
    client,
    Size(area.value.width, area.value.height + kTabStripHeight),
    platform: 'windows',
  );
  await _mount(
    run,
    SplitStage(
      model: model,
      windowKey: windowKey,
      shell: shell,
      words: words,
    ),
  );

  final mac = await openDemoSession(run, client, DevicePlatform.macos);
  // The screen of the Mac that is 16:10; the window is wider than it.
  await mac.selectDisplay(2);
  SessionViewState.of(mac).toolbarPinned = true;
  model.session = mac;
  final camera = CameraCues(run);
  run.beforeFrame = () {
    mac.debugRenderFrame();
    model.tick(run.elapsed);
    camera.fire();
  };
  await run.tester.pump();

  Rect windowRect() => run.tester.getRect(find.byKey(windowKey));
  // Just outside the corner, where the pointer takes hold of it.
  Offset cornerPoint(Size size) => windowRectFor(size).bottomRight + const Offset(2, 2);

  final displays = _toolbarIcon(Icons.desktop_windows_outlined);
  final matchSwitch = find.byKey(const ValueKey('match-window-switch'));
  const settle = Duration(milliseconds: 260);
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());

  // The camera into the menu, back to the whole stage, into the corner, over to
  // the screen that follows, and back.
  camera.at(plan.menuShot, () {
    final icon = run.tester.getRect(displays);
    final menu = Rect.fromLTWH(icon.left - 12, icon.top - 8, 150, 118);
    run.camera.focusRect(
      () => menu,
      zoom: plan.menuZoom,
      duration: seconds(0.9),
      dim: 0.34,
      vignette: 0.1,
      blur: 1.5,
    );
  });
  camera.at(plan.pullBack, () => run.camera.reset(duration: seconds(0.9)));
  model.say(words.sayBars);
  camera.at(plan.switchOn, () => model.say(words.sayVirtual));
  camera.at(plan.drags.first.start, () => model.say(words.sayDrag));
  camera.at(plan.caption, () => model.say(words.caption, strong: true));
  for (final drag in plan.drags) {
    if (drag.cornerShot case final at?) {
      camera.at(at, () {
        run.camera.focusRect(
          lagging(() {
            final rect = windowRect();
            return Rect.fromLTRB(
              rect.right - 110,
              rect.bottom - 70,
              rect.right + 30,
              rect.bottom + 25,
            );
          }),
          zoom: 2.3,
          duration: seconds(0.85),
          vignette: 0.08,
        );
      });
    }
    if (drag.hostShot case final at?) {
      camera.at(at, () {
        run.camera.focusRect(
          lagging(() => model.hostRect.inflate(30), rate: 0.25),
          zoom: 1.55,
          duration: seconds(0.85),
          dim: 0.22,
          vignette: 0.08,
          blur: 1.2,
        );
      });
    }
    if (drag.backShot case final at?) {
      camera.at(at, () => run.camera.reset(duration: seconds(0.85)));
    }
  }

  // The window is wider than the screen: bars. Open the display menu, and
  // switch the matching on.
  await run.place(const Offset(300, 250));
  await run.until(plan.openMenu - 0.75 - 0.26);
  await run.clickOn(displays, travel: seconds(0.75), settle: settle);
  await run.until(plan.openMenu + 0.9);
  await run.clickOn(
    matchSwitch,
    travel: seconds(
      plan.switchOn - run.elapsed.inMicroseconds / 1000000 - 0.26,
    ),
    settle: settle,
  );

  // The bars go and the other Mac makes a screen of the window's size; the
  // menu closes.
  await run.until(plan.closeMenu);
  await run.tester.sendKeyEvent(LogicalKeyboardKey.escape);

  // The corner of the window is dragged to one shape after the other, and each
  // time the screen follows once the hand rests.
  for (final drag in plan.drags) {
    final from = area.value;
    final to = _logical(drag.to);
    final grip = cornerPoint(from);
    // The pointer comes to the corner as the camera does, or just before it drags.
    final lead = math.max(
      0.5,
      drag.cornerShot == null ? 0.0 : drag.start - drag.cornerShot!,
    );
    await run.until(drag.start - lead);
    await run.moveToPoint(
      grip,
      duration: seconds(drag.start - run.elapsed.inMicroseconds / 1000000),
    );
    await run.until(drag.start);
    await run.animate(seconds(drag.length), (progress) {
      final eased = Curves.easeInOutCubic.transform(progress);
      final size = Size.lerp(from, to, eased)!;
      area.value = size;
      return run.place(cornerPoint(size));
    });
    if (drag.backShot case final at?) await run.until(at);
  }
}

/// Mounts the stage like [mountDesktop], with the font of the recording on the
/// toasts as well.
Future<void> _mount(MediaRecorder run, Widget child) {
  final base = run.dark ? KdTheme.dark() : KdTheme.light();
  final toast = base.snackBarTheme.contentTextStyle ?? const TextStyle(color: Colors.white);
  return run.mount(
    child,
    theme: base.copyWith(
      snackBarTheme: base.snackBarTheme.copyWith(
        contentTextStyle: toast.copyWith(fontFamily: 'Media Demo Sans'),
      ),
    ),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
  );
}
