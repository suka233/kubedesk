import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../nearby/virtual_display_driver_dialogs.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';

/// The row of Settings for the virtual display driver (Windows): whether it is installed, and
/// the way to install or remove it. Installing goes through the same explanation as the one on
/// the Nearby devices page; removing asks first, because the certificate goes with it.
class VirtualDisplayDriverTile extends StatelessWidget {
  const VirtualDisplayDriverTile({super.key, required this.driver});

  final VirtualDisplayDriverApi driver;

  Future<void> _install(BuildContext context) async {
    if (!await ensureUnlocked(context) || !context.mounted) return;
    await showInstallVirtualDisplayDriverDialog(context, driver: driver);
  }

  Future<void> _remove(BuildContext context) async {
    if (!await ensureUnlocked(context) || !context.mounted) return;
    await showRemoveVirtualDisplayDriverDialog(context, driver: driver);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<VirtualDisplayDriverState>(
    initialData: driver.state,
    stream: driver.stateChanges,
    builder: (context, snapshot) {
      final l = context.l10n;
      final t = context.kd;
      final state = snapshot.data ?? driver.state;
      final (label, tone) = switch (state) {
        VirtualDisplayDriverState.installed => (l.settingsVddInstalled, KdTone.success),
        VirtualDisplayDriverState.notInstalled => (l.settingsVddNotInstalled, KdTone.neutral),
        VirtualDisplayDriverState.busy => (l.settingsVddBusy, KdTone.accent),
        VirtualDisplayDriverState.unavailable => (l.settingsVddUnavailable, KdTone.neutral),
      };
      final busy = state == VirtualDisplayDriverState.busy;
      final button = switch (state) {
        VirtualDisplayDriverState.unavailable => null,
        VirtualDisplayDriverState.installed => OutlinedButton(
          key: const ValueKey('settings-vdd-remove'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, KdTokens.compactControlHeight),
            foregroundColor: t.danger,
          ),
          onPressed: () => unawaited(_remove(context)),
          child: Text(l.vddRemoveAction),
        ),
        VirtualDisplayDriverState.notInstalled || VirtualDisplayDriverState.busy => OutlinedButton(
          key: const ValueKey('settings-vdd-install'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, KdTokens.compactControlHeight),
            foregroundColor: t.textPrimary,
          ),
          // Not again while it is being installed (or removed: it comes back as not installed).
          onPressed: busy ? null : () => unawaited(_install(context)),
          child: Text(l.vddInstallAction),
        ),
      };
      return SettingTile(
        key: const ValueKey('settings-vdd'),
        title: l.settingsVddTitle,
        hint: state == VirtualDisplayDriverState.unavailable
            ? l.settingsVddHintUnavailable
            : l.settingsVddHint,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            KdStatusPill(
              key: const ValueKey('settings-vdd-state'),
              label: label,
              tone: tone,
              pulse: busy,
            ),
            if (button != null) ...[const SizedBox(width: KdTokens.s12), button],
          ],
        ),
      );
    },
  );
}
