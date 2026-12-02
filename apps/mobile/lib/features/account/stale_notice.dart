import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// One quiet line above a list that could not be read again: the list below is the last one that
/// came in. [onRetry] reads it again.
class StaleNotice extends StatelessWidget {
  const StaleNotice({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsets.only(left: KdTokens.s12),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off_rounded, size: 16, color: t.textTertiary),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
                child: Text(
                  l.accountListStale,
                  style: Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary),
                ),
              ),
            ),
            TextButton(
              key: const ValueKey('stale-retry'),
              style: TextButton.styleFrom(
                minimumSize: const Size(kdMinTouchTarget, kdMinTouchTarget),
                padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
              ),
              onPressed: onRetry,
              child: Text(l.actionRetry),
            ),
          ],
        ),
      ),
    );
  }
}
