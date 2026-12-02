import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'recent_logins_view.dart';

/// The latest sign-ins to the signed-in account, on a page of their own.
class RecentLoginsPage extends StatelessWidget {
  const RecentLoginsPage({super.key});

  /// Opens the page over [context].
  static Future<void> open(BuildContext context) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const RecentLoginsPage()));

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdPage(
      title: l.recentLoginsTitle,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(KdTokens.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(KdTokens.s4, 0, KdTokens.s4, KdTokens.s12),
              child: Text(
                l.recentLoginsHint,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
            ),
            const KdCard(
              padding: EdgeInsets.symmetric(horizontal: KdTokens.s16),
              child: RecentLoginsView(),
            ),
          ],
        ),
      ),
    );
  }
}
