import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'session_input_state.dart';

/// Short notice at the bottom of the picture that says why the click or key
/// the user just tried went nowhere, and what can be done about it.
class InputBlockedHint extends StatelessWidget {
  const InputBlockedHint({super.key, required this.reason, this.issue, this.onEnableInput});

  final InputNotice reason;

  /// Why the other computer says it cannot apply input; for
  /// [InputNotice.hostCannotApply].
  final HostInputIssue? issue;

  /// Switches view-only off; offered only for [InputNotice.viewOnly].
  final VoidCallback? onEnableInput;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final viewOnly = reason == InputNotice.viewOnly;
    final (title, body) = switch (reason) {
      InputNotice.viewOnly => (l.sessionInputHintViewOnlyTitle, l.sessionInputHintViewOnlyBody),
      InputNotice.hostCannotApply => hostInputExplanation(l, issue),
      InputNotice.hostDenied => (l.sessionInputHintDeniedTitle, l.sessionInputHintDeniedBody),
    };
    final icon = switch (reason) {
      InputNotice.viewOnly => Icons.visibility_rounded,
      InputNotice.hostCannotApply => hostInputIcon(issue),
      InputNotice.hostDenied => Icons.lock_outline_rounded,
    };
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$title. $body',
      child: Container(
        constraints: const BoxConstraints(maxWidth: 440),
        margin: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 12, KdTokens.s12, 12),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: t.warning.withValues(alpha: 0.5)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 20, color: t.warning),
            ),
            const SizedBox(width: KdTokens.s12),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: text.titleSmall),
                  const SizedBox(height: 2),
                  Text(body, style: text.bodySmall!.copyWith(color: t.textSecondary)),
                ],
              ),
            ),
            if (viewOnly && onEnableInput != null) ...[
              const SizedBox(width: KdTokens.s12),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, KdTokens.compactControlHeight),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                onPressed: onEnableInput,
                child: Text(l.sessionInputHintTurnOff),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// What the other computer's input problem is and what to do about it, as a
/// title and a sentence with the next step.
(String, String) hostInputExplanation(AppLocalizations l, HostInputIssue? issue) => switch (issue) {
  HostInputIssue.secureDesktop => (l.sessionHostInputSecureTitle, l.sessionHostInputSecureBody),
  HostInputIssue.accessibilityMissing => (
    l.sessionHostInputAccessTitle,
    l.sessionHostInputAccessBody,
  ),
  HostInputIssue.elevatedWindow => (
    l.sessionHostInputElevatedTitle,
    l.sessionHostInputElevatedBody,
  ),
  HostInputIssue.injectionFailed || null => (
    l.sessionHostInputFailedTitle,
    l.sessionHostInputFailedBody,
  ),
};

IconData hostInputIcon(HostInputIssue? issue) => switch (issue) {
  HostInputIssue.secureDesktop => Icons.lock_person_outlined,
  HostInputIssue.accessibilityMissing => Icons.accessibility_new_rounded,
  HostInputIssue.elevatedWindow => Icons.admin_panel_settings_outlined,
  HostInputIssue.injectionFailed || null => Icons.mouse_outlined,
};
