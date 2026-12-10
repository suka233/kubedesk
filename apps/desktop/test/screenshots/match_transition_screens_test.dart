// Renders reference images of what the controller shows while the other computer
// catches up with the matching of the window: the picture from before with the
// notice, and the picture stretched over the window when the window changes
// shape, before and after the new one arrives, and the shape it falls back to
// when it does not. Each in both languages and both brightnesses. It only runs
// when KD_SHOT_DIR names a folder to write them to, and needs a system font with
// Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeWindowControls;
import '../features/session/_held_pictures.dart';
import '_shot_support.dart';

/// The window the other computer is matched to, before and after it is made
/// narrower.
const _wide = Size(1100, 720);
const _narrow = Size(860, 720);

HeldPictureMac _mac() => HeldPictureMac(
  options: const MockOptions.test(remoteVirtualDisplays: true),
  peerId: '482 113 906',
);

Future<void> _pump(
  WidgetTester tester,
  HeldPictureMac session, {
  required Brightness brightness,
  required Locale locale,
}) async {
  shotSize(tester, _wide);
  // The screen this window is on.
  tester.view.display.size = const Size(3024, 1964);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: FakeWindowControls(),
        child: SessionPage(session: session),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump();
}

void _resizeWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size * tester.view.devicePixelRatio;
}

/// A match that is up, with a picture of the size of the window.
Future<void> _matched(WidgetTester tester, HeldPictureMac s) async {
  await SessionMatchWindow.of(s)!.setOn(true);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  s.release();
  await tester.pump();
  await tester.pump();
}

void main() {
  setUpAll(loadShotFonts);

  for (final (name, locale) in const [('en', Locale('en')), ('zh', Locale('zh'))]) {
    for (final brightness in Brightness.values) {
      final look = '$name-${brightness.name}';

      testWidgets('opening: the picture from before, and the notice ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        s
          ..freeze()
          ..startAnswer = Completer<void>();
        unawaited(SessionMatchWindow.of(s)!.setOn(true));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'match-opening-$look');
        s.startAnswer!.complete();
        s.release();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'match-opening-done-$look');
      }, skip: !canShoot);

      testWidgets('window changes shape: before, waiting, arrived ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _matched(tester, s);
        await saveShot(tester, 'match-stretch-1-before-$look');

        // The window is narrower; the picture the other computer sends is not yet.
        s.freeze();
        _resizeWindow(tester, _narrow);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await saveShot(tester, 'match-stretch-2-waiting-$look');

        s.release();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'match-stretch-3-arrived-$look');
      }, skip: !canShoot);

      testWidgets('window changes shape: the other computer does not answer ($look)', (
        tester,
      ) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _matched(tester, s);
        s
          ..freeze()
          ..resizeAnswer = Completer<void>();
        _resizeWindow(tester, _narrow);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await saveShot(tester, 'match-stretch-4-waiting-unanswered-$look');
        await tester.pump(const Duration(milliseconds: 3000));
        await saveShot(tester, 'match-stretch-5-after-3s-$look');
        s.resizeAnswer!.complete();
        await tester.pump();
      }, skip: !canShoot);
    }
  }
}
