import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/settings/whats_new_dialog.dart';
import 'package:kubedesk_desktop/features/settings/whats_new_host.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '../../windowing/test_session.dart';
import '../onboarding/_harness.dart';
import '_update_harness.dart';

const _dialog = ValueKey('whats-new-dialog');
const _dismiss = ValueKey('whats-new-dismiss');

const _news = WhatsNew(version: '0.2.0', notes: longNotes);

void main() {
  late FakeWindowHost host;
  late Workspace ws;
  late RecordingMaintenance maintenance;

  setUp(() {
    HomeNavigation.reset();
    ConnectFlow.running.value = false;
  });
  tearDown(() {
    HomeNavigation.reset();
    ConnectFlow.running.value = false;
  });

  /// The host of the card in a main window with a home tab, in an app that is set up.
  Future<void> pumpHost(
    WidgetTester tester, {
    WhatsNew? news = _news,
    int activeSessions = 0,
    Future<bool> Function()? mainWindowOpen,
    AppSettings settings = const AppSettings(serverAddress: 'https://example.com'),
    Locale locale = const Locale('en'),
    Brightness brightness = Brightness.light,
    Size size = const Size(900, 600),
  }) async {
    maintenance = RecordingMaintenance();
    addTearDown(maintenance.dispose);
    maintenance.simulateActiveSessions(activeSessions);
    await TestEnv.create(
      initial: settings,
      createClient: (options) => MockKubeDeskClient(options: options, maintenance: maintenance),
    );
    if (news != null) maintenance.simulateWhatsNew(news);
    host = FakeWindowHost();
    host.addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
    addTearDown(ws.dispose);
    setTestSize(tester, size);
    await tester.pumpWidget(
      harness(
        WhatsNewHost(workspace: ws, mainWindowOpen: mainWindowOpen),
        locale: locale,
        brightness: brightness,
      ),
    );
  }

  /// Lets [duration] of the clock pass, in steps that let the card's own animation run.
  Future<void> wait(WidgetTester tester, Duration duration) async {
    for (var left = duration; left > Duration.zero; left -= const Duration(milliseconds: 100)) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  const pause = Duration(milliseconds: 1000);

  group('when it shows', () {
    testWidgets('the card appears after a short pause, with the version and the notes', (
      tester,
    ) async {
      await pumpHost(tester);
      await wait(tester, const Duration(milliseconds: 500));
      expect(find.byKey(_dialog), findsNothing);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
      expect(find.text('Updated to 0.2.0'), findsOneWidget);
      expect(find.text('Here’s what’s new in this version.'), findsOneWidget);
      expect(find.text('Highlights'), findsOneWidget);
      expect(find.textContaining('Faster reconnects'), findsOneWidget);
      expect(find.textContaining('Clipboard sync on Windows.'), findsOneWidget);
      // Rendered, not raw.
      expect(find.textContaining('##'), findsNothing);
      expect(find.textContaining('**'), findsNothing);
      expect(find.text('Got it'), findsOneWidget);
      // Nothing is marked as seen until the person has seen it.
      expect(maintenance.dismissals, 0);
    });

    testWidgets('in Chinese, with its own words', (tester) async {
      await pumpHost(tester, locale: const Locale('zh'), brightness: Brightness.dark);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.text('已更新到 0.2.0'), findsOneWidget);
      expect(find.text('来看看这个版本带来了什么。'), findsOneWidget);
      expect(find.text('知道了'), findsOneWidget);
    });

    testWidgets('"Got it" closes it and tells the updater the notes were seen', (tester) async {
      await pumpHost(tester);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_dismiss));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsNothing);
      expect(maintenance.dismissals, 1);
      expect(maintenance.whatsNew, isNull);
    });

    testWidgets('the keyboard answers it: Enter on the button, or Escape', (tester) async {
      await pumpHost(tester);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      // The button has the focus already.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsNothing);
      expect(maintenance.dismissals, 1);

      maintenance.simulateWhatsNew(const WhatsNew(version: '0.3.0', notes: 'Newer.'));
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.text('Updated to 0.3.0'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsNothing);
      expect(maintenance.dismissals, 2);
    });

    testWidgets('a click beside the card closes it, and that counts as seen', (tester) async {
      await pumpHost(tester);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsNothing);
      expect(maintenance.dismissals, 1);
    });

    testWidgets('only once: not again for the same version, even when it was not saved', (
      tester,
    ) async {
      await pumpHost(tester);
      maintenance.dismissError = StateError('disk full');
      await wait(tester, pause);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_dismiss));
      await tester.pumpAndSettle();
      expect(maintenance.dismissals, 1);
      // The updater still offers the notes, as it would after a failed save.
      expect(maintenance.whatsNew, isNotNull);
      maintenance.simulateUpdate(const UpdateStatus(phase: UpdatePhase.idle));
      maintenance.simulateWhatsNew(_news);
      await wait(tester, const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsNothing);
      expect(maintenance.dismissals, 1);
    });

    testWidgets('a newer version later has its own card', (tester) async {
      await pumpHost(tester);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_dismiss));
      await tester.pumpAndSettle();
      maintenance.simulateWhatsNew(const WhatsNew(version: '0.3.0', notes: 'Newer.'));
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.text('Updated to 0.3.0'), findsOneWidget);
    });

    testWidgets('notes that come after the start (the check was slower) are shown then', (
      tester,
    ) async {
      await pumpHost(tester, news: null);
      await wait(tester, const Duration(seconds: 3));
      expect(find.byKey(_dialog), findsNothing);
      maintenance.simulateWhatsNew(_news);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.text('Updated to 0.2.0'), findsOneWidget);
    });

    testWidgets('no notes, or notes of white space only, show nothing', (tester) async {
      await pumpHost(
        tester,
        news: const WhatsNew(version: '0.2.0', notes: ' \n  \n'),
      );
      await wait(tester, const Duration(seconds: 3));
      expect(find.byKey(_dialog), findsNothing);
      expect(maintenance.dismissals, 0);
    });

    testWidgets('a build without a maintenance layer shows nothing and does not fail', (
      tester,
    ) async {
      await TestEnv.create(initial: const AppSettings(serverAddress: 'https://example.com'));
      host = FakeWindowHost();
      host.addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
      ws = Workspace(host: host);
      await ws.init();
      addTearDown(ws.dispose);
      await tester.pumpWidget(harness(WhatsNewHost(workspace: ws)));
      await wait(tester, const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
      expect(find.byKey(_dialog), findsNothing);
    });
  });

  group('when it waits', () {
    testWidgets('while a connection is being made, and shows when it is over', (tester) async {
      await pumpHost(tester);
      ConnectFlow.running.value = true;
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);
      ConnectFlow.running.value = false;
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('a connection that starts during the pause cancels it', (tester) async {
      await pumpHost(tester);
      await wait(tester, const Duration(milliseconds: 600));
      ConnectFlow.running.value = true;
      await wait(tester, const Duration(seconds: 2));
      expect(find.byKey(_dialog), findsNothing);
      ConnectFlow.running.value = false;
      // The pause starts over: it is not the rest of the old one.
      await wait(tester, const Duration(milliseconds: 600));
      expect(find.byKey(_dialog), findsNothing);
      await wait(tester, const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('while the main window still shows a session tab', (tester) async {
      await pumpHost(tester, activeSessions: 1);
      ws.openSession(TestSession('a'));
      maintenance.simulateActiveSessions(0);
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);
      ws.activateTab(homeTabId);
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('while a remote app session exists outside the workspace', (tester) async {
      await pumpHost(tester, activeSessions: 2);
      expect(ws.windows.single.activeTab?.isHome, isTrue);
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);

      maintenance.simulateActiveSessions(1);
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);

      maintenance.simulateActiveSessions(0);
      await tester.pump();
      await wait(tester, const Duration(milliseconds: 800));
      expect(find.byKey(_dialog), findsNothing);
      await wait(tester, const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('while a window of a session has the focus', (tester) async {
      await pumpHost(tester);
      final session = TestSession('a');
      ws.openSession(session);
      ws.activateTab(homeTabId);
      final opened = await ws.openDisplayWindow(
        session,
        displayId: 2,
        title: 'Display 2',
        onClose: () {},
      );
      expect(opened, isTrue);
      final window = ws.windows.singleWhere((w) => !w.isMain);
      host.emit(WindowFocusChanged(window.viewId, true));
      await tester.pump();
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);

      // The person looks away from that window: the main one is free.
      host.emit(WindowFocusChanged(window.viewId, false));
      await tester.pump();
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('while the settings are open', (tester) async {
      await pumpHost(tester);
      HomeNavigation.openSettings();
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);
      HomeNavigation.openHome();
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('while the first-run setup is where the home page would be', (tester) async {
      await pumpHost(tester, settings: const AppSettings());
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);
      // Skipping the setup brings the home page.
      HomeNavigation.onboardingSkipped.value = true;
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('while another dialog is open, and shows when that is closed', (tester) async {
      await pumpHost(tester);
      final context = tester.element(find.byType(WhatsNewHost));
      final other = showDialog<void>(
        context: context,
        builder: (context) => const AlertDialog(content: Text('Another question')),
      );
      await tester.pump();
      await wait(tester, const Duration(seconds: 4));
      expect(find.byKey(_dialog), findsNothing);
      expect(find.text('Another question'), findsOneWidget);
      Navigator.of(context).pop();
      await other;
      await wait(tester, pause);
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
      expect(find.text('Another question'), findsNothing);
    });

    testWidgets('while the main window is hidden in the tray, until it is opened', (
      tester,
    ) async {
      var open = false;
      var asked = 0;
      await pumpHost(
        tester,
        mainWindowOpen: () async {
          asked++;
          return open;
        },
      );
      await wait(tester, const Duration(seconds: 7));
      expect(find.byKey(_dialog), findsNothing);
      // It looks again from time to time, and does not look more often than that.
      expect(asked, inInclusiveRange(2, 5));
      open = true;
      await wait(tester, const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
      final seen = asked;
      await tester.tap(find.byKey(_dismiss));
      await tester.pumpAndSettle();
      // Nothing is asked any more once the notes were seen.
      await wait(tester, const Duration(seconds: 5));
      expect(asked, seen);
    });

    testWidgets('an answer that cannot be had counts as an open window', (tester) async {
      await pumpHost(tester, mainWindowOpen: () async => throw StateError('no native host'));
      await wait(tester, pause);
      await wait(tester, const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
    });

    testWidgets('what happens while the window is asked about is taken into account', (
      tester,
    ) async {
      final answer = Completer<bool>();
      await pumpHost(tester, mainWindowOpen: () => answer.future);
      await wait(tester, pause);
      // The person starts a connection while the native layer is still answering.
      ConnectFlow.running.value = true;
      answer.complete(true);
      await wait(tester, const Duration(seconds: 2));
      expect(find.byKey(_dialog), findsNothing);
    });

    testWidgets('a session starting during the window check restarts the pause', (tester) async {
      final answer = Completer<bool>();
      var asked = 0;
      await pumpHost(
        tester,
        mainWindowOpen: () => asked++ == 0 ? answer.future : Future.value(true),
      );
      await wait(tester, pause);
      expect(asked, 1);
      maintenance.simulateActiveSessions(1);
      await tester.pump();
      maintenance.simulateActiveSessions(0);
      await tester.pump();
      answer.complete(true);
      await wait(tester, const Duration(milliseconds: 800));
      expect(find.byKey(_dialog), findsNothing);
      await wait(tester, const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.byKey(_dialog), findsOneWidget);
      expect(asked, 2);
    });

    testWidgets('leaving before the pause is over leaves nothing behind', (tester) async {
      await pumpHost(tester);
      await wait(tester, const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
      expect(maintenance.dismissals, 0);
    });
  });

  group('the card', () {
    Future<void> pumpCard(
      WidgetTester tester, {
      required String notes,
      Size size = const Size(900, 600),
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      bool disableAnimations = false,
    }) async {
      setTestSize(tester, size);
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
              child: WhatsNewDialog(
                news: WhatsNew(version: '1.4.0', notes: notes),
              ),
            ),
          ),
          locale: locale,
          brightness: brightness,
        ),
      );
    }

    testWidgets('is all there at once when animations are off', (tester) async {
      await pumpCard(tester, notes: longNotes, disableAnimations: true);
      await tester.pump();
      final title = find.text('Updated to 1.4.0');
      expect(title, findsOneWidget);
      expect(
        tester
            .widgetList<FadeTransition>(find.byType(FadeTransition))
            .every(
              (fade) => fade.opacity.value == 1,
            ),
        isTrue,
      );
    });

    testWidgets('eases in otherwise, and has settled after a moment', (tester) async {
      await pumpCard(tester, notes: longNotes);
      await tester.pump();
      FadeTransition words() => tester.widget<FadeTransition>(
        find
            .ancestor(of: find.text('Updated to 1.4.0'), matching: find.byType(FadeTransition))
            .first,
      );
      expect(words().opacity.value, lessThan(1));
      await tester.pumpAndSettle();
      expect(words().opacity.value, 1);
    });

    testWidgets('long notes scroll inside it instead of growing it past the window', (
      tester,
    ) async {
      final many = List.generate(60, (i) => '- Entry number $i of the notes').join('\n');
      await pumpCard(tester, notes: many, size: const Size(420, 500));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byKey(_dialog));
      expect(card.height, lessThan(500));
      expect(card.width, lessThanOrEqualTo(420));
      // The button is on the screen, whatever the length of the notes.
      expect(tester.getRect(find.byKey(_dismiss)).bottom, lessThanOrEqualTo(500));
      await tester.drag(find.text('Entry number 0 of the notes'), const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(find.text('Entry number 59 of the notes'), findsOneWidget);
    });

    testWidgets('fits a narrow dark window in Chinese', (tester) async {
      await pumpCard(
        tester,
        notes: '## 新功能\n- **更快的重连**：不稳定的网络下也能很快恢复。\n- 修复拔掉显示器时的崩溃。',
        size: const Size(320, 560),
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('已更新到 1.4.0'), findsOneWidget);
      expect(find.text('新功能'), findsOneWidget);
    });

    testWidgets('the title names the dialog for screen readers', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpCard(tester, notes: 'One entry');
      await tester.pumpAndSettle();
      // The dialog is named by its title (and the line under it).
      expect(
        tester.getSemantics(find.text('Updated to 1.4.0')).label,
        startsWith('Updated to 1.4.0'),
      );
      handle.dispose();
    });
  });
}
