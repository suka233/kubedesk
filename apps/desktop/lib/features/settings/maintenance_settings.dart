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
        StreamBuilder<UpdateStatus>(
          stream: maintenance.updates,
          initialData: maintenance.currentUpdate,
          builder: (context, snapshot) {
            final status = snapshot.data!;
            // A build that cannot install an update itself only points to the download.
            final manual = maintenance.manualUpdateDownload;
            final description = switch (status.phase) {
              UpdatePhase.disabled => l.updateDisabled,
              UpdatePhase.idle => l.updateCurrent,
              UpdatePhase.checking => l.updateChecking,
              UpdatePhase.available =>
                manual != null
                    ? l.updateManualAvailable(status.version)
                    : l.updateAvailable(status.version),
              UpdatePhase.downloading => l.updateDownloading,
              UpdatePhase.ready => l.updateReady(status.version),
              UpdatePhase.waitingForSessions => l.updateWaitForSessions,
              UpdatePhase.installing => l.updateInstalling,
              UpdatePhase.failed => status.error,
            };
            return SettingTile(
              title: l.updateTitle,
              hint: description,
              block: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (status.notes.isNotEmpty) Text(status.notes),
                  if (status.busy)
                    LinearProgressIndicator(value: status.progress)
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if ((manual != null && status.phase != UpdatePhase.disabled) ||
                            status.phase == UpdatePhase.idle ||
                            status.phase == UpdatePhase.failed)
                          OutlinedButton(
                            onPressed: () => unawaited(_run(maintenance.checkForUpdates)),
                            child: Text(l.updateCheck),
                          ),
                        if (status.phase == UpdatePhase.available && manual != null)
                          ManualDownloadButton(
                            key: const ValueKey('settings-update-download-manual'),
                            download: manual,
                            onError: (message) => setState(() => _error = message),
                          ),
                        if (status.phase == UpdatePhase.ready && manual == null)
                          FilledButton(
                            onPressed: () => unawaited(_run(maintenance.restartToUpdate)),
                            child: Text(l.updateInstall),
                          ),
                        if (status.phase == UpdatePhase.waitingForSessions) ...[
                          OutlinedButton(
                            onPressed: () => unawaited(_run(maintenance.cancelPendingUpdate)),
                            child: Text(l.updateCancelPending),
                          ),
                          FilledButton(
                            onPressed: () =>
                                unawaited(_run(() => confirmForcedUpdate(context, maintenance))),
                            child: Text(l.updateRestartNow),
                          ),
                        ],
                      ],
                    ),
                ],
              ),
            );
          },
        ),
        if (maintenance.automaticUpdateSettings case final settings?) ...[
          Divider(color: context.kd.outline),
          _AutoCheckTile(settings: settings),
          if (maintenance.manualUpdateDownload == null)
            StreamBuilder<bool>(
              stream: settings.autoInstallWhenIdleChanges,
              initialData: settings.autoInstallWhenIdle,
              builder: (context, snapshot) => MergeSemantics(
                child: SettingTile(
                  title: l.updateAutoInstallTitle,
                  hint: l.updateAutoInstallHint,
                  child: Switch(
                    key: const ValueKey('settings-auto-install-update'),
                    value: snapshot.data ?? settings.autoInstallWhenIdle,
                    onChanged: (enabled) =>
                        unawaited(_run(() => settings.setAutoInstallWhenIdle(enabled))),
                  ),
                ),
              ),
            ),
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

Future<void> confirmForcedUpdate(BuildContext context, DesktopMaintenance maintenance) async {
  final l = context.l10n;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l.updateRestartNow),
      content: Text(l.updateForceConfirmation(maintenance.currentUpdate.activeSessions)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('update-confirm-restart'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.updateRestartNow),
        ),
      ],
    ),
  );
  if (accepted == true && maintenance.currentUpdate.phase == UpdatePhase.waitingForSessions) {
    await maintenance.restartToUpdate(force: true);
  }
}

/// The switch for the scheduled update checks. It follows the preference, so a
/// change made elsewhere shows up here too.
class _AutoCheckTile extends StatelessWidget {
  const _AutoCheckTile({required this.settings});

  final AutomaticUpdateSettings settings;

  Future<void> _set(BuildContext context, bool enabled) async {
    final l = context.l10n;
    try {
      await settings.setAutoCheckForUpdates(enabled);
    } on Object {
      if (context.mounted) {
        showKdToast(context, l.updateAutoCheckSaveFailed, tone: KdTone.danger);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return StreamBuilder<bool>(
      stream: settings.autoCheckForUpdatesChanges,
      initialData: settings.autoCheckForUpdates,
      builder: (context, snapshot) => MergeSemantics(
        child: SettingTile(
          title: l.updateAutoCheckTitle,
          hint: l.updateAutoCheckHint,
          child: Switch(
            key: const ValueKey('settings-auto-update-check'),
            value: snapshot.data ?? settings.autoCheckForUpdates,
            onChanged: (value) => unawaited(_set(context, value)),
          ),
        ),
      ),
    );
  }
}

/// "Download new version": opens the package address in the browser. When no
/// browser starts, [onError] gets a line that says where to download it.
class ManualDownloadButton extends StatefulWidget {
  const ManualDownloadButton({
    super.key,
    required this.download,
    this.onError,
    this.compact = false,
  });

  final ManualUpdateDownload download;

  /// A text button, for the thin notice bar, instead of the filled one.
  final bool compact;

  /// Called with the text to show when the browser could not be started.
  final ValueChanged<String>? onError;

  @override
  State<ManualDownloadButton> createState() => _ManualDownloadButtonState();
}

class _ManualDownloadButtonState extends State<ManualDownloadButton> {
  bool _opening = false;

  Future<void> _open() async {
    if (_opening) return;
    final l = context.l10n;
    final url = widget.download.updateDownloadUrl;
    setState(() => _opening = true);
    try {
      await widget.download.openUpdateDownload();
    } on Object {
      if (mounted) {
        final message = l.updateDownloadOpenFailed(url);
        final report = widget.onError;
        if (report != null) {
          report(message);
        } else {
          showKdToast(context, message, tone: KdTone.danger);
        }
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = _opening ? null : () => unawaited(_open());
    const icon = Icon(Icons.open_in_new_rounded, size: 18);
    final label = Text(context.l10n.updateDownloadNew);
    return Tooltip(
      message: widget.download.updateDownloadUrl,
      child: widget.compact
          ? TextButton.icon(onPressed: onPressed, icon: icon, label: label)
          : FilledButton.icon(onPressed: onPressed, icon: icon, label: label),
    );
  }
}
