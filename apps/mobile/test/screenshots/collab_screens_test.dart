// Renders reference images of working with other people on the same computer: the bar with the
// avatars, the list of people in each state, other people's pointers, an indication, a click that
// was held back, a request for control, the arrival of somebody, the power entries while several
// people are connected, and the phone's own list of controllers. It only runs when KD_SHOT_DIR
// names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/collab/collab_pill.dart';
import 'package:kubedesk_mobile/features/host/host_entry_page.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../support/collab_room.dart';
import '_shot_support.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// Lets what just happened be built and run [millis]: an animation starts its clock at the second
/// frame after the change.
Future<void> later(WidgetTester tester, int millis) async {
  await tester.pump();
  await tester.pump(ms(16));
  await tester.pump(ms(millis));
}

const _looks = [
  ('light-zh', LanguageSetting.zh, ThemeSetting.light),
  ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ('light-en', LanguageSetting.en, ThemeSetting.light),
  ('dark-zh', LanguageSetting.zh, ThemeSetting.dark),
];

void main() {
  setUpAll(loadShotFonts);
  setUp(skipSessionCoach);

  /// Opens a session page on [size] with the room [prepare] sets up.
  Future<(CollabTestSession, HandClock)> open(
    WidgetTester tester, {
    required LanguageSetting language,
    required ThemeSetting theme,
    Size size = const Size(390, 844),
    int others = 2,
    bool canInput = true,
    void Function(CollabTestSession session, Map<String, int> ids)? prepare,
    TouchMode mode = TouchMode.touchpad,
  }) async {
    final clock = HandClock();
    useHandClock(clock);
    final prefs = MobilePrefs();
    await prefs.setTouchMode(mode);
    final session = CollabTestSession(canInput: canInput);
    final ids = fillRoom(session, others: others);
    prepare?.call(session, ids);
    await startShot(
      tester,
      (_) => SessionPage(session: session),
      account: null,
      language: language,
      theme: theme,
      size: size,
    );
    return (session, clock);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(ms(1500));
  }

  RemoteSurface surface(WidgetTester tester) =>
      tester.widget<RemoteSurface>(find.byType(RemoteSurface));

  for (final (look, language, theme) in _looks) {
    final main = look == 'light-zh' || look == 'dark-en';

    testWidgets('bar, two people, someone else operates $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        others: 1,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      await tester.pump(ms(50));
      await saveShot(tester, 'bar-two-$look');
      expect(session.meId, isNonZero);
      await close(tester);
    }, skip: !canShoot);

    // Taking the computer over from others -----------------------------------

    void inUse(CollabTestSession s, Map<String, int> ids) {
      s.room.simulateDisconnectPermission(true);
      s.room.simulateUse(ids['Mira']!, remoteApps: ['Notes', 'Mail'], matchingWindow: true);
    }

    testWidgets('others use the computer on connecting $look', (tester) async {
      await open(tester, language: language, theme: theme, prepare: inUse);
      await later(tester, 400);
      await saveShot(tester, 'in-use-$look');
      await close(tester);
    }, skip: !canShoot);

    if (!main) continue;

    testWidgets('others use the computer, two people, landscape $look', (tester) async {
      await open(
        tester,
        language: language,
        theme: theme,
        size: const Size(844, 390),
        prepare: (s, ids) {
          inUse(s, ids);
          s.room.simulateUse(ids['Jun']!, remoteApps: ['Browser']);
        },
      );
      await later(tester, 400);
      await saveShot(tester, 'in-use-landscape-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('others use the computer, not allowed to end it $look', (tester) async {
      await open(
        tester,
        language: language,
        theme: theme,
        others: 1,
        prepare: (s, ids) {
          s.room.simulateDisconnectPermission(false);
          s.simulateMatchWindowOccupancy(ids['Mira']);
        },
      );
      await later(tester, 400);
      await saveShot(tester, 'in-use-not-allowed-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('a click held back, may take over $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) {
          s.room.simulateDisconnectPermission(true);
          s.room.simulateHolder(ids['Mira'], locked: true);
        },
      );
      session.room.simulateBlocked();
      await later(tester, 400);
      await saveShot(tester, 'blocked-take-over-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('list, may disconnect others $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) {
          inUse(s, ids);
          s.room.simulateHolder(ids['Mira'], locked: true);
        },
      );
      await tester.tap(find.byType(CollabPill));
      await later(tester, 500);
      await saveShot(tester, 'panel-disconnect-$look');
      final mira = session.room.state.participants.firstWhere((p) => p.displayName == 'Mira');
      await tester.tap(find.byKey(ValueKey('collab-disconnect-${mira.id}')));
      await later(tester, 500);
      await saveShot(tester, 'panel-disconnect-confirm-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('disconnected by another controller $look', (tester) async {
      final (session, _) = await open(tester, language: language, theme: theme);
      session.simulateParticipantDisconnect('Mira');
      await later(tester, 500);
      await saveShot(tester, 'ended-by-participant-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('bar, eight people $look', (tester) async {
      await open(
        tester,
        language: language,
        theme: theme,
        others: 7,
        prepare: (s, ids) => s.room.simulateHolder(ids['Jun']),
      );
      await tester.pump(ms(50));
      await saveShot(tester, 'bar-eight-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('bar, I operate $look', (tester) async {
      await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(s.meId),
      );
      await tester.pump(ms(50));
      await saveShot(tester, 'bar-mine-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('bar, locked $look', (tester) async {
      await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      await tester.pump(ms(50));
      await saveShot(tester, 'bar-locked-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('bar, the person at the computer $look', (tester) async {
      final (session, _) = await open(tester, language: language, theme: theme);
      session.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await later(tester, 300);
      await saveShot(tester, 'bar-local-$look');
      await close(tester);
      session.room.dispose();
    }, skip: !canShoot);

    // The list in each state --------------------------------------------------

    Future<void> panel(
      WidgetTester tester,
      String name, {
      required void Function(CollabTestSession s, Map<String, int> ids) prepare,
      void Function(CollabTestSession s, Map<String, int> ids)? after,
      bool canInput = true,
      Size size = const Size(390, 844),
    }) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: prepare,
        canInput: canInput,
        size: size,
      );
      await tester.tap(find.byType(CollabPill));
      // Not settled: the wait for an answer has a spinner that never stops.
      await tester.pump(ms(100));
      await tester.pump(ms(500));
      after?.call(session, {});
      await tester.pump(ms(100));
      await saveShot(tester, 'panel-$name-$look');
      await close(tester);
    }

    testWidgets('list, I operate $look', (tester) async {
      await panel(tester, 'mine', prepare: (s, ids) => s.room.simulateHolder(s.meId));
    }, skip: !canShoot);

    testWidgets('list, I operate and locked $look', (tester) async {
      await panel(
        tester,
        'mine-locked',
        prepare: (s, ids) => s.room.simulateHolder(s.meId, locked: true),
      );
    }, skip: !canShoot);

    testWidgets('list, somebody else operates $look', (tester) async {
      await panel(tester, 'other', prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
    }, skip: !canShoot);

    testWidgets('list, locked $look', (tester) async {
      await panel(
        tester,
        'locked',
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
    }, skip: !canShoot);

    testWidgets('list, asked for control $look', (tester) async {
      await panel(
        tester,
        'requested',
        prepare: (s, ids) {
          s.room.simulateHolder(ids['Mira'], locked: true);
          s.room.simulateControlRequest(s.meId);
        },
      );
    }, skip: !canShoot);

    testWidgets('list, somebody asks me $look', (tester) async {
      await panel(
        tester,
        'asked',
        prepare: (s, ids) {
          s.room.simulateHolder(s.meId, locked: true);
          s.room.simulateControlRequest(ids['Jun']!);
        },
      );
    }, skip: !canShoot);

    testWidgets('list, the person at the computer operates $look', (tester) async {
      final (session, _) = await open(tester, language: language, theme: theme);
      session.room.simulateHolder(session.meId);
      session.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await tester.pump(ms(100));
      await tester.tap(find.byType(CollabPill));
      await tester.pumpAndSettle();
      await saveShot(tester, 'panel-local-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('list, nobody operates $look', (tester) async {
      await panel(tester, 'idle', prepare: (s, ids) {});
    }, skip: !canShoot);

    testWidgets('list, view only $look', (tester) async {
      await panel(
        tester,
        'viewonly',
        canInput: false,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
    }, skip: !canShoot);

    testWidgets('list, eight people $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        others: 7,
        prepare: (s, ids) => s.room.simulateJoin(
          'Build bot',
          platform: CollaborationPlatform.cli,
          kind: CollaborationParticipantKind.agent,
        ),
      );
      session.room.simulateHolder(session.meId);
      await tester.pump(ms(50));
      await tester.tap(find.byType(CollabPill));
      await tester.pumpAndSettle();
      await saveShot(tester, 'panel-eight-$look');
      await close(tester);
    }, skip: !canShoot);

    // On the picture ----------------------------------------------------------

    testWidgets('pointers of others $look', (tester) async {
      final (session, clock) = await open(
        tester,
        language: language,
        theme: theme,
        others: 3,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      final display = session.currentDisplays.first.id;
      // The real cursor is where the one who operates has it.
      session.sendMouseMove(1480, 330);
      await tester.pump(ms(50));
      session.room.simulatePointer(
        session.room.state.participants.firstWhere((p) => p.displayName == 'Jun').id,
        CollaborationPoint(displayId: display, x: 0.34, y: 0.5),
      );
      session.room.simulatePointer(
        session.room.state.participants.firstWhere((p) => p.displayName == 'Dev laptop').id,
        CollaborationPoint(displayId: display, x: 0.58, y: 0.72),
      );
      for (var i = 0; i < 6; i++) {
        clock.advance(ms(16));
        await tester.pump(ms(16));
      }
      // This phone's own pointer, drawn in its colour, and a finger on the screen.
      surface(tester).engine.resetCursor(const Offset(520, 740));
      final finger = await tester.startGesture(const Offset(120, 1000));
      await finger.moveBy(const Offset(14, 0));
      await tester.pump(ms(50));
      await saveShot(tester, 'pointers-$look');
      await finger.up();
      await close(tester);
    }, skip: !canShoot);

    testWidgets('indication mid-way $look', (tester) async {
      final (session, clock) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      final display = session.currentDisplays.first.id;
      session.room.simulateSignal(
        session.meId,
        CollaborationPoint(displayId: display, x: 0.46, y: 0.52),
      );
      await tester.pump(ms(16));
      clock.advance(ms(300));
      await tester.pump(ms(16));
      await saveShot(tester, 'signal-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('a click held back $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      session.room.simulateBlocked();
      await later(tester, 400);
      await saveShot(tester, 'blocked-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('a click held back, locked $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      session.room.simulateBlocked();
      await later(tester, 400);
      await saveShot(tester, 'blocked-locked-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('request for control $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(s.meId, locked: true),
      );
      session.room.simulateControlRequest(
        session.room.state.participants.firstWhere((p) => p.displayName == 'Jun').id,
      );
      await later(tester, 400);
      await saveShot(tester, 'request-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('somebody arrives $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        others: 1,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      session.room.simulateJoin('Ana', platform: CollaborationPlatform.web);
      session.room.simulateJoin('Kit', platform: CollaborationPlatform.ios);
      await later(tester, 900);
      await saveShot(tester, 'joined-$look');
      await close(tester);
    }, skip: !canShoot);

    Future<void> options(WidgetTester tester) async {
      await tester.tap(find.byTooltip(language == LanguageSetting.zh ? '更多' : 'More'));
      await tester.pumpAndSettle();
      final entry = find.text(language == LanguageSetting.zh ? '电源' : 'Power');
      await tester.dragUntilVisible(entry, find.byType(ListView).first, const Offset(0, -120));
      await tester.pumpAndSettle();
    }

    testWidgets('power entry while several are connected $look', (tester) async {
      await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      await options(tester);
      await saveShot(tester, 'power-restricted-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('restart asks how many it disconnects $look', (tester) async {
      await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(s.meId),
      );
      await options(tester);
      await tester.tap(find.text(language == LanguageSetting.zh ? '电源' : 'Power'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(language == LanguageSetting.zh ? '重启' : 'Restart'));
      await tester.pumpAndSettle();
      await saveShot(tester, 'power-confirm-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('a pointer on another display $look', (tester) async {
      final (session, clock) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      session.room.simulatePointer(
        session.room.state.participants.firstWhere((p) => p.displayName == 'Jun').id,
        const CollaborationPoint(displayId: 2, x: 0.4, y: 0.4),
      );
      for (var i = 0; i < 4; i++) {
        clock.advance(ms(16));
        await tester.pump(ms(16));
      }
      await saveShot(tester, 'pointer-other-display-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('indication with reduced motion $look', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final (session, clock) = await open(
        tester,
        language: language,
        theme: theme,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      final display = session.currentDisplays.first.id;
      session.room.simulateSignal(
        session.room.state.participants.firstWhere((p) => p.displayName == 'Mira').id,
        CollaborationPoint(displayId: display, x: 0.6, y: 0.45),
      );
      await tester.pump(ms(16));
      clock.advance(ms(250));
      await tester.pump(ms(16));
      await saveShot(tester, 'signal-reduced-motion-$look');
      await close(tester);
    }, skip: !canShoot);
  }

  // Small screens and landscape -------------------------------------------------

  for (final (look, language, theme) in [_looks[0], _looks[1]]) {
    testWidgets('small phone, bar and list $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        size: const Size(320, 640),
        others: 4,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      session.sendMouseMove(900, 500);
      await tester.pump(ms(50));
      await saveShot(tester, 'small-bar-$look');
      await tester.tap(find.byType(CollabPill));
      await tester.pumpAndSettle();
      await saveShot(tester, 'small-list-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('landscape, bar, list and notes $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        size: const Size(844, 390),
        others: 3,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      session.room.simulateBlocked();
      await later(tester, 400);
      await saveShot(tester, 'landscape-bar-$look');
      await tester.pump(ms(4000));
      await tester.tap(find.byType(CollabPill));
      await tester.pumpAndSettle();
      await saveShot(tester, 'landscape-list-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('small landscape, list and request $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        size: const Size(640, 320),
        others: 3,
        prepare: (s, ids) => s.room.simulateHolder(s.meId),
      );
      session.room.simulateControlRequest(
        session.room.state.participants.firstWhere((p) => p.displayName == 'Jun').id,
      );
      await later(tester, 400);
      await saveShot(tester, 'small-landscape-request-$look');
      await tester.tap(find.byType(CollabPill));
      await tester.pumpAndSettle();
      await saveShot(tester, 'small-landscape-list-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('direct touch mode $look', (tester) async {
      final (session, _) = await open(
        tester,
        language: language,
        theme: theme,
        mode: TouchMode.direct,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      session.room.simulateBlocked();
      await later(tester, 400);
      await saveShot(tester, 'direct-blocked-$look');
      await close(tester);
    }, skip: !canShoot);
  }

  // The phone as the controlled computer ------------------------------------------

  for (final (look, language, theme) in [_looks[0], _looks[1]]) {
    testWidgets('list of controllers on the host $look', (tester) async {
      late MockKubeDeskClient client;
      client = await startShot(
        tester,
        (_) => const HostEntryPage(),
        account: null,
        language: language,
        theme: theme,
        size: const Size(390, 900),
      );
      final room = client.mockHostCollaboration.room;
      final a = room.simulateJoin('Mira', platform: CollaborationPlatform.macos);
      room.simulateJoin('Jun', platform: CollaborationPlatform.windows);
      room.simulateJoin(
        'Build bot',
        platform: CollaborationPlatform.cli,
        kind: CollaborationParticipantKind.agent,
      );
      room.simulateHolder(a, locked: true);
      await tester.pumpAndSettle();
      await saveShot(tester, 'host-controllers-$look');
      await close(tester);
    }, skip: !canShoot);
  }
}
