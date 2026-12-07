import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../onboarding/privacy_note.dart';
import '../settings/settings_lock.dart';
import 'install_widgets.dart';
import 'windows_install.dart';

/// Opens the install dialog: what installing brings, the two options, then the
/// progress and the way back into the installed app.
///
/// Settings that are locked with a PIN ask for it first. Does nothing where the
/// install controls do not apply, or this copy cannot install itself.
Future<void> showInstallDialog(BuildContext context) async {
  final install = WindowsInstall.of(KubeDeskClient.instance);
  if (install == null || !install.canInstall) return;
  if (!await ensureUnlocked(context) || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _InstallDialog(install: install),
  );
}

enum _Stage {
  options,
  working,

  /// Setup ran out of time but is still going: the window follows it.
  stalled,
  done,
}

class _InstallDialog extends StatefulWidget {
  const _InstallDialog({required this.install});

  final WindowsInstall install;

  @override
  State<_InstallDialog> createState() => _InstallDialogState();
}

class _InstallDialogState extends State<_InstallDialog> {
  bool _shortcut = false;
  bool _service = true;
  _Stage _stage = _Stage.options;
  InstallProgress _phase = InstallProgress.elevating;
  bool _relaunching = false;

  /// What went wrong the last time, shown above the options (or the buttons of
  /// the last step) until the next try. A cancelled prompt leaves nothing.
  InstallFailure? _failure;
  bool _failedRelaunch = false;
  StreamSubscription<InstallProgress>? _sub;

  /// The request to cancel was sent and is being answered.
  bool _cancelling = false;

  /// The installer had gone past the point where it can be stopped.
  bool _cancelTooLate = false;

  WindowsInstallAccess get _access => widget.install.access;

  @override
  void initState() {
    super.initState();
    widget.install.addListener(_onInstallState);
  }

  @override
  void dispose() {
    widget.install.removeListener(_onInstallState);
    unawaited(_sub?.cancel());
    super.dispose();
  }

  /// The install state changed: a setup that ran out of time has ended, one way
  /// or the other, or the Install button may be used again.
  void _onInstallState() {
    if (!mounted) return;
    if (_stage != _Stage.stalled) {
      setState(() {});
      return;
    }
    final state = widget.install.state;
    if (state == WindowsInstallState.installing) return;
    setState(() {
      if (state == WindowsInstallState.installed) {
        _failure = null;
        _phase = InstallProgress.done;
        _stage = _Stage.done;
      } else {
        _stage = _Stage.options;
      }
    });
  }

  Future<void> _start() async {
    if (_stage == _Stage.working) return;
    setState(() {
      _stage = _Stage.working;
      _phase = InstallProgress.elevating;
      _failure = null;
      _cancelling = false;
      _cancelTooLate = false;
    });
    unawaited(_sub?.cancel());
    _sub = _access.installProgress.listen((progress) {
      if (mounted && progress.index > _phase.index) setState(() => _phase = progress);
    });
    try {
      await _access.install(desktopShortcut: _shortcut, service: _service);
      if (mounted) {
        setState(() {
          _phase = InstallProgress.done;
          _stage = _Stage.done;
        });
      }
    } on Object catch (error) {
      if (!mounted) return;
      // Dismissing the Windows prompt, or withdrawing the request, is a choice,
      // not an error: back to the options.
      final failure = isInstallCancelled(error)
          ? null
          : InstallFailure.from(error, whileElevating: _phase == InstallProgress.elevating);
      // Setup was under way and is still: say so and follow it.
      final stalls =
          failure != null &&
          failure.kind == InstallFailureKind.timeout &&
          !failure.whileElevating &&
          widget.install.state == WindowsInstallState.installing;
      setState(() {
        _stage = stalls ? _Stage.stalled : _Stage.options;
        _failure = failure;
        _failedRelaunch = false;
        _cancelling = false;
      });
    } finally {
      unawaited(_sub?.cancel());
      _sub = null;
    }
  }

