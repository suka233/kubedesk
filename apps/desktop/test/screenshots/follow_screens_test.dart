// Renders reference images of following the operator: the notice when the
// picture goes to another display, the pill that offers to follow again, the
// row of the roster in each of its states, the zoomed-in view catching up with
// the operator's cursor, the confirmation of a restart that asks twice, and the
// wait for an answer to a request for control. It only runs when KD_SHOT_DIR
// names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/collaboration/_collab_harness.dart';
import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

const _window = Size(1100, 720);

const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.light, 'en', 'light-en'),
  (Brightness.dark, 'zh', 'dark-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

const _cast = [
  ('Mia Chen', CollaborationPlatform.windows),
  ('Ben Okafor', CollaborationPlatform.web),
  ('林悦', CollaborationPlatform.macos),
];

CollaborationPoint _at(double x, double y, [int display = 1]) =>
    CollaborationPoint(displayId: display, x: x, y: y);

class _Scene {
  _Scene(this.tester, this.session, this.ids);

  final WidgetTester tester;
  final CollabSession session;
  final List<int> ids;

  MockSessionCollaboration get room => session.mockCollaboration;

  int get me => session.selfId;

  /// Lets [milliseconds] pass in frames of about a sixtieth of a second.
  Future<void> advance(int milliseconds) async {
    await tester.pump();
    await tester.pump();
    for (var passed = 0; passed < milliseconds; passed += 16) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// Lets every notice, card and timer of the scene run out.
  Future<void> finish() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
  }
}

Future<_Scene> _open(
  WidgetTester tester,
  Brightness brightness,
  String language, {
  int people = 2,
  VideoScaleMode scale = VideoScaleMode.fit,
  Size size = _window,
}) async {
  final session = CollabSession();
  final ids = <int>[
    for (final (name, platform) in _cast.take(people))
      session.mockCollaboration.simulateJoin(name, platform: platform),
  ];
  shotSize(tester, size);
  SessionViewState.of(session)
    ..scaleMode = scale
    ..toolbarPinned = true;
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: FakeWindowControls(),
        child: SessionPage(session: session),
      ),
      brightness: brightness,
      locale: Locale(language),
    ),
  );
  addTearDown(session.close);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _Scene(tester, session, ids);
}

Future<void> _openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('collab-button')));
  await tester.pumpAndSettle();
}

