import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart' show MockOptions;
import 'package:kubedesk_desktop/features/files/format_utils.dart';
import 'package:kubedesk_desktop/features/host/host_control_pill.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';
import 'package:kubedesk_desktop/windowing/multi_view_app.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../windowing/fake_window_host.dart';
import '_frame_meter.dart';
import '_host_harness.dart';

/// What the interface of a computer that is controlled costs while nothing on
/// the screen is touched: two people control it, and the pointer rests. The
/// frames are counted for ten seconds of a 60 Hz screen (see [FrameMeter]); the
/// numbers are printed so that the cost can be compared from one change to the
/// next, and the tests keep it from creeping back.
const _span = Duration(seconds: 10);

/// A pulsing dot moves in about fifteen steps a second and the clock of the
/// elapsed time once; this leaves room for the rest of the screen.
const _shownBudget = 170;

/// What the native layer sends while two people control the computer, at the
/// pace of the mock that the application runs with `--mock`: an update of each
/// session (its traffic) every two seconds and what its controller does every
/// two and a half. Cancel the timers before the test ends.
List<Timer> _nativeFlow(HostSpyClient client) => [
  Timer.periodic(const Duration(seconds: 2), (_) {
    for (final session in client.currentHostSessions) {
      client.simulateHostVirtualDisplay(session.sessionId, null);
    }
  }),
  Timer.periodic(const Duration(milliseconds: 2500), (_) {
    for (final session in client.currentHostSessions) {
      client.simulateHostActivity(session.sessionId, HostActivityKind.input);
    }
  }),
];

void _twoControllers(HostSpyClient client) {
  client
    ..simulateHostSession(controllerName: 'Alex Chen', controllerPlatform: DevicePlatform.windows)
    ..simulateHostSession(controllerName: 'Sam Rivera', controllerPlatform: DevicePlatform.macos);
}

/// Lets the entrances of what was just shown play out.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _report(String what, FrameMeter meter) {
  // The numbers are the point of the measurement.
  // ignore: avoid_print
  print(
    'frames in 10 s, $what: ${meter.frames} (a typical frame paints '
    '${meter.typicalPaints} objects, the largest ${meter.mostPaints})',
  );
}

/// The main window of the application, with the pill and the home page, as the
/// only window of the test.
Future<HostEnv> _pumpMainWindow(WidgetTester tester) async {
  final env = await HostEnv.create(tester);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(800, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiViewApp(
      workspace: env.workspace,
      controlNoteBuilder: (_, place) => HostControlPill(place: place),
    ),
    wrapWithView: false,
  );
  _twoControllers(env.client);
  await _settle(tester);
  return env;
}

/// The small window that tells who controls the computer, as the only window of
/// the test, opened the way the application opens it.
Future<({FakeWindowHost host, HostPanelController panel})> _pumpControlWindow(
  WidgetTester tester, {
  bool expanded = false,
}) async {
  final client = HostSpyClient(options: const MockOptions.test());
  KubeDeskClient.instance = client;
  await tester.runAsync(() => client.start(dataDir: '.'));
  client.setSystemPermissions(
    const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
  );
  addTearDown(client.dispose);
  final settings = SettingsController.instance = SettingsController(client);
  await tester.runAsync(settings.load);
  // The first window that the workspace opens is the one view of the test.
  final host = FakeWindowHost(
    caps: const WindowCapabilities(platform: 'macos', multiView: true, mainViewId: -1),
    firstViewId: tester.view.viewId,
  );
  final workspace = Workspace.instance = Workspace(host: host);
  addTearDown(workspace.dispose);
  await tester.runAsync(workspace.init);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(420, 700);
  addTearDown(tester.view.reset);
  final panel = HostPanelController(
    client: client,
    workspace: workspace,
    l10n: () => lookupAppLocalizations(const Locale('en')),
    topLeftFor: (_) => const Offset(900, 60),
  );
  addTearDown(panel.dispose);
  await tester.pumpWidget(MultiViewApp(workspace: workspace), wrapWithView: false);
  panel.start();
  _twoControllers(client);
  if (expanded) panel.toggleCollapsed();
  await _settle(tester);
  expect(workspace.auxWindows, hasLength(1), reason: 'the control window opened');
  return (host: host, panel: panel);
}

