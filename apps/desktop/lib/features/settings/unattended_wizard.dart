import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../home/host_support.dart' show isLinuxDesktop;
import '../install/install_dialog.dart';
import '../install/windows_install.dart';
import '../onboarding/permission_guide.dart';
import 'fixed_password_dialog.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';
import 'unattended_background.dart';
import 'unattended_status.dart';

/// Short name of one condition, for the summary line.
String unattendedKindName(AppLocalizations l, UnattendedKind kind) => switch (kind) {
  UnattendedKind.fixedPassword => l.settingsUnattendedKindFixed,
  UnattendedKind.background => l.settingsUnattendedKindBackground,
  UnattendedKind.permissions => l.settingsUnattendedKindPermissions,
  UnattendedKind.approval => l.settingsUnattendedKindApproval,
};

/// "3 items left: fixed password, ..." or the ready sentence.
String unattendedSummary(AppLocalizations l, UnattendedReadiness r) {
  if (r.ready) return l.settingsUnattendedReady;
  final names = [
    for (final i in r.items)
      if (!i.met) unattendedKindName(l, i.kind),
  ].join(l.settingsUnattendedSeparator);
  return l.settingsUnattendedMissing(r.missing, names);
}

/// The settings row that opens the wizard. Renders nothing while the status is
/// unknown or when the client cannot report it.
class UnattendedSettingTile extends StatelessWidget {
  const UnattendedSettingTile({super.key});

  @override
  Widget build(BuildContext context) => UnattendedReadinessBuilder(
    builder: (context, r) {
      if (r == null) return const SizedBox.shrink();
      final l = context.l10n;
      return SettingTile(
        title: l.settingsUnattendedTitle,
        hint: unattendedSummary(l, r),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            KdStatusPill(
              key: const ValueKey('settings-unattended-pill'),
              label: r.ready
                  ? l.settingsUnattendedPillReady
                  : l.settingsUnattendedPillMissing(r.missing),
              tone: r.ready ? KdTone.success : KdTone.warning,
            ),
            const SizedBox(width: KdTokens.s12),
            OutlinedButton(
              key: const ValueKey('settings-unattended-open'),
              onPressed: () => unawaited(showUnattendedWizard(context)),
              // Nothing to set up for a sign-in that can only look.
              child: Text(r.readOnly ? l.settingsUnattendedCheck : l.settingsUnattendedOpen),
            ),
          ],
        ),
      );
    },
  );
}

/// A quiet line on the home device card. Renders nothing while the status is
/// unknown or when the client cannot report it.
class UnattendedHomeRow extends StatelessWidget {
  const UnattendedHomeRow({super.key});

  @override
  Widget build(BuildContext context) => UnattendedReadinessBuilder(
    builder: (context, r) {
      if (r == null) return const SizedBox.shrink();
      final l = context.l10n;
      final t = context.kd;
      return Column(
        key: const ValueKey('home-unattended-row'),
        children: [
          KdSettingRow(
            title: l.settingsUnattendedTitle,
            leading: Icon(
              r.ready ? Icons.verified_user_outlined : Icons.shield_outlined,
              size: 18,
              color: r.ready ? t.success : t.textTertiary,
            ),
            subtitle: unattendedSummary(l, r),
            trailing: OutlinedButton(
              key: const ValueKey('home-unattended-open'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(64, KdTokens.compactControlHeight),
              ),
              onPressed: () => unawaited(showUnattendedWizard(context)),
              child: Text(
                r.ready || r.readOnly ? l.settingsUnattendedCheck : l.settingsUnattendedSetUp,
              ),
            ),
          ),
          const Divider(),
        ],
      );
    },
  );
}

Future<void> showUnattendedWizard(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _UnattendedWizard());

class _UnattendedWizard extends StatefulWidget {
  const _UnattendedWizard();

  @override
  State<_UnattendedWizard> createState() => _UnattendedWizardState();
}

class _UnattendedWizardState extends State<_UnattendedWizard> with WidgetsBindingObserver {
  final GlobalKey<UnattendedReadinessBuilderState> _status = GlobalKey();
  UnattendedKind? _busy;
  bool _acting = false;
  Object? _error;

  /// Where turning on the background item stands, under its row.
  BackgroundProgress? _background;

