import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'recent_logins_view.dart';

/// Shows the latest sign-ins to the signed-in account.
Future<void> showRecentLoginsDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (context) => const _RecentLoginsDialog());

class _RecentLoginsDialog extends StatelessWidget {
  const _RecentLoginsDialog();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdDialog(
      title: l.recentLoginsTitle,
      icon: Icons.history_rounded,
      maxWidth: 560,
      actions: [
        FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(l.actionClose)),
      ],
      child: const RecentLoginsView(),
    );
  }
}
