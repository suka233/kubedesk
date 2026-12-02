// Renders reference images of what several people on one computer share with the phone: their ink
// on the picture (with the name of whoever is drawing), the note when somebody wipes it all, the
// group chat with its title, runs of messages and the note about what was said before joining, the
// note about sending too fast, the note on top of the picture for a new message, and the unread
// count on the toolbar. It only runs when KD_SHOT_DIR names a folder to write them to (see
// _shot_support.dart).
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/chat/chat_sheet.dart';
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

// The colours people draw in: the ink is the author's own choice, the same on every theme.
const _orange = 0xF26A1BFF;
const _green = 0x1FA85AFF;
const _violet = 0x7C4DFFFF;
const _yellow = 0xFFD400FF;

AnnotationStyle pen(int rgba, {double width = 7}) =>
    AnnotationStyle(tool: AnnotationTool.pen, rgba: rgba, widthPx: width);

/// Points on an ellipse, a little rough, as a hand draws it.
List<AnnotationPoint> ellipse(double cx, double cy, double rx, double ry) => [
  for (var i = 0; i <= 28; i++)
    AnnotationPoint(
      (cx + rx * math.cos(i / 28 * 2 * math.pi * 1.06 + 0.4)).clamp(0, 1),
      (cy + ry * math.sin(i / 28 * 2 * math.pi * 1.06 + 0.4) + 0.006 * math.sin(i * 1.7)).clamp(
        0,
        1,
      ),
    ),
];

int stroke(
  CollabTestSession s,
  int who,
  AnnotationStyle style,
  List<AnnotationPoint> points, {
  bool end = true,
}) {
  final id = s.mockSharedAnnotations.simulateStart(
    who,
    displayId: 1,
    style: style,
    point: points.first,
  );
  s.mockSharedAnnotations.simulatePoints(who, id, points.skip(1).toList());
  if (end) s.mockSharedAnnotations.simulateEnd(who, id);
  return id;
}

/// The room of a shot: a session whose group chat stamps messages by a clock the test moves.
class Shot {
  Shot._(this.session, this.clock, this.chatClock);

  final CollabTestSession session;
  final HandClock clock;
  final Duration Function() chatClock;

  int get me => session.meId;
  int idOf(String name) =>
      session.room.state.participants.firstWhere((p) => p.displayName == name).id;

  void say(int id, String text) => session.mockGroupChat.simulateMessage(id, text);
}