void main() {
  group('the main window of a computer that is controlled', () {
    testWidgets('shown: only the pulse moves, in a few frames a second', (tester) async {
      await _pumpMainWindow(tester);
      final meter = FrameMeter(tester);
      await meter.framesIn(_span);
      _report('main window shown', meter);

      expect(
        meter.frames,
        inInclusiveRange(100, _shownBudget),
        reason: 'no frame at every refresh',
      );
      // A pulse repaints its dot, not the page it sits on.
      expect(meter.typicalPaints, lessThan(10));
    });

    testWidgets('hidden in the tray or minimized: no frame at all', (tester) async {
      final env = await _pumpMainWindow(tester);
      final meter = FrameMeter(tester);
      env.host.emit(const WindowVisibilityChanged(0, false));
      await _settle(tester);
      await meter.framesIn(_span);
      _report('main window hidden', meter);

      expect(meter.frames, 0);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      expect(SchedulerBinding.instance.transientCallbackCount, 0);
    });

    testWidgets('hidden, with the events of the native layer flowing: only what they '
        'change is drawn', (tester) async {
      final env = await _pumpMainWindow(tester);
      final meter = FrameMeter(tester);
      final flow = _nativeFlow(env.client);
      env.host.emit(const WindowVisibilityChanged(0, false));
      await _settle(tester);
      await meter.framesIn(_span);
      _report('main window hidden, events flowing', meter);
      for (final timer in flow) {
        timer.cancel();
      }

      // No pulse and no clock: the traffic of two sessions every two seconds
      // and what their controllers do is all there is.
      expect(meter.frames, lessThanOrEqualTo(25));
    });

    testWidgets('shown again: moves again, and tells the time of now', (tester) async {
      final env = await _pumpMainWindow(tester);
      final meter = FrameMeter(tester);
      final session = env.client.currentHostSessions.first;
      final since = find.byKey(ValueKey('host-card-since-${session.sessionId}'));
      String shown() => tester.widget<Text>(since).data!.split(' · ').last;

      env.host.emit(const WindowVisibilityChanged(0, false));
      await _settle(tester);
      final before = shown();
      expect(await meter.framesIn(const Duration(seconds: 20)), 0);
      expect(shown(), before, reason: 'nobody sees it, so it is not kept up to date');

      env.host.emit(const WindowVisibilityChanged(0, true));
      await tester.pump();
      await tester.pump();
      expect(
        shown(),
        formatDuration(
          lookupAppLocalizations(const Locale('en')),
          SecondClock.currentTime().difference(session.startedAt),
        ),
      );
      expect(shown(), isNot(before));
      expect(await meter.framesIn(const Duration(seconds: 2)), greaterThan(20));
    });
  });

  group('the control window', () {
    testWidgets('shown: only the pulse moves, in a few frames a second', (tester) async {
      await _pumpControlWindow(tester);
      final meter = FrameMeter(tester);
      await meter.framesIn(_span);
      _report('control window shown', meter);

      expect(meter.frames, inInclusiveRange(100, _shownBudget));
      expect(meter.typicalPaints, lessThan(10));
    });

    testWidgets('expanded: the same', (tester) async {
      await _pumpControlWindow(tester, expanded: true);
      final meter = FrameMeter(tester);
      await meter.framesIn(_span);
      _report('control window expanded', meter);

      expect(meter.frames, inInclusiveRange(100, _shownBudget));
      expect(meter.typicalPaints, lessThan(10));
    });

    testWidgets('minimized or hidden, as the runner reports: no frame at all', (tester) async {
      final rig = await _pumpControlWindow(tester);
      final meter = FrameMeter(tester);
      final viewId = rig.panel.viewId!;
      rig.host.emit(WindowVisibilityChanged(viewId, false));
      await _settle(tester);
      await meter.framesIn(_span);
      _report('control window hidden', meter);

      expect(meter.frames, 0);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);

      rig.host.emit(WindowVisibilityChanged(viewId, true));
      await tester.pump();
      await tester.pump();
      expect(await meter.framesIn(const Duration(seconds: 2)), greaterThan(20));
    });

    testWidgets('with fewer animations asked for: the pulse stands still', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await _pumpControlWindow(tester);
      final meter = FrameMeter(tester);
      await meter.framesIn(_span);
      _report('control window, fewer animations', meter);

      // Only the clock of the elapsed time.
      expect(meter.frames, lessThanOrEqualTo(12));
    });
  });
}
