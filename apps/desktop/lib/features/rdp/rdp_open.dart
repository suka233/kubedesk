import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../util/open_link.dart';
import '../connect/connect_dialogs.dart';
import '../connect/connect_errors.dart';
import '../connect/connect_flow.dart';
import 'rdp_client.dart';
import 'rdp_tunnels.dart';

/// Where Windows listens for Remote Desktop, as the other computer sees itself.
const String _host = '127.0.0.1';
const int _port = 3389;

/// The entry of a device menu that opens the device in Remote Desktop.
class RdpMenuItem extends StatelessWidget {
  const RdpMenuItem({
    super.key,
    required this.peerId,
    required this.name,
    this.iconSize = 18,
    this.allowed = true,
  });

  final String peerId;
  final String name;
  final double iconSize;

  /// False where it is known already that the device does not allow port forwarding.
  final bool allowed;

  /// Whether a device that runs [platform] can be opened from this computer.
  static bool offeredFor(DevicePlatform platform) =>
      platform == DevicePlatform.windows && rdpClientSupported;

  @override
  Widget build(BuildContext context) {
    // The menu is already gone when its entry is carried out.
    final window = Navigator.of(context, rootNavigator: true).context;
    final l = context.l10n;
    final icon = Icon(Icons.connected_tv_rounded, size: iconSize);
    if (allowed) {
      return MenuItemButton(
        key: const ValueKey('menu-open-rdp'),
        leadingIcon: icon,
        onPressed: () => unawaited(openWithRdp(window, peerId: peerId, name: name)),
        child: Text(l.rdpOpen),
      );
    }
    final t = context.kd;
    return Tooltip(
      message: l.rdpDeniedHint,
      constraints: const BoxConstraints(maxWidth: 360),
      child: MenuItemButton(
        leadingIcon: icon,
        style: ButtonStyle(
          foregroundColor: WidgetStatePropertyAll(t.textTertiary),
          iconColor: WidgetStatePropertyAll(t.textTertiary),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.rdpOpen),
            Text(
              l.rdpDeniedTitle,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textTertiary),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the Windows computer [peerId] in the Remote Desktop client of this
/// system, through a connection that does nothing but forward its port.
/// The dialogs belong to [window], which outlives the menus and rows in it.
Future<void> openWithRdp(
  BuildContext window, {
  required String peerId,
  required String name,
}) async {
  if (RdpTunnels.instance.to(peerId) case final tunnel?) {
    await _openClient(window, tunnel);
    return;
  }
  if (!await rdpClientInstalled()) {
    if (window.mounted) await _offerClient(window);
    return;
  }
  if (!window.mounted || !await _explained(window) || !window.mounted) return;
  final session = await ConnectFlow.run(
    window,
    ConnectRequest(peerId: peerId, tunnelOnly: true),
    openTab: false,
  );
  if (session == null) return;
  if (window.mounted) showKdToast(window, window.l10n.rdpOpening);

  RdpTunnel? tunnel;
  try {
    final status = await session.probePort(host: _host, port: _port);
    if (status == RemotePortStatus.open) {
      tunnel = RdpTunnels.instance.add(
        peerId: peerId,
        name: name,
        session: session,
        forward: await session.openPortForward(remoteHost: _host, remotePort: _port),
      );
    } else if (window.mounted) {
      unawaited(_explainFailure(window, status));
    }
  } on KdError catch (error) {
    if (window.mounted) {
      final info = describeConnectError(window.l10n, error, peerId: name);
      unawaited(
        showDialog<void>(
          context: window,
          builder: (_) => ConnectErrorDialog(info: info),
        ),
      );
    }
  }
  if (tunnel == null) {
    if (window.mounted) ScaffoldMessenger.maybeOf(window)?.hideCurrentSnackBar();
    await session.close();
  } else if (window.mounted) {
    await _openClient(window, tunnel);
  }
}

Future<void> _openClient(BuildContext window, RdpTunnel tunnel) async {
  try {
    await tunnel.openClient();
  } on Object {
    await tunnel.close();
    if (!window.mounted) return;
    final l = window.l10n;
    await _tell(window, title: l.rdpClientFailedTitle, body: l.rdpClientFailedBody);
  }
}

/// Says once what to expect. False when the person decides against it.
Future<bool> _explained(BuildContext window) async {
  if (SettingsController.instance.value.remoteDesktopExplained) return true;
  final go = await showDialog<bool>(context: window, builder: (_) => const RdpIntroDialog());
  if (go != true) return false;
  try {
    await SettingsController.instance.update((s) => s.copyWith(remoteDesktopExplained: true));
  } on Object {
    // It is explained once more the next time.
  }
  return true;
}

Future<void> _offerClient(BuildContext window) {
  final l = window.l10n;
  return _tell(
    window,
    title: l.rdpNoAppTitle,
    body: l.rdpNoAppBody,
    action: FilledButton(
      autofocus: true,
      onPressed: () {
        Navigator.pop(window);
        unawaited(openLink(windowsAppPage));
      },
      child: Text(l.rdpNoAppGet),
    ),
  );
}

Future<void> _explainFailure(BuildContext window, RemotePortStatus status) {
  final l = window.l10n;
  if (status == RemotePortStatus.denied) {
    return showDialog<void>(
      context: window,
      builder: (_) => ConnectErrorDialog(info: describeForwardingDenied(l)),
    );
  }
  final (title, body) = switch (status) {
    RemotePortStatus.loginBound => (l.rdpOldPeerTitle, l.rdpOldPeerBody),
    _ => (l.rdpOffTitle, l.rdpOffBody),
  };
  return _tell(window, title: title, body: body);
}

Future<void> _tell(
  BuildContext window, {
  required String title,
  required String body,
  Widget? action,
}) => showDialog<void>(
  context: window,
  builder: (context) => KdDialog(
    title: title,
    icon: Icons.connected_tv_rounded,
    tone: KdTone.warning,
    actions: [
      OutlinedButton(
        autofocus: action == null,
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.actionClose),
      ),
      ?action,
    ],
    child: Text(
      body,
      style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: context.kd.textPrimary),
    ),
  ),
);

/// What to know before signing in with Remote Desktop for the first time.
class RdpIntroDialog extends StatelessWidget {
  const RdpIntroDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdDialog(
      title: l.rdpOpen,
      icon: Icons.connected_tv_rounded,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.actionContinue),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.rdpIntroBody, style: text.bodyLarge!.copyWith(color: t.textPrimary)),
          const SizedBox(height: KdTokens.s12),
          Text(l.rdpIntroAddress, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        ],
      ),
    );
  }
}
