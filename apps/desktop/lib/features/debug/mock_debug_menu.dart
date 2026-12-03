import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../shell/settings_controller.dart';

/// Peer IDs with a scripted outcome in the mock client, shown for quick tries.
const _scriptedPeers = <(String, String)>[
  ('demo', 'connects'),
  ('pw-office', 'needs password demo123'),
  ('offline', 'device offline'),
  ('notfound', 'unknown ID'),
  ('reject', 'declined by the other side'),
  ('timeout', 'no answer'),
  ('keychanged', 'identity key changed'),
  ('ratelimit', 'too many attempts'),
  ('network', 'network failure'),
  ('srvkey', 'server key mismatch'),
  ('slow', 'waits 8 s for approval'),
];

/// Developer menu for the mock client: simulates incoming connections, server
/// states and missing permissions. Shown only while the mock is in use; it is
/// not localised on purpose.
class MockDebugMenu extends StatelessWidget {
  const MockDebugMenu({super.key, required this.onQuickConnect});

  /// Fills the ID field with the given scripted peer and connects.
  final ValueChanged<String> onQuickConnect;

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    // The public demonstration media hide the developer tools.
    if (client is! MockKubeDeskClient || client.options.demoData != null) {
      return const SizedBox.shrink();
    }
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.call_received_rounded, size: 18),
          onPressed: () => client.simulateIncomingRequest(),
          child: const Text('Simulate incoming request'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.call_received_rounded, size: 18),
          onPressed: () => client.simulateIncomingRequest(
            controllerName: 'Admin Console',
            requested: Permission.values.toSet(),
          ),
          child: const Text('Incoming request, all permissions'),
        ),
        const Divider(height: 8),
        SubmenuButton(
          leadingIcon: const Icon(Icons.dns_outlined, size: 18),
          menuChildren: [
            MenuItemButton(
              onPressed: () => client.setServerStatus(
                ServerStatus.online(client.localDevice.id ?? 'desk-482907'),
              ),
              child: const Text('Online'),
            ),
            MenuItemButton(
              onPressed: () => client.setServerStatus(const ServerStatus.connecting()),
              child: const Text('Connecting'),
            ),
            MenuItemButton(onPressed: client.simulateServerOffline, child: const Text('Offline')),
            MenuItemButton(
              onPressed: () => client.setServerStatus(
                const ServerStatus.error(KdErrorCode.network, 'Cannot reach the server'),
              ),
              child: const Text('Error'),
            ),
          ],
          child: const Text('Server status'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.screen_share_outlined, size: 18),
          onPressed: () => client.toggleSystemPermission(SystemPermission.screenRecording),
          child: const Text('Toggle screen recording permission'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.accessibility_new_rounded, size: 18),
          onPressed: () => client.toggleSystemPermission(SystemPermission.accessibility),
          child: const Text('Toggle accessibility permission'),
        ),
        const Divider(height: 8),
        MenuItemButton(
          leadingIcon: const Icon(Icons.group_outlined, size: 18),
          onPressed: () => client.simulateHostSession(controllerName: 'Admin Console'),
          child: const Text('Simulate a session controlling this computer'),
        ),
        SubmenuButton(
          leadingIcon: const Icon(Icons.cast_connected_rounded, size: 18),
          menuChildren: _hostItems(client),
          child: const Text('Host panel'),
        ),
        SubmenuButton(
          leadingIcon: const Icon(Icons.smart_toy_outlined, size: 18),
          menuChildren: _agentItems(client),
          child: const Text('Agent access'),
        ),
        SubmenuButton(
          leadingIcon: const Icon(Icons.tune_rounded, size: 18),
          menuChildren: _sessionItems(client),
          child: const Text('Open sessions'),
        ),
        SubmenuButton(
          leadingIcon: const Icon(Icons.manage_accounts_outlined, size: 18),
          menuChildren: _accountItems(client),
          child: const Text('Account'),
        ),
        const Divider(height: 8),
        SubmenuButton(
          leadingIcon: const Icon(Icons.bolt_rounded, size: 18),
          menuChildren: [
            for (final (id, note) in _scriptedPeers)
              MenuItemButton(
                onPressed: () => onQuickConnect(id),
                trailingIcon: Text(
                  note,
                  style: TextStyle(fontSize: 11.5, color: context.kd.textTertiary),
                ),
                child: Text(id),
              ),
          ],
          child: const Text('Quick connect'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.restart_alt_rounded, size: 18),
          onPressed: () => SettingsController.instance.update((s) => s.copyWith(serverAddress: '')),
          child: const Text('Reset onboarding (clear server address)'),
        ),
      ],
      builder: (context, controller, _) => KdIconButton(
        icon: Icons.bug_report_outlined,
        tooltip: 'Mock tools',
        size: 36,
        iconSize: 20,
        selected: controller.isOpen,
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

/// Sign-in state of the mock account service. Signing in here skips the
/// password; use the real sign-in with the credentials in the item notes to
/// try the dialog, including the second step for `sam`.
List<Widget> _accountItems(MockKubeDeskClient client) => [
  for (final (name, note) in const [
    (MockAccounts.plain, 'plain account'),
    (MockAccounts.withTotp, 'two-step verification'),
    (MockAccounts.admin, 'administrator, sees all devices'),
  ])
    MenuItemButton(
      onPressed: () => client.signedInAccount = name,
      trailingIcon: Text(note, style: const TextStyle(fontSize: 11.5)),
      child: Text('Signed in as $name'),
    ),
  MenuItemButton(
    onPressed: () => client.signedInAccount = null,
    child: const Text('Signed out'),
  ),
  const Divider(height: 8),
  const MenuItemButton(
    child: Text('Credentials: password ${MockAccounts.password}, code ${MockAccounts.totpCode}'),
  ),
  const MenuItemButton(
    child: Text('Users: alex, sam (code), root, net (offline), blocked (forbidden)'),
  ),
];

/// The host side: who hosts, which kind of session controls this computer,
/// what the controller does and writes.
List<Widget> _hostItems(MockKubeDeskClient client) {
  void each(void Function(HostSessionInfo s) action) {
    for (final s in client.currentHostSessions) {
      action(s);
    }
  }

  return [
    MenuItemButton(
      onPressed: () => client.setHostBackend(
        client.hostBackend == HostBackend.app ? HostBackend.service : HostBackend.app,
      ),
      child: const Text('Toggle: hosted by the background service / by the app'),
    ),
    const Divider(height: 8),
    MenuItemButton(
      onPressed: () => client.simulateHostSession(
        controllerName: 'Unattended Desk',
        controllerPlatform: DevicePlatform.macos,
        path: LinkPath.relayQuic,
        approval: SessionApproval.automatic,
      ),
      child: const Text('Session: let in automatically, via relay, from a Mac'),
    ),
    MenuItemButton(
      onPressed: () => client.simulateHostSession(
        controllerName: 'Overlay Desk',
        directRoute: DirectRoute.overlay,
      ),
      child: const Text('Session: direct over an overlay network'),
    ),
    MenuItemButton(
      onPressed: () => client.simulateHostSession(
        controllerName: 'Remote Office',
        directRoute: DirectRoute.internet,
      ),
      child: const Text('Session: direct over the Internet'),
    ),
    MenuItemButton(
      onPressed: () => client.simulateHostSession(
        controllerName: '',
        controllerId: '482907133',
        controllerPlatform: DevicePlatform.windows,
        path: null,
      ),
      child: const Text('Session: controller without a name'),
    ),
    const Divider(height: 8),
    MenuItemButton(
      onPressed: () => each(
        (s) => client.simulateHostChatMessage(s.sessionId, 'Can you see my screen? I will fix it.'),
      ),
      child: const Text('Controller writes in the chat'),
    ),
    for (final (label, kind) in const [
      ('keyboard and mouse', HostActivityKind.input),
      ('clipboard', HostActivityKind.clipboard),
      ('file transfer', HostActivityKind.fileTransfer),
      ('terminal', HostActivityKind.terminal),
    ])
      MenuItemButton(
        onPressed: () => each((s) => client.simulateHostActivity(s.sessionId, kind)),
        child: Text('Controller uses: $label'),
      ),
  ];
}

/// Items that need agent access switched on do nothing otherwise (the mock
/// core never receives agent calls while the switch is off).
List<Widget> _agentItems(MockKubeDeskClient client) => [
  MenuItemButton(
    onPressed: () => client.setAgentEnabled(!client.agentEnabled),
    child: const Text('Toggle agent access on/off'),
  ),
  MenuItemButton(
    onPressed: () => client.simulateAgentConfirmation(),
    child: const Text('Raise confirmation: run a command'),
  ),
  MenuItemButton(
    onPressed: () => client.simulateAgentConfirmation(
      method: 'files.upload',
      summary: '~/Documents/report-2026.pdf  ->  /srv/uploads/report-2026.pdf',
    ),
    child: const Text('Raise confirmation: upload a file'),
  ),
  MenuItemButton(
    onPressed: () => client.simulateAgentConfirmation(
      method: 'files.delete',
      summary: '~/Downloads/old-backup.zip',
      timeout: const Duration(seconds: 15),
    ),
    child: const Text('Raise confirmation: times out after 15 s'),
  ),
  MenuItemButton(
    onPressed: () {
      for (final c in client.mockPendingConfirmations) {
        client.expireAgentConfirmation(c.id);
      }
    },
    child: const Text('Core gives up on waiting confirmations'),
  ),
  MenuItemButton(
    onPressed: () => client.simulateAgentActivity(method: 'screenshot'),
    child: const Text('Add activity: allowed'),
  ),
  MenuItemButton(
    onPressed: () => client.simulateAgentActivity(method: 'exec', allowed: false),
    child: const Text('Add activity: denied'),
  ),
  MenuItemButton(
    onPressed: () => client.simulateAgentPaused(!client.agentPaused),
    child: const Text('Toggle agent paused (local input detected)'),
  ),
];

List<Widget> _sessionItems(MockKubeDeskClient client) {
  void each(void Function(MockRemoteSession s) action) {
    for (final s in client.mockSessions) {
      action(s);
    }
  }

  return [
    MenuItemButton(
      onPressed: () => each(
        (s) => s.simulatePermissions(
          s.grantedPermissions.difference({
            SessionPermission.audio,
            SessionPermission.clipboardRead,
            SessionPermission.clipboardWrite,
          }),
        ),
      ),
      child: const Text('Other side turns off audio and clipboard'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulatePermissions(SessionPermission.values.toSet())),
      child: const Text('Other side turns everything on'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateRecordingPolicy()),
      child: const Text('Policy requires recording'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateRestartTimeout()),
      child: const Text('End session: restart timed out'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.mockEndSession(KdErrorCode.network)),
      child: const Text('End session: network lost'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateRemoteDisconnect()),
      child: const Text('End session: other side disconnected'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateHostDisconnect()),
      child: const Text('End session: the person there pressed Disconnect'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateHostShutdown()),
      child: const Text('End session: other computer shut down'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateEndedByPolicy()),
      child: const Text('End session: ended by policy'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateLinkStalled()),
      child: const Text('Link: stalled'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateLinkReconnecting(attempt: 2)),
      child: const Text('Link: reconnecting (attempt 2)'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateLinkRecovered()),
      child: const Text('Link: recovered'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateStatsOverlay()),
      child: const Text('Path: direct over an overlay network'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateStatsDegrade(webSocket: false)),
      child: const Text('Path: relay (QUIC)'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateStatsDegrade()),
      child: const Text('Path: relay (WebSocket)'),
    ),
    SubmenuButton(
      menuChildren: [
        for (final issue in HostInputIssue.values)
          MenuItemButton(
            onPressed: () => each((s) => s.simulateHostInputIssue(issue)),
            child: Text(switch (issue) {
              HostInputIssue.accessibilityMissing => 'Accessibility missing on the Mac',
              HostInputIssue.secureDesktop => 'Sign-in or UAC prompt (secure desktop)',
              HostInputIssue.elevatedWindow => 'Administrator window in front',
              HostInputIssue.injectionFailed => 'Injection keeps failing',
            }),
          ),
        MenuItemButton(
          onPressed: () => each((s) => s.simulateHostInputIssue(null)),
          child: const Text('It can apply input again'),
        ),
      ],
      child: const Text('Other computer cannot apply input'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateUnknownCursorShape(true)),
      child: const Text('Remote cursor shape unknown'),
    ),
    MenuItemButton(
      onPressed: () => each((s) => s.simulateUnknownCursorShape(false)),
      child: const Text('Remote cursor shape known'),
    ),
    MenuItemButton(
      onPressed: () => each(
        (s) => s.simulatePermissions(s.grantedPermissions.difference({SessionPermission.input})),
      ),
      child: const Text('Other side turns off keyboard and mouse'),
    ),
  ];
}
