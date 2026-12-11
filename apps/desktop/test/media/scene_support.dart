import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../windowing/fake_window_host.dart';
import 'recorder.dart';

/// Logical size of the window in the laptop scenes. The recordings scale it by
/// 1.2 (wide laptop frame) or 8/7 (laptop frame), which fills each opening exactly.
const kLaptopWindow = Size(1120, 700);

/// The window of the main application shell, as the apps show it.
Future<Widget> desktopShell(
  MockKubeDeskClient client,
  Size size, {
  String platform = 'macos',
}) async {
  client.setSystemPermissions(
    const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
  );
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  final previousClock = SecondClock.source;
  SecondClock.source = client.options.now;
  addTearDown(() => SecondClock.source = previousClock);

  final host = FakeWindowHost(caps: WindowCapabilities(platform: platform, multiView: false))
    ..addWindow(0, Offset.zero & size, kind: WindowKind.main);
  final workspace = Workspace.instance = Workspace(host: host);
  await workspace.init();
  addTearDown(workspace.dispose);
  HomeNavigation.reset();
  ConnectFlow.running.value = false;
  return WindowScope(
    controls: workspace.mainWindow.controls,
    child: WindowShell(
      workspace: workspace,
      window: workspace.mainWindow,
      tabBarPosition: settings.value.tabBarPosition,
      tabBuilder: (_, tab) => switch (tab.kind) {
        TabKind.home => const HomePage(),
        TabKind.connecting => ConnectionTabPage(
          connection: tab.connection!,
          onClose: () => unawaited(workspace.closeTab(tab.id)),
        ),
        TabKind.session || TabKind.display => SessionPage(
          session: tab.session!,
          displayId: tab.displayId,
        ),
        TabKind.camera => const SizedBox.shrink(),
      },
    ),
  );
}

/// Mounts [child] in the themed and localized shell of the desktop app.
Future<void> mountDesktop(MediaRecorder run, Widget child, {Widget? overlay}) => run.mount(
  child,
  overlay: overlay,
  theme: run.dark ? KdTheme.dark() : KdTheme.light(),
  localizations: AppLocalizations.delegate,
  supportedLocales: AppLocalizations.supportedLocales,
);

/// Opens a session with a demo device from the recent list, without the
/// connection dialogs, and shows it in a tab of the main window.
Future<MockRemoteSession> openSession(
  MockKubeDeskClient client,
  DevicePlatform platform,
) async {
  final peer = client.currentRecentConnections.firstWhere((d) => d.platform == platform);
  final session = await client.connect(ConnectRequest(peerId: peer.peerId, password: '123456'));
  Workspace.instance.openSession(session);
  return session as MockRemoteSession;
}

/// A mouse arrow in a color of its own, for a second person on screen.
class GuestCursor extends StatelessWidget {
  const GuestCursor({super.key, required this.position, required this.color});

  final ValueNotifier<Offset?> position;
  final Color color;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<Offset?>(
      valueListenable: position,
      builder: (context, at, _) =>
          CustomPaint(painter: _GuestPainter(at, color), size: Size.infinite),
    ),
  );
}

class _GuestPainter extends CustomPainter {
  _GuestPainter(this.at, this.color);

  final Offset? at;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = at;
    if (p == null) return;
    final arrow = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 21)
      ..lineTo(5.7, 16.3)
      ..lineTo(10.3, 25)
      ..lineTo(14, 23)
      ..lineTo(9.2, 14.7)
      ..lineTo(17, 14.4)
      ..close();
    final shifted = arrow.shift(p);
    canvas.drawPath(
      shifted,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2.2
        ..color = Colors.white,
    );
    canvas.drawPath(shifted, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_GuestPainter old) => old.at != at || old.color != color;
}

/// Where a point of the remote display (1920 x 1080 by default) is on screen,
/// with the picture fitted into its area.
Offset remotePoint(
  WidgetTester tester,
  Offset point, {
  Size display = const Size(1920, 1080),
}) {
  final area = tester.getRect(find.byType(RemoteVideoView).first);
  final scale = math.min(area.width / display.width, area.height / display.height);
  final origin = Offset(
    area.center.dx - display.width * scale / 2,
    area.center.dy - display.height * scale / 2,
  );
  return origin + point * scale;
}
