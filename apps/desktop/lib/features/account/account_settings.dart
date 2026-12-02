import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../settings/settings_widgets.dart';
import 'account_actions.dart';
import 'account_support.dart';
import 'recent_logins_dialog.dart';
import 'two_step_disable_dialog.dart';
import 'two_step_notice.dart';
import 'two_step_setup_dialog.dart';
import 'two_step_support.dart';

/// Below this width the button goes under the text, like [SettingTile] does.
const double _kStackBreakpoint = 540;

/// The "Account" section of the settings page. Renders nothing (not even its
/// gap) when the client has no accounts.
class AccountSettingsSection extends StatefulWidget {
  const AccountSettingsSection({super.key});

  @override
  State<AccountSettingsSection> createState() => _AccountSettingsSectionState();
}

class _AccountSettingsSectionState extends State<AccountSettingsSection> {
  bool _signingOut = false;

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    try {
      await AccountActions.signOut(context);
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  Future<void> _turnOnTwoStep() async {
    final result = await showTwoStepSetupDialog(context);
    if (result == TwoStepSetupResult.signInAgain && mounted) await _signInAgain();
  }

  Future<void> _turnOffTwoStep() async {
    final off = await showTwoStepDisableDialog(context);
    if (off && mounted) showKdToast(context, context.l10n.twoStepDisabledToast);
  }

  Future<void> _signInAgain() => AccountActions.signInAgain(context);

  @override
  Widget build(BuildContext context) {
    final account = accountServiceOrNull();
    if (account == null) return const SizedBox.shrink();
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(top: KdTokens.s24),
      child: SettingsSection(
        title: l.accountSectionTitle,
        children: [
          StreamBuilder<AccountUser?>(
            initialData: account.currentUser,
            stream: account.userChanges,
            builder: (context, snapshot) {
              final user = snapshot.data;
              if (account.restoring) {
                return _AccountTile(
                  key: const ValueKey('account-restoring'),
                  leading: const _TileIcon(busy: true),
                  title: l.accountRestoring,
                  subtitle: '',
                  action: const SizedBox.shrink(),
                );
              }
              if (user == null) {
                return _AccountTile(
                  key: const ValueKey('account-signed-out'),
                  leading: const _TileIcon(),
                  title: l.accountSignedOutTitle,
                  subtitle: l.accountSignedOutHint,
                  action: FilledButton(
                    key: const ValueKey('account-sign-in'),
                    onPressed: () => unawaited(AccountActions.signIn(this.context)),
                    child: Text(l.signInAction),
                  ),
                );
              }
              final tile = _AccountTile(
                key: const ValueKey('account-signed-in'),
                leading: AccountAvatar(user: user, size: 40),
                title: accountLabel(user),
                subtitle: '@${user.username}',
                pills: [
                  if (user.isAdmin)
                    KdStatusPill(
                      label: l.accountAdminPill,
                      tone: KdTone.accent,
                      dot: false,
                      icon: Icons.admin_panel_settings_outlined,
                    ),
                  if (user.totpEnabled)
                    KdStatusPill(
                      label: l.accountTotpPill,
                      tone: KdTone.success,
                      dot: false,
                      icon: Icons.verified_user_outlined,
                    ),
                ],
                action: OutlinedButton(
                  key: const ValueKey('account-sign-out'),
                  onPressed: _signingOut ? null : () => unawaited(_signOut()),
                  child: _signingOut
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: KdTokens.s8),
                            Text(l.accountSigningOut),
                          ],
                        )
                      : Text(l.accountSignOutAction),
                ),
              );
              final t = context.kd;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (needsTwoStepReminder(user)) ...[
                    const SizedBox(height: KdTokens.s16),
                    TwoStepNotice(onTurnOn: () => unawaited(_turnOnTwoStep())),
                    Divider(color: t.outline),
                  ] else if (needsSignInAgain(user)) ...[
                    const SizedBox(height: KdTokens.s16),
                    TwoStepSignInAgainNotice(onSignInAgain: () => unawaited(_signInAgain())),
                    Divider(color: t.outline),
                  ],
                  tile,
                  Divider(color: t.outline),
                  SettingTile(
                    title: l.twoStepTitle,
                    hint: user.totpEnabled ? l.twoStepRowOn : l.twoStepRowOff,
                    child: user.totpEnabled
                        ? OutlinedButton(
                            key: const ValueKey('two-step-disable'),
                            onPressed: () => unawaited(_turnOffTwoStep()),
                            child: Text(l.twoStepDisableAction),
                          )
                        : OutlinedButton(
                            key: const ValueKey('two-step-enable'),
                            onPressed: () => unawaited(_turnOnTwoStep()),
                            child: Text(l.twoStepEnableAction),
                          ),
                  ),
                  Divider(color: t.outline),
                  SettingTile(
                    title: l.recentLoginsTitle,
                    hint: l.recentLoginsHint,
                    child: OutlinedButton(
                      key: const ValueKey('account-recent-logins'),
                      onPressed: () => unawaited(showRecentLoginsDialog(this.context)),
                      child: Text(l.recentLoginsOpen),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Icon of the signed-out tile, in the style of the server tile; a spinner
/// while the account is being restored.
class _TileIcon extends StatelessWidget {
  const _TileIcon({this.busy = false});

  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
      ),
      child: busy
          ? const Center(
              child: SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : Icon(Icons.person_outline_rounded, size: 21, color: t.accent),
    );
  }
}

/// Identity (or invitation) on the left, one button on the right; under the
/// text when there is not enough room.
class _AccountTile extends StatelessWidget {
  const _AccountTile({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.action,
    this.pills = const [],
  });

  final Widget leading;
  final String title;
  final String subtitle;
  final Widget action;
  final List<Widget> pills;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final info = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        leading,
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14.5),
              ),
              const SizedBox(height: 2),
              Text(subtitle, style: text.bodySmall!.copyWith(color: t.textTertiary)),
              if (pills.isNotEmpty) ...[
                const SizedBox(height: KdTokens.s8),
                Wrap(spacing: KdTokens.s8, runSpacing: KdTokens.s8, children: pills),
              ],
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
      child: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth >= _kStackBreakpoint) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: info),
                const SizedBox(width: KdTokens.s16),
                action,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              info,
              const SizedBox(height: KdTokens.s12),
              Align(alignment: Alignment.centerLeft, child: action),
            ],
          );
        },
      ),
    );
  }
}
