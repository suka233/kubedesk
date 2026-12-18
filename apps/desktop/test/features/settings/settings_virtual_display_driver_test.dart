import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _row = ValueKey('settings-vdd');
const _state = ValueKey('settings-vdd-state');
const _install = ValueKey('settings-vdd-install');
const _remove = ValueKey('settings-vdd-remove');
const _confirm = ValueKey('vdd-confirm');

final _windows = TargetPlatformVariant.only(TargetPlatform.windows);

Finder _inDialog(Finder finder) => find.descendant(of: find.byType(Dialog), matching: finder);

Future<MockVirtualDisplayDriver> _page(
  WidgetTester tester, {
  VirtualDisplayDriverState state = VirtualDisplayDriverState.notInstalled,
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  Size size = const Size(940, 7000),
}) async {
  final env = await TestEnv.create(platform: DevicePlatform.windows, initial: settingsConfigured);
  final driver = env.client.mockVirtualDisplayDriver..simulateState(state);
  await pumpSettingsPage(tester, locale: locale, brightness: brightness, size: size);
  return driver;
}

String _pill(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byKey(_state), matching: find.byType(Text)))
    .single
    .data!;

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('the virtual display driver row', () {
    testWidgets('is below the switch of virtual displays, and says it is not installed', (
      tester,
    ) async {
      await _page(tester);
      expect(find.byKey(_row), findsOneWidget);
      expect(find.text('Virtual display driver'), findsOneWidget);
      expect(_pill(tester), 'Not installed');
      expect(find.byKey(_install), findsOneWidget);
      expect(find.byKey(_remove), findsNothing);
      final switchTop = tester
          .getTopLeft(find.byKey(const ValueKey('settings-remote-virtual-displays')))
          .dy;
      expect(tester.getTopLeft(find.byKey(_row)).dy, greaterThan(switchTop));
      // The switch points at it, rather than at KubeDesk's installer.
      expect(find.textContaining('it is installed in the row below'), findsOneWidget);
    }, variant: _windows);

    testWidgets('installs through the same explanation, and then offers Remove', (tester) async {
      final driver = await _page(tester);
      await tester.tap(find.byKey(_install));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Install the virtual display driver'), findsOneWidget);
      expect(
        _inDialog(find.textContaining('The private key is deleted right after')),
        findsOneWidget,
      );
      expect(driver.state, VirtualDisplayDriverState.notInstalled);

      await tester.tap(find.byKey(_confirm));
      await _settle(tester);
      expect(driver.state, VirtualDisplayDriverState.installed);
      expect(find.byType(Dialog), findsNothing);
      expect(_pill(tester), 'Installed');
      expect(find.byKey(_install), findsNothing);
      expect(find.byKey(_remove), findsOneWidget);
    }, variant: _windows);

    testWidgets('does not install when the explanation is cancelled', (tester) async {
      final driver = await _page(tester);
      await tester.tap(find.byKey(_install));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('vdd-cancel')));
      await _settle(tester);
      expect(driver.state, VirtualDisplayDriverState.notInstalled);
      expect(find.byType(Dialog), findsNothing);
    }, variant: _windows);

    testWidgets('asks before it removes, and says the certificate goes with it', (tester) async {
      final driver = await _page(tester, state: VirtualDisplayDriverState.installed);
      expect(_pill(tester), 'Installed');
      expect(find.byKey(_install), findsNothing);
      await tester.tap(find.byKey(_remove));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Remove the virtual display driver?'), findsOneWidget);
      expect(
        _inDialog(find.textContaining('the certificate made for it are deleted together')),
        findsOneWidget,
      );
      expect(_inDialog(find.textContaining('second screens and virtual displays')), findsOneWidget);
      expect(driver.state, VirtualDisplayDriverState.installed);

      await tester.tap(find.byKey(const ValueKey('vdd-cancel')));
      await _settle(tester);
      expect(driver.state, VirtualDisplayDriverState.installed);

      await tester.tap(find.byKey(_remove));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(_confirm));
      await _settle(tester);
      expect(driver.state, VirtualDisplayDriverState.notInstalled);
      expect(find.text('Virtual display driver removed'), findsOneWidget);
      expect(_pill(tester), 'Not installed');
      expect(find.byKey(_install), findsOneWidget);
    }, variant: _windows);

    testWidgets('a removal that failed says so, with the log, and the driver stays', (
      tester,
    ) async {
      final driver = await _page(tester, state: VirtualDisplayDriverState.installed);
      driver.simulateFailure(KdErrorCode.virtualDisplayRemoveFailed);
      await tester.tap(find.byKey(_remove));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(_confirm));
      await _settle(tester);

      expect(_inDialog(find.text('The driver wasn’t removed')), findsOneWidget);
      expect(_inDialog(find.text('virtual-display-install.log')), findsOneWidget);
      expect(find.byKey(const ValueKey('vdd-retry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('vdd-close')));
      await _settle(tester);
      expect(driver.state, VirtualDisplayDriverState.installed);
      expect(_pill(tester), 'Installed');
    }, variant: _windows);

    testWidgets('a dismissed Windows prompt during removal changes nothing', (tester) async {
      final driver = await _page(tester, state: VirtualDisplayDriverState.installed);
      driver.simulateFailure(KdErrorCode.cancelled);
      await tester.tap(find.byKey(_remove));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(_confirm));
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(driver.state, VirtualDisplayDriverState.installed);
    }, variant: _windows);

    testWidgets('while the driver is being worked on, it is told and cannot be pressed', (
      tester,
    ) async {
      final driver = await _page(tester);
      driver.simulateState(VirtualDisplayDriverState.busy);
      await tester.pump();
      await tester.pump();
      expect(_pill(tester), 'Working…');
      expect(tester.widget<OutlinedButton>(find.byKey(_install)).onPressed, isNull);
    }, variant: _windows);

    testWidgets('a copy with no driver to install shows the row as not available', (tester) async {
      await _page(tester, state: VirtualDisplayDriverState.unavailable);
      expect(find.byKey(_row), findsOneWidget);
      expect(_pill(tester), 'Not available');
      expect(find.byKey(_install), findsNothing);
      expect(find.byKey(_remove), findsNothing);
      expect(find.textContaining('Install KubeDesk with its installer first'), findsOneWidget);
    }, variant: _windows);

    testWidgets('reads in Chinese and dark in a narrow window', (tester) async {
      await _page(
        tester,
        locale: const Locale('zh'),
        brightness: Brightness.dark,
        size: const Size(480, 7000),
      );
      expect(find.text('虚拟显示驱动'), findsOneWidget);
      expect(_pill(tester), '未安装');
      expect(find.text('安装'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: _windows);

    for (final platform in [TargetPlatform.macOS, TargetPlatform.linux, TargetPlatform.android]) {
      testWidgets('is only on Windows, not on ${platform.name}', (tester) async {
        await TestEnv.create(initial: settingsConfigured);
        await pumpSettingsPage(tester);
        expect(find.byKey(_row), findsNothing);
        expect(find.text('Virtual display driver'), findsNothing);
      }, variant: TargetPlatformVariant.only(platform));
    }
  });
}
