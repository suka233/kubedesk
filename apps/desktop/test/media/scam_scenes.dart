import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/connect_card.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import 'recorder.dart';
import 'remote_desktop_scenes.dart' show openDemoSession;
import 'scene_support.dart';

const _squareWindow = Size(960, 720);

/// Scenes for the website slots `scam-warning` and `connect-paths`.
void registerScamScenes() {
  mediaScene(
    'scam-warning',
    const MediaSpec(
      size: _squareWindow,
      pixelRatio: 4 / 3,
      fps: 15,
      duration: Duration(milliseconds: 9600),
      posterAt: Duration(milliseconds: 2200),
    ),
    _scamWarning,
  );
  mediaScene(
    'connect-paths',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 8 / 7,
      fps: 15,
      duration: Duration(milliseconds: 11800),
      posterAt: Duration(milliseconds: 6000),
    ),
    _connectPaths,
  );
}

/// The first time somebody asks to control this computer: the warning, the
/// five second wait before Allow can be pressed, and Allow.
Future<void> _scamWarning(MediaRecorder run) async {
  final client = await run.startClient(DevicePlatform.macos);
  final home = await desktopShell(client, _squareWindow);
  final pending = ValueNotifier<MockIncomingRequest?>(null);
  addTearDown(pending.dispose);

  await mountDesktop(
    run,
    ValueListenableBuilder(
      valueListenable: pending,
      builder: (context, request, child) => Stack(
        fit: StackFit.expand,
        children: [
          child!,
          IgnorePointer(
            ignoring: request == null,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutCubic,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: Tween(begin: 0.97, end: 1.0).animate(animation),
                  child: child,
                ),
              ),
              child: request == null
                  ? const SizedBox.expand(key: ValueKey('none'))
                  : Stack(
                      key: const ValueKey('dialog'),
                      fit: StackFit.expand,
                      children: [
                        const ModalBarrier(color: Color(0x73101828)),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: FittedBox(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(KdTokens.rDialog),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x59101828),
                                      blurRadius: 40,
                                      offset: Offset(0, 16),
                                    ),
                                  ],
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(KdTokens.rDialog),
                                  child: SizedBox(
                                    width: 440,
                                    height: 830,
                                    child: Material(
                                      child: IncomingRequestPage(
                                        request: request,
                                        now: client.options.now,
                                        onClose: () => pending.value = null,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
      child: home,
    ),
  );
  await run.place(const Offset(850, 600));
  await run.wait(const Duration(milliseconds: 500));
  final request = client.simulateIncomingRequest(requireApproval: true, firstContact: true);
  pending.value = request;
  await run.tester.pump();

  final allow = find.byKey(const ValueKey('host-allow'));
  final labels = AppLocalizations.of(run.tester.element(allow));
  expect(request.firstContact, isTrue);
  expect(find.text(labels.hostAllowLocked(5)), findsOneWidget);
  await run.wait(const Duration(milliseconds: 5150));
  expect(find.text(labels.hostAllow), findsOneWidget);
  await run.clickOn(
    allow,
    travel: const Duration(milliseconds: 750),
    settle: const Duration(milliseconds: 380),
  );
  // Out of the way, so that no row of the page below shows a tooltip.
  await run.moveToPoint(const Offset(560, 36), duration: const Duration(milliseconds: 900));
  await run.wait(const Duration(milliseconds: 600));
  expect(request.approved, isTrue);
  expect(pending.value, isNull);
}

/// The route of a session as the toolbar tells it, and the path choice on the
/// home page that decides how routes are picked.
Future<void> _connectPaths(MediaRecorder run) async {
  final client = await run.startClient(DevicePlatform.macos);
  await mountDesktop(run, await desktopShell(client, kLaptopWindow));
  final session = await openDemoSession(run, client, DevicePlatform.windows);
  SessionViewState.of(session).toolbarPinned = true;
  run.beforeFrame = session.debugRenderFrame;
  await run.tester.pump();
  await run.place(const Offset(760, 330));
  await run.wait(const Duration(milliseconds: 500));

  final info = find.descendant(
    of: find.byType(SessionToolbar),
    matching: find.byIcon(Icons.info_outline_rounded),
  );
  await run.clickOn(info, settle: const Duration(milliseconds: 250));
  await run.wait(const Duration(milliseconds: 1800));
  session.simulateDirectRoute(DirectRoute.internet);
  await run.wait(const Duration(milliseconds: 1800));
  session.simulateStatsDegrade(webSocket: false);
  await run.wait(const Duration(milliseconds: 1800));

  // Back to the home page: the choice that lets the app pick the route.
  await run.tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await run.wait(const Duration(milliseconds: 300));
  final homeTab = find.byIcon(Icons.home_rounded);
  await run.clickOn(homeTab.first, settle: const Duration(milliseconds: 250));
  await run.wait(const Duration(milliseconds: 400));
  final card = find.byType(ConnectCard);
  final labels = AppLocalizations.of(run.tester.element(card));
  final auto = find.descendant(of: card, matching: find.text(labels.homePathAuto));
  await run.moveTo(auto, duration: const Duration(milliseconds: 700));
  await run.wait(const Duration(milliseconds: 1500));
  expect(find.byType(ConnectCard), findsOneWidget);
}
