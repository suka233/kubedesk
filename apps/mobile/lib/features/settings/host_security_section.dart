import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'allowlist_sheet.dart';
import 'idle_sheet.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';

/// The preferences that decide who may stay connected to this phone: idle
/// disconnect and the IP allowlist. The system-level ones (lock the screen at
/// the end, keep the device awake, record to a folder) are not offered on a
/// phone, where the core cannot do them.
class HostSecuritySection extends StatelessWidget {
  const HostSecuritySection({super.key, required this.access, required this.view});

  final HostSecurityAccess access;
  final SettingsLockView view;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return StreamBuilder<HostSecuritySettings>(
      initialData: access.hostSecurity,
      stream: access.hostSecurityChanges,
      builder: (context, snapshot) {
        final current = snapshot.data ?? access.hostSecurity;
        return ListenableBuilder(
          listenable: view,
          builder: (context, _) => SettingsSection(
            title: l.settingsHostSecTitle,
            trailing: view.hasPin && view.locked ? const LockedBadge() : null,
            children: [
              _IdleRow(current: current),
              _AllowlistRow(current: current),
            ],
          ),
        );
      },
    );
  }
}

/// Minutes in effect: the shorter of the local and the server value, ignoring zeros.
int effectiveIdleMinutes(HostSecuritySettings s) {
  final values = [s.idleDisconnectMinutes, s.serverIdleDisconnectMinutes].where((m) => m > 0);
  return values.isEmpty ? 0 : values.reduce((a, b) => a < b ? a : b);
}

String idleLabel(AppLocalizations l, int minutes) =>
    minutes == 0 ? l.settingsIdleOff : l.settingsIdleMinutes('$minutes');

class _IdleRow extends StatelessWidget {
  const _IdleRow({required this.current});

  final HostSecuritySettings current;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final managed = current.managed.contains('idleDisconnectMinutes');
    final effective = effectiveIdleMinutes(current);
    final server = current.serverIdleDisconnectMinutes;
    final subtitle = server > 0
        ? '${l.settingsIdleServer(idleLabel(l, server))}\n'
              '${l.settingsIdleEffective(idleLabel(l, effective))}'
        : null;
    if (managed) {
      return ManagedRow(
        key: const ValueKey('settings-idle-managed'),
        icon: Icons.timer_outlined,
        title: l.settingsIdleTitle,
        subtitle: idleLabel(l, current.idleDisconnectMinutes),
      );
    }
    return KdNavRow(
      key: const ValueKey('settings-idle'),
      icon: Icons.timer_outlined,
      title: l.settingsIdleTitle,
      subtitle: subtitle,
      trailing: SettingsValueChevron(idleLabel(l, current.idleDisconnectMinutes)),
      onTap: () => unawaited(showIdleSheet(context, current)),
    );
  }
}

class _AllowlistRow extends StatelessWidget {
  const _AllowlistRow({required this.current});

  final HostSecuritySettings current;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final managed = current.managed.contains('ipAllowlist');
    final count = current.ipAllowlist.length;
    final value = count == 0 ? l.settingsAllowOff : l.settingsAllowCount(count);
    if (managed) {
      return ManagedRow(
        key: const ValueKey('settings-allowlist-managed'),
        icon: Icons.shield_outlined,
        title: l.settingsAllowTitle,
        subtitle: value,
      );
    }
    return KdNavRow(
      key: const ValueKey('settings-allowlist'),
      icon: Icons.shield_outlined,
      title: l.settingsAllowTitle,
      trailing: SettingsValueChevron(value),
      onTap: () => unawaited(showAllowlistSheet(context, current)),
    );
  }
}