  /// Asks the installer to stop before it has changed anything. If it accepts,
  /// the install call ends as cancelled and the options come back by themselves.
  Future<void> _cancel() async {
    if (_cancelling) return;
    setState(() => _cancelling = true);
    var accepted = false;
    try {
      accepted = await _access.cancelInstall();
    } on Object {
      accepted = false;
    }
    if (!mounted || accepted) return;
    setState(() {
      _cancelling = false;
      _cancelTooLate = true;
    });
  }

  Future<void> _relaunch() async {
    if (_relaunching) return;
    setState(() {
      _relaunching = true;
      _failure = null;
    });
    try {
      await _access.relaunchInstalled();
      // The installed copy takes over and this process exits; if it is still
      // here, there is nothing more for this window to say.
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _relaunching = false;
        _failure = InstallFailure.from(error);
        _failedRelaunch = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final failure = _failure;
    final cannotInstall = failure?.kind == InstallFailureKind.launcherMissing;
    final setupRunning = widget.install.state == WindowsInstallState.installing;
    return PopScope(
      canPop: _stage != _Stage.working && !_relaunching,
      child: KdDialog(
        key: const ValueKey('install-dialog'),
        title: l.installDialogTitle,
        icon: Icons.download_for_offline_outlined,
        maxWidth: 520,
        scrollable: false,
        actions: switch (_stage) {
          _Stage.options => [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(cannotInstall ? l.actionClose : l.actionCancel),
            ),
            if (!cannotInstall)
              FilledButton.icon(
                key: const ValueKey('install-start'),
                autofocus: true,
                onPressed: setupRunning ? null : () => unawaited(_start()),
                icon: const Icon(Icons.shield_outlined, size: 18),
                label: Text(failure == null ? l.installButton : l.actionRetry),
              ),
          ],
          _Stage.working => [
            // Only while Windows still waits for the user: later nothing can be undone.
            if (_phase == InstallProgress.elevating && !_cancelTooLate)
              TextButton(
                key: const ValueKey('install-cancel'),
                onPressed: _cancelling ? null : () => unawaited(_cancel()),
                child: Text(_cancelling ? l.installCancelling : l.installCancel),
              ),
          ],
          _Stage.stalled => [
            TextButton(
              key: const ValueKey('install-close'),
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l.actionClose),
            ),
          ],
          _Stage.done => [
            TextButton(
              key: const ValueKey('install-later'),
              onPressed: _relaunching ? null : () => Navigator.of(context).pop(),
              child: Text(l.installLater),
            ),
            FilledButton(
              key: const ValueKey('install-relaunch'),
              autofocus: true,
              onPressed: _relaunching ? null : () => unawaited(_relaunch()),
              child: _relaunching
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: context.kd.textTertiary,
                          ),
                        ),
                        const SizedBox(width: KdTokens.s8),
                        Text(l.installRelaunching),
                      ],
                    )
                  : Text(l.installRelaunch),
            ),
          ],
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (failure != null)
              Padding(
                padding: const EdgeInsets.only(bottom: KdTokens.s16),
                child: InstallProblemBanner(
                  key: const ValueKey('install-error'),
                  failure: failure,
                  titleOverride: _failedRelaunch
                      ? l.installRelaunchFailedTitle
                      : l.installFailedTitle,
                ),
              ),
            Flexible(
              child: SingleChildScrollView(
                child: AnimatedSize(
                  duration: KdTokens.medium,
                  curve: KdTokens.curve,
                  alignment: Alignment.topCenter,
                  child: switch (_stage) {
                    _Stage.options => _Options(
                      shortcut: _shortcut,
                      service: _service,
                      onShortcut: (v) => setState(() => _shortcut = v),
                      onService: (v) => setState(() => _service = v),
                    ),
                    _Stage.working || _Stage.stalled || _Stage.done => _Progress(
                      phase: _phase,
                      withService: _service,
                      done: _stage == _Stage.done,
                      stalled: _stage == _Stage.stalled,
                      cancelTooLate: _cancelTooLate && _stage == _Stage.working,
                    ),
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Options extends StatelessWidget {
  const _Options({
    required this.shortcut,
    required this.service,
    required this.onShortcut,
    required this.onService,
  });

  final bool shortcut;
  final bool service;
  final ValueChanged<bool> onShortcut;
  final ValueChanged<bool> onService;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l.installIntro, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        const SizedBox(height: KdTokens.s12),
        InstallBenefit(label: l.installBenefitStartup, needsService: true, serviceOn: service),
        InstallBenefit(label: l.installBenefitLock, needsService: true, serviceOn: service),
        InstallBenefit(label: l.installBenefitUac, needsService: true, serviceOn: service),
        InstallBenefit(label: l.installBenefitShortcut, needsService: false, serviceOn: service),
        const SizedBox(height: KdTokens.s20),
        Text(
          l.installOptionsTitle.toUpperCase(),
          style: text.labelSmall!.copyWith(color: t.textTertiary, letterSpacing: 0.8),
        ),
        const SizedBox(height: KdTokens.s8),
        InstallChoice(
          key: const ValueKey('install-option-service'),
          title: l.installOptionService,
          hint: l.installOptionServiceHint,
          value: service,
          onChanged: onService,
        ),
        const SizedBox(height: KdTokens.s8),
        InstallChoice(
          key: const ValueKey('install-option-shortcut'),
          title: l.installOptionShortcut,
          hint: l.installOptionShortcutHint,
          value: shortcut,
          onChanged: onShortcut,
        ),
        const SizedBox(height: KdTokens.s16),
        InstallNote(
          key: const ValueKey('install-note-uac'),
          icon: Icons.admin_panel_settings_outlined,
          text: l.installNoteUac,
        ),
        InstallNote(
          key: const ValueKey('install-note-id'),
          icon: Icons.tag_rounded,
          text: l.installNoteId,
        ),
        InstallNote(
          key: const ValueKey('install-note-firewall'),
          icon: Icons.local_fire_department_outlined,
          text: l.installNoteFirewall,
        ),
        PrivacyNote(key: const ValueKey('install-note-privacy'), text: l.installNotePrivacy),
      ],
    );
  }
}

/// The steps of a running install, and the way on when it is done.
class _Progress extends StatelessWidget {
  const _Progress({
    required this.phase,
    required this.withService,
    required this.done,
    this.stalled = false,
    this.cancelTooLate = false,
  });

  final InstallProgress phase;
  final bool withService;
  final bool done;

  /// Setup ran out of time but goes on.
  final bool stalled;

  /// A cancel was refused: setup had gone past the point of no return.
  final bool cancelTooLate;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    // Without the service step the installer never reports it.
    final reached = !withService && phase == InstallProgress.service
        ? InstallProgress.copying
        : phase;
    InstallStepState stateOf(InstallProgress step) {
      if (done || reached == InstallProgress.done) return InstallStepState.done;
      if (step == InstallProgress.done) return InstallStepState.pending;
      if (reached.index > step.index) return InstallStepState.done;
      return reached == step ? InstallStepState.active : InstallStepState.pending;
    }

    final steps = [
      (
        InstallProgress.elevating,
        l.installStepElevating,
        stateOf(InstallProgress.elevating) == InstallStepState.active
            ? l.installStepElevatingHint
            : null,
      ),
      (InstallProgress.copying, l.installStepCopying, null),
      if (withService) (InstallProgress.service, l.installStepService, null),
      (InstallProgress.done, l.installStepDone, null),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (step, label, hint) in steps)
          InstallStep(
            key: ValueKey('install-step-${step.name}'),
            label: label,
            hint: hint,
            state: stateOf(step),
          ),
        const SizedBox(height: KdTokens.s12),
        if (done)
          KdBanner(
            key: const ValueKey('install-done'),
            tone: KdTone.success,
            title: l.installDoneTitle,
            message: l.installDoneBody,
          )
        else if (stalled)
          Text(
            l.installStalledWait,
            key: const ValueKey('install-stalled'),
            style: text.bodySmall!.copyWith(color: t.textTertiary),
          )
        else ...[
          if (cancelTooLate)
            Padding(
              padding: const EdgeInsets.only(bottom: KdTokens.s4),
              child: Text(
                l.installCancelTooLate,
                key: const ValueKey('install-cancel-late'),
                style: text.bodySmall!.copyWith(color: t.warning),
              ),
            ),
          Text(l.installKeepOpen, style: text.bodySmall!.copyWith(color: t.textTertiary)),
        ],
      ],
    );
  }
}
