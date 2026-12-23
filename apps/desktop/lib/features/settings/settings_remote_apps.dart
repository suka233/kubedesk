import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/app_desktop_memory.dart';
import '../../shell/app_view_memory.dart';
import '../session/app_shell/remote_app_shell.dart';
import '../session/app_view_picker.dart' show AppViewIcon;
import '../session/app_windows/app_window_registry.dart';
import 'settings_island_style.dart';
import 'settings_widgets.dart';

/// What the person decides about remote apps as parts of this computer: how the island at
/// the top of their windows looks and comes out, whether the program stays in the tray when
/// its main window is closed, and, for each app of each other computer they have used,
/// whether its notifications are shown here too.
///
/// Each part is only there where it is of use: the island where remote apps have windows of
/// their own, the rest where the program has a tray and notifications to give them to.
class RemoteAppsSettingsSection extends StatelessWidget {
  const RemoteAppsSettingsSection({super.key, this.memory, this.island, this.isMac});

  /// What is kept; the one of the process where none is given.
  final AppDesktopMemory? memory;

  /// Where the choices for the island are kept; the one of the process where none is given.
  final AppViewMemory? island;

  /// Whether this is a Mac, for how the tray is called; worked out where null.
  final bool? isMac;

  @override
  Widget build(BuildContext context) {
    final memory = this.memory ?? AppDesktopMemory.instance;
    final island =
        this.island ??
        (RemoteAppViewRegistry.instance.windows == null ? null : AppViewMemory.instance);
    if (memory == null && island == null) return const SizedBox.shrink();
    final l = context.l10n;
    final mac =
        isMac ?? RemoteAppShell.instance?.isMac ?? defaultTargetPlatform == TargetPlatform.macOS;
    return ListenableBuilder(
      listenable: Listenable.merge([memory, island]),
      builder: (context, _) => Padding(
        padding: const EdgeInsets.only(top: KdTokens.s24),
        child: SettingsSection(
          title: l.settingsSectionRemoteApps,
          children: [
            if (island != null) ...[
              SettingTile(
                title: l.appIslandStyle,
                hint: l.settingsIslandStyleHint,
                block: true,
                child: IslandStyleOptions(
                  value: island.islandStyle,
                  onChanged: island.setIslandStyle,
                ),
              ),
              SettingTile(
                title: l.settingsIslandHover,
                hint: l.settingsIslandHoverHint,
                child: Switch(
                  key: const ValueKey('settings-island-hover'),
                  value: island.islandHoverExpand,
                  onChanged: island.setIslandHoverExpand,
                ),
              ),
            ],
            if (memory != null) ...[
              SettingTile(
                title: mac ? l.settingsKeepInMenuBar : l.settingsKeepInTray,
                hint: mac ? l.settingsKeepInMenuBarHint : l.settingsKeepInTrayHint,
                child: Switch(
                  key: const ValueKey('settings-keep-in-tray'),
                  value: memory.keepInTray,
                  onChanged: memory.setKeepInTray,
                ),
              ),
              SettingTile(
                title: l.settingsAppNotifications,
                hint: l.settingsAppNotificationsHint,
                block: true,
                child: _NotificationList(memory: memory),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NotificationList extends StatelessWidget {
  const _NotificationList({required this.memory});

  final AppDesktopMemory memory;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final records = memory.records;
    if (records.isEmpty) {
      return Container(
        key: const ValueKey('settings-app-notifications-empty'),
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16, horizontal: KdTokens.s16),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
        ),
        child: Row(
          children: [
            Icon(Icons.apps_outlined, size: 20, color: t.textTertiary),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                l.settingsAppNotificationsEmpty,
                style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: t.outline),
        borderRadius: BorderRadius.circular(KdTokens.rControl),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < records.length; i++) ...[
            if (i > 0) Divider(height: 1, color: t.outline),
            _AppRow(memory: memory, record: records[i]),
          ],
        ],
      ),
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({required this.memory, required this.record});

  final AppDesktopMemory memory;
  final RemoteAppRecord record;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final label = l.settingsAppNotificationsFor(record.appName, record.deviceName);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s8),
      child: Row(
        children: [
          AppViewIcon(icon: record.iconPng, name: record.appName, size: 32),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  record.appName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 1),
                Row(
                  children: [
                    Icon(Icons.computer_rounded, size: 13, color: t.textTertiary),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        record.deviceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ),
                    if (record.shortcut.exists) ...[
                      const SizedBox(width: KdTokens.s8),
                      Icon(Icons.push_pin_rounded, size: 12, color: t.textTertiary),
                      const SizedBox(width: 2),
                      Text(
                        l.settingsAppHasShortcut,
                        key: ValueKey('settings-app-shortcut-${record.peerId}-${record.appKey}'),
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          Semantics(
            label: label,
            child: Switch(
              key: ValueKey('settings-app-notifications-${record.peerId}-${record.appKey}'),
              value: record.notifications,
              onChanged: (on) => memory.setNotifications(
                record.peerId,
                record.appKey,
                on,
                appName: record.appName,
                deviceName: record.deviceName,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
