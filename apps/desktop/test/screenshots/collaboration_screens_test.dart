// Renders reference images of several people in one session: the avatars in the
// toolbar, the roster in every state, the others' pointers, the signals, the
// notices, the menus that wait for whoever operates, and the confirmation that
// says how many people an action disconnects. It only runs when KD_SHOT_DIR
// names a folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/collaboration/_collab_harness.dart';
import '../features/session/_harness.dart' show FakeWindowControls;
import '../features/voice/_voice_fakes.dart';
import '_shot_support.dart';

const _window = Size(1100, 720);

const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.light, 'en', 'light-en'),
  (Brightness.dark, 'zh', 'dark-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

/// People of the shots, in the order they join.
const _cast = [
  ('Mia Chen', CollaborationPlatform.windows),
  ('林悦', CollaborationPlatform.macos),
  ('Ben Okafor', CollaborationPlatform.web),
  ('Ravi Patel', CollaborationPlatform.ios),
  ('Ada Lin', CollaborationPlatform.android),
  ('Noah Fischer', CollaborationPlatform.linux),
  ('Eva Kowalski', CollaborationPlatform.windows),
];

/// The scene of one shot: the session, its clock and the people in it.
class _Scene {
  _Scene(this.tester, this.session, this.clock, this.ids);

  final WidgetTester tester;
  final CollabSession session;
  final TestClock clock;
  final List<int> ids;

  MockSessionCollaboration get room => session.mockCollaboration;

  int get me => session.selfId;

  /// Lets time pass: the clock of the pointers and the frames of the animations.
  Future<void> advance(Duration time) async {
    // What was just made is built first, so that its animation starts now.
    await tester.pump();
    clock.now += time;
    await tester.pump(time);
  }

  /// Draws what happened, with the animations of a moment ago done.
  Future<void> calm() async {
    // An animation that starts while a frame is laid out has its first frame in
    // the next one, so it takes two before it moves.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 450));
  }

  /// Lets every notice, card and pointer of the scene run out, so that the test
  /// ends with nothing pending.
  Future<void> finish() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
  }
}

/// Opens a session whose people are already there when the page opens, so that
/// nobody is announced as having joined.
Future<_Scene> _open(
  WidgetTester tester,
  Brightness brightness,
  String language, {
  int people = 0,
  FakeControlSwitch? controlSwitch,
  void Function(CollabSession session, List<int> ids)? prepare,
}) async {
  final clock = TestClock();
  final session = CollabSession();
  final ids = <int>[
    for (final (name, platform) in _cast.take(people))
      session.mockCollaboration.simulateJoin(name, platform: platform),
  ];
  prepare?.call(session, ids);
  shotSize(tester, _window);
  CollaborationLive.of(session, clock: clock.call);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: FakeWindowControls(),
        child: SessionPage(session: session, controlSwitch: controlSwitch),
      ),
      brightness: brightness,
      locale: Locale(language),
    ),
  );
  addTearDown(session.close);
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _Scene(tester, session, clock, ids);
}

Future<void> _openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('collab-button')));
  await tester.pumpAndSettle();
}

Future<void> _openToolbarMenu(WidgetTester tester, IconData icon) async {
  await tester.tap(find.descendant(of: find.byType(SessionToolbar), matching: find.byIcon(icon)));
  await tester.pumpAndSettle();
}

