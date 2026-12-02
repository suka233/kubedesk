// Renders reference images of what several people share in one session: their
// marks on the picture with the name of whoever is drawing, the menu that clears
// them, the group chat with its notes and previews, and the chat as the person
// at the controlled computer sees it. It only runs when KD_SHOT_DIR names a
// folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/annotation/annotation_live.dart';
import 'package:kubedesk_desktop/features/annotation/shared_ink.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/features/host/host_sessions_card.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/collaboration/_collab_harness.dart';
import '../features/host/_host_harness.dart';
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
  ('林悦', CollaborationPlatform.macos),
  ('Ben Okafor', CollaborationPlatform.web),
];

class _Scene {
  _Scene(this.tester, this.session, this.clock, this.ids);

  final WidgetTester tester;
  final CollabSession session;
  final TestClock clock;
  final List<int> ids;

  MockSessionCollaboration get room => session.mockCollaboration;
  MockSharedAnnotations get ink => session.mockSharedAnnotations;
  MockGroupChat get chat => session.mockGroupChat;
  int get me => session.selfId;

  Future<void> advance(Duration time) async {
    await tester.pump();
    clock.now += time;
    await tester.pump(time);
  }

  Future<void> calm() async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 450));
  }

  Future<void> finish() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
  }

  /// One stroke of [person] in the colour that person has; with [finish] false it
  /// is still being drawn.
  int draw(
    int person,
    List<Offset> points, {
    bool finish = true,
    AnnotationTool tool = AnnotationTool.pen,
    double width = 8,
  }) {
    final colour = room.state.byId(person)!.colorIndex;
    final id = ink.simulateStart(
      person,
      displayId: 1,
      style: AnnotationStyle(
        tool: tool,
        rgba: participantInkRgba(colour),
        widthPx: width,
      ),
      point: AnnotationPoint(points.first.dx, points.first.dy),
    );
    if (points.length > 1) {
      ink.simulatePoints(person, id, [for (final p in points.skip(1)) AnnotationPoint(p.dx, p.dy)]);
    }
    if (finish) ink.simulateEnd(person, id);
    return id;
  }
}

List<Offset> _ellipse(double cx, double cy, double rx, double ry) => [
  for (var i = 0; i <= 40; i++)
    Offset(cx + rx * math.cos(i / 40 * 2 * math.pi), cy + ry * math.sin(i / 40 * 2 * math.pi)),
];

Future<_Scene> _open(
  WidgetTester tester,
  Brightness brightness,
  String language, {
  int people = 0,
  bool chatOpen = false,
}) async {
  final clock = TestClock();
  final session = CollabSession();
  final ids = <int>[
    for (final (name, platform) in _cast.take(people))
      session.mockCollaboration.simulateJoin(name, platform: platform),
  ];
  shotSize(tester, _window);
  CollaborationLive.of(session, clock: clock.call);
  SharedInkLive.of(session, clock: clock.call);
  SessionViewState.of(session).chatOpen = chatOpen;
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
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _Scene(tester, session, clock, ids);
}

