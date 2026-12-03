import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/connect_card.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/host/incoming_request_page.dart';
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

const _size = Size(1160, 820);

void main() {
  mediaScene(
    'desktop-fraud',
    const MediaSpec(
      size: _size,
      pixelRatio: 1,
      fps: 12,
      duration: Duration(seconds: 7),
      posterAt: Duration(seconds: 1),
    ),
    (run) async {
      final client = await run.startClient(DevicePlatform.macos);
      final home = await _desktop(client);
      final pending = ValueNotifier<MockIncomingRequest?>(null);
      addTearDown(pending.dispose);

      await _mount(
        run,
        ValueListenableBuilder(
          valueListenable: pending,
          builder: (context, request, child) => Stack(
            fit: StackFit.expand,
            children: [
              child!,
              if (request != null) ...[
                const ModalBarrier(color: Colors.black45),
                Center(
                  child: SizedBox(
                    width: 440,
                    height: 752,
                    child: Material(
                      elevation: 16,
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      child: IncomingRequestPage(
                        request: request,
                        now: client.options.now,
                        onClose: () => pending.value = null,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          child: home,
        ),
      );
      await run.place(const Offset(837, 671));
      await run.wait(const Duration(milliseconds: 500));
      final request = client.simulateIncomingRequest(requireApproval: true, firstContact: true);
      pending.value = request;
      await run.tester.pump();

      final allow = find.byKey(const ValueKey('host-allow'));
      final labels = AppLocalizations.of(run.tester.element(allow));
      expect(request.firstContact, isTrue);
      expect(find.text(labels.hostAllowLocked(5)), findsOneWidget);
      await run.wait(const Duration(milliseconds: 4500));
      await run.moveTo(allow, duration: const Duration(milliseconds: 500));
      expect(find.text(labels.hostAllow), findsOneWidget);
      await run.wait(const Duration(milliseconds: 250));
      await run.click();
      await run.wait(const Duration(milliseconds: 500));
      expect(request.approved, isTrue);
      expect(pending.value, isNull);
    },
  );

  mediaScene(
    'desktop-connect',
    const MediaSpec(
      size: _size,
      pixelRatio: 1,
      fps: 12,
      duration: Duration(seconds: 5),
      posterAt: Duration(milliseconds: 3600),
    ),
    (run) async {
      final client = await run.startClient(DevicePlatform.macos);
      await _mount(run, await _desktop(client));
      run.beforeFrame = () {
        client.mockSessions.firstOrNull?.debugRenderFrame();
      };

      final card = find.byType(ConnectCard);
      final field = find.descendant(of: card, matching: find.byType(TextField));
      final labels = AppLocalizations.of(run.tester.element(card));
      final connect = find.descendant(of: card, matching: find.text(labels.homeConnectButton));
      final peer = client.currentRecentConnections.firstWhere(
        (device) => device.platform == DevicePlatform.windows,
      );

      await run.place(const Offset(660, 370));
      await run.wait(const Duration(milliseconds: 330));
      await run.moveTo(field);
      await run.click();
      await run.type(field, peer.peerId);
      await run.moveTo(connect);
      await run.click();
      await run.wait(const Duration(seconds: 2));
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions.single.peerName, peer.name);
    },
  );
}

Future<Widget> _desktop(MockKubeDeskClient client) async {
  client.setSystemPermissions(
    const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
  );
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  final previousClock = SecondClock.source;
  SecondClock.source = client.options.now;
  addTearDown(() => SecondClock.source = previousClock);

  final host = FakeWindowHost(caps: const WindowCapabilities(platform: 'macos', multiView: false))
    ..addWindow(0, Offset.zero & _size, kind: WindowKind.main);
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
        TabKind.session || TabKind.display => SessionPage(
          session: tab.session!,
          displayId: tab.displayId,
        ),
        TabKind.camera => const SizedBox.shrink(),
      },
    ),
  );
}

Future<void> _mount(MediaRecorder run, Widget child) => run.mount(
  child,
  theme: run.dark ? KdTheme.dark() : KdTheme.light(),
  localizations: AppLocalizations.delegate,
  supportedLocales: AppLocalizations.supportedLocales,
);
