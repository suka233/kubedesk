import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';
import 'package:kubedesk_desktop/features/session/app_windows/session_app_windows.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/multi_view_app.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../../windowing/fake_window_host.dart';
import '_seamless_harness.dart';

void main() {
  testWidgets('a window list drives the shell, popup placement, drag and close', (tester) async {
    final id = tester.view.viewId;
    const size = Size(801, 603);
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final host = FakeWindowHost(
      caps: const WindowCapabilities(platform: 'windows', multiView: true, mainViewId: -1),
      firstViewId: id,
    );
    final rig = SeamlessRig.create(
      host: host,
      session: SeamlessMac(titleBar: 100),
    );
    final workspace = Workspace(host: host);
    final settings = SettingsController.instance = SettingsController(
      MockKubeDeskClient(options: const MockOptions.test()),
    );
    addTearDown(workspace.dispose);
    addTearDown(settings.dispose);
    await workspace.init();
    await tester.pumpWidget(MultiViewApp(workspace: workspace), wrapWithView: false);
    expect(find.byType(AppWindowView), findsNothing);

    await rig.open(tester);
    final initial = <WindowGeometryChanged>[];
    final subscription = host.events.listen((event) {
      if (event is WindowGeometryChanged &&
          event.viewId == id &&
          rig.windows.windowById(1)?.viewId == null) {
        initial.add(event);
      }
    });
    addTearDown(subscription.cancel);
    await rig.list(tester, [
      window(1, width: 801, height: 603, active: true),
      popup(7, parent: 1, x: 100, y: 300),
    ]);

    expect(initial.single.screenPositionPx, const Offset(100, 100));
    expect(initial.single.resize?.contentSizePx, size);
    expect(rig.view(1), id);
    expect(find.byType(AppWindowView), findsOneWidget);
    expect(find.byType(WindowShell), findsNothing);
    expect(rig.windows.windowById(1)!.focused, isTrue);
    final menu = rig.windows.popups.single.viewId!;
    expect(rig.registry.builderFor(menu), isNotNull);
    expect(host.remoteAppSpecs[menu]!.ownerViewId, id);
    expect(host.remoteAppSpecs[menu]!.topLeft, const Offset(220, 652));

    const down = Offset(100, 12);
    const moved = Offset(135, 18);
    final hit = tester.hitTestOnBinding(down, viewId: id);
    tester.binding.dispatchEvent(
      PointerDownEvent(
        viewId: id,
        pointer: 17,
        kind: PointerDeviceKind.mouse,
        position: down,
        buttons: kPrimaryButton,
      ),
      hit,
    );
    await settle(tester);
    tester.binding.dispatchEvent(
      PointerMoveEvent(
        viewId: id,
        pointer: 17,
        kind: PointerDeviceKind.mouse,
        position: moved,
        delta: moved - down,
        buttons: kPrimaryButton,
      ),
      hit,
    );
    await settle(tester);
    expect(host.calls, contains('drag:$id'));
    expect(rig.windows.windowById(1)!.nativeDragging, isTrue);
    expect(rig.session.appViewPointerLog, isEmpty);

    // Only the runner reports the release. The next click works even without a hover.
    host.moved(id, const Offset(-90, 160));
    host.emit(WindowDragEnded(id));
    await settle(tester);
    expect(rig.windows.windowById(1)!.nativeDragging, isFalse);
    expect(rig.windows.popups.single.viewId, menu);
    expect(host.remoteAppSpecs[menu]!.topLeft, const Offset(30, 712));
    expect(host.calls, contains('update:$menu'));
    await tester.tapAt(const Offset(150, 160));
    await settle(tester);
    expect(
      rig.session.appViewPointerLog.map((item) {
        final (_, x, y, event) = item;
        return (x, y, (event as AppViewPointerButton).down);
      }),
      [(300, 320, true), (300, 320, false)],
    );

    host.closeRequested(id);
    await settle(tester);
    expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
    expect(rig.session.appViewWindows!.byId(1), isNotNull);
    expect(rig.session.subscribedDisplayIds, isEmpty);
    expect(host.remoteAppSpecs, isEmpty);
    expect(rig.registry.builderFor(menu), isNull);
    expect(find.byType(AppWindowView), findsNothing);
    await tester.pumpWidget(const ViewCollection(views: []), wrapWithView: false);
    await tester.pump(kAppWindowsEmptyEnd);
    await settle(tester);
  });
}
