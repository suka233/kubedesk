import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/connect_card.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/toolbar_dock.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import 'recorder.dart';
import 'scene_support.dart';

/// The other computer's confirmation window, shown as a small inset on top of
/// the controller's screen while the connection waits for it.
class HostInset extends StatelessWidget {
  const HostInset({
    super.key,
    required this.shown,
    required this.title,
    required this.badge,
    required this.page,
    this.width = 320,
  });

  final ValueListenable<bool> shown;
  final String title;
  final String badge;
  final Widget? page;
  final double width;

  static const _pageSize = Size(440, 620);

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final scale = width / _pageSize.width;
    return ValueListenableBuilder<bool>(
      valueListenable: shown,
      builder: (context, visible, _) => Positioned(
        top: 52,
        right: 14,
        width: width,
        child: IgnorePointer(
          ignoring: !visible,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 280),
            opacity: visible ? 1 : 0,
            child: AnimatedSlide(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              offset: visible ? Offset.zero : const Offset(0.06, 0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(KdTokens.rCard),
                  border: Border.all(color: t.outlineStrong),
                  boxShadow: const [
                    BoxShadow(color: Color(0x40101828), blurRadius: 28, offset: Offset(0, 12)),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(KdTokens.rCard - 1),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        height: 34,
                        color: t.surfaceSunken,
                        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
                        child: Row(
                          children: [
                            Icon(Icons.desktop_windows_outlined, size: 15, color: t.textSecondary),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelLarge,
                              ),
                            ),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: t.accentSoft,
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                child: Text(
                                  badge,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.labelSmall!.copyWith(color: t.accent),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: width,
                        height: _pageSize.height * scale,
                        child: FittedBox(
                          fit: BoxFit.fill,
                          child: SizedBox(
                            width: _pageSize.width,
                            height: _pageSize.height,
                            child: page ?? const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The story of the home page: type an ID, the other person allows, and the
/// remote desktop opens and is used a little.
void registerHeroScenes() {
  mediaScene(
    'hero',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 1.2,
      fps: 15,
      duration: Duration(seconds: 24),
      posterAt: Duration(seconds: 16),
    ),
    (run) => _hero(run, short: false),
  );
  mediaScene(
    'hero-short',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 1.2,
      fps: 15,
      duration: Duration(milliseconds: 11500),
      posterAt: Duration(seconds: 8),
    ),
    (run) => _hero(run, short: true),
  );
}

Future<void> _hero(MediaRecorder run, {required bool short}) async {
  // The short cut keeps every step and shortens the pauses between them.
  Duration ms(int full, [int? quick]) =>
      Duration(milliseconds: short ? (quick ?? full ~/ 2) : full);

  final client = await run.startClient(
    DevicePlatform.macos,
    stepDelay: const Duration(milliseconds: 420),
  );
  final host = MockKubeDeskClient(options: run.demoOptions(DevicePlatform.windows));
  addTearDown(host.dispose);
  final home = await desktopShell(client, kLaptopWindow);
  final shown = ValueNotifier<bool>(false);
  final request = ValueNotifier<MockIncomingRequest?>(null);
  final hostCursor = ValueNotifier<Offset?>(null);
  addTearDown(shown.dispose);
  addTearDown(request.dispose);
  addTearDown(hostCursor.dispose);

  final peer = client.currentRecentConnections.firstWhere(
    (device) => device.platform == DevicePlatform.windows,
  );
  final chinese = run.locale.languageCode == 'zh';
  await mountDesktop(
    run,
    home,
    overlay: Stack(
      fit: StackFit.expand,
      children: [
        ValueListenableBuilder<MockIncomingRequest?>(
          valueListenable: request,
          builder: (context, pending, _) => HostInset(
            shown: shown,
            title: peer.name,
            badge: chinese ? '被控端' : 'Host',
            page: pending == null
                ? null
                : MediaQuery(
                    data: const MediaQueryData(size: Size(440, 620)),
                    child: IncomingRequestPage(
                      request: pending,
                      now: host.options.now,
                      onClose: () {},
                    ),
                  ),
          ),
        ),
        GuestCursor(position: hostCursor, color: const Color(0xFF1FA971)),
      ],
    ),
  );
  run.beforeFrame = () {
    for (final session in client.mockSessions) {
      session.debugRenderFrame();
    }
  };

  final card = find.byType(ConnectCard);
  final field = find.descendant(of: card, matching: find.byType(TextField));
  final labels = AppLocalizations.of(run.tester.element(card));
  final connect = find.descendant(of: card, matching: find.text(labels.homeConnectButton));

  await run.place(const Offset(560, 130));
  await run.wait(ms(600, 500));
  await run.clickOn(field, travel: short ? ms(0, 480) : null, settle: ms(260, 140));
  await run.wait(ms(250, 120));
  await run.type(field, peer.peerId, interval: ms(95, 55));
  await run.wait(ms(500, 220));

  client.holdNextApproval();
  await run.moveTo(connect, duration: short ? ms(0, 520) : null);
  await run.wait(ms(300, 180));
  await run.click();
  // Connecting, then waiting for the other computer.
  await run.wait(ms(1500, 950));

  request.value = host.simulateIncomingRequest(requireApproval: true);
  await run.tester.pump();
  shown.value = true;
  await run.wait(ms(1800, 700));
  final allow = find.byKey(const ValueKey('host-allow'));
  final target = run.tester.getCenter(allow);
  final start = target + const Offset(-70, 120);
  hostCursor.value = start;
  await run.animate(ms(900, 600), (t) {
    hostCursor.value = Offset.lerp(start, target, Curves.easeInOutCubic.transform(t));
  });
  await run.wait(ms(380, 220));
  run.tester.widget<FilledButton>(allow).onPressed!();
  await run.wait(ms(450, 300));
  hostCursor.value = null;
  shown.value = false;
  client.grantApproval();
  await run.wait(ms(2200, 1500));
  expect(find.byType(SessionPage), findsOneWidget);
  await run.wait(ms(600, 250));

  // Work on the other computer: pick a file, then search the folder.
  final desktop = DemoLayout(const Size(1920, 1080), DevicePlatform.windows, 0);
  Offset onScreen(Offset remote) => remotePoint(run.tester, remote);
  await run.clickAtPoint(onScreen(desktop.fileTile(1).center), settle: ms(260, 160));
  await run.wait(ms(900, 450));
  await run.clickAtPoint(onScreen(desktop.filesSearch.center), settle: ms(260, 160));
  await run.wait(ms(400, 200));
  await run.typeKeys('v3', interval: ms(220, 160));
  await run.wait(ms(1600, 800));
  if (!short) {
    await run.clickAtPoint(onScreen(desktop.fileTile(0).center));
    await run.wait(const Duration(milliseconds: 1400));
    // The toolbar comes back from its handle at the top edge.
    await run.clickOn(find.byType(ToolbarHandle));
    await run.wait(const Duration(milliseconds: 1000));
    final info = find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.info_outline_rounded),
    );
    await run.moveTo(info);
    await run.wait(const Duration(milliseconds: 1600));
  }
}