Future<void> _chooseDisplay(WidgetTester tester, int id) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('display-item-$id')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    testWidgets('the picture goes to another display ($name)', (tester) async {
      final scene = await _open(tester, brightness, language);
      scene.room
        ..simulateHolder(scene.ids[0])
        ..simulateHolderPosition(_at(0.5, 0.5));
      await scene.advance(100);
      scene.room.simulateHolderPosition(_at(0.5, 0.5, 2));
      // The 400 milliseconds it waits, and the picture coming in.
      await scene.advance(400);
      await scene.advance(700);
      await saveShot(tester, 'follow-switched-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('following is paused, and can be resumed ($name)', (tester) async {
      var scene = await _open(tester, brightness, language);
      scene.room
        ..simulateHolder(scene.ids[0])
        ..simulateHolderPosition(_at(0.5, 0.5, 2));
      await scene.advance(600);
      await _chooseDisplay(tester, 1);
      await scene.advance(600);
      await saveShot(tester, 'follow-paused-$name');
      await scene.finish();

      // Over the notice of a click that went nowhere.
      scene = await _open(tester, brightness, language);
      scene.room
        ..simulateHolder(scene.ids[0])
        ..simulateHolderPosition(_at(0.5, 0.5, 2));
      await scene.advance(600);
      await _chooseDisplay(tester, 1);
      scene.room.simulateBlocked();
      await scene.advance(700);
      await saveShot(tester, 'follow-paused-blocked-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the row of the roster in each state ($name)', (tester) async {
      // Somebody else operates: the picture follows.
      var scene = await _open(tester, brightness, language);
      scene.room
        ..simulateHolder(scene.ids[0])
        ..simulateHolderPosition(_at(0.5, 0.5));
      await scene.advance(100);
      await _openPanel(tester);
      await saveShot(tester, 'follow-row-following-$name');
      await scene.finish();

      // The viewer moved the picture themselves.
      scene = await _open(tester, brightness, language);
      scene.room
        ..simulateHolder(scene.ids[0])
        ..simulateHolderPosition(_at(0.5, 0.5, 2));
      await scene.advance(600);
      await _chooseDisplay(tester, 1);
      await _openPanel(tester);
      await saveShot(tester, 'follow-row-paused-$name');
      await scene.finish();

      // The viewer operates.
      scene = await _open(tester, brightness, language);
      scene.room.simulateHolder(scene.me);
      await scene.advance(100);
      await _openPanel(tester);
      await saveShot(tester, 'follow-row-mine-$name');
      await scene.finish();

      // Switched off.
      scene = await _open(tester, brightness, language);
      scene.room
        ..simulateHolder(scene.ids[0])
        ..simulateHolderPosition(_at(0.5, 0.5));
      await scene.session.sessionCollaboration.setFollowOperator(false);
      await scene.advance(100);
      await _openPanel(tester);
      await saveShot(tester, 'follow-row-off-$name');
      await scene.finish();

      // Nobody operates.
      scene = await _open(tester, brightness, language);
      await scene.advance(100);
      await _openPanel(tester);
      await saveShot(tester, 'follow-row-idle-$name');
      await scene.finish();

      // The person at the computer is using it.
      scene = await _open(tester, brightness, language);
      scene.room
        ..simulateHolderPosition(_at(0.5, 0.5))
        ..simulateLocalActivity(duration: const Duration(seconds: 20));
      await scene.advance(100);
      await _openPanel(tester);
      await saveShot(tester, 'follow-row-local-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the zoomed-in view catches up with the cursor ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, scale: VideoScaleMode.original);
      scene.room
        ..simulateHolder(scene.ids[0])
        ..simulateHolderPosition(_at(0.34, 0.4));
      scene.session.sendMouseMove(653, 432);
      await scene.advance(600);
      // The cursor nears the right edge of what is shown...
      scene.session.sendMouseMove(1070, 432);
      scene.room.simulateHolderPosition(_at(1070 / 1919, 432 / 1079));
      await scene.advance(0);
      await saveShot(tester, 'follow-viewport-edge-$name');
      // ... and the view brings it back towards the middle.
      await scene.advance(1200);
      await saveShot(tester, 'follow-viewport-back-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the number of people changed while confirming ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 3);
      scene.room.simulateHolder(scene.me);
      await scene.advance(100);
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.more_horiz_rounded),
        ),
      );
      await tester.pumpAndSettle();
      final words = language == 'zh'
          ? ('远程电源', '重启', '重启')
          : ('Remote power', 'Restart', 'Restart');
      await tester.tap(find.text(words.$1));
      await tester.pumpAndSettle();
      await tester.tap(find.text(words.$2));
      await tester.pumpAndSettle();
      // Somebody comes while the dialog is up; confirming asks again.
      scene.room.simulateJoin('Noah Fischer', platform: CollaborationPlatform.linux);
      await tester.pump();
      await tester.tap(
        find.descendant(of: find.byType(Dialog), matching: find.text(words.$3)),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'follow-restart-recheck-$name');
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.text(language == 'zh' ? '取消' : 'Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('waiting for an answer, with a way to take the request back ($name)', (
      tester,
    ) async {
      final scene = await _open(tester, brightness, language);
      scene.room.simulateHolder(scene.ids[0], locked: true);
      await scene.advance(100);
      await _openPanel(tester);
      await tester.tap(find.byKey(const ValueKey('collab-request')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'follow-request-waiting-$name');
      await scene.finish();
    }, skip: !canShoot);
  }
}
