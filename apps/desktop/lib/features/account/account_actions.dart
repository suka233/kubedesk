import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'account_support.dart';
import 'sign_in_dialog.dart';

/// Sign-in and sign-out with the toasts that tell the user how it went.
///
/// Pass the context of a widget that stays on screen while the account state
/// changes (a `State`'s own context, not that of the button that disappears).
abstract final class AccountActions {
  /// Opens the sign-in dialog; a successful sign-in is confirmed with a toast. With [username],
  /// the name is already filled in.
  static Future<void> signIn(BuildContext context, {String? username}) async {
    final signedIn = await showSignInDialog(context, username: username, announce: false);
    if (!signedIn || !context.mounted) return;
    final user = accountServiceOrNull()?.currentUser;
    // One toast: who signed in, and how adding this computer to My devices went.
    announceDeviceClaim(
      context,
      lead: user == null ? null : context.l10n.accountSignedInToast(accountLabel(user)),
    );
  }

  /// Signs the current account out and opens the sign-in dialog for the same name, so that the
  /// next session starts with the sign-in method the account has now.
  static Future<void> signInAgain(BuildContext context) async {
    final username = accountServiceOrNull()?.currentUser?.username;
    if (!await signOut(context) || !context.mounted) return;
    await signIn(context, username: username);
  }

  /// Signs out and shows a toast. Returns whether the sign-out worked.
  static Future<bool> signOut(BuildContext context) async {
    final account = accountServiceOrNull();
    if (account == null) return false;
    var ok = true;
    try {
      await account.signOut();
    } on Object {
      ok = false;
    }
    if (context.mounted) {
      final l = context.l10n;
      showKdToast(
        context,
        ok ? l.accountSignedOutToast : l.accountSignOutFailed,
        tone: ok ? KdTone.neutral : KdTone.danger,
      );
    }
    return ok;
  }
}
