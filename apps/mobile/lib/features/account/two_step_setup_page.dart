import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import 'account_support.dart';
import 'sign_in_sheet.dart' show BusyLabel;
import 'two_step_support.dart';

enum _Phase { loading, failed, ready, done }

/// Turns two-step verification on for the signed-in account, on a page of its own: it gets a key
/// from the server, offers it to copy (the authenticator app is usually on this very phone) and as
/// a QR code (for another device), and turns two-step verification on once one code from the
/// authenticator proves it works. An administrator whose session does not count yet for
/// administrator sign-ins is then asked to sign in again.
class TwoStepSetupPage extends StatefulWidget {
  const TwoStepSetupPage({super.key});

  /// Opens the page over [context]. Completes with how it ended, or null when it was left without
  /// turning anything on.
  static Future<TwoStepSetupResult?> open(BuildContext context) => Navigator.of(
    context,
  ).push(MaterialPageRoute<TwoStepSetupResult>(builder: (_) => const TwoStepSetupPage()));

  @override
  State<TwoStepSetupPage> createState() => _TwoStepSetupPageState();
}

class _TwoStepSetupPageState extends State<TwoStepSetupPage> {
  final TextEditingController _code = TextEditingController();
  final FocusNode _codeFocus = FocusNode();

  _Phase _phase = _Phase.loading;
  AccountTotpSetup? _setup;
  KdError? _error;
  bool _busy = false;
  bool _signInAgain = false;
  bool _keyCopied = false;
  Timer? _copiedTimer;
  int _round = 0;

  @override
  void initState() {
    super.initState();
    _code.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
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
      _keyCopied = false;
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

  Future<void> _copyKey() async {
    final secret = _setup?.secret;
    if (secret == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final message = context.l10n.twoStepKeyCopied;
    await Clipboard.setData(ClipboardData(text: secret));
    showToastOn(messenger, message);
    if (!mounted) return;
    setState(() => _keyCopied = true);
    _copiedTimer?.cancel();
    _copiedTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _keyCopied = false);
    });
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final bottom = _bottom(context);
    return PopScope(
      canPop: !_busy,
      child: KdPage(
        title: l.twoStepSetupTitle,
        body: AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          child: KeyedSubtree(key: ValueKey(_phase), child: _body(context)),
        ),
        bottom: bottom == null ? null : SizedBox(width: double.infinity, child: bottom),
      ),
    );
  }

  Widget? _bottom(BuildContext context) {
    final l = context.l10n;
    switch (_phase) {
      case _Phase.loading:
        return null;
      case _Phase.failed:
        if (_error != null && !canRetrySetup(_error!)) return null;
        return FilledButton(
          key: const ValueKey('two-step-retry'),
          onPressed: () => unawaited(_load()),
          child: Text(l.actionRetry),
        );
      case _Phase.ready:
        return FilledButton(
          key: const ValueKey('two-step-confirm'),
          onPressed: _canConfirm ? () => unawaited(_confirm()) : null,
          child: BusyLabel(
            busy: _busy,
            label: l.twoStepConfirmAction,
            busyLabel: l.twoStepConfirmBusy,
          ),
        );
      case _Phase.done:
        if (!_signInAgain) {
          return FilledButton(
            key: const ValueKey('two-step-finish'),
            onPressed: () => _close(TwoStepSetupResult.done),
            child: Text(l.actionDone),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              key: const ValueKey('two-step-sign-in-again'),
              onPressed: () => _close(TwoStepSetupResult.signInAgain),
              child: Text(l.twoStepAgainAction),
            ),
            const SizedBox(height: KdTokens.s8),
            TextButton(
              key: const ValueKey('two-step-later'),
              onPressed: () => _close(TwoStepSetupResult.done),
              child: Text(l.twoStepDoneLater),
            ),
          ],
        );
    }
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    switch (_phase) {
      case _Phase.loading:
        return Center(
          child: Semantics(
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox.square(
                  dimension: 28,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(
                  l.twoStepSetupPreparing,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
              ],
            ),
          ),
        );
      case _Phase.failed:
        return SingleChildScrollView(
          padding: const EdgeInsets.all(KdTokens.s16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l.twoStepSetupFailedTitle,
                style: text.titleMedium!.copyWith(color: t.textPrimary),
              ),
              const SizedBox(height: KdTokens.s12),
              twoStepErrorBanner(context, _error!, enabling: true),
            ],
          ),
        );
      case _Phase.done:
        return _doneView(context);
      case _Phase.ready:
        return _readyView(context);
    }
  }

  Widget _doneView(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(KdTokens.s24),
      child: Column(
        key: const ValueKey('two-step-done'),
        children: [
          const SizedBox(height: KdTokens.s32),
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(color: t.successSoft, shape: BoxShape.circle),
            child: Icon(Icons.verified_user_rounded, size: 36, color: t.success),
          ),
          const SizedBox(height: KdTokens.s20),
          Semantics(
            header: true,
            child: Text(
              l.twoStepDoneTitle,
              style: text.headlineSmall!.copyWith(color: t.textPrimary),
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          Text(
            _signInAgain ? l.twoStepDoneAgainBody : l.twoStepDonePlainBody,
            textAlign: TextAlign.center,
            style: text.bodyLarge!.copyWith(color: t.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _readyView(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final setup = _setup!;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TwoStepStepLabel(number: 1, label: l.twoStepStepAdd),
          const SizedBox(height: KdTokens.s12),
          KdCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l.twoStepKeyLabel, style: text.labelMedium!.copyWith(color: t.textTertiary)),
                const SizedBox(height: KdTokens.s8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: KdTokens.s12,
                    vertical: KdTokens.s12,
                  ),
                  decoration: BoxDecoration(
                    color: t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rControl),
                    border: Border.all(color: t.outline),
                  ),
                  child: SelectableText(
                    groupedKey(setup.secret),
                    key: const ValueKey('two-step-secret'),
                    textAlign: TextAlign.center,
                    style: monoStyle(
                      context,
                      size: 19,
                      weight: FontWeight.w600,
                      letterSpacing: 1.5,
                    ),
                  ),
                ),
                const SizedBox(height: KdTokens.s12),
                FilledButton.icon(
                  key: const ValueKey('two-step-copy-key'),
                  style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
                  onPressed: () => unawaited(_copyKey()),
                  icon: Icon(_keyCopied ? Icons.check_rounded : Icons.copy_rounded, size: 18),
                  label: Text(_keyCopied ? l.twoStepKeyCopied : l.twoStepKeyCopy),
                ),
                const SizedBox(height: KdTokens.s12),
                Text(
                  l.twoStepPhoneHint,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
                const SizedBox(height: KdTokens.s16),
                Divider(color: t.outline),
                const SizedBox(height: KdTokens.s16),
                Text(
                  l.twoStepScanOther,
                  textAlign: TextAlign.center,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
                const SizedBox(height: KdTokens.s12),
                Center(
                  child: KdQrCode(
                    key: const ValueKey('two-step-qr'),
                    data: setup.otpauthUrl,
                    size: 200,
                    semanticsLabel: l.twoStepQrLabel,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: KdTokens.s24),
          TwoStepStepLabel(number: 2, label: l.twoStepStepConfirm),
          const SizedBox(height: KdTokens.s12),
          KdCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
            ),
          ),
          const SizedBox(height: KdTokens.s16),
        ],
      ),
    );
  }
}
