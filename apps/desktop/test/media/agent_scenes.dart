import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/host/agent_confirmation_page.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/host/host_control_pill.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../windowing/fake_window_host.dart';
import 'recorder.dart';
import 'scene_support.dart';

/// Logical size of the agent scene: a 4:3 window shown at 4/3 times its size.
const _window = Size(960, 720);

/// Scenes for the website slot `agent-interface`.
void registerAgentScenes() {
  mediaScene(
    'agent-interface',
    const MediaSpec(
      size: _window,
      pixelRatio: 4 / 3,
      fps: 15,
      duration: Duration(seconds: 11),
      posterAt: Duration(milliseconds: 9600),
    ),
    (run) async => _agent(run),
  );
}

/// The shell of the main window with the bar that tells about an agent whose
/// pointer was paused, as the real application shows it on every window.
Future<Widget> _hostShell(MockKubeDeskClient client) async {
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
    ..addWindow(0, Offset.zero & _window, kind: WindowKind.main);
  final workspace = Workspace.instance = Workspace(host: host);
  await workspace.init();
  addTearDown(workspace.dispose);
  HomeNavigation.reset();
  return WindowScope(
    controls: workspace.mainWindow.controls,
    child: WindowShell(
      workspace: workspace,
      window: workspace.mainWindow,
      tabBarPosition: settings.value.tabBarPosition,
      bannerBuilder: (context) => const HostBanner(),
      controlNoteBuilder: (context, place) => HostControlPill(place: place),
      tabBuilder: (_, tab) => const HomePage(),
    ),
  );
}

/// The confirmation window of the other computer's agent, drawn as a window on
/// top of the settings, in the language of the recording.
class _ConfirmationWindow extends StatelessWidget {
  const _ConfirmationWindow({required this.shown, required this.title, required this.page});

  final ValueListenable<bool> shown;
  final String title;
  final Widget? page;

  static const _pageSize = Size(440, 560);

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    const scale = 1.0;
    return ValueListenableBuilder<bool>(
      valueListenable: shown,
      builder: (context, visible, _) => Stack(
        children: [
          Positioned.fill(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 220),
              opacity: visible ? 1 : 0,
              child: const ColoredBox(color: Color(0x4D101828)),
            ),
          ),
          Center(
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 260),
              opacity: visible ? 1 : 0,
              child: AnimatedScale(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                scale: visible ? 1 : 0.96,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(KdTokens.rCard),
                    border: Border.all(color: t.outlineStrong),
                    boxShadow: const [
                      BoxShadow(color: Color(0x59101828), blurRadius: 40, offset: Offset(0, 16)),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(KdTokens.rCard - 1),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          height: 36,
                          width: _pageSize.width * scale,
                          color: t.surfaceSunken,
                          alignment: Alignment.center,
                          child: Text(title, style: Theme.of(context).textTheme.labelLarge),
                        ),
                        SizedBox(
                          width: _pageSize.width * scale,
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
        ],
      ),
    );
  }
}

Future<void> _agent(MediaRecorder run) async {
  final client = await run.startClient(DevicePlatform.macos);
  final chinese = run.locale.languageCode == 'zh';
  final shell = await _hostShell(client);
  final shown = ValueNotifier<bool>(false);
  final confirmation = ValueNotifier<AgentConfirmation?>(null);
  addTearDown(shown.dispose);
  addTearDown(confirmation.dispose);

  late AppLocalizations labels;
  await mountDesktop(
    run,
    shell,
    overlay: ValueListenableBuilder<AgentConfirmation?>(
      valueListenable: confirmation,
      builder: (context, pending, _) {
        labels = AppLocalizations.of(context);
        return _ConfirmationWindow(
          shown: shown,
          title: labels.hostAgentWindowTitle,
          page: pending == null
              ? null
              : MediaQuery(
                  data: const MediaQueryData(size: Size(440, 560)),
                  child: AgentConfirmationPage(
                    confirmation: pending,
                    now: client.options.now,
                    onAnswer: (allow) => client.answerAgentConfirmation(pending.id, allow: allow),
                    onClose: () {},
                  ),
                ),
        );
      },
    ),
  );

  // The settings page of the main window, at the section about agents.
  HomeNavigation.openSettings();
  await run.tester.pumpAndSettle();
  final switchTile = find.byKey(const ValueKey('settings-agent-access'));
  await run.tester.ensureVisible(switchTile);
  await run.tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, 150));
  await run.tester.pumpAndSettle();
  final agentName = chinese ? 'Aster 智能体' : 'Aster agent';
  Future<void> until(double seconds) async {
    final left = Duration(milliseconds: (seconds * 1000).round()) - run.elapsed;
    if (left > Duration.zero) await run.wait(left);
  }

  await run.place(const Offset(430, 300));
  await until(0.5);
  await run.clickOn(
    switchTile,
    travel: const Duration(milliseconds: 650),
    settle: const Duration(milliseconds: 220),
  );
  await until(2.7);
  final allow = find.widgetWithText(FilledButton, labels.hostAgentRiskAllow);
  await run.clickOn(
    allow,
    travel: const Duration(milliseconds: 700),
    settle: const Duration(milliseconds: 300),
  );
  await until(4.1);

  // The agent starts working; every call it makes is listed.
  client.simulateAgentActivity(peerName: agentName, method: 'screenshot');
  await until(4.7);
  client.simulateAgentActivity(peerName: agentName, method: 'mouse.click');
  await until(5.3);

  // One action needs the person's word.
  final pending = client.simulateAgentConfirmation(
    peerName: agentName,
    method: 'files.copy',
    summary: chinese ? '把「海报 终稿.png」复制到桌面' : 'Copy "Poster final.png" to the Desktop',
  )!;
  confirmation.value = pending;
  await run.tester.pump();
  shown.value = true;
  await until(6.2);
  final allowAction = find.widgetWithText(FilledButton, labels.hostAgentAllow);
  await run.moveTo(allowAction, duration: const Duration(milliseconds: 650));
  await run.wait(const Duration(milliseconds: 300));
  run.tester.widget<FilledButton>(allowAction).onPressed!();
  await run.wait(const Duration(milliseconds: 350));
  shown.value = false;
  await until(7.9);
  client.simulateAgentActivity(peerName: agentName, method: 'keyboard.type');
  await until(8.4);

  // Somebody uses the computer: the agent stops on its own.
  await run.moveToPoint(const Offset(620, 470), duration: const Duration(milliseconds: 450));
  client.simulateAgentPaused(true);
  await run.moveToPoint(const Offset(470, 400), duration: const Duration(milliseconds: 450));
  await until(11.0);
}
