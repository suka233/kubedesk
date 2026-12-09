import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/host_support.dart';
import '../install/install_dialog.dart';
import '../install/windows_install.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';
import 'unattended_status.dart';

/// "Run in the background (unattended)". On macOS it is a switch for the login
/// item that keeps hosting after the window closes; on Windows it shows the state
/// of the installed service, or that it needs the installed edition. On Linux it
/// shows the state of the systemd service, where there is one: starting and
/// removing it are the business of systemd and the package manager, so there is
/// nothing to press. Other platforms have no such thing and show nothing.
class BackgroundRunTile extends StatelessWidget {
  const BackgroundRunTile({
    super.key,
    required this.enabled,
    required this.onChanged,
  });

  /// Whether the login item is switched on in the settings (macOS).
  final bool enabled;
  final ValueChanged<bool> onChanged;

  /// Whether this platform has a background mode to show at all.
  static bool appliesTo(DevicePlatform platform) =>
      platform == DevicePlatform.macos || platform == DevicePlatform.windows;

  /// Whether to show this tile on this computer: [appliesTo], and a Linux
  /// desktop that has the background service.
  static bool shownFor(KubeDeskClient client) =>
      appliesTo(client.localDevice.platform) || linuxServiceOf(client) != LinuxService.absent;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final platform = KubeDeskClient.instance.localDevice.platform;
    if (platform == DevicePlatform.macos) {
      return SettingTile(
        title: l.settingsBackgroundTitle,
        hint: l.settingsBackgroundMacHint,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ProtectedMark(),
            const SizedBox(width: KdTokens.s8),
            Switch(
              key: const ValueKey('settings-launch-at-login'),
              value: enabled,
              onChanged: onChanged,
            ),
          ],
        ),
      );
    }
    if (platform == DevicePlatform.linux) {
      return LinuxServiceBuilder(
        builder: (context, service) {
          final running = service == LinuxService.running;
          return SettingTile(
            title: l.settingsBackgroundTitle,
            hint: running ? l.settingsBackgroundLinuxHint : l.settingsBackgroundLinuxStoppedHint,
            child: KdStatusPill(
              key: const ValueKey('settings-background-state'),
              label: running ? l.settingsBackgroundRunning : l.settingsBackgroundStopped,
              tone: running ? KdTone.success : KdTone.warning,
            ),
          );
        },
      );
    }
    return WindowsInstallBuilder(
      builder: (context, install) => UnattendedReadinessBuilder(
        builder: (context, r) {
          final item = r?.items.where((i) => i.kind == UnattendedKind.background).firstOrNull;
          if (item == null) {
            return SettingTile(
              title: l.settingsBackgroundTitle,
              hint: l.settingsBackgroundWindowsHint,
              child: const SizedBox.shrink(),
            );
          }
          if (item.block != UnattendedBlock.afterInstall) {
            return SettingTile(
              title: l.settingsBackgroundTitle,
              hint: l.settingsBackgroundWindowsHint,
              child: item.met
                  ? KdStatusPill(
                      key: const ValueKey('settings-background-state'),
                      label: l.settingsBackgroundRunning,
                      tone: KdTone.success,
                    )
                  : KdStatusPill(
                      key: const ValueKey('settings-background-state'),
                      label: l.settingsBackgroundStopped,
                      tone: KdTone.warning,
                    ),
            );
          }
          // Not hosted by a service: portable, or installed without one.
          if (install == null) {
            return SettingTile(
              title: l.settingsBackgroundTitle,
              hint: l.settingsBackgroundAfterInstallHint,
              child: KdStatusPill(
                key: const ValueKey('settings-background-state'),
                label: l.settingsBackgroundAfterInstall,
                dot: false,
                icon: Icons.download_for_offline_outlined,
              ),
            );
          }
          final state = install.state;
          final installed = state == WindowsInstallState.installed;
          return SettingTile(
            title: l.settingsBackgroundTitle,
            hint: installed ? l.installedNoServiceHint : l.settingsBackgroundAfterInstallHint,
            child: OutlinedButton(
              key: const ValueKey('settings-background-install'),
              onPressed: state == WindowsInstallState.installing
                  ? null
                  : () => unawaited(showInstallDialog(context)),
              child: Text(installed ? l.installReinstall : l.installActionShort),
            ),
          );
        },
      ),
    );
  }
}
