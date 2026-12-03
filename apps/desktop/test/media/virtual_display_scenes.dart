import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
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

/// Scenes for the website slot `macos-virtual-display`.
void registerVirtualDisplayScenes() {
  mediaScene(
    'macos-virtual-display',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 8 / 7,
      fps: 15,
      duration: Duration(milliseconds: 12500),
      posterAt: Duration(milliseconds: 7300),
    ),
    _virtualDisplay,
  );
}

/// The soft wallpaper behind the application window, and the window itself,
/// whose size the script changes like somebody dragging its corner.
class _Desk extends StatelessWidget {
  const _Desk({required this.size, required this.child});

  static const origin = Offset(36, 22);

  final ValueListenable<Size> size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const CustomPaint(painter: _WallpaperPainter()),
        ValueListenableBuilder<Size>(
          valueListenable: size,
          builder: (context, window, _) => Positioned(
            left: origin.dx,
            top: origin.dy,
            width: window.width,
            height: window.height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [
                  BoxShadow(color: Color(0x55101828), blurRadius: 40, offset: Offset(0, 18)),
                  BoxShadow(color: Color(0x22101828), blurRadius: 4),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(size: window),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _WallpaperPainter extends CustomPainter {
  const _WallpaperPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          const [Color(0xFFCFD8F7), Color(0xFFE9CDEB), Color(0xFFFAE0CB)],
          const [0, 0.55, 1],
        ),
    );
    void orb(double x, double y, double r, Color color) => canvas.drawCircle(
      Offset(size.width * x, size.height * y),
      size.height * r,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.height * r * 0.35),
    );
    orb(0.85, 0.15, 0.4, const Color(0x66FFFFFF));
    orb(0.1, 0.95, 0.35, const Color(0x55A7B6F2));
  }

  @override
  bool shouldRepaint(_WallpaperPainter oldDelegate) => false;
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

Finder _toolbarIcon(IconData icon) =>
    find.descendant(of: find.byType(SessionToolbar), matching: find.byIcon(icon));

Future<void> _virtualDisplay(MediaRecorder run) async {
  // The Mac's screen is what the window is matched to; the screen this window
  // sits on limits how large the matched screen may be.
  run.tester.view.display.size = const Size(2560, 1600);
  final client = await startHeldClient(
    run,
    DevicePlatform.windows,
    remoteVirtualDisplays: true,
    // One display at a time: a new display then replaces the picture of the tab.
    multiDisplay: false,
  );
  final window = ValueNotifier<Size>(const Size(1048, 656));
  addTearDown(window.dispose);
  final shell = await desktopShell(client, kLaptopWindow, platform: 'windows');
  await _mount(run, _Desk(size: window, child: shell));

  final mac = await openDemoSession(run, client, DevicePlatform.macos);
  SessionViewState.of(mac).toolbarPinned = true;
  run.beforeFrame = mac.debugRenderFrame;
  await run.tester.pump();
  await run.wait(const Duration(milliseconds: 500));

  const quick = Duration(milliseconds: 400);
  const settle = Duration(milliseconds: 110);
  const opens = Duration(milliseconds: 170);
  final displays = _toolbarIcon(Icons.desktop_windows_outlined);

  // A new virtual display from the display menu.
  await run.place(const Offset(560, 330));
  await run.clickOn(displays, travel: const Duration(milliseconds: 550), settle: settle);
  await run.wait(opens);
  await run.moveTo(find.byKey(const ValueKey('display-add-virtual')), duration: quick);
  await run.wait(const Duration(milliseconds: 500));
  await run.clickOn(
    find.byKey(const ValueKey('display-add-virtual-1920x1080')),
    travel: const Duration(milliseconds: 300),
    settle: settle,
  );
  await run.wait(const Duration(milliseconds: 700));

  // Back to the Mac's own screen, and the window matched.
  await run.clickOn(displays, travel: quick, settle: settle);
  await run.wait(opens);
  await run.clickOn(find.byKey(const ValueKey('display-item-1')), travel: quick, settle: settle);
  await run.wait(const Duration(milliseconds: 200));
  await run.clickOn(displays, travel: quick, settle: settle);
  await run.wait(opens);
  await run.clickOn(
    find.byKey(const ValueKey('match-window-switch')),
    travel: quick,
    settle: settle,
  );
  await run.wait(const Duration(milliseconds: 800));
  await run.tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await run.wait(const Duration(milliseconds: 150));

  // Drag the corner of the window: the Mac's screen follows its size.
  var corner = _Desk.origin + Offset(window.value.width - 5, window.value.height - 5);
  Future<void> drag(Offset to, {bool approach = false}) async {
    final from = corner;
    final start = window.value;
    const frames = 12;
    if (approach) {
      await run.moveToPoint(from, duration: quick);
      await run.wait(const Duration(milliseconds: 80));
    }
    for (var i = 1; i <= frames; i++) {
      final e = Curves.easeInOut.transform(i / frames);
      window.value = Size(
        start.width + (to.dx - from.dx) * e,
        start.height + (to.dy - from.dy) * e,
      );
      await run.moveToPoint(
        Offset.lerp(from, to, e)!,
        duration: const Duration(microseconds: 66666),
        bend: 0,
      );
    }
    corner = to;
  }

  await drag(const Offset(790, 507), approach: true);
  await run.wait(const Duration(milliseconds: 800));
  await drag(const Offset(1076, 672));
  await run.wait(const Duration(milliseconds: 1000));
}