void main() {
  setUpAll(loadShotFonts);
  setUp(skipSessionCoach);

  Duration elapsed = Duration.zero;

  /// Opens a session page on [size] with [others] besides this phone.
  Future<Shot> open(
    WidgetTester tester, {
    required LanguageSetting language,
    required ThemeSetting theme,
    Size size = const Size(390, 844),
    int others = 3,
    double textScale = 1,
    void Function(Shot shot)? before,
    Widget Function(CollabTestSession session)? home,
  }) async {
    final clock = HandClock();
    useHandClock(clock);
    final prefs = MobilePrefs();
    await prefs.setTouchMode(TouchMode.touchpad);
    final base = DateTime.now().subtract(const Duration(minutes: 14));
    elapsed = Duration.zero;
    final session = CollabTestSession(chatNow: () => base.add(elapsed));
    fillRoom(session, others: others);
    final shot = Shot._(session, clock, () => elapsed);
    before?.call(shot);
    await startShot(
      tester,
      (_) => home?.call(session) ?? SessionPage(session: session),
      account: null,
      language: language,
      theme: theme,
      size: size,
    );
    if (textScale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
    }
    return shot;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(ms(10000));
  }

  /// The messages of a lively afternoon, in the words of [zh] or English.
  void talk(Shot s, {required bool zh}) {
    final mira = s.idOf('Mira');
    final jun = s.idOf('Jun');
    void gap(int seconds) => elapsed += Duration(seconds: seconds);
    s.say(
      mira,
      zh ? '早上好，能帮我看一下左边的构建输出吗？' : 'Morning! Could you look at the build output on the left?',
    );
    gap(20);
    s.say(mira, zh ? '一直卡在最后一步。' : 'It keeps stopping at the last step.');
    gap(75);
    s.say(jun, zh ? '我来看看。' : 'On it.');
    gap(70);
    s.say(0, zh ? '我在电脑前，随便操作。' : "I'm at the desk, go ahead.");
    gap(55);
    s.say(s.me, zh ? '收到，我先把日志拉下来。' : "Got it, I'll pull the logs first.");
    gap(65);
    s.say(mira, zh ? '谢谢！' : 'Thanks!');
    gap(8);
    s.say(mira, zh ? '看到报错了吗？' : 'See the error?');
  }

  /// Opens the chat the way a person does: by the note on top of the picture while it is there,
  /// otherwise from the options.
  Future<void> openChat(WidgetTester tester, {required bool zh}) async {
    // What was said reaches the page a frame later, and the note has to settle before it takes
    // a tap.
    await later(tester, 350);
    final note = find.byKey(const ValueKey('chat-preview'));
    if (note.evaluate().isNotEmpty) {
      await tester.tap(note);
    } else {
      await tester.tap(find.byTooltip(zh ? '更多' : 'More'));
      await tester.pumpAndSettle();
      final row = find.text(zh ? '聊天' : 'Chat');
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find
            .descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable))
            .first,
      );
      await tester.tap(row);
    }
    await tester.pumpAndSettle();
  }

  for (final (look, language, theme) in _looks) {
    final main = look == 'light-zh' || look == 'dark-en';
    final zh = language == LanguageSetting.zh;

    // Ink --------------------------------------------------------------------

    testWidgets('ink of three people, one is drawing $look', (tester) async {
      late int dev;
      final s = await open(
        tester,
        language: language,
        theme: theme,
        before: (s) {
          final mira = s.idOf('Mira');
          final jun = s.idOf('Jun');
          // What was there before this phone came: no names with it.
          stroke(s.session, mira, pen(_orange), ellipse(0.67, 0.25, 0.19, 0.19));
          stroke(
            s.session,
            jun,
            const AnnotationStyle(tool: AnnotationTool.arrow, rgba: _green, widthPx: 8),
            const [AnnotationPoint(0.16, 0.74), AnnotationPoint(0.27, 0.5)],
          );
          stroke(
            s.session,
            s.idOf('Dev laptop'),
            const AnnotationStyle(tool: AnnotationTool.highlighter, rgba: _yellow, widthPx: 30),
            const [
              AnnotationPoint(0.55, 0.5),
              AnnotationPoint(0.72, 0.505),
              AnnotationPoint(0.87, 0.5),
            ],
          );
          stroke(
            s.session,
            jun,
            const AnnotationStyle(tool: AnnotationTool.rectangle, rgba: _green, widthPx: 6),
            const [AnnotationPoint(0.06, 0.6), AnnotationPoint(0.46, 0.83)],
          );
          dev = s.idOf('Dev laptop');
        },
      );
      // Live: Dev laptop is drawing a curve under the chart, and has not lifted the pen.
      final live = [
        for (var i = 0; i <= 14; i++)
          AnnotationPoint(0.54 + 0.026 * i, 0.77 + 0.03 * math.sin(i / 14 * 2 * math.pi)),
      ];
      stroke(s.session, dev, pen(_violet), live, end: false);
      await tester.pump(ms(50));
      await saveShot(tester, 'ink-three-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('group chat with runs, the computer and my own $look', (tester) async {
      final s = await open(tester, language: language, theme: theme, before: (s) {});
      talk(s, zh: zh);
      await openChat(tester, zh: zh);
      await saveShot(tester, 'chat-group-$look');
      await close(tester);
    }, skip: !canShoot);

    testWidgets('sending too fast $look', (tester) async {
      final s = await open(tester, language: language, theme: theme);
      s.say(s.idOf('Mira'), zh ? '再发一次试试？' : 'Try again?');
      await openChat(tester, zh: zh);
      final send = find.byTooltip(zh ? '发送' : 'Send');
      for (var i = 1; i <= 5; i++) {
        await tester.enterText(find.byType(TextField), zh ? '第 $i 条' : 'Message $i');
        await tester.pump();
        await tester.tap(send);
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byType(TextField), zh ? '第 6 条' : 'Message 6');
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      await tester.pump(ms(250));
      await saveShot(tester, 'chat-limited-$look');
      await tester.pump(ms(3500));
      await close(tester);
    }, skip: !canShoot);

    testWidgets('a new message on top of the picture $look', (tester) async {
      final s = await open(tester, language: language, theme: theme);
      s.say(
        s.idOf('Mira'),
        zh ? '看到报错了吗？第 3 步退出码是 2。' : 'See the error? Step 3 exits with code 2.',
      );
      await later(tester, 350);
      await saveShot(tester, 'preview-$look');
      await tester.pump(ms(7000));
      await close(tester);
    }, skip: !canShoot);

    testWidgets('the count stays on the toolbar when the note is gone $look', (tester) async {
      final s = await open(tester, language: language, theme: theme);
      s.say(s.idOf('Mira'), zh ? '看到了吗？' : 'See it?');
      elapsed += const Duration(seconds: 2);
      s.say(s.idOf('Jun'), zh ? '我也在看。' : 'Looking too.');
      elapsed += const Duration(seconds: 2);
      s.say(0, zh ? '好的。' : 'Sure.');
      await later(tester, 350);
      await tester.pump(ms(7000));
      await later(tester, 350);
      await saveShot(tester, 'badge-$look');
      await close(tester);
    }, skip: !canShoot);

    if (main) {
      testWidgets('ink while the picture is zoomed $look', (tester) async {
        final s = await open(
          tester,
          language: language,
          theme: theme,
          before: (s) {
            stroke(
              s.session,
              s.idOf('Mira'),
              pen(_orange, width: 9),
              ellipse(0.67, 0.25, 0.19, 0.19),
            );
            stroke(
              s.session,
              s.idOf('Jun'),
              const AnnotationStyle(tool: AnnotationTool.arrow, rgba: _green, widthPx: 8),
              const [AnnotationPoint(0.16, 0.74), AnnotationPoint(0.27, 0.5)],
            );
          },
        );
        final view = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).view;
        view.zoomBy(2.4, const Offset(260, 420));
        await tester.pump(ms(50));
        await saveShot(tester, 'ink-zoomed-$look');
        expect(s.me, isNonZero);
        await close(tester);
      }, skip: !canShoot);

      testWidgets('somebody wipes it all $look', (tester) async {
        final s = await open(
          tester,
          language: language,
          theme: theme,
          before: (s) {
            stroke(s.session, s.idOf('Jun'), pen(_green), ellipse(0.3, 0.3, 0.2, 0.2));
          },
        );
        await tester.pump(ms(50));
        s.session.mockSharedAnnotations.simulateClear(s.idOf('Mira'), all: true);
        await later(tester, 300);
        await saveShot(tester, 'ink-cleared-$look');
        await tester.pump(ms(3500));
        await close(tester);
      }, skip: !canShoot);

      testWidgets('group chat, nobody wrote yet $look', (tester) async {
        await open(tester, language: language, theme: theme);
        await openChat(tester, zh: zh);
        await saveShot(tester, 'chat-empty-$look');
        await close(tester);
      }, skip: !canShoot);

      testWidgets('group chat, an agent and many people $look', (tester) async {
        final s = await open(
          tester,
          language: language,
          theme: theme,
          others: 6,
          before: (s) => s.session.room.simulateJoin(
            'Helper',
            kind: CollaborationParticipantKind.agent,
            platform: CollaborationPlatform.cli,
          ),
        );
        final bot = s.idOf('Helper');
        s.say(s.idOf('Ana'), zh ? '大家都到了吗？' : 'Is everybody here?');
        elapsed += const Duration(seconds: 30);
        s.say(bot, zh ? '构建在第 3 步失败，退出码 2。' : 'The build failed at step 3 with exit code 2.');
        elapsed += const Duration(seconds: 30);
        s.say(s.idOf('Kit'), zh ? '我也看到了。' : 'I see it too.');
        await openChat(tester, zh: zh);
        await saveShot(tester, 'chat-many-$look');
        await close(tester);
      }, skip: !canShoot);

      testWidgets('a chat of two, as it always was $look', (tester) async {
        final s = await open(tester, language: language, theme: theme, others: 0);
        s.say(0, zh ? '我在电脑前，随便操作。' : "I'm at the desk, go ahead.");
        elapsed += const Duration(seconds: 40);
        s.say(s.me, zh ? '收到。' : 'Got it.');
        await openChat(tester, zh: zh);
        await saveShot(tester, 'chat-two-$look');
        await close(tester);
      }, skip: !canShoot);

      testWidgets('a chat of two on top of the picture $look', (tester) async {
        final s = await open(tester, language: language, theme: theme, others: 0);
        s.say(0, zh ? '五分钟后回来。' : 'Back in five.');
        await later(tester, 350);
        await saveShot(tester, 'preview-two-$look');
        await tester.pump(ms(7000));
        await close(tester);
      }, skip: !canShoot);

      testWidgets('on its side, large text, a small phone $look', (tester) async {
        final s = await open(
          tester,
          language: language,
          theme: theme,
          size: const Size(844, 390),
          before: (s) {
            stroke(
              s.session,
              s.idOf('Mira'),
              pen(_orange, width: 9),
              ellipse(0.67, 0.25, 0.19, 0.19),
            );
          },
        );
        stroke(s.session, s.idOf('Jun'), pen(_green), ellipse(0.3, 0.6, 0.15, 0.2), end: false);
        s.say(s.idOf('Mira'), zh ? '看到报错了吗？' : 'See the error?');
        await later(tester, 350);
        await saveShot(tester, 'landscape-$look');
        await tester.pump(ms(7000));
        await close(tester);
      }, skip: !canShoot);

      testWidgets('group chat on a small phone with large text $look', (tester) async {
        final s = await open(
          tester,
          language: language,
          theme: theme,
          size: const Size(320, 640),
          textScale: 1.3,
        );
        talk(s, zh: zh);
        await openChat(tester, zh: zh);
        await saveShot(tester, 'chat-group-small-$look');
        await close(tester);
      }, skip: !canShoot);

      testWidgets('group chat on its side with the keyboard up $look', (tester) async {
        // On a plain page: the session page itself does not fit a keyboard on its side.
        final s = await open(
          tester,
          language: language,
          theme: theme,
          size: const Size(844, 390),
          home: (session) => Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showChatSheet(context, session),
                  child: const Text('open chat'),
                ),
              ),
            ),
          ),
        );
        talk(s, zh: zh);
        await tester.tap(find.text('open chat'));
        await tester.pumpAndSettle();
        // About 220 of the 390 logical pixels, at two physical pixels to each.
        tester.view.viewInsets = const FakeViewPadding(bottom: 440);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        await saveShot(tester, 'chat-group-landscape-$look');
        await close(tester);
      }, skip: !canShoot);
    }
  }
}
