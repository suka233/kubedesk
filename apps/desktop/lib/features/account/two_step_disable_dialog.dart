import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'account_support.dart';
import 'sign_in_dialog.dart' show BusyLabel;
import 'two_step_support.dart';

/// Opens the dialog that turns two-step verification off for the signed-in account. Completes
/// with true once it is off.
Future<bool> showTwoStepDisableDialog(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const TwoStepDisableDialog(),
    ) ??
    false;

/// Says what turning two-step verification off means, and asks for the code that is on screen in
/// the authenticator app right now.
class TwoStepDisableDialog extends StatefulWidget {
  const TwoStepDisableDialog({super.key});

  @override
  State<TwoStepDisableDialog> createState() => _TwoStepDisableDialogState();
}

class _TwoStepDisableDialogState extends State<TwoStepDisableDialog> {
  final TextEditingController _code = TextEditingController();
  final FocusNode _codeFocus = FocusNode();

  bool _busy = false;
  KdError? _error;

  @override
  void initState() {
    super.initState();
    _code.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  bool get _canConfirm => !_busy && _code.text.length == kTwoStepCodeLength;

  Future<void> _confirm() async {
    final account = accountServiceOrNull();
    if (account == null || !_canConfirm) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await account.totpDisable(_code.text);
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (e) {
      if (!mounted) return;
      final error = asKdError(e);
      setState(() {
        _busy = false;
        _error = error;
      });
      if (classifyTwoStepError(error, enabling: false) == TwoStepFailure.code) {
        _code.clear();
        _codeFocus.requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final admin = accountServiceOrNull()?.currentUser?.isAdmin ?? false;
    return KdDialog(
      title: l.twoStepDisableTitle,
      icon: Icons.gpp_bad_outlined,
      tone: KdTone.danger,
      maxWidth: 460,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: const ValueKey('two-step-disable-confirm'),
          style: FilledButton.styleFrom(backgroundColor: t.danger),
          onPressed: _canConfirm ? () => unawaited(_confirm()) : null,
          child: BusyLabel(
            busy: _busy,
            label: _busy ? l.twoStepDisableBusy : l.twoStepDisableConfirm,
          ),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l.twoStepDisableBody, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          if (admin) ...[
            const SizedBox(height: KdTokens.s12),
            KdBanner(
              key: const ValueKey('two-step-disable-admin'),
              tone: KdTone.warning,
              title: l.twoStepDisableAdminTitle,
              message: l.twoStepDisableAdminBody,
              icon: Icons.gpp_maybe_outlined,
            ),
          ],
          const SizedBox(height: KdTokens.s20),
          TwoStepCodeField(
            controller: _code,
            focusNode: _codeFocus,
            enabled: !_busy,
            autofocus: true,
            hint: l.twoStepDisableCodeHint,
            onChanged: (_) {
              if (_error != null && !_busy) setState(() => _error = null);
            },
            onSubmitted: () => unawaited(_confirm()),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: KdTokens.s16),
            twoStepErrorBanner(context, error, enabling: false),
          ],
        ],
      ),
    );
  }
}
