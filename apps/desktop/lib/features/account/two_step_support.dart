import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import 'account_support.dart';

/// Length of the code an authenticator app shows.
const int kTwoStepCodeLength = 6;

/// How setting up or removing two-step verification ends, as far as the caller has to act on it.
enum TwoStepSetupResult {
  /// It is on; nothing else is needed.
  done,

  /// It is on, and the user asked to sign in again right away.
  signInAgain,
}

/// What went wrong with a request to set up or remove two-step verification.
enum TwoStepFailure {
  code,
  expired,
  rateLimited,
  alreadyOn,
  notOn,
  signedOut,
  network,

  /// An administrator account may only start setup from an allowed network, or once the server
  /// operator has allowed it.
  untrusted,
  other,
}

/// Sorts a failed request by what the user can do about it. [enabling] is true for the calls that
/// turn it on, where `invalid_request` means the key is gone; when turning it off it means there
/// is nothing to turn off.
TwoStepFailure classifyTwoStepError(KdError error, {required bool enabling}) =>
    switch (error.code) {
      AccountErrorCode.invalidCredentials => TwoStepFailure.code,
      'invalid_request' => enabling ? TwoStepFailure.expired : TwoStepFailure.notOn,
      'conflict' => TwoStepFailure.alreadyOn,
      KdErrorCode.rateLimited => TwoStepFailure.rateLimited,
      KdErrorCode.notSignedIn => TwoStepFailure.signedOut,
      KdErrorCode.network => TwoStepFailure.network,
      AccountErrorCode.twoStepSetupUntrusted => TwoStepFailure.untrusted,
      _ => TwoStepFailure.other,
    };

/// Whether asking again for a key can help after [error]: not when the account already has it, nor
/// when nobody is signed in any more.
bool canRetrySetup(KdError error) => switch (classifyTwoStepError(error, enabling: true)) {
  TwoStepFailure.alreadyOn || TwoStepFailure.signedOut => false,
  _ => true,
};

/// Any thrown object as a [KdError].
KdError asKdError(Object error) => error is KdError ? error : KdError('unknown', '$error');

/// The key in groups of four ("JBSW Y3DP EHPK 3PXP"), easier to read and to type by hand.
String groupedKey(String secret) {
  final parts = <String>[];
  for (var i = 0; i < secret.length; i += 4) {
    parts.add(secret.substring(i, i + 4 > secret.length ? secret.length : i + 4));
  }
  return parts.join(' ');
}

/// The box that explains a failed request. With [onNewKey], an expired key offers a new one.
Widget twoStepErrorBanner(
  BuildContext context,
  KdError error, {
  required bool enabling,
  VoidCallback? onNewKey,
}) {
  final l = context.l10n;
  final KdBanner banner = switch (classifyTwoStepError(error, enabling: enabling)) {
    TwoStepFailure.code => KdBanner(
      tone: KdTone.danger,
      title: l.twoStepErrorCodeTitle,
      message: l.twoStepErrorCodeBody,
    ),
    TwoStepFailure.expired => KdBanner(
      tone: KdTone.warning,
      title: l.twoStepErrorExpiredTitle,
      message: l.twoStepErrorExpiredBody,
      icon: Icons.timer_off_outlined,
      actions: [
        if (onNewKey != null)
          OutlinedButton(
            key: const ValueKey('two-step-new-key'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(64, KdTokens.compactControlHeight),
            ),
            onPressed: onNewKey,
            child: Text(l.twoStepNewKey),
          ),
      ],
    ),
    TwoStepFailure.rateLimited => KdBanner(
      tone: KdTone.warning,
      title: l.twoStepErrorRateTitle,
      message: l.twoStepErrorRateBody,
      icon: Icons.hourglass_top_rounded,
    ),
    TwoStepFailure.alreadyOn => KdBanner(
      tone: KdTone.neutral,
      title: l.twoStepErrorAlreadyOnTitle,
      message: l.twoStepErrorAlreadyOnBody,
    ),
    TwoStepFailure.notOn => KdBanner(
      tone: KdTone.neutral,
      title: l.twoStepErrorNotOnTitle,
      message: l.twoStepErrorNotOnBody,
    ),
    TwoStepFailure.signedOut => KdBanner(
      tone: KdTone.warning,
      title: l.twoStepErrorSignedOutTitle,
      message: l.twoStepErrorSignedOutBody,
      icon: Icons.logout_rounded,
    ),
    TwoStepFailure.network => KdBanner(
      tone: KdTone.warning,
      title: l.twoStepErrorNetworkTitle,
      message: l.twoStepErrorNetworkBody,
      icon: Icons.wifi_off_rounded,
    ),
    TwoStepFailure.untrusted => KdBanner(
      tone: KdTone.warning,
      title: l.twoStepErrorUntrustedTitle,
      message: l.twoStepErrorUntrustedBody,
      icon: Icons.gpp_maybe_outlined,
    ),
    TwoStepFailure.other => KdBanner(
      tone: KdTone.danger,
      title: l.twoStepErrorOtherTitle,
      message: l.twoStepErrorOtherBody(error.code),
    ),
  };
  return Semantics(
    key: const ValueKey('two-step-error'),
    liveRegion: true,
    container: true,
    child: banner,
  );
}

/// "1  Add it to your authenticator app": a numbered heading of one part of the flow.
class TwoStepStepLabel extends StatelessWidget {
  const TwoStepStepLabel({super.key, required this.number, required this.label});

  final int number;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Row(
      children: [
        ExcludeSemantics(
          child: Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
            child: Text(
              '$number',
              style: text.labelMedium!.copyWith(
                color: t.accent,
                fontWeight: FontWeight.w700,
                height: 1,
              ),
            ),
          ),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(label, style: text.titleSmall!.copyWith(color: t.textPrimary)),
        ),
      ],
    );
  }
}

/// The box for the six digits, drawn large; Enter sends them.
class TwoStepCodeField extends StatelessWidget {
  const TwoStepCodeField({
    super.key,
    required this.controller,
    required this.enabled,
    required this.onChanged,
    required this.onSubmitted,
    this.focusNode,
    this.autofocus = false,
    this.hint,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool enabled;
  final bool autofocus;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmitted;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return TextField(
      key: const ValueKey('two-step-code'),
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      readOnly: !enabled,
      maxLength: kTwoStepCodeLength,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      textAlign: TextAlign.center,
      autocorrect: false,
      enableSuggestions: false,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      style: monoStyle(context, size: 26, weight: FontWeight.w600, letterSpacing: 10),
      onChanged: onChanged,
      onSubmitted: (_) => onSubmitted(),
      decoration: InputDecoration(
        labelText: l.signInCodeLabel,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        hintText: '000000',
        hintStyle: monoStyle(
          context,
          size: 26,
          weight: FontWeight.w600,
          letterSpacing: 10,
          color: context.kd.textTertiary.withValues(alpha: 0.5),
        ),
        helperText: hint,
        helperMaxLines: 2,
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      ),
    );
  }
}
