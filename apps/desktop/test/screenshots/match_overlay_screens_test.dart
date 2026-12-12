// Renders reference images of the card over the picture while matching the window
// makes, resizes or puts back the screen of the other computer, of the display menu
// at those steps, and of the notices that say why it did not work. Each in the
// languages and brightnesses that tell something. It only runs when KD_SHOT_DIR
// names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_match_transition.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeWindowControls;
import '../features/session/_held_pictures.dart';
import '_shot_support.dart';

const _wide = Size(1100, 720);
const _narrow = Size(420, 640);

class _TakeOverMac extends HeldPictureMac {
  _TakeOverMac() : super(options: const MockOptions.test(remoteVirtualDisplays: true));

  Completer<void>? hold;

  @override
  Future<MatchedDisplay> takeOverMatchWindow(MatchWindowSize size) async {
    await hold?.future;
    return super.takeOverMatchWindow(size);
  }
}

HeldPictureMac _mac({String? failure}) => HeldPictureMac(
  options: MockOptions.test(remoteVirtualDisplays: true, matchWindowFailureCode: failure),
  peerId: '482 113 906',
);

Future<void> _pump(
  WidgetTester tester,
  HeldPictureMac session, {
  required Brightness brightness,
  required Locale locale,
  Size size = _wide,
  double ratio = 2,
}) async {
  shotSize(tester, size);
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size * ratio;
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

/// Turned on, and the other computer has not sent anything from the new screen.
Future<void> _opening(WidgetTester tester, HeldPictureMac s) async {
  s
    ..freeze()
    ..startAnswer = Completer<void>();
  unawaited(SessionMatchWindow.of(s)!.setOn(true));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// A match that is up.
Future<void> _matched(WidgetTester tester, HeldPictureMac s) async {
  await SessionMatchWindow.of(s)!.setOn(true);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  s.release();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pump(const Duration(milliseconds: 500));
}

/// Lets what is going on run out, so that no timer is left behind.
Future<void> _finish(WidgetTester tester, HeldPictureMac s) async {
  s.startAnswer?.complete();
  s.resizeAnswer?.complete();
  s.release();
  await tester.pump(const Duration(seconds: 35));
}

void main() {
  setUpAll(loadShotFonts);

  for (final (name, locale) in const [('en', Locale('en')), ('zh', Locale('zh'))]) {
    for (final brightness in Brightness.values) {
      final look = '$name-${brightness.name}';

      testWidgets('opening, wide ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _opening(tester, s);
        await saveShot(tester, '01-opening-wide-$look');
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('opening, narrow ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale, size: _narrow);
        await _opening(tester, s);
        await saveShot(tester, '02-opening-narrow-$look');
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('opening, slow network ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _opening(tester, s);
        await tester.pump(kMatchSlowAfter + const Duration(milliseconds: 800));
        // The line comes in by growing.
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, '03-opening-slow-$look');
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('canceling ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _opening(tester, s);
        await tester.tap(find.byKey(const ValueKey('match-transition-cancel')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await saveShot(tester, '04-canceling-$look');
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('closing ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _matched(tester, s);
        s.freeze();
        await SessionMatchWindow.of(s)!.setOn(false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await saveShot(tester, '05-closing-$look');
        // The restoring does not end: what can be done, after a while.
        await tester.pump(kMatchStuckAfter + const Duration(milliseconds: 800));
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, '05-closing-stuck-$look');
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('adjusting, taking longer than a moment ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _matched(tester, s);
        s
          ..freeze()
          ..resizeAnswer = Completer<void>();
        tester.view.physicalSize = const Size(860, 720) * 2;
        await tester.pump();
        await tester.pump(kMatchWindowDebounce + kMatchAdjustCardDelay);
        await tester.pump(const Duration(milliseconds: 600));
        await saveShot(tester, '06-adjusting-$look');
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('taking over ($look)', (tester) async {
        final s = _TakeOverMac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        s
          ..freeze()
          ..hold = Completer<void>();
        unawaited(SessionMatchWindow.of(s)!.takeOver());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await saveShot(tester, '07-takeover-$look');
        s.hold!.complete();
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('display menu while opening ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _opening(tester, s);
        await _openDisplayMenu(tester);
        await saveShot(tester, '08-menu-opening-$look');
        await _finish(tester, s);
      }, skip: !canShoot);

      testWidgets('display menu while restoring ($look)', (tester) async {
        final s = _mac();
        addTearDown(s.close);
        await _pump(tester, s, brightness: brightness, locale: locale);
        await _matched(tester, s);
        s.freeze();
        await SessionMatchWindow.of(s)!.setOn(false);
        await tester.pump();
        await _openDisplayMenu(tester);
        await saveShot(tester, '09-menu-closing-$look');
        await _finish(tester, s);
      }, skip: !canShoot);
    }
  }

  // The notices: what happened, which picture is shown now, what can be done.
  for (final (file, failure, name, brightness) in [
    ('session-limit', 'virtual_display_session_limit', 'zh', Brightness.light),
    ('session-limit', 'virtual_display_session_limit', 'en', Brightness.dark),
    ('control-required', 'control_required', 'zh', Brightness.dark),
    ('control-required', 'control_required', 'en', Brightness.light),
    ('creation-failed', 'virtual_display_creation_failed', 'zh', Brightness.light),
    ('timeout', 'timeout', 'zh', Brightness.light),
  ]) {
    final locale = Locale(name);
    testWidgets('notice: $file ($name, ${brightness.name})', (tester) async {
      final s = _mac(failure: failure);
      addTearDown(s.close);
      await _pump(tester, s, brightness: brightness, locale: locale);
      unawaited(SessionMatchWindow.of(s)!.setOn(true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 500));
      await saveShot(tester, '10-notice-$file-$name-${brightness.name}');
      await tester.pump(const Duration(seconds: 35));
    }, skip: !canShoot);
  }

  for (final (name, brightness) in const [('zh', Brightness.light), ('en', Brightness.dark)]) {
    testWidgets('notice: the other computer ended it ($name)', (tester) async {
      final s = _mac();
      addTearDown(s.close);
      await _pump(tester, s, brightness: brightness, locale: Locale(name));
      await _matched(tester, s);
      s.simulateMatchWindowEnd();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 500));
      await saveShot(tester, '10-notice-host-ended-$name-${brightness.name}');
      await tester.pump(const Duration(seconds: 35));
    }, skip: !canShoot);

    testWidgets('notice: taken over by somebody else ($name)', (tester) async {
      final s = _mac();
      addTearDown(s.close);
      final other = s.mockCollaboration.simulateJoin(name == 'zh' ? '小陈的电脑' : 'Alex Chen');
      s.mockCollaboration.simulateHolder(s.mockCollaboration.state.selfId);
      await _pump(tester, s, brightness: brightness, locale: Locale(name));
      await _matched(tester, s);
      s.simulateMatchWindowTakenOver(other);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 500));
      await saveShot(tester, '10-notice-taken-over-$name-${brightness.name}');
      await tester.pump(const Duration(seconds: 35));
    }, skip: !canShoot);
  }
}
