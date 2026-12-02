import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';

import '../host/_host_harness.dart';
import '../onboarding/_harness.dart' show harness, setTestSize;

const _lan = ValueKey('settings-lan-discovery');
const _agent = ValueKey('settings-agent-access');

Future<HostEnv> _pump(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(940, 7000),
}) async {
  final env = await HostEnv.create(tester);
  setTestSize(tester, size);
  await tester.pumpWidget(
    harness(
      SettingsPage(onBack: () {}),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
  return env;
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

bool _on(WidgetTester tester, Key key) => tester.widget<Switch>(find.byKey(key)).value;

/// Lets a dialog open or close.
Future<void> _settleDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  group('local network', () {
    testWidgets('is off by default and the switch tells the core', (tester) async {
      final env = await _pump(tester);
      expect(find.text('Discovery and agents'), findsOneWidget);
      expect(find.text('Visible on the local network'), findsOneWidget);
      expect(_on(tester, _lan), isFalse);

      await tester.tap(find.byKey(_lan));
      await _flush(tester);
      expect(env.client.mockDiscoveryEnabled, isTrue);
      expect(_on(tester, _lan), isTrue);
      expect(env.client.lanDiscoveryEnabled, isTrue);

      await tester.tap(find.byKey(_lan));
      await _flush(tester);
      expect(env.client.mockDiscoveryEnabled, isFalse);
      expect(_on(tester, _lan), isFalse);
    });

    testWidgets('a failure leaves the switch where it was and says so', (tester) async {
      final env = await _pump(tester);
      env.client.failNextLanDiscovery = const KdError('network');
      await tester.tap(find.byKey(_lan));
      await _flush(tester);
      expect(_on(tester, _lan), isFalse);
      expect(find.text('Could not change visibility on the local network.'), findsOneWidget);
    });

    testWidgets('follows a change that comes from the core, and reads the stored value', (
      tester,
    ) async {
      final env = await _pump(tester);
      expect(_on(tester, _lan), isFalse);
      await env.client.setLanDiscovery(true);
      await _flush(tester);
      expect(_on(tester, _lan), isTrue);

      // A page opened later starts from the persisted value, not from "off".
      await tester.pumpWidget(const SizedBox());
      setTestSize(tester, const Size(940, 7000));
      await tester.pumpWidget(harness(SettingsPage(onBack: () {})));
      await tester.pumpAndSettle();
      expect(_on(tester, _lan), isTrue);
    });

    testWidgets('remembers the choice while the settings page is rebuilt', (tester) async {
      await _pump(tester);
      await tester.tap(find.byKey(_lan));
      await _flush(tester);
      await tester.pumpWidget(const SizedBox());
      setTestSize(tester, const Size(940, 7000));
      await tester.pumpWidget(harness(SettingsPage(onBack: () {})));
      await tester.pumpAndSettle();
      expect(_on(tester, _lan), isTrue);
    });
  });

  group('agent access', () {
    testWidgets('is off by default and shows neither activity nor notices', (tester) async {
      await _pump(tester);
      expect(find.text('Allow AI agents to use this computer'), findsOneWidget);
      expect(_on(tester, _agent), isFalse);
      expect(find.text('Recent agent activity'), findsNothing);
      expect(find.textContaining('Someone is using this computer'), findsNothing);
    });

    testWidgets('turning it on asks first, and Cancel leaves it off', (tester) async {
      final env = await _pump(tester);
      await tester.tap(find.byKey(_agent));
      await _settleDialog(tester);

      expect(find.text('Allow AI agents to use this computer?'), findsOneWidget);
      expect(find.text('It can see your screen and everything on it.'), findsOneWidget);
      expect(
        find.text('Every sensitive action asks for your confirmation, one by one.'),
        findsOneWidget,
      );
      expect(
        find.text('You can switch this off at any time. All agent sessions then disconnect.'),
        findsOneWidget,
      );
      expect(env.client.agentEnabled, isFalse);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await _settleDialog(tester);
      expect(env.client.agentEnabled, isFalse);
      expect(_on(tester, _agent), isFalse);
      expect(find.text('Allow AI agents to use this computer?'), findsNothing);
    });

    testWidgets('Enter in the dialog cancels, it never confirms by accident', (tester) async {
      final env = await _pump(tester);
      await tester.tap(find.byKey(_agent));
      await _settleDialog(tester);
      expect(
        tester.widget<TextButton>(find.widgetWithText(TextButton, 'Cancel')).autofocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settleDialog(tester);
      expect(env.client.agentEnabled, isFalse);
    });

    testWidgets('confirming turns it on and shows the empty activity list', (tester) async {
      final env = await _pump(tester);
      await tester.tap(find.byKey(_agent));
      await _settleDialog(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Allow agent access'));
      await _settleDialog(tester);
      await _flush(tester);

      expect(env.client.agentEnabled, isTrue);
      expect(_on(tester, _agent), isTrue);
      expect(find.text('Recent agent activity'), findsOneWidget);
      expect(find.text('No agent activity yet'), findsOneWidget);
    });

    testWidgets('turning it off needs no question and tells what happened', (tester) async {
      final env = await _pump(tester);
      await env.client.setAgentEnabled(true);
      await _flush(tester);
      expect(_on(tester, _agent), isTrue);

      await tester.tap(find.byKey(_agent));
      await _flush(tester);
      expect(find.text('Allow AI agents to use this computer?'), findsNothing);
      expect(env.client.agentEnabled, isFalse);
      expect(_on(tester, _agent), isFalse);
      expect(
        find.text('Agent access is off; agent sessions were disconnected.'),
        findsOneWidget,
      );
      expect(find.text('Recent agent activity'), findsNothing);
    });

    testWidgets('lists the recent activity, newest first, denied calls in red', (tester) async {
      final env = await _pump(tester);
      await env.client.setAgentEnabled(true);
      env.client
        ..simulateAgentActivity(peerName: 'Agent one', method: 'screenshot')
        ..simulateAgentActivity(peerName: 'Agent two', method: 'exec', allowed: false);
      await _flush(tester);

      final methods = tester
          .widgetList<Text>(
            find.byWidgetPredicate(
              (w) => w is Text && w.data == 'exec' || w is Text && w.data == 'screenshot',
            ),
          )
          .map((t) => t.data)
          .toList();
      expect(methods, ['exec', 'screenshot']);
      expect(find.text('Agent two'), findsOneWidget);
      expect(find.byIcon(Icons.block_rounded), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_outline_rounded), findsOneWidget);
      expect(find.text('Just now'), findsNWidgets(2));
      final denied = tester.widget<Text>(find.text('exec'));
      expect(denied.style!.color, KdTokens.light.danger);
    });

    testWidgets('a long history scrolls inside a box of about eight rows', (tester) async {
      final env = await _pump(tester);
      await env.client.setAgentEnabled(true);
      for (var i = 0; i < 30; i++) {
        env.client.simulateAgentActivity(method: 'call-$i');
      }
      await _flush(tester);
      final box = tester.getSize(
        find.descendant(of: find.byType(SettingsPage), matching: find.byType(ListView)).last,
      );
      expect(box.height, lessThanOrEqualTo(8 * 44 + 2));
      expect(find.text('call-29'), findsOneWidget);
      expect(find.text('call-0'), findsNothing);
    });

    testWidgets('says when local input has paused the agent, and when it resumes', (tester) async {
      final env = await _pump(tester);
      await env.client.setAgentEnabled(true);
      env.client.simulateAgentPaused(true);
      await _flush(tester);
      expect(
        find.text("Someone is using this computer. The agent's mouse and keyboard are paused."),
        findsOneWidget,
      );

      env.client.simulateAgentPaused(false);
      await _flush(tester);
      expect(find.textContaining('Someone is using this computer'), findsNothing);
    });
  });

  testWidgets('reads in Chinese and dark without overflowing', (tester) async {
    final env = await _pump(
      tester,
      brightness: Brightness.dark,
      locale: const Locale('zh'),
      size: const Size(700, 7000),
    );
    await env.client.setAgentEnabled(true);
    env.client
      ..simulateAgentActivity(method: 'screenshot')
      ..simulateAgentActivity(method: 'exec', allowed: false)
      ..simulateAgentPaused(true);
    await _flush(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('发现与智能体'), findsOneWidget);
    expect(find.text('在局域网中可见'), findsOneWidget);
    expect(find.text('允许 AI 智能体使用这台电脑'), findsOneWidget);
    expect(find.text('智能体最近活动'), findsOneWidget);
    expect(find.text('检测到本机有人操作，智能体的鼠标键盘已暂停'), findsOneWidget);

    await tester.tap(find.byKey(_agent));
    await _flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Agent access is off'), findsNothing);
    expect(find.text('已关闭智能体访问，所有智能体会话已断开。'), findsOneWidget);
  });

  testWidgets('the risk dialog reads in Chinese and dark', (tester) async {
    await _pump(
      tester,
      brightness: Brightness.dark,
      locale: const Locale('zh'),
      size: const Size(700, 7000),
    );
    await tester.tap(find.byKey(_agent));
    await _settleDialog(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('允许 AI 智能体使用这台电脑？'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '允许智能体访问'), findsOneWidget);
  });
}