  /// Whether a check that the person asked for after allowing the item is running.
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Coming back from System Settings, the item may have been allowed: look, and carry on if so.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _background is BackgroundNeedsApproval && !_acting) {
      unawaited(_continueIfAllowed());
    }
  }

  Future<void> _continueIfAllowed() async {
    final maintenance = KubeDeskClient.instance.desktopMaintenance;
    if (maintenance == null) return;
    try {
      if ((await maintenance.hostServiceStatus()).registration != 'enabled') return;
    } on Exception {
      return;
    }
    if (mounted && _background is BackgroundNeedsApproval && !_acting) {
      await _turnOnBackground();
    }
  }

  /// Runs one action. [spin] shows the button as busy; actions that open a
  /// dialog of their own leave it off, since the dialog is the activity.
  Future<void> _run(
    UnattendedKind kind,
    Future<void> Function() action, {
    bool spin = true,
  }) async {
    if (_acting) return;
    setState(() {
      _acting = true;
      _busy = spin ? kind : null;
      _error = null;
    });
    try {
      await action();
    } on Object catch (error) {
      if (mounted) _error = error;
    } finally {
      if (mounted) {
        setState(() {
          _acting = false;
          _busy = null;
        });
        unawaited(_status.currentState?.reload());
      }
    }
  }

  Future<void> _change(AppSettings Function(AppSettings s) change) async {
    await runUnlocked(context, () => SettingsController.instance.update(change));
  }

  /// Turns the background item on and says how it went. [recheck] is the person asking again
  /// after they allowed the item in System Settings.
  Future<void> _turnOnBackground({bool recheck = false}) async {
    if (_acting) return;
    setState(() {
      _acting = true;
      _error = null;
      if (recheck) {
        _checking = true;
      } else {
        _busy = UnattendedKind.background;
        _background = const BackgroundWorking();
      }
    });
    BackgroundProgress? next;
    try {
      final done = await runUnlocked(
        context,
        () => SettingsController.instance.update((s) => s.copyWith(launchAtLogin: true)),
      );
      // Giving up on the PIN is not a failure: back to where it was.
      next = done ? const BackgroundDone() : null;
    } on HostServiceChangeException catch (change) {
      next = switch (change.result) {
        HostServiceChangeResult(status: HostServiceChangeStatus.enabled) => const BackgroundDone(),
        HostServiceChangeResult(status: HostServiceChangeStatus.disabled) => null,
        HostServiceChangeResult(
          status: HostServiceChangeStatus.requiresApproval,
          :final openLoginSettings?,
        ) =>
          BackgroundNeedsApproval(openLoginSettings, stillWaiting: recheck),
        HostServiceChangeResult(status: HostServiceChangeStatus.requiresApproval) =>
          BackgroundFailed(change),
        HostServiceChangeResult(status: HostServiceChangeStatus.requiresTrustedServer) =>
          const BackgroundNeedsServer(),
        HostServiceChangeResult(:final error) => BackgroundFailed(error),
      };
    } on Object catch (error) {
      if (isSettingsGateError(error)) {
        _error = error;
      } else {
        next = BackgroundFailed(error);
      }
    }
    if (!mounted) return;
    setState(() {
      _acting = false;
      _busy = null;
      _checking = false;
      _background = next;
    });
    unawaited(_status.currentState?.reload());
  }

  /// Opens the Login Items pane; if even that fails, says so like any other failure.
  Future<void> _openLoginSettings(Future<void> Function() open) async {
    try {
      await open();
    } on Exception catch (error) {
      if (mounted) setState(() => _background = BackgroundFailed(error));
    }
  }

  Future<void> _act(UnattendedItem item, UnattendedReadiness r) => switch (item.kind) {
    UnattendedKind.fixedPassword => _run(
      item.kind,
      () => showFixedPasswordDialog(context),
      spin: false,
    ),
    UnattendedKind.background => _turnOnBackground(),
    UnattendedKind.permissions => _run(
      item.kind,
      () => showPermissionGuideDialog(context, forService: r.backgroundEnabled),
      spin: false,
    ),
    UnattendedKind.approval => _run(
      item.kind,
      () => _change((s) => s.copyWith(approvalMode: ApprovalMode.fixedPasswordDirect)),
    ),
  };

  /// The note under the background row, once the person has tried to turn it on.
  Widget? _backgroundNote(UnattendedItem item, UnattendedReadiness r) {
    final progress = _background;
    if (progress == null || (item.met && progress is! BackgroundDone)) return null;
    final maintenance = KubeDeskClient.instance.desktopMaintenance;
    return BackgroundProgressNote(
      progress: progress,
      checking: _checking,
      permissionsNext: r.items.any((i) => i.kind == UnattendedKind.permissions && !i.met),
      canOpenLoginSettings: maintenance != null && r.platform == DevicePlatform.macos,
      onOpenLoginSettings: () => unawaited(
        _openLoginSettings(switch (progress) {
          BackgroundNeedsApproval(:final openLoginSettings) => openLoginSettings,
          _ => maintenance!.openLoginSettings,
        }),
      ),
      onRecheck: () => unawaited(_turnOnBackground(recheck: true)),
      onRetry: () => unawaited(_turnOnBackground()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdDialog(
      title: l.settingsUnattendedTitle,
      icon: Icons.shield_outlined,
      maxWidth: 560,
      actions: [
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionDone),
        ),
      ],
      child: UnattendedReadinessBuilder(
        key: _status,
        builder: (context, r) {
          if (r == null) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: KdTokens.s24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l.settingsUnattendedIntro,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
              const SizedBox(height: KdTokens.s12),
              Align(
                alignment: Alignment.centerLeft,
                child: KdStatusPill(
                  key: const ValueKey('wizard-summary'),
                  label: r.ready
                      ? l.settingsUnattendedPillReady
                      : l.settingsUnattendedPillMissing(r.missing),
                  tone: r.ready ? KdTone.success : KdTone.warning,
                ),
              ),
              const SizedBox(height: KdTokens.s8),
              for (final item in r.items)
                _ItemRow(
                  item: item,
                  busy: _busy == item.kind,
                  disabled: _acting,
                  platform: r.platform,
                  note: item.kind == UnattendedKind.background ? _backgroundNote(item, r) : null,
                  // The note has buttons of its own for these two, and one of them leads.
                  showAction:
                      item.kind != UnattendedKind.background ||
                      (_background is! BackgroundNeedsApproval && _background is! BackgroundFailed),
                  onAction: () => unawaited(_act(item, r)),
                  onInstall: () => unawaited(
                    _run(item.kind, () => showInstallDialog(context), spin: false),
                  ),
                ),
              if (_error case final error?) ...[
                const SizedBox(height: KdTokens.s8),
                Text(
                  settingsErrorText(l, error),
                  style: text.bodySmall!.copyWith(color: t.danger),
                ),
                // A bare "try again" tells nobody what happened.
                if (!isSettingsGateError(error)) TechnicalDetails(text: technicalDetails(error)),
              ],
              const SizedBox(height: KdTokens.s12),
              const _SleepReminder(),
            ],
          );
        },
      ),
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.item,
    required this.busy,
    required this.disabled,
    required this.platform,
    required this.onAction,
    required this.onInstall,
    this.note,
    this.showAction = true,
  });

  final UnattendedItem item;
  final bool busy;
  final bool disabled;
  final DevicePlatform platform;
  final VoidCallback onAction;

  /// Shown under the row: how the action went and what to do next.
  final Widget? note;

  /// Whether the action button shows; a [note] with buttons of its own can take its place.
  final bool showAction;

  /// Opens the install dialog (Windows without the service).
  final VoidCallback onInstall;

  String _title(AppLocalizations l) => switch (item.kind) {
    UnattendedKind.fixedPassword => l.settingsUnattendedFixedTitle,
    UnattendedKind.background => l.settingsBackgroundTitle,
    UnattendedKind.permissions => l.settingsUnattendedPermissionsTitle,
    UnattendedKind.approval => l.settingsUnattendedApprovalTitle,
  };

  String _detail(AppLocalizations l) {
    switch (item.kind) {
      case UnattendedKind.fixedPassword:
        if (item.met) return l.settingsUnattendedFixedMet;
        return item.block == UnattendedBlock.administrator
            ? l.settingsUnattendedFixedAdminOnly
            : l.settingsUnattendedFixedMissing;
      case UnattendedKind.background:
        if (platform == DevicePlatform.macos) {
          return item.met
              ? l.settingsUnattendedBackgroundMacMet(Brand.productName)
              : l.settingsUnattendedBackgroundMacMissing(Brand.productName);
        }
        if (item.met) return l.settingsUnattendedBackgroundMet;
        return switch (item.block) {
          UnattendedBlock.afterInstall =>
            WindowsInstall.of(KubeDeskClient.instance)?.state == WindowsInstallState.installed
                ? l.installedNoServiceHint
                : l.settingsBackgroundAfterInstallHint,
          UnattendedBlock.serviceStopped =>
            platform == DevicePlatform.linux
                ? l.settingsUnattendedBackgroundStoppedLinux
                : l.settingsUnattendedBackgroundStopped,
          _ => l.settingsUnattendedBackgroundMissing,
        };
      case UnattendedKind.permissions:
        return item.met
            ? l.settingsUnattendedPermissionsMet
            : l.settingsUnattendedPermissionsMissing;
      case UnattendedKind.approval:
        if (item.met) return l.settingsUnattendedApprovalMet;
        return switch (item.block) {
          UnattendedBlock.managed => l.settingsUnattendedApprovalManaged,
          UnattendedBlock.administrator => l.settingsUnattendedApprovalAdminOnly,
          _ => l.settingsUnattendedApprovalMissing,
        };
    }
  }

  String _action(AppLocalizations l) => switch (item.kind) {
    UnattendedKind.fixedPassword => l.settingsUnattendedFixedAction,
    UnattendedKind.background => l.settingsUnattendedBackgroundAction,
    UnattendedKind.permissions => l.settingsUnattendedPermissionsAction,
    UnattendedKind.approval => l.settingsUnattendedApprovalAction,
  };

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final blocked = !item.met && item.block != UnattendedBlock.none;
    final tone = item.met ? t.success : (blocked ? t.textTertiary : t.warning);
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(
            item.met
                ? Icons.check_circle_rounded
                : item.block == UnattendedBlock.administrator
                ? Icons.lock_outline_rounded
                : blocked
                ? Icons.schedule_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 20,
            color: tone,
          ),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _title(l),
                style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(_detail(l), style: text.bodySmall!.copyWith(color: t.textSecondary)),
            ],
          ),
        ),
        if (item.actionable && showAction) ...[
          const SizedBox(width: KdTokens.s12),
          OutlinedButton(
            key: ValueKey('wizard-action-${item.kind.name}'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(64, KdTokens.compactControlHeight),
              foregroundColor: t.textPrimary,
            ),
            onPressed: disabled ? null : onAction,
            child: busy
                ? SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: t.textTertiary),
                  )
                : Text(_action(l)),
          ),
        ] else if (item.block == UnattendedBlock.afterInstall) ...[
          const SizedBox(width: KdTokens.s12),
          WindowsInstallBuilder(
            builder: (context, install) => install == null
                ? KdStatusPill(
                    key: const ValueKey('wizard-after-install'),
                    label: l.settingsBackgroundAfterInstall,
                    dot: false,
                    icon: Icons.download_for_offline_outlined,
                  )
                : OutlinedButton(
                    key: const ValueKey('wizard-install'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(64, KdTokens.compactControlHeight),
                      foregroundColor: t.textPrimary,
                    ),
                    onPressed: disabled || install.state == WindowsInstallState.installing
                        ? null
                        : onInstall,
                    child: Text(
                      install.state == WindowsInstallState.installed
                          ? l.installReinstall
                          : l.installButton,
                    ),
                  ),
          ),
        ],
      ],
    );
    return Semantics(
      container: true,
      label: '${_title(l)}, ${item.met ? l.settingsUnattendedPillReady : _detail(l)}',
      child: Padding(
        key: ValueKey('wizard-item-${item.kind.name}'),
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
        child: note == null
            ? row
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  row,
                  // Under the text, in line with it.
                  Padding(
                    padding: const EdgeInsets.only(left: 32, top: KdTokens.s8),
                    child: note,
                  ),
                ],
              ),
      ),
    );
  }
}

