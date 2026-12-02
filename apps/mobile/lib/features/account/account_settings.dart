import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../settings/settings_widgets.dart';
import 'account_support.dart';
import 'recent_logins_page.dart';
import 'sign_in_sheet.dart';
import 'two_step_disable_sheet.dart';
import 'two_step_notice.dart';
import 'two_step_setup_page.dart';
import 'two_step_support.dart';

/// Signs the current account out and says how it went on [context]. Returns
/// true when the account is signed out.
Future<bool> signOutWithFeedback(BuildContext context) async {
  final account = accountServiceOrNull();
  if (account == null) return false;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await account.signOut();
  } on Object {
    showToastOn(messenger, l.accountSignOutFailed);
    return false;
  }
  showToastOn(messenger, l.accountSignedOut);
  return true;
}

/// Signs the current account out and opens the sign-in sheet for the same name, so that the next
/// session starts with the sign-in method the account has now. Pass the context of a widget that
/// stays on screen while the account state changes.
Future<void> signInAgain(BuildContext context) async {
  final username = accountServiceOrNull()?.currentUser?.username;
  if (!await signOutWithFeedback(context) || !context.mounted) return;
  await showSignInSheet(context, username: username);
}

/// The "Account" group of the settings page: who is signed in and the button
/// to sign in or out. Follows the account live; while the account of the
/// previous run is being restored it shows that instead of "Not signed in".
/// Renders nothing when the client has no accounts.
class AccountSettingsSection extends StatelessWidget {
  const AccountSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final account = accountServiceOrNull();
    if (account == null) return const SizedBox.shrink();
    return StreamBuilder<AccountUser?>(
      initialData: account.currentUser,
      stream: account.userChanges,
      builder: (context, snapshot) {
        final user = snapshot.data;
        final l = context.l10n;
        return SettingsSection(
          title: l.accountSection,
          children: account.restoring
              ? const [_RestoringRow()]
              : user == null
              ? const [_SignedOutRows()]
              : [
                  _SignedInRows(user: user, onSignInAgain: () => unawaited(signInAgain(context))),
                ],
        );
      },
    );
  }
}

class _RestoringRow extends StatelessWidget {
  const _RestoringRow();

  @override
  Widget build(BuildContext context) => KdNavRow(
    key: const ValueKey('account-restoring'),
    icon: Icons.account_circle_outlined,
    title: context.l10n.accountRestoring,
    trailing: const SizedBox.square(
      dimension: 20,
      child: CircularProgressIndicator(strokeWidth: 2),
    ),
  );
}

class _SignedOutRows extends StatelessWidget {
  const _SignedOutRows();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      children: [
        KdNavRow(
          icon: Icons.account_circle_outlined,
          title: l.accountNotSignedIn,
          subtitle: l.accountNotSignedInHint,
          trailing: const SizedBox.shrink(),
        ),
        Divider(height: 1, indent: KdTokens.s16, color: context.kd.outline),
        KdNavRow(
          key: const ValueKey('account-sign-in'),
          icon: Icons.login_rounded,
          title: l.signInAction,
          onTap: () => unawaited(showSignInSheet(context)),
        ),
      ],
    );
  }
}

class _SignedInRows extends StatefulWidget {
  const _SignedInRows({required this.user, required this.onSignInAgain});

  final AccountUser user;

  /// Signs out and in again; the rows themselves are gone once the account is signed out.
  final VoidCallback onSignInAgain;

  @override
  State<_SignedInRows> createState() => _SignedInRowsState();
}

class _SignedInRowsState extends State<_SignedInRows> {
  bool _busy = false;

  Future<void> _signOut() async {
    setState(() => _busy = true);
    await signOutWithFeedback(context);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _turnOnTwoStep() async {
    final result = await TwoStepSetupPage.open(context);
    if (result == TwoStepSetupResult.signInAgain) widget.onSignInAgain();
  }

  Future<void> _turnOffTwoStep() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final message = context.l10n.twoStepDisabledToast;
    if (await showTwoStepDisableSheet(context)) showToastOn(messenger, message);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final user = widget.user;
    return Column(
      children: [
        if (needsTwoStepReminder(user))
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s16, KdTokens.s16, 0),
            child: TwoStepNotice(onTurnOn: () => unawaited(_turnOnTwoStep())),
          )
        else if (needsSignInAgain(user))
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s16, KdTokens.s16, 0),
            child: TwoStepSignInAgainNotice(onSignInAgain: widget.onSignInAgain),
          ),
        Padding(
          padding: const EdgeInsets.all(KdTokens.s16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AccountAvatar(user: user, size: 44),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      accountLabel(user),
                      key: const ValueKey('account-name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      l.accountUsername(user.username),
                      key: const ValueKey('account-username'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                    if (user.isAdmin || user.totpEnabled) ...[
                      const SizedBox(height: KdTokens.s8),
                      Wrap(
                        spacing: KdTokens.s8,
                        runSpacing: KdTokens.s8,
                        children: [
                          if (user.isAdmin)
                            KdStatusPill(
                              label: l.accountAdmin,
                              tone: KdTone.accent,
                              icon: Icons.admin_panel_settings_outlined,
                            ),
                          if (user.totpEnabled)
                            KdStatusPill(
                              label: l.accountTwoStep,
                              tone: KdTone.success,
                              icon: Icons.verified_user_outlined,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, indent: KdTokens.s16, color: t.outline),
        KdNavRow(
          key: const ValueKey('account-two-step'),
          icon: Icons.verified_user_outlined,
          title: l.twoStepTitle,
          subtitle: user.totpEnabled ? l.twoStepRowOn : l.twoStepRowOff,
          trailing: Text(
            user.totpEnabled ? l.twoStepDisableAction : l.twoStepEnableAction,
            style: text.labelLarge!.copyWith(
              color: user.totpEnabled ? t.danger : t.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          onTap: () => unawaited(user.totpEnabled ? _turnOffTwoStep() : _turnOnTwoStep()),
        ),
        Divider(height: 1, indent: KdTokens.s16, color: t.outline),
        KdNavRow(
          key: const ValueKey('account-recent-logins'),
          icon: Icons.history_rounded,
          title: l.recentLoginsTitle,
          subtitle: l.recentLoginsHint,
          onTap: () => unawaited(RecentLoginsPage.open(context)),
        ),
        Divider(height: 1, indent: KdTokens.s16, color: t.outline),
        KdNavRow(
          key: const ValueKey('account-sign-out'),
          icon: Icons.logout_rounded,
          tone: KdTone.danger,
          title: l.accountSignOut,
          trailing: _busy
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const SizedBox.shrink(),
          onTap: _busy ? null : () => unawaited(_signOut()),
        ),
      ],
    );
  }
}
