import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_navigation.dart';
import 'account_actions.dart';
import 'account_support.dart';

/// Window width below which the header drops the name and the button label.
const double _kCompactWidth = 560;

/// Sign-in state at the top of the home page: a "Sign in" button, or the
/// signed-in user with a menu. While the account of the previous run is being
/// restored it shows a quiet spinner that cannot be clicked. Renders nothing
/// when the client has no accounts.
class AccountHeaderEntry extends StatefulWidget {
  const AccountHeaderEntry({super.key});

  @override
  State<AccountHeaderEntry> createState() => _AccountHeaderEntryState();
}

class _AccountHeaderEntryState extends State<AccountHeaderEntry> {
  @override
  Widget build(BuildContext context) {
    final account = accountServiceOrNull();
    if (account == null) return const SizedBox.shrink();
    // The header row gives its children unbounded width, so the window width
    // decides when the entry gets compact.
    final compact = MediaQuery.sizeOf(context).width < _kCompactWidth;
    return StreamBuilder<AccountUser?>(
      initialData: account.currentUser,
      stream: account.userChanges,
      builder: (context, snapshot) {
        final user = snapshot.data;
        if (account.restoring) return const _Restoring();
        if (user == null) {
          return _SignInButton(
            compact: compact,
            onPressed: () => unawaited(AccountActions.signIn(this.context)),
          );
        }
        return _UserMenu(
          user: user,
          compact: compact,
          onSignOut: () => unawaited(AccountActions.signOut(this.context)),
        );
      },
    );
  }
}

class _Restoring extends StatelessWidget {
  const _Restoring();

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.accountRestoring;
    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        child: const SizedBox.square(
          key: ValueKey('header-restoring'),
          dimension: 36,
          child: Center(
            child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          ),
        ),
      ),
    );
  }
}

class _SignInButton extends StatelessWidget {
  const _SignInButton({required this.compact, required this.onPressed});

  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (compact) {
      return KdIconButton(
        icon: Icons.person_outline_rounded,
        tooltip: l.signInAction,
        size: 36,
        iconSize: 20,
        onPressed: onPressed,
      );
    }
    // A text button: signing in is optional, so it does not need a frame to be found.
    return TextButton.icon(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
      ),
      onPressed: onPressed,
      icon: const Icon(Icons.person_outline_rounded, size: 18),
      label: Text(l.signInAction),
    );
  }
}

class _UserMenu extends StatelessWidget {
  const _UserMenu({required this.user, required this.compact, required this.onSignOut});

  final AccountUser user;
  final bool compact;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = accountLabel(user);
    return MenuAnchor(
      menuChildren: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
          child: Semantics(
            container: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 180, maxWidth: 260),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall,
                  ),
                  Text(
                    '@${user.username}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ],
              ),
            ),
          ),
        ),
        const Divider(height: 8),
        MenuItemButton(
          leadingIcon: const Icon(Icons.manage_accounts_outlined, size: 18),
          onPressed: HomeNavigation.openSettings,
          child: Text(l.accountMenuSettings),
        ),
        const Divider(height: 8),
        MenuItemButton(
          leadingIcon: const Icon(Icons.logout_rounded, size: 18),
          onPressed: onSignOut,
          child: Text(l.accountSignOutAction),
        ),
      ],
      builder: (context, controller, _) {
        final open = controller.isOpen;
        return Tooltip(
          message: l.accountMenuTooltip(name),
          child: Semantics(
            button: true,
            expanded: open,
            label: l.accountMenuTooltip(name),
            excludeSemantics: true,
            onTap: () => open ? controller.close() : controller.open(),
            child: Material(
              color: open ? t.surfaceSunken : Colors.transparent,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              child: InkWell(
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                hoverColor: t.surfaceSunken,
                focusColor: t.accentSoft,
                onTap: () => open ? controller.close() : controller.open(),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AccountAvatar(user: user, size: 28),
                      if (!compact) ...[
                        const SizedBox(width: KdTokens.s8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 140),
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.labelLarge!.copyWith(color: t.textPrimary),
                          ),
                        ),
                      ],
                      const SizedBox(width: KdTokens.s4),
                      Icon(
                        open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                        size: 18,
                        color: t.textTertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
