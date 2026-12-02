import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// One permission the host side needs: why, whether it is granted, and the
/// button that opens the system page for it.
class HostPermissionCard extends StatelessWidget {
  const HostPermissionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.why,
    required this.granted,
    required this.onOpenSettings,
  });

  final IconData icon;
  final String title;
  final String why;

  /// Null while the state is not known yet.
  final bool? granted;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final known = granted != null;
    final ok = granted ?? false;
    final tone = !known ? KdTone.neutral : (ok ? KdTone.success : KdTone.warning);
    return KdCard(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: tone.background(t),
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: Icon(
                  icon,
                  size: 22,
                  color: tone == KdTone.neutral ? t.textSecondary : tone.foreground(t),
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(header: true, child: Text(title, style: text.titleMedium)),
                    const SizedBox(height: KdTokens.s4),
                    if (known)
                      KdStatusPill(
                        label: ok ? l.hostGranted : l.hostMissing,
                        tone: tone,
                        icon: ok ? Icons.check_rounded : null,
                      )
                    else
                      const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          Text(why, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          const SizedBox(height: KdTokens.s16),
          SizedBox(
            width: double.infinity,
            child: ok
                ? OutlinedButton.icon(
                    onPressed: onOpenSettings,
                    icon: const Icon(Icons.settings_outlined, size: 18),
                    label: Text(l.hostOpenSettings),
                  )
                : FilledButton.icon(
                    onPressed: known ? onOpenSettings : null,
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: Text(l.hostAuthorise),
                  ),
          ),
        ],
      ),
    );
  }
}
