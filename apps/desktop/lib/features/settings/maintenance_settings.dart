import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../home/host_support.dart' show isLinuxDesktop;
import '../onboarding/permission_guide.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';
import 'update_tile.dart';

/// Uses the existing settings rows for update and host-service actions.
class MaintenanceSettings extends StatefulWidget {
  const MaintenanceSettings({super.key, required this.maintenance});
  final DesktopMaintenance maintenance;
  @override
  State<MaintenanceSettings> createState() => _MaintenanceSettingsState();
}

class _MaintenanceSettingsState extends State<MaintenanceSettings> {
  HostServiceStatus? _service;
  String? _error;
  bool _busy = false;

  /// Whether the block for the login item's permissions and removal shows. A
  /// Linux service has none of it: systemd and the package manager run and
  /// remove it, and its state is on the "Run in the background" row.
  bool get _showsService =>
      widget.maintenance.hostServiceSupported && !isLinuxDesktop(KubeDeskClient.instance);

  @override
  void initState() {
    super.initState();
    if (_showsService) unawaited(_refresh());
    SettingsController.instance.addListener(_settingsChanged);
  }

  void _settingsChanged() {
    if (_showsService) unawaited(_refresh());
  }

  @override
  void dispose() {
    SettingsController.instance.removeListener(_settingsChanged);
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final state = await widget.maintenance.hostServiceStatus();
      if (mounted) setState(() => _service = state);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (_showsService) await _refresh();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = isSettingsGateError(error)
              ? settingsErrorText(context.l10n, error)
              : '$error',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final maintenance = widget.maintenance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_showsService)
          SettingTile(
            title: l.hostServiceTitle,
            hint: l.hostServiceBody,
            block: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_service == null && _error == null) const LinearProgressIndicator(),
                if (_service != null) ...[
                  Text(_service!.enabled ? l.hostServiceRunning : l.hostServiceStopped),
                  if (_service!.registration == 'requiresApproval')
                    Text(l.hostServiceNeedsApproval),
                  if (_service!.error.isNotEmpty)
                    Text(_service!.error, style: TextStyle(color: context.kd.danger)),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(showPermissionGuideDialog(context, forService: true)),
                      child: Text(l.permissionGuideDialogTitle),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_run(maintenance.openLoginSettings)),
                      child: Text(l.hostServiceLoginSettings),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(
                              _run(() async {
                                // The PIN comes first: removing the process halfway
                                // would leave the switch on a service that is gone.
                                if (!await ensureUnlocked(this.context)) return;
                                await maintenance.uninstallHostService();
                                if (!mounted) return;
                                await runUnlocked(
                                  this.context,
                                  () => SettingsController.instance.update(
                                    (settings) => settings.copyWith(launchAtLogin: false),
                                  ),
                                );
                              }),
                            ),
                      child: Text(l.hostServiceUninstall),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (_showsService) Divider(color: context.kd.outline),
        UpdateTile(maintenance: maintenance),
        if (maintenance.automaticUpdateSettings case final settings?) ...[
          Divider(color: context.kd.outline),
          _UpdateSwitchTile(
            switchKey: const ValueKey('settings-auto-update-check'),
            title: l.updateAutoCheckTitle,
            hint: l.updateAutoCheckHint,
            value: settings.autoCheckForUpdates,
            changes: settings.autoCheckForUpdatesChanges,
            save: settings.setAutoCheckForUpdates,
          ),
          // Installing by itself belongs to the builds that install by themselves.
          if (maintenance.manualUpdateDownload == null) ...[
            Divider(color: context.kd.outline),
            _UpdateSwitchTile(
              switchKey: const ValueKey('settings-auto-install-update'),
              title: l.updateAutoInstallTitle,
              hint: l.updateAutoInstallHint,
              value: settings.autoInstallWhenIdle,
              changes: settings.autoInstallWhenIdleChanges,
              save: settings.setAutoInstallWhenIdle,
            ),
          ],
        ],
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(_error!, style: TextStyle(color: context.kd.danger)),
          ),
      ],
    );
  }
}

/// A switch for one of the update preferences. It follows the preference, so a
/// change made elsewhere shows up here too.
class _UpdateSwitchTile extends StatelessWidget {
  const _UpdateSwitchTile({
    required this.switchKey,
    required this.title,
    required this.hint,
    required this.value,
    required this.changes,
    required this.save,
  });

  final Key switchKey;
  final String title;
  final String hint;

  /// The saved value; the stream carries the changes after it.
  final bool value;
  final Stream<bool> changes;
  final Future<void> Function(bool enabled) save;

  Future<void> _set(BuildContext context, bool enabled) async {
    final l = context.l10n;
    try {
      await save(enabled);
    } on Object {
      if (context.mounted) {
        showKdToast(context, l.updateAutoCheckSaveFailed, tone: KdTone.danger);
      }
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
    stream: changes,
    initialData: value,
    builder: (context, snapshot) => MergeSemantics(
      child: SettingTile(
        title: title,
        hint: hint,
        child: Switch(
          key: switchKey,
          value: snapshot.data ?? value,
          onChanged: (enabled) => unawaited(_set(context, enabled)),
        ),
      ),
    ),
  );
}
