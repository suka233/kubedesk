import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import 'recorder.dart';
import 'remote_desktop_scenes.dart';
import 'scene_support.dart';
import 'signature_stage.dart';

/// Scenes for the website slot `match-window` and the README clip.
void registerMatchWindowScenes() {
  mediaScene(
    'match-window',
    stageSpec(const Duration(milliseconds: 12700), const Duration(milliseconds: 12100)),
    (run) => _matchWindow(run, _longBeats),
  );
  mediaScene(
    'match-window-short',
    stageSpec(const Duration(milliseconds: 7900), const Duration(milliseconds: 7300)),
    (run) => _matchWindow(run, _shortBeats),
  );
}

/// Seconds into a scene at which each step starts.
class _Beats {
  const _Beats({
    required this.openMenu,
    required this.switchOn,
    required this.closeMenu,
    required this.corner,
    required this.drag,
    required this.pullOut,
    this.wide,
    this.cornerZoom = 2.2,
    this.follow,
    this.dragLength = 0.95,
  });

  /// The click on the display icon.
  final double openMenu;

  /// The click on the switch.
  final double switchOn;

  /// The menu closes and the camera leaves it.
  final double closeMenu;

  /// Where the camera shows the whole stage before it goes to the corner, if
  /// it does; the move to the corner starts at [corner] either way.
  final double? wide;
  final double corner;
  final double cornerZoom;

  /// Where the camera steps back a little to follow the dragged corner, if it
  /// stays at [cornerZoom] until then.
  final double? follow;

  /// The pointer starts to drag the corner.
  final double drag;
  final double dragLength;

  /// The camera leaves the corner.
  final double pullOut;
}

const _longBeats = _Beats(
  openMenu: 1.35,
  switchOn: 3.0,
  closeMenu: 4.0,
  wide: 4.0,
  corner: 5.35,
  follow: 7.5,
  drag: 7.65,
  pullOut: 10.55,
);

const _shortBeats = _Beats(
  openMenu: 0.9,
  switchOn: 2.35,
  closeMenu: 3.3,
  corner: 3.3,
  cornerZoom: 1.8,
  drag: 4.4,
  dragLength: 0.8,
  pullOut: 6.2,
);

/// The window is wider than the controlled screen, so that the picture has
/// bars at both sides until the screen follows the window. The picture area
/// (the window below its 40 pixel tab strip) is twice as wide as it is high,
/// at both sizes, so that the picture grows evenly while the corner is dragged.
/// Each side of the area is a multiple of 1.4 logical pixels, which is an even
/// number of pixels at the recording's scale, so that the screen of the other
/// computer fills the window to its last pixel.
const _startSize = Size(840, 460);
const _endSize = Size(1008, 544);
const _stageOrigin = Offset(56, 70);

Finder _toolbarIcon(IconData icon) =>
    find.descendant(of: find.byType(SessionToolbar), matching: find.byIcon(icon));

/// A window the script resizes like somebody who drags its corner, on the
/// brand stage.
Future<void> _matchWindow(MediaRecorder run, _Beats beats) async {
  // The screen this window sits on limits how large the matched screen may be.
  run.tester.view.display.size = const Size(2560, 1600);
  final client = await startHeldClient(
    run,
    DevicePlatform.windows,
    remoteVirtualDisplays: true,
    // One display at a time: a new display then replaces the picture of the tab.
    multiDisplay: false,
    rasterScale: 3,
  );
  final window = ValueNotifier<Size>(_startSize);
  addTearDown(window.dispose);
  final windowKey = GlobalKey();
  final shell = await desktopShell(client, _startSize, platform: 'windows');
  await _mount(
    run,
    SignatureStage(window: window, windowKey: windowKey, origin: _stageOrigin, child: shell),
  );

  final mac = await openDemoSession(run, client, DevicePlatform.macos);
  SessionViewState.of(mac).toolbarPinned = true;
  final camera = CameraCues(run);
  run.beforeFrame = () {
    mac.debugRenderFrame();
    camera.fire();
  };
  await run.tester.pump();

  Rect windowRect() => run.tester.getRect(find.byKey(windowKey));
  // Just outside the corner, where the pointer takes hold of it.
  Offset cornerPoint(Size size) => _stageOrigin + size.bottomRight(Offset.zero) + const Offset(2, 2);

  final displays = _toolbarIcon(Icons.desktop_windows_outlined);
  final matchSwitch = find.byKey(const ValueKey('match-window-switch'));
  const settle = Duration(milliseconds: 260);
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());

  // The camera: into the menu, out to the whole stage, into the corner, out.
  camera.at(beats.openMenu + 0.2, () {
    final menu = run.tester.getRect(displays).expandToInclude(
      run.tester.getRect(find.byKey(const ValueKey('match-window-hidpi'))),
    );
    // The row of the matched screen is wider than the rows the menu has now.
    final area = Rect.fromLTRB(
      menu.left - 18,
      menu.top - 18,
      menu.right + (run.locale.languageCode == 'zh' ? 70 : 170),
      menu.bottom + 40,
    );
    run.camera.focusRect(
      () => area,
      zoom: math.min(2.05, kStageSize.width * 0.94 / area.width),
      duration: seconds(0.9),
      dim: 0.34,
      vignette: 0.1,
      blur: 1.5,
    );
  });
  if (beats.wide case final wide?) {
    camera.at(wide, () => run.camera.reset(duration: seconds(0.9)));
  }
  camera.at(beats.corner, () {
    run.camera.focusRect(
      () {
        final rect = windowRect();
        return Rect.fromLTRB(rect.right - 300, rect.bottom - 190, rect.right + 40, rect.bottom + 30);
      },
      zoom: beats.cornerZoom,
      duration: seconds(0.9),
      vignette: 0.08,
    );
  });
  if (beats.follow case final follow?) {
    camera.at(follow, () {
      run.camera.focusRect(
        () {
          final rect = windowRect();
          return Rect.fromLTRB(rect.right - 380, rect.bottom - 240, rect.right + 40, rect.bottom + 30);
        },
        zoom: 1.65,
        duration: seconds(0.8),
        vignette: 0.08,
      );
    });
  }
  camera.at(beats.pullOut, () => run.camera.reset(duration: seconds(0.95)));

  // The picture of the other screen has bars above and below. Open the display
  // menu, and switch the matching on.
  await run.place(const Offset(540, 330));
  await run.until(beats.openMenu - 0.75 - 0.26);
  await run.clickOn(displays, travel: seconds(0.75), settle: settle);
  await run.until(beats.openMenu + 1.0);
  await run.clickOn(
    matchSwitch,
    travel: seconds(beats.switchOn - run.elapsed.inMicroseconds / 1000000 - 0.26),
    settle: settle,
  );

  // The bars go; the menu says how large the other screen now is.
  await run.until(beats.closeMenu);
  await run.tester.sendKeyEvent(LogicalKeyboardKey.escape);

  // The pointer takes hold of the corner as the camera arrives.
  await run.until(beats.corner);
  await run.moveToPoint(cornerPoint(window.value), duration: seconds(0.9));

  // Drag the corner; the screen follows once the window stops.
  await run.until(beats.drag);
  await run.animate(seconds(beats.dragLength), (progress) {
    final eased = Curves.easeInOutCubic.transform(progress);
    final size = Size.lerp(_startSize, _endSize, eased)!;
    window.value = size;
    return run.place(cornerPoint(size));
  });
  await run.until(beats.pullOut + 1.0);
}

/// Mounts the shell like [mountDesktop], with the font of the recording on the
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
