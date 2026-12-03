import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../shell/settings_controller.dart';

/// Peer IDs with a scripted outcome in the mock client, shown for quick tries.
const _scriptedPeers = <(String, String)>[
  ('office-pc', 'connects'),
  ('mac-mini', 'connects'),
  ('pw-1', 'needs password demo123'),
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

/// Developer menu for the mock client: quick connects to scripted devices,
/// server states, and a reset of the first-run flow. Shown only while the
/// mock is in use; it is not localised on purpose.
class MockDebugMenu extends StatelessWidget {
  const MockDebugMenu({super.key, required this.onQuickConnect});

  /// Connects to the given scripted peer.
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
        SubmenuButton(
          leadingIcon: const Icon(Icons.manage_accounts_outlined, size: 18),
          menuChildren: [
            MenuItemButton(
              onPressed: () => client.signedInAccount = MockAccounts.plain,
              child: const Text('Sign in as alex'),
            ),
            MenuItemButton(
              onPressed: () => client.signedInAccount = MockAccounts.admin,
              child: const Text('Sign in as admin'),
            ),
            MenuItemButton(
              onPressed: () => client.signedInAccount = null,
              child: const Text('Sign out'),
            ),
            MenuItemButton(
              onPressed: () => client.mockAccountDevices = const [],
              child: const Text('Empty device list'),
            ),
          ],
          child: const Text('Account'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.restart_alt_rounded, size: 18),
          onPressed: () => SettingsController.instance.update((s) => s.copyWith(serverAddress: '')),
          child: const Text('Reset first-run setup'),
        ),
      ],
      builder: (context, controller, _) => KdIconButton(
        icon: Icons.bug_report_outlined,
        tooltip: 'Mock tools',
        size: kdMinTouchTarget,
        iconSize: 22,
        selected: controller.isOpen,
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
