import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import 'account_support.dart';
import 'sign_in_dialog.dart' show BusyLabel;
import 'two_step_support.dart';

/// Below this width the code sits above the key instead of beside it.
const double _kWideBreakpoint = 440;

/// Opens the dialog that turns two-step verification on for the signed-in account. Completes
/// with how it ended, or null when it was closed without turning anything on.
Future<TwoStepSetupResult?> showTwoStepSetupDialog(BuildContext context) =>
    showDialog<TwoStepSetupResult>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const TwoStepSetupDialog(),
    );

enum _Phase { loading, failed, ready, done }

/// Gets a key from the server, shows it as a QR code and as text, and turns two-step verification
/// on once the user proves the authenticator works with one code. An administrator whose session
/// does not count yet for administrator sign-ins is then asked to sign in again.
class TwoStepSetupDialog extends StatefulWidget {
  const TwoStepSetupDialog({super.key});

  @override
  State<TwoStepSetupDialog> createState() => _TwoStepSetupDialogState();
}

class _TwoStepSetupDialogState extends State<TwoStepSetupDialog> {
  final TextEditingController _code = TextEditingController();
  final FocusNode _codeFocus = FocusNode();

  _Phase _phase = _Phase.loading;
  AccountTotpSetup? _setup;
  KdError? _error;
  bool _busy = false;
  bool _signInAgain = false;
  int _round = 0;

  @override
  void initState() {
    super.initState();
    _code.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  bool get _canConfirm =>
      _phase == _Phase.ready && !_busy && _code.text.length == kTwoStepCodeLength;

  /// Asks for a new key; only the latest request is allowed to land.
  Future<void> _load() async {
    final account = accountServiceOrNull();
    if (account == null) return;
    final round = ++_round;
    setState(() {
      _phase = _Phase.loading;
      _error = null;
      _setup = null;
      _code.clear();
    });
    try {
      final setup = await account.totpSetup();
      if (!mounted || round != _round) return;
      setState(() {
        _setup = setup;
        _phase = _Phase.ready;
      });
    } on Object catch (e) {
      if (!mounted || round != _round) return;
      setState(() {
        _error = asKdError(e);
        _phase = _Phase.failed;
      });
    }
  }

  Future<void> _confirm() async {
    final account = accountServiceOrNull();
    if (account == null || !_canConfirm) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final user = await account.totpEnable(_code.text);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _signInAgain = needsSignInAgain(user);
        _phase = _Phase.done;
      });
    } on Object catch (e) {
      if (!mounted) return;
      final error = asKdError(e);
      setState(() {
        _busy = false;
        _error = error;
      });
      if (classifyTwoStepError(error, enabling: true) == TwoStepFailure.code) {
        _code.clear();
        _codeFocus.requestFocus();
      }
    }
  }

  void _close([TwoStepSetupResult? result]) => Navigator.of(context).pop(result);

  List<Widget> _actions(BuildContext context) {
    final l = context.l10n;
    return switch (_phase) {
      _Phase.done when _signInAgain => [
        TextButton(
          key: const ValueKey('two-step-later'),
          onPressed: () => _close(TwoStepSetupResult.done),
          child: Text(l.twoStepDoneLater),
        ),
        FilledButton(
          key: const ValueKey('two-step-sign-in-again'),
          onPressed: () => _close(TwoStepSetupResult.signInAgain),
          child: Text(l.twoStepAgainAction),
        ),
      ],
      _Phase.done => [
        FilledButton(
          key: const ValueKey('two-step-finish'),
          onPressed: () => _close(TwoStepSetupResult.done),
          child: Text(l.actionDone),
        ),
      ],
      _Phase.failed => [
        TextButton(onPressed: _close, child: Text(l.actionClose)),
        if (_error != null && canRetrySetup(_error!))
          FilledButton(
            key: const ValueKey('two-step-retry'),
            onPressed: () => unawaited(_load()),
            child: Text(l.actionRetry),
          ),
      ],
      _ => [
        TextButton(onPressed: _busy ? null : _close, child: Text(l.actionCancel)),
        FilledButton(
          key: const ValueKey('two-step-confirm'),
          onPressed: _canConfirm ? () => unawaited(_confirm()) : null,
          child: BusyLabel(
            busy: _busy,
            label: _busy ? l.twoStepConfirmBusy : l.twoStepConfirmAction,
          ),
        ),
      ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final done = _phase == _Phase.done;
    return KdDialog(
      title: l.twoStepSetupTitle,
      icon: done ? Icons.verified_user_rounded : Icons.shield_outlined,
      tone: done ? KdTone.success : KdTone.accent,
      maxWidth: 520,
      actions: _actions(context),
      child: AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          switchOutCurve: KdTokens.curve,
          child: KeyedSubtree(key: ValueKey(_phase), child: _body(context)),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    switch (_phase) {
      case _Phase.loading:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: KdTokens.s32),
          child: Semantics(
            liveRegion: true,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: KdTokens.s12),
                Text(
                  l.twoStepSetupPreparing,
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                    color: context.kd.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        );
      case _Phase.failed:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.twoStepSetupFailedTitle,
              style: Theme.of(context).textTheme.titleSmall!.copyWith(
                color: context.kd.textPrimary,
              ),
            ),
            const SizedBox(height: KdTokens.s12),
            twoStepErrorBanner(context, _error!, enabling: true),
          ],
        );
      case _Phase.done:
        return KdBanner(
          key: const ValueKey('two-step-done'),
          tone: KdTone.success,
          title: l.twoStepDoneTitle,
          message: _signInAgain ? l.twoStepDoneAgainBody : l.twoStepDonePlainBody,
          icon: Icons.check_circle_outline_rounded,
        );
      case _Phase.ready:
        return _ready(context);
    }
  }

  Widget _ready(BuildContext context) {
    final l = context.l10n;
    final setup = _setup!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TwoStepStepLabel(number: 1, label: l.twoStepStepAdd),
        const SizedBox(height: KdTokens.s12),
        _KeyPanel(setup: setup),
        const SizedBox(height: KdTokens.s24),
        TwoStepStepLabel(number: 2, label: l.twoStepStepConfirm),
        const SizedBox(height: KdTokens.s12),
        TwoStepCodeField(
          controller: _code,
          focusNode: _codeFocus,
          enabled: !_busy,
          hint: l.twoStepCodeHint,
          onChanged: (_) {
            if (_error != null && !_busy) setState(() => _error = null);
          },
          onSubmitted: () => unawaited(_confirm()),
        ),
        if (_error case final error?) ...[
          const SizedBox(height: KdTokens.s16),
          twoStepErrorBanner(
            context,
            error,
            enabling: true,
            onNewKey: () => unawaited(_load()),
          ),
        ],
      ],
    );
  }
}

