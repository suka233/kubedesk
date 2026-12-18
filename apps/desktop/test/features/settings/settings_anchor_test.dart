import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _switch = ValueKey('settings-remote-virtual-displays');
const _marker = ValueKey('settings-anchor-marker');

double _scrolled(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable)).first,
    )
    .position
    .pixels;

double _glow(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(find.byKey(_marker));
  return (box.decoration as BoxDecoration).color!.a;
}

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  setUp(HomeNavigation.reset);
  tearDown(HomeNavigation.reset);

  group('opening the settings at a setting', () {
    testWidgets('a page that is already open scrolls there, and marks it once', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, size: const Size(940, 600));
      expect(_scrolled(tester), 0);
      expect(_glow(tester), 0);

      HomeNavigation.openSettings(at: SettingsItem.remoteVirtualDisplays);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // It glides rather than jumps.
      expect(_scrolled(tester), greaterThan(0));
      await tester.pump(const Duration(milliseconds: 400));
      final rect = tester.getRect(find.byKey(_switch));
      expect(rect.top, greaterThan(0));
      expect(rect.bottom, lessThan(600));
      expect(_glow(tester), greaterThan(0.5));
      expect(HomeNavigation.settingsTarget.value, isNull);

      await tester.pumpAndSettle();
      expect(_glow(tester), 0);
      expect(find.byKey(_switch), findsOneWidget);
    }, variant: mac);

    testWidgets('a user who scrolled away is not pulled back by a rebuild', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      HomeNavigation.openSettings(at: SettingsItem.remoteVirtualDisplays);
      await pumpSettingsPage(tester, size: const Size(940, 600));
      final arrived = _scrolled(tester);
      expect(arrived, greaterThan(0));

      await tester.drag(find.byType(SettingsPage), const Offset(0, 400));
      await tester.pumpAndSettle();
      final away = _scrolled(tester);
      expect(away, lessThan(arrived));

      // The settings rebuild (any change does that); the request was taken and is not repeated.
      await tester.pumpWidget(
        harness(SettingsPage(onBack: () {}), locale: const Locale('en')),
      );
      await tester.pumpAndSettle();
      expect(_scrolled(tester), away);
    }, variant: mac);

    testWidgets('the switch stays usable while it is marked', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      HomeNavigation.openSettings(at: SettingsItem.remoteVirtualDisplays);
      await pumpSettingsPage(tester, size: const Size(940, 600));
      expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isFalse);

      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(_switch));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.allowRemoteVirtualDisplays, isTrue);
    }, variant: mac);

    testWidgets('a page opened without a setting stays at the top, unmarked', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      HomeNavigation.openSettings();
      await pumpSettingsPage(tester, size: const Size(940, 600));
      expect(_scrolled(tester), 0);
      expect(_glow(tester), 0);
    }, variant: mac);

    testWidgets(
      'on a system without the switch the request is left unanswered, harmlessly',
      (
        tester,
      ) async {
        await TestEnv.create(initial: settingsConfigured);
        HomeNavigation.openSettings(at: SettingsItem.remoteVirtualDisplays);
        await pumpSettingsPage(tester, size: const Size(940, 600));
        expect(find.byKey(_switch), findsNothing);
        expect(_scrolled(tester), 0);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  });
}