void main() {
  setUpAll(loadShotFonts);

  for (final (brightness, language, name) in _variants) {
    testWidgets('three people draw on the picture ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 3);
      scene.room.simulateHolder(scene.ids[0]);
      // Sam, who looks at the picture, has marked a spot of their own.
      final mine = AnnotationLive.of(scene.session)!..enter();
      mine
        ..beginStroke(const Offset(0.1, 0.62))
        ..extendStroke(const Offset(0.16, 0.6))
        ..extendStroke(const Offset(0.22, 0.64))
        ..extendStroke(const Offset(0.3, 0.6))
        ..endStroke();
      // Mia circled something a while ago; 林悦 underlined it; Ben is drawing.
      scene.draw(scene.ids[0], _ellipse(0.46, 0.3, 0.11, 0.13));
      scene.draw(scene.ids[1], [
        const Offset(0.3, 0.5),
        const Offset(0.46, 0.52),
        const Offset(0.62, 0.5),
      ]);
      scene.draw(
        scene.ids[2],
        [for (var i = 0; i < 12; i++) Offset(0.64 + i * 0.012, 0.68 - (i % 2) * 0.04 + i * 0.006)],
        finish: false,
      );
      await scene.advance(const Duration(milliseconds: 100));
      await scene.advance(const Duration(milliseconds: 100));
      await scene.calm();
      await saveShot(tester, 'ink-three-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the menu that clears the marks ($name)', (tester) async {
      // Somebody else operates: only clearing one's own is open.
      var scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.ids[0]);
      final live = AnnotationLive.of(scene.session)!..enter();
      live
        ..beginStroke(const Offset(0.2, 0.55))
        ..extendStroke(const Offset(0.3, 0.5))
        ..endStroke();
      scene.draw(scene.ids[0], _ellipse(0.55, 0.35, 0.1, 0.12));
      await scene.calm();
      await tester.tap(find.byKey(const ValueKey('annotate-clear')));
      await scene.calm();
      await saveShot(tester, 'clear-menu-$name');
      await scene.finish();

      // This viewer operates: both are open.
      scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.me);
      AnnotationLive.of(scene.session)!.enter();
      scene.draw(scene.ids[0], _ellipse(0.55, 0.35, 0.1, 0.12));
      await scene.calm();
      await tester.tap(find.byKey(const ValueKey('annotate-clear')));
      await scene.calm();
      await saveShot(tester, 'clear-menu-holder-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('somebody clears everything ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 2);
      scene.room.simulateHolder(scene.ids[0]);
      scene.draw(scene.ids[1], _ellipse(0.5, 0.4, 0.12, 0.14));
      await scene.calm();
      scene.ink.simulateClear(scene.ids[0], all: true);
      await scene.advance(const Duration(milliseconds: 100));
      await scene.advance(const Duration(milliseconds: 300));
      await saveShot(tester, 'ink-cleared-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('the group chat ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 3, chatOpen: true);
      scene.room.simulateHolder(scene.ids[0]);
      final c = scene.chat;
      c.simulateMessage(
        scene.ids[0],
        language == 'zh' ? '我把方案放在桌面上了' : 'The draft is on the desktop now',
      );
      c.simulateMessage(
        scene.ids[0],
        language == 'zh' ? '第三页的图表还要再调一下' : 'The chart on page 3 still needs work',
      );
      c.simulateMessage(scene.ids[1], language == 'zh' ? '收到，我来改' : 'Got it, I will fix it');
      c.simulateMessage(
        0,
        language == 'zh' ? '我这边也在看，先别关文件' : 'I am watching too, keep the file open',
      );
      await scene.session.groupChat!.send(
        language == 'zh' ? '好的，改完告诉大家' : 'OK, I will tell everyone when it is done',
      );
      c.simulateMessage(
        scene.ids[2],
        language == 'zh' ? '需要我帮忙核对数据吗？' : 'Want me to check the numbers?',
      );
      await scene.calm();
      await saveShot(tester, 'chat-group-$name');
      await scene.finish();

      // Nothing was said yet.
      final empty = await _open(tester, brightness, language, people: 3, chatOpen: true);
      await empty.calm();
      await saveShot(tester, 'chat-empty-$name');
      await empty.finish();
    }, skip: !canShoot);

    testWidgets('writing too fast ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 2, chatOpen: true);
      final c = scene.chat;
      c.simulateMessage(scene.ids[0], language == 'zh' ? '看到了吗？' : 'Can you see it?');
      for (var i = 0; i < 5; i++) {
        await scene.session.groupChat!.send('${language == 'zh' ? '好' : 'ok'} $i');
      }
      await scene.calm();
      await tester.enterText(find.byType(TextField), language == 'zh' ? '再发一条' : 'One more');
      await tester.pump();
      await tester.tap(find.widgetWithIcon(FilledButton, Icons.arrow_upward_rounded));
      await scene.calm();
      await saveShot(tester, 'chat-too-fast-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('a message while the chat is closed ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 3);
      scene.room.simulateHolder(scene.ids[1]);
      scene.chat.simulateMessage(
        scene.ids[2],
        language == 'zh' ? '这一页可以先跳过' : 'We can skip this page for now',
      );
      await scene.advance(const Duration(milliseconds: 100));
      scene.chat.simulateMessage(
        scene.ids[0],
        language == 'zh' ? '我这边没有声音，你们呢？' : 'I hear nothing here, how about you?',
      );
      await scene.advance(const Duration(milliseconds: 100));
      await scene.calm();
      await saveShot(tester, 'chat-preview-$name');
      await scene.finish();
    }, skip: !canShoot);

    testWidgets('a chat of two stays as it was ($name)', (tester) async {
      final scene = await _open(tester, brightness, language, people: 1, chatOpen: true);
      scene.room.simulateHolder(scene.me);
      // Only this viewer and the computer: the person there writes back.
      scene.chat.simulateMessage(
        0,
        language == 'zh' ? '你好，能看到我的屏幕吗？' : 'Hi, can you see my screen?',
      );
      await scene.session.groupChat!.send(language == 'zh' ? '能看到，开始吧' : 'Yes, go ahead');
      await scene.calm();
      await saveShot(tester, 'chat-group-two-$name');
      await scene.finish();

      final solo = await _open(tester, brightness, language, chatOpen: true);
      solo.chat.simulateMessage(
        0,
        language == 'zh' ? '你好，能看到我的屏幕吗？' : 'Hi, can you see my screen?',
      );
      await solo.session.groupChat!.send(language == 'zh' ? '能看到，开始吧' : 'Yes, go ahead');
      await solo.calm();
      await saveShot(tester, 'chat-pair-$name');
      await solo.finish();
    }, skip: !canShoot);

    testWidgets('the chat on the controlled computer ($name)', (tester) async {
      final env = await HostEnv.create(tester);
      final controller = HostPanelController(
        client: env.client,
        workspace: env.workspace,
        l10n: () => lookupAppLocalizations(Locale(language)),
        topLeftFor: (size) => const Offset(900, 60),
      )..start();
      addTearDown(controller.dispose);
      final mia = env.client.simulateHostSession(
        controllerName: 'Mia Chen',
        controllerPlatform: DevicePlatform.windows,
      );
      final lin = env.client.simulateHostSession(
        controllerName: '林悦',
        controllerPlatform: DevicePlatform.macos,
      );
      final ben = env.client.simulateHostSession(
        controllerName: 'Ben Okafor',
        controllerPlatform: DevicePlatform.web,
      );
      await tester.pump();
      await tester.pump();
      controller.openChat();
      shotSize(tester, Size(420, controller.size.height));
      await tester.pumpWidget(
        shotApp(
          HostPanelPage(controller: controller),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      env.client.simulateHostChatMessage(
        mia.sessionId,
        language == 'zh' ? '可以把第二个窗口也共享吗？' : 'Can you share the second window too?',
      );
      await env.client.hostGroupChat!.send(language == 'zh' ? '可以，稍等' : 'Sure, one moment');
      env.client.simulateHostChatMessage(
        lin.sessionId,
        language == 'zh' ? '我也想看一下' : 'I would like to see it too',
      );
      env.client.simulateHostChatMessage(ben.sessionId, language == 'zh' ? '收到' : 'Got it');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await saveShot(tester, 'host-chat-$name');

      // The same group from the card on the home page, opened.
      shotSize(tester, const Size(560, 1000));
      await tester.pumpWidget(
        shotApp(
          const SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: HostSessionsCard(gap: 20),
          ),
          brightness: brightness,
          locale: Locale(language),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('host-card-group-chat-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await saveShot(tester, 'host-card-chat-$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    }, skip: !canShoot);
  }
}
