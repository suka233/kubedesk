import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/settings_accept.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

ApprovalMode _shown(WidgetTester tester) =>
    tester.widget<AcceptModeOptions>(find.byType(AcceptModeOptions)).value;

Finder _option(ApprovalMode m) => find.byKey(ValueKey('settings-accept-${m.name}'));

void main() {
  testWidgets('shows the three ways with the recommended one selected by default', (tester) async {
    await TestEnv.create(initial: settingsConfigured);
    await pumpSettingsPage(tester);
    expect(find.text('How to accept connections'), findsOneWidget);
    expect(
      find.text('Fixed password connects directly; one-time passwords need confirmation'),
      findsOneWidget,
    );
    expect(find.text('Connect directly when the password is correct'), findsOneWidget);
    expect(find.text('Always ask me to confirm'), findsOneWidget);
    expect(find.text('Recommended'), findsOneWidget);
    expect(_shown(tester), ApprovalMode.fixedPasswordDirect);
    expect(find.byKey(const ValueKey('settings-accept-managed')), findsNothing);
  });

  testWidgets('each choice saves its own mode', (tester) async {
    final env = await TestEnv.create(initial: settingsConfigured);
    await pumpSettingsPage(tester);
    for (final m in [
      ApprovalMode.passwordDirect,
      ApprovalMode.alwaysConfirm,
      ApprovalMode.fixedPasswordDirect,
    ]) {
      await tester.tap(_option(m));
      await tester.pump();
      expect(env.settings.value.approvalMode, m);
      expect((await env.client.loadSettings()).approvalMode, m);
      expect(_shown(tester), m);
    }
  });

  testWidgets('an option can be chosen with the keyboard', (tester) async {
    final env = await TestEnv.create(initial: settingsConfigured);
    await pumpSettingsPage(tester);
    final focus = find
        .descendant(
          of: find.descendant(
            of: _option(ApprovalMode.alwaysConfirm),
            matching: find.byType(FocusableActionDetector),
          ),
          matching: find.byType(Focus),
        )
        .first;
    Focus.of(
      tester.element(find.descendant(of: focus, matching: find.byType(GestureDetector)).first),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(env.settings.value.approvalMode, ApprovalMode.alwaysConfirm);
  });

  testWidgets('an administrator-fixed mode is shown disabled with a label', (tester) async {
    final env = await TestEnv.create(
      initial: settingsConfigured.copyWith(approvalMode: ApprovalMode.alwaysConfirm),
    );
    env.client.simulateHostSecurity(const HostSecuritySettings(managed: {'approvalMode'}));
    await pumpSettingsPage(tester);
    expect(find.byKey(const ValueKey('settings-accept-managed')), findsOneWidget);
    expect(find.text('Required by your administrator'), findsOneWidget);
    expect(_shown(tester), ApprovalMode.alwaysConfirm);

    await tester.tap(_option(ApprovalMode.passwordDirect));
    await tester.pump();
    expect(env.settings.value.approvalMode, ApprovalMode.alwaysConfirm);
    expect(find.text('Enter your PIN to unlock settings'), findsNothing);
  });

  testWidgets('the label appears when the administrator fixes it while the page is open', (
    tester,
  ) async {
    final env = await TestEnv.create(initial: settingsConfigured);
    await pumpSettingsPage(tester);
    expect(find.byKey(const ValueKey('settings-accept-managed')), findsNothing);
    env.client.simulateHostSecurity(const HostSecuritySettings(managed: {'approvalMode'}));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-accept-managed')), findsOneWidget);
  });

  testWidgets('reads in Chinese and dark', (tester) async {
    await TestEnv.create(initial: settingsConfigured);
    await pumpSettingsPage(
      tester,
      size: const Size(480, 7000),
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    expect(find.text('固定密码直接连接，一次性密码需要确认'), findsOneWidget);
    expect(find.text('密码正确就直接连接'), findsOneWidget);
    expect(find.text('每次都需要我确认'), findsOneWidget);
    expect(find.text('推荐'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
