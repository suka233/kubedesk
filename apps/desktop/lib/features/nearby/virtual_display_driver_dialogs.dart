import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import '../install/install_widgets.dart';
import 'virtual_display_driver_texts.dart';

/// Explains what installing the virtual display driver does, and installs it once the person
/// agrees (Windows then asks for administrator permission). Returns whether it was installed.
/// The Windows prompt being dismissed closes the dialog with nothing said: it is the answer.
Future<bool> showInstallVirtualDisplayDriverDialog(
  BuildContext context, {
  VirtualDisplayDriverApi? driver,
}) => _show(context, driver ?? currentVirtualDisplayDriver(), _DriverAction.install);

/// Asks whether to remove the driver (and with it the certificate made for it), then removes
/// it. Returns whether it was removed.
Future<bool> showRemoveVirtualDisplayDriverDialog(
  BuildContext context, {
  VirtualDisplayDriverApi? driver,
}) => _show(context, driver ?? currentVirtualDisplayDriver(), _DriverAction.remove);

Future<bool> _show(
  BuildContext context,
  VirtualDisplayDriverApi? driver,
  _DriverAction action,
) async {
  if (driver == null) return false;
  final done = await showDialog<bool>(
    context: context,
    builder: (_) => _DriverDialog(driver: driver, action: action),
  );
  return done == true;
}

enum _DriverAction { install, remove }

enum _Stage { confirm, working, failed }

class _DriverDialog extends StatefulWidget {
  const _DriverDialog({required this.driver, required this.action});

  final VirtualDisplayDriverApi driver;
  final _DriverAction action;

  @override
  State<_DriverDialog> createState() => _DriverDialogState();
}

class _DriverDialogState extends State<_DriverDialog> {
  _Stage _stage = _Stage.confirm;
  DriverFailureInfo? _failure;

  bool get _installing => widget.action == _DriverAction.install;

  Future<void> _run() async {
    if (_stage == _Stage.working) return;
    final l = context.l10n;
    setState(() {
      _stage = _Stage.working;
      _failure = null;
    });
    try {
      await (_installing ? widget.driver.install() : widget.driver.remove());
      if (!mounted) return;
      // The toast belongs to the page behind, which shows the new state as well.
      showKdToast(context, _installing ? l.vddInstalled : l.vddRemoved);
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      final failure = describeDriverFailure(l, error, removing: !_installing);
      if (failure == null) {
        Navigator.of(context).pop(false);
        return;
      }
      setState(() {
        _stage = _Stage.failed;
        _failure = failure;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final failure = _failure;
    final retry = failure?.retryable ?? false;
    return PopScope(
      canPop: _stage != _Stage.working,
      child: KdDialog(
        key: ValueKey(_installing ? 'vdd-install-dialog' : 'vdd-remove-dialog'),
        title: _installing ? l.vddInstallTitle : l.vddRemoveTitle,
        icon: _installing ? Icons.add_to_queue_rounded : Icons.delete_outline_rounded,
        tone: _installing ? KdTone.accent : KdTone.danger,
        maxWidth: 480,
        actions: switch (_stage) {
          _Stage.confirm => [
            TextButton(
              key: const ValueKey('vdd-cancel'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l.actionCancel),
            ),
            FilledButton(
              key: const ValueKey('vdd-confirm'),
              style: _installing ? null : FilledButton.styleFrom(backgroundColor: t.danger),
              onPressed: () => unawaited(_run()),
              child: Text(_installing ? l.vddInstallAction : l.vddRemoveAction),
            ),
          ],
          _Stage.working => const [],
          _Stage.failed => [
            TextButton(
              key: const ValueKey('vdd-close'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l.actionClose),
            ),
            if (retry)
              FilledButton(
                key: const ValueKey('vdd-retry'),
                style: _installing ? null : FilledButton.styleFrom(backgroundColor: t.danger),
                onPressed: () => unawaited(_run()),
                child: Text(l.actionRetry),
              ),
          ],
        },
        child: AnimatedSize(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: switch (_stage) {
            _Stage.confirm =>
              _installing ? const _InstallExplanation() : const _RemoveExplanation(),
            _Stage.working => InstallStep(
              key: const ValueKey('vdd-working'),
              label: _installing ? l.vddInstalling : l.vddRemoving,
              hint: l.installStepElevatingHint,
              state: InstallStepState.active,
            ),
            _Stage.failed => _Failure(key: const ValueKey('vdd-failure'), info: failure!),
          },
        ),
      ),
    );
  }
}

/// What installing does, in the order it happens, and the Windows prompt that follows.
class _InstallExplanation extends StatelessWidget {
  const _InstallExplanation();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('vdd-install-explanation'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.vddInstallLead, style: text.bodyMedium!.copyWith(color: context.kd.textPrimary)),
        const SizedBox(height: KdTokens.s12),
        _Point(icon: Icons.key_off_outlined, text: l.vddInstallCertificate),
        _Point(icon: Icons.verified_user_outlined, text: l.vddInstallTrust),
        _Point(icon: Icons.delete_sweep_outlined, text: l.vddInstallRemoval),
        _Point(icon: Icons.admin_panel_settings_outlined, text: l.vddAdminNext),
      ],
    );
  }
}

class _RemoveExplanation extends StatelessWidget {
  const _RemoveExplanation();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('vdd-remove-explanation'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.vddRemoveBody, style: text.bodyMedium!.copyWith(color: context.kd.textPrimary)),
        const SizedBox(height: KdTokens.s12),
        _Point(icon: Icons.admin_panel_settings_outlined, text: l.vddAdminNext),
      ],
    );
  }
}

/// One thing to know, with a small icon that hints at what it is about.
class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: ExcludeSemantics(child: Icon(icon, size: 18, color: t.textTertiary)),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// A failed install or removal: what happened, and where the log is when the error names it.
class _Failure extends StatelessWidget {
  const _Failure({super.key, required this.info});

  final DriverFailureInfo info;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final path = info.logPath;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KdBanner(tone: KdTone.danger, title: info.title, message: info.body),
          if (path != null) ...[
            const SizedBox(height: KdTokens.s12),
            Text(
              l.vddLogFile,
              style: text.labelMedium!.copyWith(color: t.textTertiary),
            ),
            const SizedBox(height: KdTokens.s4),
            Container(
              key: const ValueKey('vdd-log-path'),
              padding: const EdgeInsets.only(left: KdTokens.s12),
              decoration: BoxDecoration(
                color: t.surfaceSunken,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                border: Border.all(color: t.outline),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
                      child: SelectableText(
                        path,
                        style: monoStyle(
                          context,
                          size: 12.5,
                          weight: FontWeight.w400,
                          color: t.textPrimary,
                          letterSpacing: 0,
                        ),
                      ),
                    ),
                  ),
                  KdCopyButton(
                    text: () => path,
                    tooltip: l.vddLogCopy,
                    copiedTooltip: l.vddLogCopied,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
