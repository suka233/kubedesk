import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../settings/settings_lock.dart';
import 'install_widgets.dart';
import 'windows_install.dart';

/// Asks whether to remove the installed app, then runs the uninstall.
///
/// The installed app quits when the uninstaller is ready to delete its files,
/// so the "done" step is only seen when the app runs from somewhere else.
Future<void> showUninstallDialog(BuildContext context) async {
  final install = WindowsInstall.of(KubeDeskClient.instance);
  if (install == null) return;
  if (!await ensureUnlocked(context) || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _UninstallDialog(install: install),
  );
}

enum _Stage { confirm, working, done }

class _UninstallDialog extends StatefulWidget {
  const _UninstallDialog({required this.install});

  final WindowsInstall install;

  @override
  State<_UninstallDialog> createState() => _UninstallDialogState();
}

class _UninstallDialogState extends State<_UninstallDialog> {
  _Stage _stage = _Stage.confirm;
  InstallFailure? _failure;

  @override
  void initState() {
    super.initState();
    widget.install.addListener(_onInstallState);
  }

  @override
  void dispose() {
    widget.install.removeListener(_onInstallState);
    super.dispose();
  }

  /// The state of setup changed: the button may be free again.
  void _onInstallState() {
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    if (_stage == _Stage.working) return;
    setState(() {
      _stage = _Stage.working;
      _failure = null;
    });
    try {
      await widget.install.access.uninstall();
      if (mounted) setState(() => _stage = _Stage.done);
    } on Object catch (error) {
      if (!mounted) return;
      // Dismissing the Windows prompt is a choice, not an error: back to the question.
      // A timeout while setup is still busy means it was under way; otherwise the
      // prompt was never answered and nothing was changed.
      final failure = isInstallCancelled(error)
          ? null
          : InstallFailure.from(
              error,
              whileElevating: widget.install.state != WindowsInstallState.installing,
            );
      setState(() {
        _stage = _Stage.confirm;
        _failure = failure;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final failure = _failure;
    final cannotRun = failure?.kind == InstallFailureKind.launcherMissing;
    return PopScope(
      canPop: _stage != _Stage.working,
      child: KdDialog(
        key: const ValueKey('uninstall-dialog'),
        title: _stage == _Stage.done ? l.uninstallDoneTitle : l.uninstallDialogTitle,
        icon: _stage == _Stage.done ? Icons.check_rounded : Icons.delete_outline_rounded,
        tone: _stage == _Stage.done ? KdTone.success : KdTone.danger,
        maxWidth: 460,
        actions: switch (_stage) {
          _Stage.confirm => [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(cannotRun ? l.actionClose : l.actionCancel),
            ),
            if (!cannotRun)
              FilledButton(
                key: const ValueKey('uninstall-confirm'),
                style: FilledButton.styleFrom(backgroundColor: t.danger),
                // Not while an earlier setup is still running.
                onPressed: widget.install.state == WindowsInstallState.installing
                    ? null
                    : () => unawaited(_start()),
                child: Text(failure == null ? l.uninstallButton : l.actionRetry),
              ),
          ],
          _Stage.working => const [],
          _Stage.done => [
            FilledButton(
              key: const ValueKey('uninstall-done'),
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l.actionDone),
            ),
          ],
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (failure != null) ...[
              InstallProblemBanner(
                key: const ValueKey('uninstall-error'),
                failure: failure,
                titleOverride: l.uninstallFailedTitle,
              ),
              const SizedBox(height: KdTokens.s16),
            ],
            switch (_stage) {
              _Stage.confirm => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l.uninstallBodyRemoves, style: text.bodyMedium),
                  const SizedBox(height: KdTokens.s12),
                  InstallNote(
                    key: const ValueKey('uninstall-note-keeps'),
                    icon: Icons.fingerprint_rounded,
                    text: l.uninstallBodyKeeps,
                  ),
                  InstallNote(
                    key: const ValueKey('uninstall-note-exit'),
                    icon: Icons.admin_panel_settings_outlined,
                    text: l.uninstallBodyExit,
                  ),
                ],
              ),
              _Stage.working => InstallStep(
                key: const ValueKey('uninstall-working'),
                label: l.uninstallWorking,
                hint: l.installStepElevatingHint,
                state: InstallStepState.active,
              ),
              _Stage.done => Text(
                l.uninstallDoneBody,
                key: const ValueKey('uninstall-done-body'),
                style: text.bodyMedium,
              ),
            },
          ],
        ),
      ),
    );
  }
}
