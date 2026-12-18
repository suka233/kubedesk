import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '_harness.dart';

const _switch = ValueKey('peer-second-screen-switch');

/// A Mac whose second screen the core refuses to change, for [code].
class _RefusingMac extends MockRemoteSession {
  _RefusingMac({this.code = KdErrorCode.secondScreenRejected})
    : super(
        options: const MockOptions.test(remoteVirtualDisplays: true),
        sessionId: 'mac-2',
        peerId: 'office-mac',
        peerName: 'Office Mac',
        peerPlatform: DevicePlatform.macos,
      );

  final String code;

  @override
  Future<void> setPeerAlsoSecondScreen(bool on, {SecondScreenSide? side}) =>
      on ? Future.error(KdError(code)) : super.setPeerAlsoSecondScreen(on, side: side);
}

/// A mock Mac that can be a second screen, in a session of a computer that can host one.
Future<(MockRemoteSession, MockKubeDeskClient)> _pump(
  WidgetTester tester, {
  DevicePlatform peer = DevicePlatform.macos,
  bool hostSupported = true,
  String? hostReason,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final client = MockKubeDeskClient(
    options: MockOptions.test(
      platform: hostSupported ? DevicePlatform.macos : DevicePlatform.linux,
      remoteVirtualDisplays: true,
    ),
  );
  if (hostReason != null) client.mockSecondScreen.simulateHostSupport(hostReason);
  final s = MockRemoteSession(
    options: const MockOptions.test(remoteVirtualDisplays: true),
    sessionId: 'mac-1',
    peerId: 'office-mac',
    peerName: 'Office Mac',
    peerPlatform: peer,
  )..configureSecondScreen(client.mockSecondScreen);
  s.simulatePermissions({SessionPermission.view, SessionPermission.input});
  addTearDown(s.close);
  tester.view.display.size = const Size(1920, 1080);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    brightness: brightness,
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  await tester.pump();
  return (s, client);
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
  // What the session reports reaches the screen with the frame after the report.
  await tester.pump();
}

void main() {
  testWidgets('a controlled Mac that can be a second screen gets the switch in the display menu', (
    tester,
  ) async {
    await _pump(tester);
    await _openMenu(tester);
    expect(find.byKey(_switch), findsOneWidget);
    expect(find.text('Also use Office Mac as a second screen'), findsOneWidget);
    expect(
      find.text('The screen of Office Mac shows an extra screen of this computer.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('peer-second-screen-side')), findsOneWidget);
  });

  testWidgets('a peer that cannot be a second screen has no switch', (tester) async {
    await _pump(tester, peer: DevicePlatform.linux);
    // Nothing else is in the menu either, so there is no menu to open.
    expect(find.byKey(_switch), findsNothing);
  });

  testWidgets('turning it on asks the session, with the side chosen before', (tester) async {
    final (s, _) = await _pump(tester);
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('peer-second-screen-side')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('peer-second-screen-side-left')));
    await tester.pump(const Duration(milliseconds: 400));

    await _openMenu(tester);
    await tester.tap(find.byKey(_switch));
    // The mock takes a step to set the screen up.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final reported = await tester.runAsync(() => s.peerSecondScreenChanges.first);
    expect(reported, isTrue);

    await _openMenu(tester);
    final item = tester.widget<Switch>(
      find.descendant(of: find.byKey(_switch), matching: find.byType(Switch)),
    );
    expect(item.value, isTrue);
  });

  testWidgets('turning it off ends the companion', (tester) async {
    final (s, _) = await _pump(tester);
    await tester.runAsync(() => s.setPeerAlsoSecondScreen(true));
    await _openMenu(tester);
    await tester.tap(find.byKey(_switch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final reported = await tester.runAsync(() => s.peerSecondScreenChanges.first);
    expect(reported, isFalse);
  });

  testWidgets('goes with the session', (tester) async {
    final (s, _) = await _pump(tester);
    await tester.runAsync(s.close);
    await tester.pump();
    expect(find.byKey(_switch), findsNothing);
  });

  testWidgets('says when it could not be changed', (tester) async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(platform: DevicePlatform.macos, remoteVirtualDisplays: true),
    );
    final s = _RefusingMac()..configureSecondScreen(client.mockSecondScreen);
    s.simulatePermissions({SessionPermission.view, SessionPermission.input});
    addTearDown(s.close);
    tester.view.display.size = const Size(1920, 1080);
    await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
    SessionViewState.of(s).toolbarPinned = true;
    await tester.pump();
    await _openMenu(tester);
    await tester.tap(find.byKey(_switch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text("Couldn't change the second screen. Try again."), findsOneWidget);
  });

  testWidgets('says where to install the driver when this computer has none', (tester) async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(platform: DevicePlatform.macos, remoteVirtualDisplays: true),
    );
    final s = _RefusingMac(code: KdErrorCode.secondScreenNoDriver)
      ..configureSecondScreen(client.mockSecondScreen);
    s.simulatePermissions({SessionPermission.view, SessionPermission.input});
    addTearDown(s.close);
    tester.view.display.size = const Size(1920, 1080);
    await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
    SessionViewState.of(s).toolbarPinned = true;
    await tester.pump();
    await _openMenu(tester);
    await tester.tap(find.byKey(_switch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.text(
        'This computer has no virtual display driver yet. Install it in Nearby devices › Second screen.',
      ),
      findsOneWidget,
    );
    expect(find.text("Couldn't change the second screen. Try again."), findsNothing);
  });

  testWidgets('has no switch while this computer cannot host a screen for lack of the driver', (
    tester,
  ) async {
    await _pump(tester, hostReason: 'noDriver');
    // The core does not offer it then; the page of Nearby devices is where the driver is
    // installed. The menu has the displays of the other computer, and not the switch.
    await _openMenu(tester);
    expect(find.byKey(_switch), findsNothing);
    expect(find.byKey(const ValueKey('peer-second-screen-side')), findsNothing);
  });
}
