import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../account/account_settings.dart' show signInAgain;
import '../account/account_support.dart';
import '../account/two_step_setup_page.dart';
import '../account/two_step_support.dart' show TwoStepSetupResult;

/// Why this phone may not decide an administrator sign-in.
enum AdminBlock {
  /// No account is signed in on this phone.
  notSignedIn,

  /// The signed-in account is not an administrator.
  notAdmin,

  /// The session did not start on an allowed network, and two-step verification is not on yet.
  needsTwoStep,

  /// Two-step verification is on, but this session was opened without a code.
  needsCodeSignIn;

  /// Whether signing in differently with the same account lifts the block.
  bool get isUntrusted => this == needsTwoStep || this == needsCodeSignIn;
}

/// Whether the signed-in account may decide an administrator sign-in, and if not, why. With
/// [refused], the server turned this session down as an approver whatever the profile says.
AdminBlock? adminBlockFor(AccountUser? user, {bool refused = false}) {
  if (user == null) return AdminBlock.notSignedIn;
  if (!user.isAdmin) return AdminBlock.notAdmin;
  if (user.adminTrusted && !refused) return null;
  return user.totpEnabled ? AdminBlock.needsCodeSignIn : AdminBlock.needsTwoStep;
}

String _title(AppLocalizations l, AdminBlock block) => switch (block) {
  AdminBlock.notSignedIn => l.scanLoginNoAccountTitle,
  AdminBlock.notAdmin => l.scanAdminNotAdminTitle,
  AdminBlock.needsTwoStep => l.scanAdminNeedTwoStepTitle,
  AdminBlock.needsCodeSignIn => l.scanAdminNeedCodeTitle,
};

String _body(AppLocalizations l, AdminBlock block) => switch (block) {
  AdminBlock.notSignedIn => l.scanLoginNoAccountBody,
  AdminBlock.notAdmin => l.scanAdminNotAdminBody,
  AdminBlock.needsTwoStep => l.scanAdminNeedTwoStepBody,
  AdminBlock.needsCodeSignIn => l.scanAdminNeedCodeBody,
};

/// Explains why an administrator sign-in cannot be approved from this phone, when the code
/// could not even be read for that reason. The sheet follows the account: once it is signed in
/// the way the server wants, the sheet closes, and the code can be scanned again.
Future<void> showAdminBlocked(BuildContext context, AdminBlock block) => showKdSheet<void>(
  context,
  title: context.l10n.scanAdminTitle,
  builder: (_) => _BlockedSheet(block: block),
);

class _BlockedSheet extends StatefulWidget {
  const _BlockedSheet({required this.block});

  final AdminBlock block;

  @override
  State<_BlockedSheet> createState() => _BlockedSheetState();
}

class _BlockedSheetState extends State<_BlockedSheet> {
  late AdminBlock _block = widget.block;

  /// Only a block that a different sign-in lifts follows the account; the others stay as shown.
  late final bool _follows = widget.block.isUntrusted;
  StreamSubscription<AccountUser?>? _account;

  @override
  void initState() {
    super.initState();
    _account = accountServiceOrNull()?.userChanges.listen(_onAccount);
  }

  @override
  void dispose() {
    unawaited(_account?.cancel());
    super.dispose();
  }

  void _onAccount(AccountUser? user) {
    if (!mounted || !_follows) return;
    final next = adminBlockFor(user);
    if (next == null) {
      Navigator.of(context).pop();
    } else {
      setState(() => _block = next);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AdminBlockNotice(block: _block),
        const SizedBox(height: KdTokens.s16),
        AdminBlockButtons(block: _block),
      ],
    ),
  );
}

/// What is wrong, in words, and for an account without two-step verification the other way out.
class AdminBlockNotice extends StatelessWidget {
  const AdminBlockNotice({super.key, required this.block});

  final AdminBlock block;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdBanner(
          key: ValueKey('admin-block-${block.name}'),
          tone: KdTone.warning,
          title: _title(l, block),
          message: _body(l, block),
          icon: switch (block) {
            AdminBlock.needsTwoStep => Icons.gpp_maybe_outlined,
            AdminBlock.needsCodeSignIn => Icons.login_rounded,
            _ => null,
          },
        ),
        if (block == AdminBlock.needsTwoStep) ...[
          const SizedBox(height: KdTokens.s12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.home_work_outlined, size: 18, color: t.textTertiary),
                const SizedBox(width: KdTokens.s8),
                Expanded(
                  child: Text(
                    l.scanAdminNeedTwoStepOr,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// The way out of a block, if the account can do something about it, and Close.
class AdminBlockButtons extends StatefulWidget {
  const AdminBlockButtons({super.key, required this.block});

  final AdminBlock block;

  @override
  State<AdminBlockButtons> createState() => _AdminBlockButtonsState();
}

class _AdminBlockButtonsState extends State<AdminBlockButtons> {
  bool _running = false;

  /// Turns two-step verification on in the page of the settings, or signs out and in again.
  /// The block itself follows the account, so nothing is reported back here.
  Future<void> _act() async {
    setState(() => _running = true);
    try {
      if (widget.block == AdminBlock.needsTwoStep) {
        final result = await TwoStepSetupPage.open(context);
        if (result == TwoStepSetupResult.signInAgain && mounted) await signInAgain(context);
      } else {
        await signInAgain(context);
      }
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final action = switch (widget.block) {
      AdminBlock.needsTwoStep => l.scanAdminNeedTwoStepAction,
      AdminBlock.needsCodeSignIn => l.scanAdminNeedCodeAction,
      _ => null,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (action != null) ...[
          FilledButton(
            key: const ValueKey('admin-block-action'),
            onPressed: _running ? null : () => unawaited(_act()),
            child: Text(action),
          ),
          const SizedBox(height: KdTokens.s8),
        ],
        OutlinedButton(
          key: const ValueKey('admin-block-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionClose),
        ),
      ],
    );
  }
}
