import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Tells an administrator without two-step verification that, without it, a phone cannot approve
/// administrator sign-ins from outside the allowed networks, and starts turning it on.
class TwoStepNotice extends StatelessWidget {
  const TwoStepNotice({super.key, required this.onTurnOn});

  final VoidCallback onTurnOn;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdBanner(
      key: const ValueKey('two-step-notice'),
      tone: KdTone.warning,
      title: l.twoStepOffTitle,
      message: l.twoStepOffBody,
      icon: Icons.gpp_maybe_outlined,
      actions: [
        FilledButton(
          key: const ValueKey('two-step-start'),
          style: FilledButton.styleFrom(minimumSize: const Size(64, KdTokens.compactControlHeight)),
          onPressed: onTurnOn,
          child: Text(l.twoStepOffAction),
        ),
      ],
    );
  }
}

/// Tells an administrator who turned two-step verification on in this session that the session
/// does not count for administrator sign-ins yet: signing in again with a code makes it count.
class TwoStepSignInAgainNotice extends StatelessWidget {
  const TwoStepSignInAgainNotice({super.key, required this.onSignInAgain});

  final VoidCallback onSignInAgain;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdBanner(
      key: const ValueKey('two-step-again-notice'),
      tone: KdTone.warning,
      title: l.twoStepAgainTitle,
      message: l.twoStepAgainBody,
      icon: Icons.login_rounded,
      actions: [
        FilledButton(
          key: const ValueKey('two-step-again'),
          style: FilledButton.styleFrom(minimumSize: const Size(64, KdTokens.compactControlHeight)),
          onPressed: onSignInAgain,
          child: Text(l.twoStepAgainAction),
        ),
      ],
    );
  }
}
