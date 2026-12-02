import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'settings_widgets.dart';
import 'settings_write.dart';

/// Short name of an accept mode, as shown on the settings row and in the sheet.
String acceptModeTitle(AppLocalizations l, ApprovalMode mode) => switch (mode) {
  ApprovalMode.fixedPasswordDirect => l.settingsAcceptFixedTitle,
  ApprovalMode.passwordDirect => l.settingsAcceptPasswordTitle,
  ApprovalMode.alwaysConfirm => l.settingsAcceptAlwaysTitle,
};

String _hint(AppLocalizations l, ApprovalMode mode) => switch (mode) {
  ApprovalMode.fixedPasswordDirect => l.settingsAcceptFixedHint,
  ApprovalMode.passwordDirect => l.settingsAcceptPasswordHint,
  ApprovalMode.alwaysConfirm => l.settingsAcceptAlwaysHint,
};

/// Whether an administrator fixed the accept mode.
bool acceptModeManaged() =>
    KubeDeskClient.instance.hostSecurityAccess?.hostSecurity.managed.contains('approvalMode') ??
    false;

/// The row that shows the current accept mode and opens the picker.
class AcceptModeRow extends StatelessWidget {
  const AcceptModeRow({super.key, required this.mode, required this.managed, this.onPicked});

  final ApprovalMode mode;
  final bool managed;

  /// Called with the mode the user chose, before it is written.
  final ValueChanged<ApprovalMode>? onPicked;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (managed) {
      return ManagedRow(
        key: const ValueKey('accept-mode-managed'),
        icon: Icons.verified_user_outlined,
        title: l.settingsAcceptTitle,
        subtitle: acceptModeTitle(l, mode),
        note: l.settingsAcceptManaged,
      );
    }
    return KdNavRow(
      icon: Icons.verified_user_outlined,
      title: l.settingsAcceptTitle,
      subtitle: acceptModeTitle(l, mode),
      onTap: () => unawaited(_pick(context)),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final picked = await showKdSheet<ApprovalMode>(
      context,
      title: context.l10n.settingsAcceptTitle,
      builder: (_) => _AcceptModeSheet(current: mode),
    );
    if (picked == null || picked == mode || !context.mounted) return;
    onPicked?.call(picked);
    await writeSettingsQuietly(context, (s) => s.copyWith(approvalMode: picked));
  }
}

class _AcceptModeSheet extends StatelessWidget {
  const _AcceptModeSheet({required this.current});

  final ApprovalMode current;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
      child: Semantics(
        container: true,
        label: l.settingsAcceptTitle,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final mode in ApprovalMode.values) ...[
              _ModeTile(
                key: ValueKey('accept-mode-${mode.name}'),
                title: acceptModeTitle(l, mode),
                hint: _hint(l, mode),
                recommended: mode == ApprovalMode.fixedPasswordDirect,
                selected: mode == current,
                onTap: () => Navigator.of(context).pop(mode),
              ),
              if (mode != ApprovalMode.values.last) const SizedBox(height: KdTokens.s8),
            ],
          ],
        ),
      ),
    );
  }
}

/// One radio-style choice with its explanation, selected by tapping anywhere.
class _ModeTile extends StatelessWidget {
  const _ModeTile({
    super.key,
    required this.title,
    required this.hint,
    required this.selected,
    required this.recommended,
    required this.onTap,
  });

  final String title;
  final String hint;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final radius = BorderRadius.circular(KdTokens.rControl + 2);
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      child: Material(
        color: selected ? t.accentSoft : t.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: selected ? t.accent.withValues(alpha: 0.6) : t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.all(KdTokens.s16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      size: 22,
                      color: selected ? t.accent : t.textTertiary,
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600)),
                        if (recommended) ...[
                          const SizedBox(height: KdTokens.s4),
                          Row(
                            children: [
                              Icon(Icons.thumb_up_alt_outlined, size: 14, color: t.accent),
                              const SizedBox(width: 6),
                              Text(
                                l.settingsAcceptRecommended,
                                style: text.labelMedium!.copyWith(color: t.accent),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: KdTokens.s4),
                        Text(hint, style: text.bodySmall!.copyWith(color: t.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