/// The QR code, and under or beside it the key as text with a button that copies it.
class _KeyPanel extends StatelessWidget {
  const _KeyPanel({required this.setup});

  final AccountTotpSetup setup;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final qr = KdQrCode(
      key: const ValueKey('two-step-qr'),
      data: setup.otpauthUrl,
      size: 176,
      semanticsLabel: l.twoStepQrLabel,
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l.twoStepScanBody, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
        const SizedBox(height: KdTokens.s12),
        Text(l.twoStepManualHint, style: text.bodySmall!.copyWith(color: t.textTertiary)),
        const SizedBox(height: KdTokens.s8),
        _KeyBox(secret: setup.secret),
      ],
    );
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth >= _kWideBreakpoint) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              qr,
              const SizedBox(width: KdTokens.s20),
              Expanded(child: details),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: qr),
            const SizedBox(height: KdTokens.s16),
            details,
          ],
        );
      },
    );
  }
}

/// The key in groups of four, selectable, with its copy button.
class _KeyBox extends StatelessWidget {
  const _KeyBox({required this.secret});

  final String secret;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.only(left: 14, right: KdTokens.s4, top: 2, bottom: 2),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: l.twoStepKeyLabel,
              child: SelectableText(
                groupedKey(secret),
                key: const ValueKey('two-step-secret'),
                style: monoStyle(context, size: 15, weight: FontWeight.w600, letterSpacing: 1),
              ),
            ),
          ),
          KdCopyButton(
            key: const ValueKey('two-step-copy-key'),
            text: () => secret,
            tooltip: l.twoStepKeyCopy,
            copiedTooltip: l.twoStepKeyCopied,
          ),
        ],
      ),
    );
  }
}
