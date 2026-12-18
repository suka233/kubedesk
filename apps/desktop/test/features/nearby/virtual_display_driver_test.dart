import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_card.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_texts.dart';
import 'package:kubedesk_desktop/features/nearby/virtual_display_driver_texts.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '_nearby_env.dart';

const _install = ValueKey('second-install-driver');
const _confirm = ValueKey('vdd-confirm');
const _banner = ValueKey('second-host-support');

/// The card of the Nearby devices page on a Windows computer whose driver is [state].
Future<MockVirtualDisplayDriver> _card(
  WidgetTester tester, {
  VirtualDisplayDriverState state = VirtualDisplayDriverState.notInstalled,
  Locale? locale,
}) async {
  final env = await NearbyEnv.create(
    tester,
    fake: false,
    options: const MockOptions.test(platform: DevicePlatform.windows),
  );
  if (locale?.languageCode == 'zh') await env.useChineseAndDark(tester);
  await pumpNearby(
    tester,
    const SingleChildScrollView(child: SecondScreenFeatureCard()),
    size: const Size(1180, 900),
  );
  final driver = env.client.mockVirtualDisplayDriver;
  driver.simulateState(state);
  if (state == VirtualDisplayDriverState.unavailable) {
    // A computer with no driver to install: the support still says it is missing.
    env.client.mockSecondScreen.simulateHostSupport('noDriver');
  }
  await flush(tester);
  return driver;
}

/// The card with a driver of its own, whose install is held until the test lets it go.
Future<void> _cardWith(WidgetTester tester, VirtualDisplayDriverApi driver) async {
  final env = await NearbyEnv.create(
    tester,
    fake: false,
    options: const MockOptions.test(platform: DevicePlatform.windows),
  );
  await pumpNearby(
    tester,
    SingleChildScrollView(child: SecondScreenFeatureCard(driver: driver)),
    size: const Size(1180, 900),
  );
  env.client.mockSecondScreen.simulateHostSupport('noDriver');
  await flush(tester);
}

class _HeldDriver implements VirtualDisplayDriverApi {
  final _changes = StreamController<VirtualDisplayDriverState>.broadcast();
  VirtualDisplayDriverState _state = VirtualDisplayDriverState.notInstalled;
  Completer<void>? _pending;
  int installs = 0;

  @override
  VirtualDisplayDriverState get state => _state;

  @override
  Stream<VirtualDisplayDriverState> get stateChanges => Stream.multi((output) {
    final sub = _changes.stream.listen(output.add, onDone: output.close);
    output.add(_state);
    output.onCancel = sub.cancel;
  });

  void _set(VirtualDisplayDriverState state) {
    _state = state;
    _changes.add(state);
  }

  @override
  Future<void> install() async {
    installs++;
    _set(VirtualDisplayDriverState.busy);
    _pending = Completer<void>();
    await _pending!.future;
  }

  @override
  Future<void> remove() => throw UnimplementedError();

  /// Windows has answered: the driver is in.
  void finish() {
    _set(VirtualDisplayDriverState.installed);
    _pending!.complete();
  }
}

Finder _inDialog(Finder finder) => find.descendant(of: find.byType(Dialog), matching: finder);

