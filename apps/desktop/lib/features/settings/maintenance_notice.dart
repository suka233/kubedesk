import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/host_support.dart' show isLinuxDesktop;
import '../onboarding/permission_guide.dart';
import 'maintenance_settings.dart' show ManualDownloadButton, confirmForcedUpdate;

/// Verified update notification and the first-run host-permission entry point.
class MaintenanceNotice extends StatefulWidget {
  const MaintenanceNotice({super.key, this.promptForPermissions = true});

  /// Lets a background relaunch stay in the tray.
  final bool promptForPermissions;
  @override
  State<MaintenanceNotice> createState() => _MaintenanceNoticeState();
}

class _MaintenanceNoticeState extends State<MaintenanceNotice> {
  static bool _permissionPromptShown = false;

  @override
  void initState() {
    super.initState();
    // A Linux service needs no permission from the person at the computer.
    if (widget.promptForPermissions &&
        !_permissionPromptShown &&
        !isLinuxDesktop(KubeDeskClient.instance) &&
        KubeDeskClient.instance.desktopMaintenance?.hostServiceSupported == true) {
      _permissionPromptShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_promptPermissions()));
    }
  }

  Future<void> _promptPermissions() async {
    try {
      final permissions = await KubeDeskClient.instance.desktopMaintenance!.helperPermissions();
      if (mounted && permissions.applicable && !permissions.allGranted) {
        await showPermissionGuideDialog(context, forService: true);
      }
    } catch (_) {
      if (mounted) await showPermissionGuideDialog(context, forService: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final maintenance = KubeDeskClient.instance.desktopMaintenance;
    if (maintenance == null) return const SizedBox.shrink();
    return StreamBuilder<UpdateStatus>(
      stream: maintenance.updates,
      initialData: maintenance.currentUpdate,
      builder: (context, snapshot) {
        final status = snapshot.data!;
        final manual = maintenance.manualUpdateDownload;
        if (!const {
          UpdatePhase.available,
          UpdatePhase.downloading,
          UpdatePhase.ready,
          UpdatePhase.waitingForSessions,
          UpdatePhase.installing,
        }.contains(status.phase)) {
          return const SizedBox.shrink();
        }
        return Semantics(
          liveRegion: true,
          child: Material(
            color: context.kd.accentSoft,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      status.phase == UpdatePhase.waitingForSessions
                          ? context.l10n.updateWaitForSessions
                          : manual != null
                          ? context.l10n.updateManualAvailable(status.version)
                          : context.l10n.updateAvailable(status.version),
                    ),
                  ),
                  if (status.busy)
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, value: status.progress),
                    )
                  else if (manual != null)
                    ManualDownloadButton(
                      key: const ValueKey('update-notice-download-manual'),
                      download: manual,
                      compact: true,
                    )
                  else if (status.phase == UpdatePhase.ready)
                    TextButton(
                      onPressed: () => unawaited(_run(context, maintenance.restartToUpdate)),
                      child: Text(context.l10n.updateInstall),
                    )
                  else if (status.phase == UpdatePhase.waitingForSessions) ...[
                    TextButton(
                      onPressed: () => unawaited(_run(context, maintenance.cancelPendingUpdate)),
                      child: Text(context.l10n.updateCancelPending),
                    ),
                    TextButton(
                      onPressed: () =>
                          unawaited(_run(context, () => confirmForcedUpdate(context, maintenance))),
                      child: Text(context.l10n.updateRestartNow),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _run(BuildContext context, Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (context.mounted) showKdToast(context, '$error');
    }
  }
}
