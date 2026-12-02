import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/routes.dart';
import 'account_settings.dart';
import 'account_support.dart';
import 'sign_in_sheet.dart';

enum _MenuAction { addressBooks, settings, signOut }

/// Sign-in state in the header of the home page: a sign-in button, or the
/// signed-in user's avatar, which opens a small menu. While the account of the
/// previous run is being restored it shows a quiet spinner that cannot be
/// tapped. Renders nothing when the client has no accounts.
class AccountHeaderEntry extends StatelessWidget {
  const AccountHeaderEntry({super.key});

  Future<void> _openMenu(BuildContext context, AccountUser user) async {
    final l = context.l10n;
    final action = await showKdSheet<_MenuAction>(
      context,
      title: accountLabel(user),
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        child: KdListGroup(
          children: [
            KdNavRow(
              key: const ValueKey('account-menu-books'),
              icon: Icons.collections_bookmark_outlined,
              title: l.addressBookTitle,
              onTap: () => Navigator.pop(sheet, _MenuAction.addressBooks),
            ),
            KdNavRow(
              icon: Icons.manage_accounts_outlined,
              title: l.accountMenuSettings,
              onTap: () => Navigator.pop(sheet, _MenuAction.settings),
            ),
            KdNavRow(
              icon: Icons.logout_rounded,
              tone: KdTone.danger,
              title: l.accountSignOut,
              trailing: const SizedBox.shrink(),
              onTap: () => Navigator.pop(sheet, _MenuAction.signOut),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    switch (action) {
      case _MenuAction.addressBooks:
        unawaited(AppRoutes.openAddressBook(context));
      case _MenuAction.settings:
        unawaited(AppRoutes.openSettings(context));
      case _MenuAction.signOut:
        unawaited(signOutWithFeedback(context));
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = accountServiceOrNull();
    if (account == null) return const SizedBox.shrink();
    final l = context.l10n;
    return StreamBuilder<AccountUser?>(
      initialData: account.currentUser,
      stream: account.userChanges,
      builder: (context, snapshot) {
        final user = snapshot.data;
        if (account.restoring) {
          return Semantics(
            label: l.accountRestoring,
            child: const SizedBox.square(
              key: ValueKey('header-restoring'),
              dimension: kdMinTouchTarget,
              child: Center(
                child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          );
        }
        if (user == null) {
          return KdIconButton(
            key: const ValueKey('header-sign-in'),
            icon: Icons.account_circle_outlined,
            tooltip: l.signInAction,
            size: kdMinTouchTarget,
            iconSize: 24,
            onPressed: () => unawaited(showSignInSheet(context)),
          );
        }
        final name = accountLabel(user);
        return Semantics(
          button: true,
          label: l.accountHeaderTooltip(name),
          excludeSemantics: true,
          child: Tooltip(
            message: l.accountHeaderTooltip(name),
            child: InkResponse(
              key: const ValueKey('header-account'),
              onTap: () => unawaited(_openMenu(context, user)),
              radius: 24,
              child: SizedBox.square(
                dimension: kdMinTouchTarget,
                child: Center(child: AccountAvatar(user: user, size: 32)),
              ),
            ),
          ),
        );
      },
    );
  }
}