CollaborationPoint _at(double x, double y, [int display = 1]) =>
    CollaborationPoint(displayId: display, x: x, y: y);

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    testWidgets('avatars in the toolbar ($name)', (tester) async {
      var scene = await _open(tester, brightness, language, people: 1);
      scene.room.simulateHolder(scene.ids[0]);
      await scene.calm();
      await saveShot(tester, 'toolbar-2-people-$name');
      await scene.finish();

      scene = await _open(tester, brightness, language, people: 7);
      scene.room.simulateHolder(scene.ids[5]);
      await scene.calm();
      await saveShot(tester, 'toolbar-8-people-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the roster in every state ($name)', (tester) async {
      // Somebody else is operating.
      var scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.ids[0]);
      await scene.calm();
      await _openPanel(tester);
      await saveShot(tester, 'panel-other-operating-$name');
      await scene.finish();

      // This viewer is operating.
      scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.me);
      await scene.calm();
      await _openPanel(tester);
      await saveShot(tester, 'panel-i-operate-$name');
      await scene.finish();

      // This viewer locked control and two people ask for it.
      scene = await _open(tester, brightness, language, people: 3);
      scene.room.simulateHolder(scene.me, locked: true);
      scene.room.simulateControlRequest(scene.ids[1]);
      scene.room.simulateControlRequest(scene.ids[2]);
      await scene.calm();
      await _openPanel(tester);
      await saveShot(tester, 'panel-i-locked-$name');
      await scene.finish();

      // Somebody else locked control.
      scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.ids[0], locked: true);
      await scene.calm();
      await _openPanel(tester);
      await saveShot(tester, 'panel-locked-$name');

      // This viewer asked and waits.
      await tester.tap(find.byKey(const ValueKey('collab-request')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'panel-requested-$name');
      await scene.finish();

      // The person at the computer is using it.
      scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.ids[0]);
      scene.room.simulateLocalActivity(duration: const Duration(seconds: 20));
      await scene.calm();
      await _openPanel(tester);
      await saveShot(tester, 'panel-local-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('pointers, ripples and the cursor tag ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 3);
      // Sam looks on; Mia has the mouse and the real cursor is where she left it.
      scene.room.simulateHolder(scene.ids[0]);
      scene.session.sendMouseMove(1010, 640);
      await scene.calm();
      scene.room.simulatePointer(scene.ids[1], _at(0.2, 0.28));
      scene.room.simulatePointer(scene.ids[2], _at(0.62, 0.52));
      // And somebody is looking at the other display.
      scene.room.simulatePointer(scene.ids[0], _at(0.5, 0.5, 2));
      await scene.advance(const Duration(milliseconds: 40));
      await scene.advance(const Duration(milliseconds: 40));
      await scene.advance(const Duration(milliseconds: 40));
      await saveShot(tester, 'pointers-$name');

      // Signals: the middle of the two rings.
      scene.room.simulateSignal(scene.ids[1], _at(0.2, 0.28));
      scene.room.simulateSignal(scene.ids[2], _at(0.62, 0.52));
      await scene.advance(const Duration(milliseconds: 40));
      await scene.advance(const Duration(milliseconds: 260));
      await saveShot(tester, 'ripple-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('a click that went nowhere ($name)', (tester) async {
      var scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.ids[0]);
      await scene.calm();
      scene.room.simulateSignal(scene.me, _at(0.45, 0.45));
      scene.room.simulateBlocked();
      await scene.advance(const Duration(milliseconds: 40));
      await scene.advance(const Duration(milliseconds: 300));
      await saveShot(tester, 'blocked-busy-$name');
      await scene.finish();

      scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.ids[0], locked: true);
      await scene.calm();
      scene.room.simulateSignal(scene.me, _at(0.45, 0.45));
      scene.room.simulateBlocked();
      await scene.advance(const Duration(milliseconds: 40));
      await scene.advance(const Duration(milliseconds: 300));
      await saveShot(tester, 'blocked-locked-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('a request for control and the notices ($name)', (tester) async {
      var scene = await _open(tester, brightness, language, people: 3);
      scene.room.simulateHolder(scene.me, locked: true);
      scene.room.simulateControlRequest(scene.ids[1]);
      // The card slides in; a shot is taken once it is all there.
      await scene.advance(const Duration(milliseconds: 100));
      await scene.calm();
      await saveShot(tester, 'request-card-$name');
      await scene.finish();

      // Two people come, one goes, something is done to the computer.
      scene = await _open(tester, brightness, language, people: 3);
      scene.room.simulateHolder(scene.ids[0]);
      await scene.calm();
      scene.room.simulateJoin('Ada Lin', platform: CollaborationPlatform.android);
      scene.room.simulateJoin('Noah Fischer', platform: CollaborationPlatform.linux);
      await scene.advance(const Duration(milliseconds: 800));
      scene.room.simulateSharedAction(scene.ids[0], CollaborationSharedAction.matchWindow);
      await scene.advance(const Duration(milliseconds: 100));
      scene.room.simulateLeave(scene.ids[2]);
      await scene.advance(const Duration(milliseconds: 1100));
      await scene.advance(const Duration(milliseconds: 300));
      await saveShot(tester, 'toasts-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the menus that wait for whoever operates ($name)', (tester) async {
      final scene = await _open(
        tester,
        brightness,
        language,
        people: 2,
        controlSwitch: FakeControlSwitch(),
      );
      scene.room.simulateHolder(scene.ids[0]);
      await scene.calm();
      await _openToolbarMenu(tester, Icons.desktop_windows_outlined);
      final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await hover.addPointer(location: Offset.zero);
      await hover.moveTo(tester.getCenter(find.byKey(const ValueKey('match-window-switch'))));
      await tester.pump(const Duration(seconds: 1));
      await saveShot(tester, 'menu-display-restricted-$name');
      await hover.removePointer();
      await tester.tapAt(const Offset(40, 700));
      await tester.pumpAndSettle();

      await _openToolbarMenu(tester, Icons.more_horiz_rounded);
      final power = find.byKey(const ValueKey('power-menu-restricted'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(power));
      await tester.pump(const Duration(seconds: 1));
      await saveShot(tester, 'menu-more-restricted-$name');
      await mouse.removePointer();
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the confirmation says how many people it disconnects ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 3);
      scene.room.simulateHolder(scene.me);
      await scene.calm();
      await _openToolbarMenu(tester, Icons.more_horiz_rounded);
      final words = language == 'zh' ? ('远程电源', '重启') : ('Remote power', 'Restart');
      await tester.tap(find.text(words.$1));
      await tester.pumpAndSettle();
      await tester.tap(find.text(words.$2));
      await tester.pumpAndSettle();
      await saveShot(tester, 'power-confirm-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('taking over from others ($name)', (tester) async {
      Future<_Scene> open({required bool allowed, int people = 2}) => _open(
        tester,
        brightness,
        language,
        people: people,
        prepare: (session, ids) {
          final room = session.mockCollaboration..simulateDisconnectPermission(allowed);
          if (allowed) {
            room.simulateUse(ids[0], remoteApps: ['Notes', 'Mail'], matchingWindow: true);
          }
          session.simulateMatchWindowOccupancy(ids[0]);
        },
      );

      var scene = await open(allowed: true);
      await scene.calm();
      await saveShot(tester, 'in-use-$name');
      scene.room.simulateHolder(scene.ids[0], locked: true);
      await scene.calm();
      await _openPanel(tester);
      await saveShot(tester, 'panel-disconnect-$name');
      await tester.tap(find.byKey(ValueKey('collab-disconnect-${scene.ids[1]}')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'disconnect-confirm-$name');
      await scene.finish();

      scene = await open(allowed: false, people: 1);
      await scene.calm();
      await saveShot(tester, 'in-use-not-allowed-$name');
      await scene.finish();

      scene = await _open(tester, brightness, language, people: 2);
      scene.room
        ..simulateDisconnectPermission(true)
        ..simulateHolder(scene.ids[0], locked: true);
      await scene.calm();
      scene.room.simulateBlocked();
      await scene.calm();
      await saveShot(tester, 'blocked-take-over-$name');
      scene.session.simulateParticipantDisconnect('Mia Chen');
      await scene.calm();
      await saveShot(tester, 'ended-by-participant-$name');
      await scene.finish();
    }, skip: !canShoot);
  }
}