Future<void> _pressInstall(WidgetTester tester) async {
  await tester.tap(find.byKey(_install));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('a computer without the driver', () {
    testWidgets('offers to install it, and no longer sends the person to Settings', (tester) async {
      await _card(tester);
      expect(find.byKey(_banner), findsOneWidget);
      expect(find.text('The virtual display driver is not installed'), findsOneWidget);
      expect(find.byKey(_install), findsOneWidget);
      expect(find.text('Install driver'), findsOneWidget);
      expect(find.byKey(const ValueKey('second-open-settings')), findsNothing);
      expect(find.textContaining('It is installed with KubeDesk'), findsNothing);
      expect(find.textContaining('repair KubeDesk'), findsNothing);
      expect(tester.widget<FilledButton>(find.byKey(_install)).onPressed, isNotNull);
    });

    testWidgets('says what installing does before anything is installed', (tester) async {
      final driver = await _card(tester);
      await _pressInstall(tester);

      expect(find.text('Install the virtual display driver'), findsOneWidget);
      expect(
        _inDialog(find.textContaining('extra screens, which second screens use')),
        findsOneWidget,
      );
      expect(_inDialog(find.textContaining('only for this driver')), findsOneWidget);
      expect(
        _inDialog(find.textContaining('The private key is deleted right after')),
        findsOneWidget,
      );
      expect(
        _inDialog(find.textContaining('list of certificates this computer trusts')),
        findsOneWidget,
      );
      expect(_inDialog(find.textContaining('uninstall KubeDesk')), findsOneWidget);
      expect(
        _inDialog(find.textContaining('Windows asks for administrator permission')),
        findsOneWidget,
      );
      // Nothing was asked of the driver yet.
      expect(driver.state, VirtualDisplayDriverState.notInstalled);

      await tester.tap(find.byKey(const ValueKey('vdd-cancel')));
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(driver.state, VirtualDisplayDriverState.notInstalled);
      expect(find.byKey(_install), findsOneWidget);
    });

    testWidgets('installs after the person agrees, and the card becomes usable', (tester) async {
      final driver = await _card(tester);
      await _pressInstall(tester);
      await tester.tap(find.byKey(_confirm));
      await _settle(tester);

      expect(driver.state, VirtualDisplayDriverState.installed);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Virtual display driver installed'), findsOneWidget);
      // The support was refreshed with it: the banner is gone, and devices are offered.
      expect(find.byKey(_banner), findsNothing);
      expect(find.text('Use another device as a second screen'), findsOneWidget);
    });

    testWidgets('shows that it is working, and cannot be pressed twice', (tester) async {
      final driver = await _card(tester);
      // Another part of the app (or a second window) is installing it now.
      driver.simulateState(VirtualDisplayDriverState.busy);
      await flush(tester);
      expect(find.text('Installing…'), findsOneWidget);
      expect(find.text('Install driver'), findsNothing);
      expect(tester.widget<FilledButton>(find.byKey(_install)).onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.byKey(_install), warnIfMissed: false);
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('keeps the dialog on its working step until Windows has answered', (tester) async {
      final held = _HeldDriver();
      await _cardWith(tester, held);
      await _pressInstall(tester);
      await tester.tap(find.byKey(_confirm));
      await tester.pump();
      expect(held.installs, 1);
      expect(_inDialog(find.text('Installing the virtual display driver…')), findsOneWidget);
      expect(find.byKey(_confirm), findsNothing);
      expect(find.byKey(const ValueKey('vdd-cancel')), findsNothing);
      // Neither Escape nor a click outside gives up on it.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tapAt(const Offset(4, 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsOneWidget);

      held.finish();
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Virtual display driver installed'), findsOneWidget);
    });

    testWidgets('a dismissed Windows prompt leaves everything as it was, quietly', (tester) async {
      final driver = await _card(tester);
      driver.simulateFailure(KdErrorCode.cancelled);
      await _pressInstall(tester);
      await tester.tap(find.byKey(_confirm));
      await _settle(tester);

      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('wasn’t'), findsNothing);
      expect(driver.state, VirtualDisplayDriverState.notInstalled);
      expect(tester.widget<FilledButton>(find.byKey(_install)).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a policy that refuses the certificate is explained, with the log', (tester) async {
      final driver = await _card(tester);
      driver.simulateFailure(KdErrorCode.virtualDisplayCertificateDenied);
      await _pressInstall(tester);
      await tester.tap(find.byKey(_confirm));
      await _settle(tester);

      expect(_inDialog(find.text('Windows didn’t accept the certificate')), findsOneWidget);
      expect(_inDialog(find.textContaining('company or organisation')), findsOneWidget);
      expect(_inDialog(find.textContaining('Contact your administrator')), findsOneWidget);
      expect(_inDialog(find.text('virtual-display-install.log')), findsOneWidget);
      // Asking again does not change a policy: only Close.
      expect(find.byKey(const ValueKey('vdd-retry')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('vdd-close')));
      await _settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(driver.state, VirtualDisplayDriverState.notInstalled);
      expect(find.byKey(_install), findsOneWidget);
    });

    testWidgets('a failed install says where the log is, and can be tried again', (tester) async {
      final driver = await _card(tester);
      driver.simulateFailure(KdErrorCode.virtualDisplayInstallFailed);
      await _pressInstall(tester);
      await tester.tap(find.byKey(_confirm));
      await _settle(tester);

      expect(_inDialog(find.text('The driver wasn’t installed')), findsOneWidget);
      expect(_inDialog(find.text('virtual-display-install.log')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      await tester.tap(find.byKey(const ValueKey('vdd-retry')));
      await _settle(tester);
      expect(driver.state, VirtualDisplayDriverState.installed);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byKey(_banner), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      await _card(tester, locale: const Locale('zh'));
      expect(find.text('还没有安装虚拟显示驱动'), findsOneWidget);
      expect(find.text('安装驱动'), findsOneWidget);
      await _pressInstall(tester);
      expect(find.text('安装虚拟显示驱动'), findsOneWidget);
      expect(_inDialog(find.textContaining('给副屏用')), findsOneWidget);
      expect(_inDialog(find.textContaining('签完马上删掉私钥')), findsOneWidget);
      expect(_inDialog(find.textContaining('放进系统的受信任列表')), findsOneWidget);
      expect(_inDialog(find.textContaining('一起删掉')), findsOneWidget);
      expect(_inDialog(find.textContaining('请求管理员权限')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('a copy that has no driver to install', () {
    testWidgets('says to install KubeDesk first, with no button', (tester) async {
      await _card(tester, state: VirtualDisplayDriverState.unavailable);
      expect(find.byKey(_banner), findsOneWidget);
      expect(find.text('The virtual display driver is not installed'), findsOneWidget);
      expect(find.textContaining('Install KubeDesk with its installer first'), findsOneWidget);
      expect(find.byKey(_install), findsNothing);
      expect(find.byKey(const ValueKey('second-open-settings')), findsNothing);
    });
  });

  group('what is told', () {
    final l = lookupAppLocalizations(const Locale('en'));

    test('the log path is what follows "Log:"', () {
      expect(
        driverLogPath(
          r'Virtual display setup returned 7. Log: C:\Program Files\KubeDesk\setup.log',
        ),
        r'C:\Program Files\KubeDesk\setup.log',
      );
      expect(driverLogPath('No log in this one'), isNull);
      expect(driverLogPath('Log: '), isNull);
      expect(driverLogPath(''), isNull);
    });

    test('every error of the driver has its words, and a dismissed prompt has none', () {
      for (final removing in [false, true]) {
        expect(
          describeDriverFailure(l, const KdError(KdErrorCode.cancelled), removing: removing),
          isNull,
        );
      }
      for (final code in [
        KdErrorCode.virtualDisplayCertificateDenied,
        KdErrorCode.virtualDisplayInstallFailed,
        KdErrorCode.virtualDisplayRemoveFailed,
        KdErrorCode.virtualDisplayUnavailable,
        'busy',
        'something-else',
      ]) {
        final info = describeDriverFailure(l, KdError(code, 'x. Log: a.log'), removing: false)!;
        expect(info.title, isNotEmpty, reason: code);
        expect(info.body, isNotEmpty, reason: code);
      }
      expect(
        describeDriverFailure(l, StateError('odd'), removing: true)!.title,
        'The driver wasn’t removed',
      );
    });

    test(
      'a driver that is not installed, but can be, is offered; otherwise the step is KubeDesk',
      () {
        for (final state in [
          VirtualDisplayDriverState.notInstalled,
          VirtualDisplayDriverState.busy,
          VirtualDisplayDriverState.installed,
        ]) {
          final info = describeHostSupport(l, 'noDriver', driver: state);
          expect(info.installsDriver, isTrue, reason: state.name);
          expect(info.opensSettings, isFalse, reason: state.name);
        }
        for (final state in [null, VirtualDisplayDriverState.unavailable]) {
          final info = describeHostSupport(l, 'noDriver', driver: state);
          expect(info.installsDriver, isFalse);
          expect(info.opensSettings, isFalse);
          expect(info.body, contains('Install KubeDesk'));
        }
      },
    );
  });
}