/// A computer that went to sleep cannot be reached. Says so, and offers the
/// "keep awake while controlled" switch right here when the client has it.
class _SleepReminder extends StatefulWidget {
  const _SleepReminder();

  @override
  State<_SleepReminder> createState() => _SleepReminderState();
}

class _SleepReminderState extends State<_SleepReminder> {
  Future<void> _toggle(HostSecurityAccess access, bool value) async {
    final l = context.l10n;
    try {
      await runUnlocked(
        context,
        () => access.setHostSecurity(access.hostSecurity.copyWith(keepAwake: value)),
      );
    } on KdError catch (error) {
      if (mounted) showKdToast(context, settingsErrorText(l, error), tone: KdTone.danger);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final client = KubeDeskClient.instance;
    // A Linux desktop cannot keep itself awake for a connection: there is no switch.
    final linux = isLinuxDesktop(client);
    final access = linux ? null : client.hostSecurityAccess;
    return Container(
      key: const ValueKey('wizard-sleep-reminder'),
      padding: const EdgeInsets.all(KdTokens.s16),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: t.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.bedtime_outlined, size: 20, color: t.textSecondary),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.settingsUnattendedSleepTitle,
                      style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      linux ? l.settingsUnattendedSleepBodyLinux : l.settingsUnattendedSleepBody,
                      style: text.bodySmall!.copyWith(color: t.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (access != null) ...[
            const SizedBox(height: KdTokens.s8),
            StreamBuilder<HostSecuritySettings>(
              initialData: access.hostSecurity,
              stream: access.hostSecurityChanges,
              builder: (context, snapshot) {
                final s = snapshot.data ?? access.hostSecurity;
                final managed = s.managed.contains('keepAwake');
                return Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.settingsHostSecAwakeTitle,
                        style: text.bodyMedium!.copyWith(fontWeight: FontWeight.w500),
                      ),
                    ),
                    Switch(
                      key: const ValueKey('wizard-keep-awake'),
                      value: s.keepAwake,
                      onChanged: managed ? null : (v) => unawaited(_toggle(access, v)),
                    ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}
