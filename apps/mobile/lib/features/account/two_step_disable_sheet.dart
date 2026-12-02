import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'account_support.dart';
import 'sign_in_sheet.dart' show BusyLabel;
import 'two_step_support.dart';

/// Opens the sheet that turns two-step verification off for the signed-in account. Completes with
/// true once it is off.
Future<bool> showTwoStepDisableSheet(BuildContext context) async =>
    await showKdSheet<bool>(
      context,
      title: context.l10n.twoStepDisableTitle,
      builder: (_) => const TwoStepDisableForm(),
    ) ??
    false;

/// Says what turning two-step verification off means, and asks for the code that is on screen in
/// the authenticator app right now. Pops with true once it is off.
class TwoStepDisableForm extends StatefulWidget {
  const TwoStepDisableForm({super.key});

  @override
  State<TwoStepDisableForm> createState() => _TwoStepDisableFormState();
}

class _TwoStepDisableFormState extends State<TwoStepDisableForm> {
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
    return PopScope(
      canPop: !_busy,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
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
            const SizedBox(height: KdTokens.s20),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('two-step-disable-cancel'),
                    onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                    child: Text(l.actionCancel),
                  ),
                ),
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('two-step-disable-confirm'),
                    style: FilledButton.styleFrom(backgroundColor: t.danger),
                    onPressed: _canConfirm ? () => unawaited(_confirm()) : null,
                    child: BusyLabel(
                      busy: _busy,
                      label: l.twoStepDisableConfirm,
                      busyLabel: l.twoStepDisableBusy,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
